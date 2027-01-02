defmodule Doppelgang.CardModel do
  @moduledoc """
  How much is a card worth to a drafter? A small neural network gives each
  card a value from its attributes (`features/1`: what `Doppelgang.DeckModel`
  reads of a card, without its rating, plus its colours, types, how many
  abilities, triggers and static abilities it has, and how much text), never
  from its name, so it rates a cube it has never seen. A deck's strength is
  the sum of its cards' values, and the chance that deck A beats deck B is
  `sigmoid(strength(A) - strength(B) + play)`: fitted on drafted decks playing
  each other (`mix doppelgang.deck_data`, `mix doppelgang.card_model`), the
  values are what each card added to its decks' results.

  One level further, a card's worth depends on the deck it is in: each card
  also gets a correction per deck kind (`kinds/0`: a deck's colour pair, see
  `deck_kind/1`), fitted jointly with the rest and pulled hard towards zero
  (`deck_decay:` of `fit/5`), so a kind with little data falls back on the
  cube's value. A model without them (no `deck_offsets`) values cards as before.

  Added to what the network says of a card is what its part says that reads all of what the card is, among the cards of its
  environment (`Doppelgang.CardNet`).

  `values/3` turns them into ratings for `Doppelgang.Draft` and
  `Doppelgang.Deckbuilder` (`%{name => rating}`, on `Doppelgang.Rating`'s
  scale), in place of `Doppelgang.Rating.values/1`.
  """

  import Nx.Defn

  alias Doppelgang.{Card, CardNet, CardRows, DeckModel, Rating}

  @colours [:W, :U, :B, :R, :G]
  @types [:artifact, :enchantment, :instant, :sorcery, :planeswalker]

  @names (DeckModel.card_names() -- ["rating"]) ++
           Enum.map(@colours, &"#{&1}") ++
           Enum.map(@types, &to_string/1) ++
           [
             "legendary",
             "activated abilities",
             "triggers",
             "static abilities",
             "keywords",
             "words of text"
           ]

  # Read by the value network only (other models take `features/1` as it was).
  @extra_names [
    "flash",
    "alternative cost",
    "free alternative cost",
    "divided effect",
    "double strike power",
    "stats over cheapest cost"
  ]

  # What a land is (all zero for a spell): intrinsic to the card, never to the deck it is in.
  @land_names [
    "colours made",
    "colours fetched",
    "enters tapped",
    "enters tapped unless",
    "life cost",
    "cycling",
    "other abilities",
    "creature land",
    "draws cards"
  ]
  # The card among the cards its deck could play (`CardModel.Context`).
  @model_names @names ++
                 @extra_names ++
                 @land_names ++
                 Enum.map(Doppelgang.Traits.names(), &"trait: #{&1}") ++
                 Doppelgang.CardModel.Context.names()

  @doc "The names of a card's features, in `features/1`'s order."
  def names, do: @names

  @doc "A card's features (`names/0`), as floats."
  def features(%Card{} = card) do
    colours = Card.colours(card)
    statics = length(card.statics || []) + if(card.static, do: 1, else: 0)
    words = (card.text || "") |> String.split() |> length()

    (Enum.drop(DeckModel.card_vector(card), -1) ++
       Enum.map(@colours, &flag(&1 in colours)) ++
       Enum.map(@types, &flag(&1 in card.types)) ++
       [
         flag(:legendary in card.supertypes),
         Enum.count(card.abilities, &(&1.kind == :activated)),
         length(card.triggers),
         statics,
         Enum.count(card.keywords, &is_atom/1),
         min(words, 120) / 10
       ])
    |> Enum.map(&(&1 * 1.0))
  end

  @doc "The names of the value network's features: `names/0` and what only it reads."
  def model_names, do: @model_names

  @doc "The names of the land features among `model_names/0`."
  def land_names, do: @land_names

  @no_context List.duplicate(0.0, length(Doppelgang.CardModel.Context.names()))

  @doc """
  A card's features as the value network reads them (`model_names/0`); `context` is the card's row among the
  cards of its environment (`Doppelgang.CardModel.Context.row/2`), zeros where there is none.
  """
  def model_features(%Card{} = card, context \\ @no_context) do
    features(card) ++
      Enum.map(
        [
          flag(:flash in card.keywords),
          flag(card.alternative_costs != []),
          flag(Enum.any?(card.alternative_costs, &free?/1)),
          flag(divided?(card)),
          if(:double_strike in card.keywords and is_integer(card.power), do: card.power, else: 0),
          stats_over_cheapest_cost(card)
        ],
        &(&1 * 1.0)
      ) ++ land_features(card) ++ Doppelgang.Traits.vector(card) ++ context
  end

  @doc """
  Whether `model` reads land features (`model_names/0`'s land entries), and so values lands
  itself rather than leaving them to `Doppelgang.Rating.heuristic/1`.
  """
  def reads_lands?(model), do: Map.get(model, :lands, "colours made" in model.names)

  @doc "`model` knowing where its cards are played: an environment and a deck's colours (`[]` for all)."
  def placed(model, environment, colours),
    do: Map.put(model, :place, {environment, Enum.sort(colours)})

  @doc """
  `model` reading all of `model_names/0`, rating every card as it did (`Doppelgang.Widen`). One that
  never saw a land feature still leaves lands to the heuristic, until it is fitted again.
  """
  def widen(%{names: @model_names} = model), do: units(model)

  def widen(%{names: names, params: {w1, b1, w2, u, play}} = model) do
    wide = &Doppelgang.Widen.tensor(&1, names, @model_names, &2)

    units(%{
      Map.put(model, :lands, reads_lands?(model))
      | names: @model_names,
        mean: wide.(model.mean, 0.0),
        sd: wide.(model.sd, 1.0),
        params: {wide.(w1, 0.0), b1, w2, wide.(u, 0.0), play}
    })
  end

  # Hidden units it hasn't got yet read at random and say nothing.
  defp units(%{params: {w1, b1, w2, u, play}} = model) do
    {k, have} = Nx.shape(w1)
    more = Doppelgang.NetSizes.units(:card) - have

    if more <= 0 do
      model
    else
      fresh =
        more
        |> Doppelgang.Net.spare(k)
        |> Nx.from_binary(:f32, backend: Nx.BinaryBackend)
        |> Nx.reshape({more, k})
        |> Nx.transpose()

      zeros = Nx.broadcast(Nx.tensor(0.0, type: :f32, backend: Nx.BinaryBackend), {more})
      join = fn a, b, axis -> Nx.concatenate([binary(a), b], axis: axis) end
      %{model | params: {join.(w1, fresh, 1), join.(b1, zeros, 0), join.(w2, zeros, 0), u, play}}
    end
  end

  # The land features in `@land_names` order: the colours its mana abilities make, the colours
  # a fetch finds, how it enters, what it costs, and what else it does.
  defp land_features(card) do
    if Card.land?(card) do
      text = card.text || ""
      colours = @colours

      made =
        for %{kind: :mana, add: add} <- Card.abilities(card),
            key <- Map.keys(add),
            c <- Doppelgang.Mana.colours_of(key),
            c in colours,
            uniq: true,
            do: c

      conditional = text =~ ~r/enters tapped unless|you may pay \d+ life\. If you don't/i

      [
        length(made),
        if(Card.fetch?(card), do: length(Doppelgang.Cube.colours(card)), else: 0),
        flag(not conditional and text =~ ~r/enters tapped/i),
        flag(conditional),
        flag(text =~ ~r/pay \d+ life|deals? \d+ damage to you/i),
        flag(text =~ ~r/cycling/i),
        Enum.count(Card.abilities(card), &(&1.kind not in [:mana, :activated])),
        flag(text =~ ~r/becomes? a [^.]*creature/i),
        flag(text =~ ~r/draw a card|draw \w+ cards/i)
      ]
      |> Enum.map(&(&1 * 1.0))
    else
      List.duplicate(0.0, length(@land_names))
    end
  end

  # Power (twice it with double strike) and toughness beyond two for each mana of the cheapest
  # way to cast it: a card with a free alternative cost counts as costing what the card it
  # exiles or discards does, two mana.
  defp stats_over_cheapest_cost(card) do
    if Card.creature?(card) and is_integer(card.power) and is_integer(card.toughness) do
      power = if :double_strike in card.keywords, do: 2 * card.power, else: card.power
      cost = if Enum.any?(card.alternative_costs, &free?/1), do: 2, else: Card.mana_value(card)
      power + card.toughness - 2 * min(cost, Card.mana_value(card))
    else
      0
    end
  end

  # An alternative cost with no mana in it ("exile a red card from your hand").
  defp free?(%{cost: cost}), do: not Enum.any?(cost, &match?({:mana, _}, &1))

  # Damage or counters divided among targets: one effect that can reach several.
  defp divided?(card) do
    inspect([card.triggers, card.abilities, card.spell]) =~ ":divided"
  end

  # The `names` columns of `model_features/2` for each card, among the cards of `place` (`{environment, colours}`).
  defp matrix(cards, names, place) do
    index = @model_names |> Enum.with_index() |> Map.new()
    picks = Enum.map(names, &Map.fetch!(index, &1))

    Enum.map(cards, fn card ->
      all =
        card |> model_features(Doppelgang.CardModel.Context.row(place, card)) |> List.to_tuple()

      Enum.map(picks, &elem(all, &1))
    end)
  end

  @doc """
  What `model`'s values are divided by for its ratings (`spread_as/3`): a belief that proved too strong is worth fewer
  log-odds, but as good a card beside the others as before. 1.0 for a model never corrected.
  """
  def unit(model), do: Map.get(model, :unit, 1.0)

  @doc "The inputs of `model`'s network for each card (`model.names`), as they are, before the network scales them."
  def inputs(model, cards), do: matrix(cards, model.names, model[:place])

  @doc """
  `model` whose network says `scale` times what it said, and `worths.(i)` more for each one that input `i` (its place in
  `model.names`) is: exactly, what is linear needs no fitting. What that is worth to `spells` on average is given to lands
  too: nothing was learned of those.
  """
  def more(model, worths, scale, spells) do
    {w1, b1, w2, u, play} = model.params
    n = length(model.names)
    by = Nx.tensor(for(i <- 0..(n - 1), do: Map.get(worths, i, 0.0)), type: :f32)
    land = Enum.find_index(model.names, &(&1 == "trait: land"))

    by =
      if land && spells != [] do
        level =
          model
          |> inputs(spells)
          |> Nx.tensor(type: :f32)
          |> Nx.dot(by)
          |> Nx.mean()
          |> Nx.to_number()

        Nx.put_slice(by, [land], Nx.tensor([level], type: :f32))
      else
        by
      end

    u = u |> Nx.multiply(scale) |> Nx.add(Nx.multiply(by, model.sd))
    params = {w1, b1, Nx.multiply(w2, scale), u, play}

    CardNet.times(%{model | params: map(params, &Nx.backend_copy(&1, Nx.BinaryBackend))}, scale)
  end

  @doc """
  `model` with ratings (`Doppelgang.DeckNets.ratings/1`) spread as wide over `cards` as those of `before`: the networks that
  read them learned from ratings of that spread. A fit may say which cards are better and by how much beside the others,
  not that all differences are larger now: said turn after turn, they would grow without end.
  """
  def spread_as(model, before, cards) do
    wide = fn m -> m |> predict(cards) |> Nx.standard_deviation() |> Nx.to_number() end
    {now, was} = {wide.(model), wide.(before)}

    if now > 1.0e-6 and was > 1.0e-6,
      do: Map.put(model, :unit, unit(before) * now / was),
      else: model
  end

  defp flag(true), do: 1.0
  defp flag(false), do: 0.0

  ## Values

  @doc """
  The cards' values by `model`, in log-odds a deck gains with each: a
  tensor, every card in one batch.
  """
  def predict(model, cards, kind \\ nil) do
    values = plain(model, cards)

    values =
      if CardNet.on?(model),
        do: Nx.add(values, Nx.tensor(CardNet.says(model, seen(model, cards)), type: :f32)),
        else: values

    values =
      case Map.get(model, :offsets, %{}) do
        offsets when offsets == %{} ->
          values

        offsets ->
          Nx.add(values, Nx.tensor(Enum.map(cards, &Map.get(offsets, &1.name, 0.0)), type: :f32))
      end

    case {kind, Map.get(model, :deck_offsets, %{})} do
      {nil, _} ->
        values

      {_, deck_offsets} when deck_offsets == %{} ->
        values

      {kind, deck_offsets} ->
        Nx.add(
          values,
          Nx.tensor(Enum.map(cards, &correction(deck_offsets, &1.name, kind)), type: :f32)
        )
    end
  end

  # What the network says of cards without its part, and what the part reads of them.
  defp plain(model, cards) do
    x = cards |> matrix(model.names, model[:place]) |> Nx.tensor(type: :f32)
    card_values(model.params, Nx.divide(Nx.subtract(x, model.mean), model.sd))
  end

  defp seen(model, cards) do
    {environment, colours} = model[:place] || {nil, []}
    CardRows.worth(cards, CardRows.about(environment), colours)
  end

  defp correction(deck_offsets, name, kind),
    do: deck_offsets |> Map.get(name, %{}) |> Map.get(kind, 0.0)

  @kinds for(a <- 0..4, b <- (a + 1)..4//1, do: "#{Enum.at(@colours, a)}#{Enum.at(@colours, b)}") ++
           Enum.map(@colours, &to_string/1) ++ ["C"]

  @doc """
  The deck kinds: each colour pair ("WU", "WB", ... in WUBRG order), each
  single colour ("W"), and "C" for a deck with no coloured spell.
  """
  def kinds, do: @kinds

  @doc "The colour-pair kinds of `kinds/0`."
  def pairs, do: Enum.filter(@kinds, &(String.length(&1) == 2))

  @doc """
  A deck's kind (`kinds/0`) from its cards: its two main colours, those
  with the most spells (a gold spell counts in each of its colours; ties go
  to WUBRG order). A deck of one colour is that colour's kind, so are decks
  splashing a third colour or more of the same two mains, and a deck with no
  coloured spell is "C".
  """
  def deck_kind(cards) do
    counts =
      for card <- cards, not Card.land?(card), colour <- Card.colours(card), reduce: %{} do
        acc -> Map.update(acc, colour, 1, &(&1 + 1))
      end

    counts
    |> Enum.sort_by(fn {colour, n} -> {-n, Enum.find_index(@colours, &(&1 == colour))} end)
    |> Enum.take(2)
    |> Enum.map(&elem(&1, 0))
    |> Enum.sort_by(fn colour -> Enum.find_index(@colours, &(&1 == colour)) end)
    |> case do
      [] -> "C"
      colours -> Enum.map_join(colours, &to_string/1)
    end
  end

  @doc """
  Each kind's corrections as rating points (`%{kind => %{name => points}}`,
  `scale` points per unit of log-odds as for `values/3`), for the spells of
  `cards` the model has corrections for; empty for a model without any.
  """
  def deck_values(model, cards, opts \\ []) do
    scale = Keyword.get(opts, :scale, 2.5)
    deck_offsets = Map.get(model, :deck_offsets, %{})
    names = cards |> Enum.reject(&Card.land?/1) |> Enum.map(& &1.name) |> Enum.uniq()

    if deck_offsets == %{} do
      %{}
    else
      Map.new(@kinds, fn kind ->
        {kind,
         for(name <- names, c = correction(deck_offsets, name, kind), c != 0.0, into: %{}) do
           {name, scale * c}
         end}
      end)
    end
  end

  @doc "One card's value by `model` (`predict/2`)."
  def value(model, %Card{} = card), do: model |> predict([card]) |> Nx.to_flat_list() |> hd()

  @doc """
  Ratings for drafting `cards` (`%{name => rating}`): each spell's value
  around the cube's average, `scale` rating points per unit of log-odds
  (default 2.5, about 10 points per 100% of win rate, the scale of
  `Doppelgang.Rating.learned/2`), centred on the average rating the
  heuristic gives the cube's spells. Lands are valued by the network too, on the same scale,
  when it reads land features (`reads_lands?/1`); otherwise they keep the heuristic's rating.
  What a land does for the colours of the deck it lands in is for the drafter to weigh.
  """
  def values(model, cards, opts \\ []) do
    scale = Keyword.get(opts, :scale, 2.5)
    heuristic = Rating.heuristic(cards)
    uniq = Enum.uniq_by(cards, & &1.name)
    {lands, spells} = Enum.split_with(uniq, &Card.land?/1)
    lands = if reads_lands?(model), do: lands, else: []

    if spells == [] do
      heuristic
    else
      raw = predict(model, spells)
      mean = Nx.mean(raw)
      level = Nx.mean(Nx.tensor(Enum.map(spells, &heuristic[&1.name]), type: :f32))
      ratings = rescale(raw, level, scale, mean) |> Nx.to_flat_list()
      named = Map.new(Enum.zip(Enum.map(spells, & &1.name), ratings))

      land_ratings =
        if lands == [] do
          %{}
        else
          lands
          |> then(&predict(model, &1))
          |> rescale(level, scale, mean)
          |> Nx.to_flat_list()
          |> then(&Map.new(Enum.zip(Enum.map(lands, fn l -> l.name end), &1)))
        end

      heuristic |> Map.merge(named) |> Map.merge(land_ratings)
    end
  end

  defnp(rescale(raw, level, scale, mean), do: Nx.max(level + scale * (raw - mean), 0.0))

  @doc "Saves a model (`fit/5`), its tensors copied off EXLA so the file is plain data."
  def save(model, path \\ "priv/card_model.etf") do
    model =
      model
      |> CardNet.packed_for_file()
      |> Map.update!(:mean, &binary/1)
      |> Map.update!(:sd, &binary/1)
      |> Map.update!(:params, fn params ->
        params |> Tuple.to_list() |> Enum.map(&binary/1) |> List.to_tuple()
      end)

    File.write!(path, :erlang.term_to_binary(model, [:compressed]))
  end

  defp binary(t), do: Nx.backend_copy(t, Nx.BinaryBackend)

  @doc """
  The project's saved model for a draft `environment` (a cube's name, such as
  "on_a_stick", or a retail set's): its fine-tuned model,
  `priv/card_models/<environment>.etf`, or else the base,
  `priv/card_model.etf`; nil if there's neither. Loaded once.
  """
  def saved(environment \\ nil) do
    key = {__MODULE__, :saved, environment}

    case :persistent_term.get(key, :none) do
      :none ->
        priv = :code.priv_dir(:doppelgang)
        tuned = environment && Path.join([priv, "card_models", "#{environment}.etf"])
        base = Path.join(priv, "card_model.etf")

        model =
          cond do
            tuned && File.exists?(tuned) -> tuned |> load() |> widen() |> placed(environment, [])
            File.exists?(base) -> base |> load() |> widen() |> placed(environment, [])
            true -> nil
          end

        :persistent_term.put(key, model)
        model

      model ->
        model
    end
  end

  @doc "Loads a saved model (one saved as lists, before tensors, too)."
  def load(path \\ "priv/card_model.etf") do
    case path |> File.read!() |> :erlang.binary_to_term() |> CardNet.from_file() do
      %{params: _} = model ->
        model

      %{w1: w1} = old ->
        tensor = &Nx.tensor(&1, type: :f32)

        %{
          kind: :card_mlp,
          names: old.names,
          mean: tensor.(old.mean),
          sd: tensor.(old.sd),
          params:
            {w1 |> tensor.() |> Nx.transpose(), tensor.(old.b1), tensor.(old.w2), tensor.(old.u),
             tensor.(old.play)}
        }
    end
  end

  ## Fitting

  @doc """
  Fits a model. `cards`: the distinct `Doppelgang.Card`s the decks hold;
  `decks`: one list of card indexes (into `cards`) per deck; `games` and
  `held`: `{first, second, first_won?}` deck indexes, to fit on and to choose
  the step by. A deck holding two copies of a card (a retail draft's commons)
  counts it twice. Full-batch Adam. Options: `hidden:` (16), `steps:` (600),
  `rate:` (0.01), `decay:` (1.0e-3), `seed:`, `log:` (given `{step, loss,
  held loss}` every 20 steps), `environment:` (what the games are of, kept
  with the model).

  With `base:` (a fitted model) it fine-tunes the base for one draft
  environment instead: it starts from the base's weights and inputs'
  scaling, and `decay` pulls the weights towards the base's rather than
  towards zero, so an environment with few games stays close to the base
  and one with many learns what is worth more or less there. It also
  learns an offset for each of the environment's cards (`offsets:`, default
  true with a base), pulled towards zero by `card_decay:` (default 1.0e-3): what
  the environment's games say of a card beyond what its attributes do, for
  that environment alone (the model keeps them by name, `offsets`).

  With `deck_decay:` (default nil, none) it also learns a correction for each
  card in each deck kind (`deck_kind/1` of the deck holding it), what the
  games say of a card in that kind of deck beyond its value in the
  environment, pulled towards zero by `deck_decay` (the model keeps them by
  name and kind, `deck_offsets`).
  """
  def fit(cards, decks, games, held, opts \\ []) do
    hidden = Keyword.get(opts, :hidden, Doppelgang.NetSizes.units(:card))
    steps = Keyword.get(opts, :steps, 600)
    rate = Keyword.get(opts, :rate, 0.01)
    decay = Keyword.get(opts, :decay, 1.0e-3)
    log = Keyword.get(opts, :log, fn _ -> :ok end)
    base = Keyword.get(opts, :base)
    card_decay = Keyword.get(opts, :card_decay, 1.0e-3)
    mask = if Keyword.get(opts, :offsets, base != nil), do: 1.0, else: 0.0
    deck_decay = Keyword.get(opts, :deck_decay)
    dmask = if deck_decay, do: 1.0, else: 0.0
    deck_decay = deck_decay || 0.0
    rng = :rand.seed_s(:exsss, {Keyword.get(opts, :seed, 1), 7, 11})

    fnames = if base, do: base.names, else: model_names()
    place = Keyword.get(opts, :place, base && base[:place])
    x = cards |> matrix(fnames, place) |> Nx.tensor(type: :f32)

    {mean, sd} =
      if base,
        do: {base.mean, base.sd},
        else:
          {Nx.mean(x, axes: [0]),
           x
           |> Nx.standard_deviation(axes: [0])
           |> then(&Nx.select(Nx.less(&1, 1.0e-6), 1.0, &1))}

    z = Nx.divide(Nx.subtract(x, mean), sd)
    k = Nx.axis_size(z, 1)
    counts = entries(decks, kinds_of(cards, decks))
    nk = length(@kinds)

    params = if base, do: base.params, else: k |> initial(hidden, rng) |> elem(0)
    zeros = map(params, &Nx.broadcast(0.0, Nx.shape(&1)))
    # What the weights are pulled towards: zero, or the base's.
    anchor = base_weights(base && base.params, zeros)
    r = Nx.broadcast(Nx.tensor(0.0, type: :f32), {length(cards)})
    d = Nx.broadcast(Nx.tensor(0.0, type: :f32), {length(cards), nk})
    state = {params, r, d}
    zero_state = {zeros, Nx.broadcast(Nx.tensor(0.0, type: :f32), {length(cards)}), d}
    {a, b, y} = game_tensors(games)
    {ha, hb, hy} = game_tensors(held)

    {_, _, _, best} =
      Enum.reduce(1..steps, {state, zero_state, zero_state, {state, :infinity}}, fn t,
                                                                                    {state, m, v,
                                                                                     best} ->
        {state, m, v, l} =
          step(state, m, v, z, counts, a, b, y, anchor, {mask, dmask}, t,
            rate: rate,
            decay: decay,
            card_decay: card_decay,
            deck_decay: deck_decay
          )

        if rem(t, 20) == 0 do
          held_loss =
            Nx.to_number(
              loss(state, z, counts, ha, hb, hy, anchor, {0.0, 0.0, 0.0}, {mask, dmask})
            )

          log.({t, Nx.to_number(l), held_loss})
          best = if held_loss < elem(best, 1), do: {state, held_loss}, else: best
          {state, m, v, best}
        else
          {state, m, v, best}
        end
      end)

    {{params, r, d}, _} = best

    offsets =
      if mask == 1.0,
        do: cards |> Enum.map(& &1.name) |> Enum.zip(Nx.to_flat_list(r)) |> Map.new(),
        else: %{}

    %{
      kind: :card_mlp,
      names: fnames,
      environment: Keyword.get(opts, :environment),
      fine_tuned: base != nil,
      place: place,
      mean: mean,
      sd: sd,
      params: params,
      offsets: offsets,
      deck_offsets: if(dmask == 1.0, do: deck_offsets(cards, d), else: %{})
    }
  end

  defp deck_offsets(cards, d) do
    rows = Nx.to_list(d)

    for {card, row} <- Enum.zip(cards, rows), into: %{} do
      {card.name, @kinds |> Enum.zip(row) |> Enum.reject(&(elem(&1, 1) == 0.0)) |> Map.new()}
    end
  end

  # Each deck's kind index (`deck_kind/1`).
  defp kinds_of(cards, decks) do
    by_index = List.to_tuple(cards)

    Enum.map(decks, fn deck ->
      kind = deck |> Enum.map(&elem(by_index, &1)) |> deck_kind()
      Enum.find_index(@kinds, &(&1 == kind))
    end)
  end

  defp base_weights(nil, {w1, _, w2, u, _}), do: {w1, w2, u}
  defp base_weights({w1, _, w2, u, _}, _), do: {w1, w2, u}

  @doc "Held-out log loss and accuracy of `model` on `games` between `decks` of `cards`."
  def evaluate(_model, _cards, _decks, []), do: %{log_loss: 0.0, accuracy: 0.0}

  def evaluate(model, cards, decks, games) do
    {a, b, y} = game_tensors(games)
    entries = entries(decks, kinds_of(cards, decks))

    {log_loss, accuracy} =
      scores(predict(model, cards), deck_tensor(model, cards), entries, a, b, y, model.params)

    %{log_loss: Nx.to_number(log_loss), accuracy: Nx.to_number(accuracy)}
  end

  defp deck_tensor(model, cards) do
    deck_offsets = Map.get(model, :deck_offsets, %{})

    cards
    |> Enum.map(fn card -> Enum.map(@kinds, &correction(deck_offsets, card.name, &1)) end)
    |> Nx.tensor(type: :f32)
  end

  defnp scores(values, d, {zeros, deck, card, kidx}, a, b, y, {_, _, _, _, play}) do
    s = Nx.indexed_add(zeros, deck, Nx.take(values, card) + Nx.take(Nx.flatten(d), kidx))
    logit = Nx.take(s, a) - Nx.take(s, b) + play
    ce = Nx.max(logit, 0.0) - logit * y + Nx.log(1.0 + Nx.exp(-Nx.abs(logit)))
    {Nx.mean(ce), Nx.mean(Nx.equal(Nx.greater(logit, 0.0), y))}
  end

  # Every card of every deck: `{zeros, deck, card, kidx}`, a zero strength per deck and, entry by
  # entry, the deck's row, the card's index and its place in the cards-by-kinds corrections
  # (`card * kinds + deck's kind`), to sum each deck's card values.
  defp entries(decks, kinds) do
    nk = length(@kinds)

    pairs =
      for {{d, kind}, row} <- Enum.with_index(Enum.zip(decks, kinds)), c <- d, do: {row, c, kind}

    {Nx.broadcast(Nx.tensor(0.0, type: :f32), {length(decks)}),
     Nx.tensor(Enum.map(pairs, &[elem(&1, 0)])), Nx.tensor(Enum.map(pairs, &elem(&1, 1))),
     Nx.tensor(Enum.map(pairs, fn {_, c, kind} -> c * nk + kind end))}
  end

  defp game_tensors(games) do
    {Nx.tensor(Enum.map(games, &elem(&1, 0))), Nx.tensor(Enum.map(games, &elem(&1, 1))),
     Nx.tensor(Enum.map(games, &if(elem(&1, 2), do: 1.0, else: 0.0)), type: :f32)}
  end

  defp initial(k, hidden, rng) do
    {w1, rng} = normals(k * hidden, :math.sqrt(2 / k), rng)
    {w2, rng} = normals(hidden, :math.sqrt(1 / hidden) * 0.1, rng)

    {{Nx.tensor(w1, type: :f32) |> Nx.reshape({k, hidden}),
      Nx.broadcast(Nx.tensor(0.0), {hidden}), Nx.tensor(w2, type: :f32),
      Nx.broadcast(Nx.tensor(0.0), {k}), Nx.tensor(0.0)}, rng}
  end

  defp normals(n, sd, rng) do
    Enum.map_reduce(1..n, rng, fn _, rng ->
      {v, rng} = :rand.normal_s(rng)
      {v * sd, rng}
    end)
  end

  defp map({a, b, c, d, e}, f), do: {f.(a), f.(b), f.(c), f.(d), f.(e)}

  @doc """
  `model` with its network (not its corrections by name) moved towards saying `targets` of `cards`, each counting
  by its `weights`: what cards of a kind turned out to be worth is then what the network says of that kind. One card
  in five is left out, and the step kept is the one that says theirs best; if none does better than the network as
  it was, it stays. Options: `:steps` (300), `:rate` (0.003), `:decay` (1.0e-3, towards the weights it had).
  """
  def toward(model, cards, targets, weights, opts \\ []) do
    held? = fn card -> rem(:erlang.phash2(card.name), 5) == 0 end
    rows = Enum.zip([cards, targets, weights])
    {he, tr} = Enum.split_with(rows, fn {card, _, _} -> held?.(card) end)

    if length(tr) < 20 or length(he) < 4 do
      model
    else
      data = fn rows ->
        x =
          rows
          |> Enum.map(&elem(&1, 0))
          |> matrix(model.names, model[:place])
          |> Nx.tensor(type: :f32)

        {Nx.divide(Nx.subtract(x, model.mean), model.sd),
         Nx.tensor(Enum.map(rows, &elem(&1, 1)), type: :f32),
         Nx.tensor(Enum.map(rows, &elem(&1, 2)), type: :f32)}
      end

      {{z, t, w}, {hz, ht, hw}} = {data.(tr), data.(he)}
      anchor = model.params
      zeros = map(anchor, &Nx.multiply(&1, 0.0))
      rate = Keyword.get(opts, :rate, 0.003)
      decay = Keyword.get(opts, :decay, 1.0e-3)
      miss = fn params -> Nx.to_number(toward_loss(params, hz, ht, hw, anchor, 0.0)) end

      {best, _, _} =
        Enum.reduce(
          1..Keyword.get(opts, :steps, 300),
          {{anchor, miss.(anchor)}, {anchor, zeros, zeros}, 0},
          fn
            i, {best, {params, m, v}, _} ->
              {params, m, v} =
                toward_step(params, m, v, z, t, w, anchor, i, rate: rate, decay: decay)

              now = if rem(i, 10) == 0, do: miss.(params)
              best = if now && now < elem(best, 1), do: {params, now}, else: best
              {best, {params, m, v}, i}
          end
        )

      new = %{model | params: map(elem(best, 0), &Nx.backend_copy(&1, Nx.BinaryBackend))}
      with_part(model, new, {tr, he}, opts)
    end
  end

  # The part learns what the rest doesn't say of the cards.
  defp with_part(old, new, {tr, he}, opts) do
    {shared, _} = seen(old, [])
    about = CardRows.about(elem(old[:place] || {nil, []}, 0))
    colours = elem(old[:place] || {nil, []}, 1)

    rows = fn rows ->
      for {card, target, weight} <- rows do
        see = fn ->
          {_, own} = CardRows.worth([card], about, colours)
          {shared, own}
        end

        %{card: card, see: see, target: [target], weight: weight}
      end
    end

    base = fn net, rows ->
      net |> plain(Enum.map(rows, & &1.card)) |> Nx.to_list() |> Enum.map(&[&1])
    end

    opts = [least: 20, least_held: 4, batch: 16, epochs: 40, seed: Keyword.get(opts, :seed, 1)]
    {net, _} = CardNet.learn(old, new, {rows.(tr), rows.(he)}, base, :square, opts)
    net
  end

  defn toward_loss(params, z, t, w, anchor, decay) do
    {w1, _, w2, u, _} = params
    {a1, _, a2, a3, _} = anchor

    Nx.sum(w * (card_values(params, z) - t) ** 2) / Nx.sum(w) +
      decay * (Nx.sum((w1 - a1) ** 2) + Nx.sum((w2 - a2) ** 2) + Nx.sum((u - a3) ** 2))
  end

  defn toward_step(params, m, v, z, t, w, anchor, i, opts \\ []) do
    opts = keyword!(opts, rate: 0.003, decay: 1.0e-3)
    grads = grad(params, &toward_loss(&1, z, t, w, anchor, opts[:decay]))
    {p1, p2, p3, p4, p5} = params
    {g1, g2, g3, g4, _} = grads
    {m1, m2, m3, m4, m5} = m
    {v1, v2, v3, v4, v5} = v
    {p1, m1, v1} = adam(p1, g1, m1, v1, i, opts[:rate])
    {p2, m2, v2} = adam(p2, g2, m2, v2, i, opts[:rate])
    {p3, m3, v3} = adam(p3, g3, m3, v3, i, opts[:rate])
    {p4, m4, v4} = adam(p4, g4, m4, v4, i, opts[:rate])
    {{p1, p2, p3, p4, p5}, {m1, m2, m3, m4, m5}, {v1, v2, v3, v4, v5}}
  end

  defn card_values({w1, b1, w2, u, _play}, z) do
    Nx.dot(Nx.max(Nx.dot(z, w1) + b1, 0.0), w2) + Nx.dot(z, u)
  end

  defn loss(
         {{_, _, _, _, play} = params, r, d},
         z,
         {zeros, deck, card, kidx},
         a,
         b,
         y,
         {a1, a2, a3},
         {decay, card_decay, deck_decay},
         {mask, dmask}
       ) do
    values = card_values(params, z) + mask * r
    dvalues = dmask * Nx.take(Nx.flatten(d), kidx)
    s = Nx.indexed_add(zeros, deck, Nx.take(values, card) + dvalues)
    logit = Nx.take(s, a) - Nx.take(s, b) + play
    ce = Nx.max(logit, 0.0) - logit * y + Nx.log(1.0 + Nx.exp(-Nx.abs(logit)))
    {w1, _, w2, u, _} = params

    Nx.mean(ce) +
      decay * (Nx.sum((w1 - a1) ** 2) + Nx.sum((w2 - a2) ** 2) + Nx.sum((u - a3) ** 2)) +
      card_decay * Nx.sum(r * r) + deck_decay * Nx.sum(d * d)
  end

  defn step(
         {params, r, d} = state,
         {m, mr, md},
         {v, vr, vd},
         z,
         counts,
         a,
         b,
         y,
         anchor,
         masks,
         t,
         opts \\ []
       ) do
    opts = keyword!(opts, rate: 0.01, decay: 1.0e-3, card_decay: 1.0e-3, deck_decay: 1.0e-2)

    {l, {grads, gr, gd}} =
      value_and_grad(
        state,
        &loss(
          &1,
          z,
          counts,
          a,
          b,
          y,
          anchor,
          {opts[:decay], opts[:card_decay], opts[:deck_decay]},
          masks
        )
      )

    {r, mr, vr} = adam(r, gr, mr, vr, t, opts[:rate])
    {d, md, vd} = adam(d, gd, md, vd, t, opts[:rate])
    {p1, p2, p3, p4, p5} = params
    {g1, g2, g3, g4, g5} = grads
    {m1, m2, m3, m4, m5} = m
    {v1, v2, v3, v4, v5} = v
    {p1, m1, v1} = adam(p1, g1, m1, v1, t, opts[:rate])
    {p2, m2, v2} = adam(p2, g2, m2, v2, t, opts[:rate])
    {p3, m3, v3} = adam(p3, g3, m3, v3, t, opts[:rate])
    {p4, m4, v4} = adam(p4, g4, m4, v4, t, opts[:rate])
    {p5, m5, v5} = adam(p5, g5, m5, v5, t, opts[:rate])

    {{{p1, p2, p3, p4, p5}, r, d}, {{m1, m2, m3, m4, m5}, mr, md}, {{v1, v2, v3, v4, v5}, vr, vd},
     l}
  end

  defnp adam(p, g, m, v, t, rate) do
    m = 0.9 * m + 0.1 * g
    v = 0.999 * v + 0.001 * g * g
    m_hat = m / (1 - Nx.pow(0.9, t))
    v_hat = v / (1 - Nx.pow(0.999, t))
    {p - rate * m_hat / (Nx.sqrt(v_hat) + 1.0e-8), m, v}
  end
end
