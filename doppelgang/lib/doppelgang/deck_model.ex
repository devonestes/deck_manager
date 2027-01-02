defmodule Doppelgang.DeckModel do
  @moduledoc """
  How strong is a deck? A small neural network gives each 40-card deck a
  strength, and the chance that deck A beats deck B is
  `sigmoid(strength(A) - strength(B) + play)`, `play` being what going first
  is worth (Bradley–Terry with a learned strength). Fitted on drafted decks
  playing each other (`mix doppelgang.deck_data`, `mix doppelgang.deck_model`).

  A deck is described (`features/1`) by the sum of its cards' attributes
  (`card_vector/1`: mana value, type, power and toughness and how big they
  are for the cost, keywords, everything the card does (`Card.does/1`: a
  creature that destroys a creature as it enters is removal too), colours,
  abilities, its rating), its creature curve and its mana (sources of each
  colour, how castable its spells are). Never which cards they are: a model
  that judged decks by what it learned of each card would know nothing of
  another cube's. The strength is a one-hidden-layer network (ReLU)
  plus a linear part, fitted with Adam on cross-entropy with an L2 penalty;
  the epoch kept is the one that best predicts games of drafts held back.
  `strength/2` runs in plain Elixir.

  Added to it is what its part says that reads every card of the deck by itself (`Doppelgang.CardNet`).
  """

  import Nx.Defn

  alias Doppelgang.{Card, CardNet, CardRows, Companion, Cube, Deckbuilder, Odds, Synergy, Traits}

  @keywords ~w(flying first_strike double_strike deathtouch lifelink trample vigilance haste
               reach menace hexproof indestructible defender)a
  @roles ~w(counter burn removal discard pump draw tokens lifegain tap)a
  @colours [:W, :U, :B, :R, :G]

  @card_names [
                "land",
                "basic land",
                "fixing land",
                "creature",
                "power",
                "toughness",
                "stats over cost"
              ] ++
                Enum.map(0..6, &"mana value #{&1}#{if &1 == 6, do: "+", else: ""}") ++
                Enum.map(@keywords, &to_string/1) ++
                Enum.map(@roles, &to_string/1) ++
                [
                  "other spell",
                  "colours",
                  "multicoloured",
                  "activated ability",
                  "trigger",
                  "rating"
                ]

  @doc "The names of a card's attributes, in `card_vector/1`'s order."
  def card_names, do: @card_names

  @doc "A card's attributes (`card_names/0`), as floats."
  def card_vector(%Card{} = card, ratings \\ nil) do
    land? = Card.land?(card)
    creature? = Card.creature?(card)
    mv = if land?, do: nil, else: min(Card.mana_value(card), 6)
    role = Card.role(card)
    does = Card.does(card)
    colours = length(Card.colours(card))
    int = fn v -> if is_integer(v), do: v, else: 0 end

    # Power and toughness beyond two for each mana it costs.
    ([
       flag(land?),
       flag(land? and :basic in card.supertypes),
       flag(land? and length(Cube.fixing(card)) >= 2),
       flag(creature?),
       if(creature?, do: int.(card.power), else: 0),
       if(creature?, do: int.(card.toughness), else: 0),
       if(creature?,
         do: int.(card.power) + int.(card.toughness) - 2 * Card.mana_value(card),
         else: 0
       )
     ] ++
       Enum.map(0..6, &flag(mv == &1)) ++
       Enum.map(@keywords, &flag(&1 in card.keywords)) ++
       Enum.map(@roles, &flag(role == &1 or &1 in does)) ++
       [
         flag(not land? and not creature? and role not in @roles),
         colours,
         flag(colours >= 2),
         flag(Enum.any?(card.abilities, &(&1.kind == :activated))),
         flag(card.triggers != []),
         rating(card.name, ratings)
       ])
    |> Enum.map(&(&1 * 1.0))
  end

  defp flag(true), do: 1
  defp flag(false), do: 0

  # What a deck is as a whole: its best and worst cards by its own values, its mana, its first turns, its repeats.
  @shape ~w(worth_mean worth_best worth_best_five worth_worst_five worth_spread worth_cheap worth_dear worth_creatures
            worth_removal worth_left_out lands_low_chance lands_high_chance two_on_two three_on_three four_on_four
            five_on_five play_on_one play_on_two play_on_three play_on_four play_on_five hardest_pips
            scarcest_sources off_curve most_copies repeats legendary_repeats same_type creature_power_per_mana
            carriers_per_equipment answers_big answers_fliers late_cards spells nonbasic_lands colourless
            splash_cards average_mana_value cheap_interaction)

  # How its mana works out and what hangs on what.
  @draws ~w(bad_draw no_play_by_three mana_spent_16 mana_spent_17 mana_spent_18 best_lands lands_off_best
            early_double_pips wipes_own_board tricks_without_bodies worn_without_bodies needs_partner weakest_card
            speed_over_set best_card_share best_card_copies mana_sinks protects_best on_the_play_plan long_game_plan
            splash_risk bombs won_with_16 won_with_17 won_with_18 won_with_as_many)

  @doc "The names of a deck's features, in `features/3`'s order."
  def names do
    Enum.map(@card_names, &"total #{&1}") ++
      Enum.map(~w(2- 3 4 5+), &"creatures at #{&1}") ++
      Enum.map(@colours, &"#{&1} cards") ++
      Enum.map(@colours, &"#{&1} sources") ++
      ["deck colours", "castability"] ++
      Enum.map(Traits.names(), &"all #{&1}") ++
      @shape ++ Enum.map(Synergy.group_names(), &"together: #{&1}") ++ @draws
  end

  @doc "A deck's features (`names/0`) from its card names."
  def features(deck, ratings \\ nil, left_out \\ [], environment \\ nil) do
    names = Companion.starting(deck)
    cards = Enum.map(names, &card/1)
    {lands, spells} = Enum.split_with(cards, &Card.land?/1)
    vectors = Enum.map(names, &vector(&1, ratings))
    totals = Enum.zip_with(vectors, &Enum.sum/1)

    creature_mvs = for c <- spells, Card.creature?(c), do: Card.mana_value(c)

    sources =
      Map.new(@colours, fn colour ->
        from_lands = Enum.count(lands, &(colour in Cube.fixing(&1)))
        from_spells = Enum.count(spells, &(colour in Cube.fixing(&1)))
        {colour, from_lands + 0.5 * from_spells}
      end)

    used = Enum.filter(@colours, fn c -> Enum.any?(spells, &(c in Card.colours(&1))) end)
    together = Synergy.group(spells)

    castability =
      case spells do
        [] -> 0.0
        _ -> Enum.sum(Enum.map(spells, &Deckbuilder.castability(&1, sources))) / length(spells)
      end

    (totals ++
       [
         Enum.count(creature_mvs, &(&1 <= 2)),
         Enum.count(creature_mvs, &(&1 == 3)),
         Enum.count(creature_mvs, &(&1 == 4)),
         Enum.count(creature_mvs, &(&1 >= 5))
       ] ++
       Enum.map(@colours, fn c -> Enum.count(spells, &(c in Card.colours(&1))) end) ++
       Enum.map(@colours, &sources[&1]) ++
       [length(used), castability] ++
       Traits.total(cards) ++
       shape(cards, lands, spells, {sources, used, castability}, ratings, left_out))
    |> Enum.map(&(&1 * 1.0))
    |> per_forty(length(names), Companion.chosen(deck))
    |> Kernel.++(together)
    |> Kernel.++(draws(cards, lands, spells, {sources, together, environment}, ratings))
  end

  defp shape(cards, lands, spells, {sources, used, castability}, ratings, left_out) do
    n = max(length(cards), 1)
    l = length(lands)
    traits = Enum.map(spells, &{&1, Traits.of(&1), rating(&1.name, ratings)})
    worths = traits |> Enum.map(&elem(&1, 2)) |> Enum.sort(:desc)
    mean = average(worths)
    of = fn keep? -> average(for {c, t, w} <- traits, keep?.(c, t), do: w) end
    count = fn keep? -> Enum.count(traits, fn {c, t, _} -> keep?.(c, t) end) end
    lands_by = fn k, turn -> Odds.at_least(k, n, l, 6 + turn) end

    play_on = fn turn ->
      Odds.at_least(1, n, count.(fn _, t -> t.mv == turn end), 6 + turn) * lands_by.(turn, turn)
    end

    copies = spells |> Enum.frequencies_by(& &1.name) |> Map.values()
    creatures = Enum.filter(traits, fn {_, t, _} -> t.creature end)

    types =
      creatures
      |> Enum.flat_map(fn {_, t, _} -> t.subtypes end)
      |> Enum.frequencies()
      |> Map.values()

    mana = Enum.sum(for {_, t, _} <- creatures, do: t.mv)
    worn = count.(fn _, t -> t.equipment or t.aura end)

    main =
      used
      |> Enum.sort_by(fn c -> -Enum.count(spells, &(c in Card.colours(&1))) end)
      |> Enum.take(2)

    legends = for {c, %{legendary: true}, _} <- traits, do: c.name

    [
      mean,
      Enum.at(worths, 0, 0.0),
      average(Enum.take(worths, 5)),
      average(Enum.take(worths, -5)),
      :math.sqrt(average(Enum.map(worths, &((&1 - mean) ** 2)))),
      of.(fn _, t -> t.mv <= 2 end),
      of.(fn _, t -> t.mv >= 5 end),
      of.(fn _, t -> t.creature end),
      of.(fn _, t -> t.removal end),
      left_out |> Enum.map(&rating(&1, ratings)) |> Enum.sort(:desc) |> Enum.take(5) |> average(),
      1.0 - lands_by.(3, 4),
      lands_by.(6, 5),
      lands_by.(2, 2),
      lands_by.(3, 3),
      lands_by.(4, 4),
      lands_by.(5, 5)
    ] ++
      Enum.map(1..5, play_on) ++
      [
        traits |> Enum.map(fn {_, t, _} -> t.pips end) |> Enum.max(fn -> 0 end),
        used |> Enum.map(&sources[&1]) |> Enum.min(fn -> 0 end),
        1.0 - castability,
        Enum.max(copies, fn -> 0 end),
        Enum.count(copies, &(&1 > 1)),
        length(legends) - length(Enum.uniq(legends)),
        Enum.max(types, fn -> 0 end),
        Enum.sum(for {_, t, _} <- creatures, do: t.power) / max(mana, 1),
        length(creatures) / max(worn, 1),
        count.(fn _, t -> t.removal and t.hits_creature and t.mv >= 2 end),
        count.(fn c, t -> t.flier or :reach in c.keywords or (t.removal and t.fast) end),
        count.(fn _, t -> t.draws or t.draws_again or t.digs or t.makes_tokens_again end),
        length(spells),
        Enum.count(lands, &(:basic not in &1.supertypes)),
        count.(fn _, t -> t.colours == [] end),
        count.(fn _, t -> t.colours -- main != [] end),
        average(for {_, t, _} <- traits, do: t.mv),
        count.(fn _, t -> t.mv <= 2 and (t.removal or t.counterspell or t.trick) end)
      ]
  end

  # What the mana lets a deck do, from its curve alone: the mana it spends in seven turns with `lands` lands.
  defp spends(costs, lands, n) do
    mean = average(costs)
    playable = fn turn -> Enum.count(costs, &(&1 <= turn)) end

    Enum.sum(
      for turn <- 1..7 do
        mana = Enum.sum(for k <- 1..turn, do: Odds.at_least(k, n, lands, 6 + turn))

        # Spells left to spend it on: those drawn that cost no more, less what the turns before used.
        drawn = (6 + turn) * playable.(turn) / n
        min(mana, max(drawn * max(mean, 1.0) - max(turn - 3, 0) * mean * 0.6, 0.0))
      end
    )
  end

  @unfed Enum.find_index(Synergy.group_names(), &(&1 == :payoffs_unfed))

  defp draws(cards, lands, spells, {sources, together, environment}, ratings) do
    n = max(length(cards), 1)
    l = length(lands)
    traits = Enum.map(spells, &{&1, Traits.of(&1), rating(&1.name, ratings)})
    count = fn keep? -> Enum.count(traits, fn {_, t, _} -> keep?.(t) end) end
    costs = Enum.map(traits, fn {_, t, _} -> t.mv end)
    worths = traits |> Enum.map(&elem(&1, 2)) |> Enum.sort(:desc)
    [s16, s17, s18] = for k <- 16..18, do: spends(costs, k, n)
    best_lands = Enum.max_by(13..20, &spends(costs, &1, n))
    bodies = count.(& &1.creature)
    best = Enum.max_by(traits, &elem(&1, 2), fn -> nil end)
    mean = average(worths)

    colour_risk =
      for {c, _, _} <- traits,
          {colour, k} <-
            c |> Card.coloured_symbols() |> Enum.flat_map(&List.wrap/1) |> Enum.frequencies() do
        1.0 -
          Odds.at_least(k, n, round(Map.get(sources, colour, 0)), 6 + max(Card.mana_value(c), 2))
      end

    [
      1.0 - Odds.at_least(3, n, l, 10) + Odds.at_least(7, n, l, 11),
      1.0 - Odds.at_least(1, n, Enum.count(costs, &(&1 <= 3)), 9),
      s16 / 10,
      s17 / 10,
      s18 / 10,
      best_lands / 20,
      abs(best_lands - l) / 5,
      count.(&(&1.mv in 2..3 and &1.pips >= 2)) / 5,
      count.(& &1.sweeps) * bodies / 15,
      count.(& &1.trick) * max(12 - bodies, 0) / 12,
      count.(&(&1.equipment or &1.aura)) * max(12 - bodies, 0) / 12,
      # (The group has them as `payoffs_unfed`; here as a share of the deck.)
      Enum.at(together, @unfed) / max(length(spells), 1),
      List.last(worths) || 0.0,
      (average(costs) - 3.0) / 2,
      if(worths == [], do: 0.0, else: (hd(worths) - mean) / max(mean, 0.5)),
      if(best, do: Enum.count(spells, &(&1.name == elem(best, 0).name)), else: 0),
      count.(&(&1.activated > 0 or &1.x_cost)) / 5,
      count.(&(&1.counterspell or &1.protected or (&1.trick and not &1.removal))) / 5,
      (count.(&(&1.creature and &1.mv <= 2)) + count.(& &1.burns_face)) / 10,
      (count.(&(&1.draws or &1.draws_again)) + count.(&(&1.mv >= 6)) + count.(& &1.sweeps)) / 10,
      average(colour_risk),
      Enum.count(worths, &(&1 > mean + 1.5)) / 4
      | Enum.map([16, 17, 18, l], &Doppelgang.CardStats.lands(environment, &1))
    ]
    |> Enum.map(&(&1 * 1.0))
  end

  defp average([]), do: 0.0
  defp average(xs), do: Enum.sum(xs) / length(xs)

  # A deck that is larger because its companion asks for it, as 40 cards of the same: every
  # feature is a count or a sum over its cards but its colours, castability and shape.
  defp per_forty(features, _size, nil), do: features
  defp per_forty(features, size, _companion) when size <= 40, do: features

  defp per_forty(features, size, _companion) do
    {counts, shape} = Enum.split(features, -length(@shape))
    {counts, traits} = Enum.split(counts, -length(Traits.names()))
    {counts, last} = Enum.split(counts, -2)
    scale = fn xs -> Enum.map(xs, &(&1 * 40 / size)) end
    scale.(counts) ++ last ++ scale.(traits) ++ shape
  end

  # Cards and their vectors, worked out once; what a card is worth depends on the deck.
  defp card(name), do: cached({:card, name}, fn -> Card.get(name) end)

  defp vector(name, ratings) do
    bare = cached({:vector, name}, fn -> name |> card() |> card_vector() |> Enum.drop(-1) end)
    bare ++ [rating(name, ratings) * 1.0]
  end

  # What a card is worth in this deck, by its type's own card values. There is no general rating: without any
  # values every card is an ordinary one.
  @ordinary 1.4
  defp rating(_name, ratings) when ratings in [nil, %{}], do: @ordinary
  defp rating(name, ratings), do: Map.get(ratings, name, @ordinary)

  defp cached(key, make) do
    case :persistent_term.get({__MODULE__, key}, nil) do
      nil ->
        value = make.()
        :persistent_term.put({__MODULE__, key}, value)
        value

      value ->
        value
    end
  end

  ## Strength

  @doc """
  A deck's strength by `model`, from its card names (plain Elixir). The model carries what its type's cards are worth
  (`with_ratings/2`); `left_out` are the pool's cards that stay in the sideboard.
  """
  def strength(model, names, left_out \\ []) do
    plain =
      if CardNet.raw?(model),
        do: 0.0,
        else: strength_of(model, features(names, model[:ratings], left_out, model[:environment]))

    if CardNet.on?(model), do: plain + hd(CardNet.says(model, seen(model, [names]))), else: plain
  end

  @doc "The examples of `Doppelgang.CardNet` for `decks` (names), by the card values of `model`'s type."
  def seen(model, decks) do
    about = CardRows.about(model[:environment], model[:ratings])
    {[], for(names <- decks, do: [CardRows.deck(names, about)])}
  end

  @doc "`model` judging decks by these card values, a deck type's own."
  def with_ratings(model, ratings, environment \\ nil)
  def with_ratings(nil, _ratings, _environment), do: nil

  def with_ratings(model, ratings, environment),
    do: Map.merge(model, %{ratings: ratings, environment: environment || model[:environment]})

  @doc "A deck's strength by `model`, from its features: without what its part says."
  def strength_of(%{raw: true}, _x), do: 0.0

  def strength_of(model, x) do
    model |> Doppelgang.Net.pack() |> Doppelgang.Net.says(x)
  end

  @doc "The chance that the first deck beats the second, by strengths, going first or not."
  def chance(model, a, b, first? \\ true) do
    play = if first?, do: model.play, else: -model.play
    sigmoid(a - b + play)
  end

  defp sigmoid(z) when z >= 0, do: 1 / (1 + :math.exp(-z))
  defp sigmoid(z), do: :math.exp(z) / (1 + :math.exp(z))

  ## Fitting

  @doc """
  Fits a model. `x`: a tensor of decks' features (one row a deck); `games`:
  `{first, second, first_won?}` deck rows; `held`: games to choose the epoch
  by. Options: `hidden:` (default 32), `epochs:` (default 40), `batch:` (default
  1024), `rate:` (default 0.003), `decay:` (default 1.0e-3), `seed:`, `start:` (a fitted model
  to carry on from, with its standardising; the epoch kept is never worse on `held` than it),
  `log:` (a function given `{epoch, training loss, held loss}`).
  """
  def fit(x, games, held, opts \\ []) do
    hidden = Keyword.get(opts, :hidden, 32)
    epochs = Keyword.get(opts, :epochs, 40)
    batch = Keyword.get(opts, :batch, 1024)
    rate = Keyword.get(opts, :rate, 0.003)
    decay = Keyword.get(opts, :decay, 1.0e-3)
    log = Keyword.get(opts, :log, fn _ -> :ok end)
    rng = :rand.seed_s(:exsss, {Keyword.get(opts, :seed, 1), 3, 5})

    x = Nx.as_type(x, :f32)
    start = Keyword.get(opts, :start)
    start = start && Doppelgang.Widen.settle(start, x)

    {mean, sd} =
      if start do
        {tensor(start.mean), tensor(start.sd)}
      else
        {Nx.mean(x, axes: [0]),
         x
         |> Nx.standard_deviation(axes: [0])
         |> then(&Nx.select(Nx.less(&1, 1.0e-6), 1.0, &1))}
      end

    z = Nx.divide(Nx.subtract(x, mean), sd)
    k = Nx.axis_size(z, 1)

    {params, rng} = if start, do: {resume(start), rng}, else: initial(k, hidden, rng)
    zeros = map(params, &Nx.broadcast(0.0, Nx.shape(&1)))
    {a, b, y} = game_tensors(games)
    {ha, hb, hy} = game_tensors(held)
    n = length(games)

    first_best =
      if start,
        do: {params, Nx.to_number(loss(params, z, ha, hb, hy, 0.0))},
        else: {params, :infinity}

    {_, _, _, best, _, _} =
      Enum.reduce(1..epochs, {params, zeros, zeros, first_best, 0, rng}, fn epoch,
                                                                            {params, m, v, best,
                                                                             t, rng} ->
        {order, rng} = shuffle(n, rng)

        {params, m, v, t, losses} =
          order
          |> Enum.chunk_every(batch)
          |> Enum.reduce({params, m, v, t, []}, fn idx, {params, m, v, t, losses} ->
            i = Nx.tensor(idx)
            t = t + 1

            {params, m, v, l} =
              step(params, m, v, z, Nx.take(a, i), Nx.take(b, i), Nx.take(y, i), t,
                rate: rate,
                decay: decay
              )

            {params, m, v, t, [Nx.to_number(l) | losses]}
          end)

        held_loss = Nx.to_number(loss(params, z, ha, hb, hy, 0.0))
        log.({epoch, Enum.sum(losses) / length(losses), held_loss})
        best = if held_loss < elem(best, 1), do: {params, held_loss}, else: best
        {params, m, v, best, t, rng}
      end)

    {{w1, b1, w2, u, play}, _} = best

    f32 = &(&1 |> Nx.as_type(:f32) |> Nx.to_binary())

    Doppelgang.Net.rounded(%{
      kind: :deck_mlp,
      names: names(),
      mean: f32.(mean),
      sd: f32.(sd),
      w1: w1 |> Nx.transpose() |> f32.(),
      b1: f32.(b1),
      w2: f32.(w2),
      b2: 0.0,
      u: f32.(u),
      play: Nx.to_number(play)
    })
  end

  @doc "Held-out log loss and accuracy of `model` on `games`, given the decks' features."
  def evaluate(model, features, games) do
    strengths = Map.new(features, fn {i, x} -> {i, strength_of(model, x)} end)

    scored =
      for {a, b, won?} <- games do
        p = chance(model, strengths[a], strengths[b])
        y = if won?, do: 1.0, else: 0.0
        q = min(max(p, 1.0e-6), 1 - 1.0e-6)
        {-(y * :math.log(q) + (1 - y) * :math.log(1 - q)), p > 0.5 == won?}
      end

    n = max(length(scored), 1)

    %{
      log_loss: Enum.sum(Enum.map(scored, &elem(&1, 0))) / n,
      accuracy: Enum.count(scored, &elem(&1, 1)) / n
    }
  end

  defp game_tensors(games) do
    {Nx.tensor(Enum.map(games, &elem(&1, 0))), Nx.tensor(Enum.map(games, &elem(&1, 1))),
     Nx.tensor(Enum.map(games, &if(elem(&1, 2), do: 1.0, else: 0.0)), type: :f32)}
  end

  defp initial(k, hidden, rng) do
    {w1, rng} = normals(k * hidden, :math.sqrt(2 / k), rng)
    {w2, rng} = normals(hidden, :math.sqrt(1 / hidden), rng)

    {{Nx.tensor(w1, type: :f32) |> Nx.reshape({k, hidden}),
      Nx.broadcast(Nx.tensor(0.0), {hidden}), Nx.tensor(w2, type: :f32),
      Nx.broadcast(Nx.tensor(0.0), {k}), Nx.tensor(0.0)}, rng}
  end

  defp resume(m) do
    {m.w1
     |> tensor()
     |> Nx.reshape({Doppelgang.Net.units(m), Doppelgang.Net.width(m)})
     |> Nx.transpose(), tensor(m.b1), tensor(m.w2), tensor(m.u), Nx.tensor(m.play, type: :f32)}
  end

  defp tensor(b), do: Nx.from_binary(b, :f32)

  defp normals(n, sd, rng) do
    Enum.map_reduce(1..n, rng, fn _, rng ->
      {v, rng} = :rand.normal_s(rng)
      {v * sd, rng}
    end)
  end

  defp shuffle(n, rng) do
    {keys, rng} = Enum.map_reduce(1..n, rng, fn _, rng -> :rand.uniform_s(rng) end)
    {keys |> Enum.with_index() |> Enum.sort() |> Enum.map(&elem(&1, 1)), rng}
  end

  defp map({a, b, c, d, e}, f), do: {f.(a), f.(b), f.(c), f.(d), f.(e)}

  defn strengths({w1, b1, w2, u, _play}, z) do
    Nx.dot(Nx.max(Nx.dot(z, w1) + b1, 0.0), w2) + Nx.dot(z, u)
  end

  defn loss({_, _, _, _, play} = params, z, a, b, y, decay) do
    s = strengths(params, z)
    logit = Nx.take(s, a) - Nx.take(s, b) + play
    # Stable binary cross-entropy from logits.
    ce = Nx.max(logit, 0.0) - logit * y + Nx.log(1.0 + Nx.exp(-Nx.abs(logit)))
    {w1, _, w2, u, _} = params
    Nx.mean(ce) + decay * (Nx.sum(w1 * w1) + Nx.sum(w2 * w2) + Nx.sum(u * u))
  end

  defn step(params, m, v, z, a, b, y, t, opts \\ []) do
    opts = keyword!(opts, rate: 0.003, decay: 1.0e-3)
    {l, grads} = value_and_grad(params, &loss(&1, z, a, b, y, opts[:decay]))
    {p1, p2, p3, p4, p5} = params
    {g1, g2, g3, g4, g5} = grads
    {m1, m2, m3, m4, m5} = m
    {v1, v2, v3, v4, v5} = v
    {p1, m1, v1} = adam(p1, g1, m1, v1, t, opts[:rate])
    {p2, m2, v2} = adam(p2, g2, m2, v2, t, opts[:rate])
    {p3, m3, v3} = adam(p3, g3, m3, v3, t, opts[:rate])
    {p4, m4, v4} = adam(p4, g4, m4, v4, t, opts[:rate])
    {p5, m5, v5} = adam(p5, g5, m5, v5, t, opts[:rate])
    {{p1, p2, p3, p4, p5}, {m1, m2, m3, m4, m5}, {v1, v2, v3, v4, v5}, l}
  end

  defn adam(p, g, m, v, t, rate) do
    m = 0.9 * m + 0.1 * g
    v = 0.999 * v + 0.001 * g * g
    m_hat = m / (1 - Nx.pow(0.9, t))
    v_hat = v / (1 - Nx.pow(0.999, t))
    {p - rate * m_hat / (Nx.sqrt(v_hat) + 1.0e-8), m, v}
  end

  @doc "Saves a model (default `priv/deck_model.etf`)."
  def save(model, path \\ "priv/deck_model.etf"),
    do: Doppelgang.Net.write(path, model)

  @doc "How many hidden units every deck network has."
  def units, do: Doppelgang.NetSizes.units(:deck)

  @doc "`model` in today's shape, judging every deck as it did (`Doppelgang.Widen`)."
  def widen(model), do: Doppelgang.Widen.lists(model, names(), units())

  @doc "Loads a model (default the project's `priv/deck_model.etf`)."
  def load(path \\ nil) do
    (path || Path.join(:code.priv_dir(:doppelgang), "deck_model.etf"))
    |> to_string()
    |> Doppelgang.Net.read!()
  end
end
