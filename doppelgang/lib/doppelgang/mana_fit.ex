defmodule Doppelgang.ManaFit do
  @moduledoc """
  What a deck's mana is worth, from how its cards came off the shuffle (`fit/5`, `value/3`).

  How many lands a deck plays is chosen, by a land or two, and its results by number of lands say next to nothing: a
  land more moves a deck by a point, a hundred drafts tell a type's decks apart by five. But how many lands COME is
  chance, in every game and for both players, and that swings games by twenty points. So a game is read as played by
  its first shuffle: what a player could have done with these cards in this order, if nobody stopped them (`names/0`:
  the mana they could have spent, by a simple hand played out, the lands among the first cards and the later ones, the
  spells left in hand for want of a colour). The shuffle is known from a game's seed (`Doppelgang.new/2`), it owes
  nothing to how the game went or how long it lasted, and hands that were sent back count with what sending them back
  led to. What each of it does to the result is fitted for all types together, with a deviation for each type pulled
  towards nothing by as much as predicts held-out games best; what earlier turns found is where a turn starts, and
  counts for as much as it rests on.

  What a deck's mana is worth is then the mean over many shuffles of it (`value/3`): so a deck of dear spells wants more
  lands than one of cheap spells, one that plays a third colour pays for it by the cards that get stuck, and neither
  needs decks of its kind to have been tried.

  Beside those few numbers its part (`Doppelgang.CardNet`) reads the cards as they came, one by one: the same for all types.
  """

  alias Doppelgang.{Card, CardNet, CardRows, Companion}

  @names ["mana spent", "mana spent early", "lands of twelve", "lands of twelve squared"] ++
           ["later lands", "later lands squared", "stuck for a colour"]
  @width length(@names)

  # Turns played out alone, and those that count as early.
  @turns 7
  @early 4
  # The first cards seen (a hand and five draws) and those after them that most games still see.
  @first 12
  @later 8

  @own [nil, 1000.0, 300.0, 100.0]
  @keep 0.7
  @margin 0.0002
  @shuffles 400

  @doc "What of a shuffle counts, in `inputs/2`'s order."
  def names, do: @names

  ## One shuffle

  @doc "What the player who begins (`first?`) or doesn't could have done with a deck's cards (names) in this order: `names/0`, as floats."
  def inputs(order, first?) do
    cards = Enum.map(order, &card/1)
    lands = fn cards -> Enum.count(cards, & &1.land) end
    k = lands.(Enum.take(cards, @first)) - 5
    later = lands.(Enum.slice(cards, @first, @later)) - 3.4
    {spent, early, stuck} = alone(cards, first?)
    [spent / 10, early / 5, k * 1.0, k * k * 1.0, later, later * later, stuck * 1.0]
  end

  # The cards played out: a land each turn, the one that most helps the spells in hand, and the dearest spells there is
  # mana for. `{mana spent, mana spent early, spells there is mana but not the colour for at the end}`.
  defp alone(cards, first?) do
    {hand, library} = Enum.split(cards, 7)

    s =
      Enum.reduce(1..@turns, {hand, library, [], 0, 0}, fn turn,
                                                           {hand, library, sources, all, early} ->
        {hand, library} =
          case library do
            [card | rest] when turn > 1 or not first? -> {[card | hand], rest}
            _ -> {hand, library}
          end

        {lands, spells} = Enum.split_with(hand, & &1.land)
        {lands, sources, mana} = land(lands, spells, sources)
        dear = Enum.sort_by(spells, &(-&1.mv))
        {left, spells, more} = spend(mana, dear, sources, [], [])
        spent = mana - left

        {lands ++ spells, library, more ++ sources, all + spent,
         if(turn <= @early, do: early + spent, else: early)}
      end)

    {hand, _, sources, all, early} = s

    stuck =
      Enum.count(hand, &(not &1.land and &1.mv <= length(sources) and not pays?(&1, sources)))

    {all, early, stuck}
  end

  defp land([], _spells, sources), do: {[], sources, length(sources)}

  defp land(lands, spells, sources) do
    mana = length(sources) + 1

    land =
      Enum.max_by(lands, fn land ->
        with_it = [land | sources]

        {Enum.count(
           spells,
           &(&1.mv <= mana and not pays?(&1, sources) and pays?(&1, with_it))
         ), Enum.count(spells, &(missing(&1, with_it) < missing(&1, sources))), land.tapped}
      end)

    {List.delete(lands, land), [land | sources], if(land.tapped, do: mana - 1, else: mana)}
  end

  defp spend(mana, [], _sources, kept, more), do: {mana, kept, more}

  defp spend(mana, [spell | rest], sources, kept, more) do
    if spell.mv <= mana and pays?(spell, sources) do
      more = if spell.makes == [], do: more, else: [spell | more]
      spend(mana - spell.mv, rest, sources, kept, more)
    else
      spend(mana, rest, sources, [spell | kept], more)
    end
  end

  defp pays?(spell, sources), do: missing(spell, sources) == 0

  defp missing(%{needs: needs}, sources) do
    Enum.reduce(needs, 0, fn {colours, k}, acc ->
      acc + max(k - Enum.count(sources, &source?(&1.makes, colours)), 0)
    end)
  end

  defp source?(makes, colours), do: :any in makes or Enum.any?(colours, &(&1 in makes))

  # What counts of a card here, worked out once.
  defp card(name) do
    case :persistent_term.get({__MODULE__, name}, nil) do
      nil ->
        card = read(Card.get(name))
        :persistent_term.put({__MODULE__, name}, card)
        card

      card ->
        card
    end
  end

  defp read(card) do
    land = Card.land?(card)

    %{
      land: land,
      mv: if(land, do: 0, else: Card.mana_value(card)),
      tapped: land and (card.text || "") =~ ~r/enters tapped(?! unless)/i,
      makes:
        cond do
          land -> Card.land_colours(card)
          Enum.any?(card.abilities, &(&1.kind == :mana)) -> [:any]
          true -> []
        end,
      needs:
        if(land,
          do: [],
          else:
            card
            |> Card.coloured_symbols()
            |> Enum.map(&List.wrap/1)
            |> Enum.frequencies()
            |> Map.to_list()
        )
    }
  end

  @doc "The order the two decks' cards were in after the first shuffle of the game `seed` between them."
  def shuffled(decks, seed) do
    state = Doppelgang.new(decks, seed: seed)

    for p <- [0, 1],
        do: Enum.map(Doppelgang.State.player(state, p).library, & &1.card.name)
  end

  ## A deck

  @doc "A model that knows nothing yet."
  def new,
    do: %{kind: :mana, all: zeros(), own: zeros(), known: zeros(), names: @names}

  defp zeros, do: List.duplicate(0.0, @width)

  @doc """
  What the mana of `deck` (names) is worth by `model`, in log-odds: the mean over `shuffles:` (#{@shuffles}) of it, half
  of them on the play. Only differences between decks mean anything. Decks that share cards share their shuffles, so that
  they differ by what differs between them.
  """
  def value(model, deck, opts \\ []) do
    weights = weights(model)
    n = Keyword.get(opts, :shuffles, @shuffles)

    # Which copy of a card each is.
    {cards, _} =
      deck
      |> Companion.starting()
      |> Enum.map_reduce(%{}, fn name, seen ->
        k = Map.get(seen, name, 0)
        {{name, k}, Map.put(seen, name, k + 1)}
      end)

    orders =
      for i <- 1..n,
          do:
            {cards |> Enum.sort_by(&:erlang.phash2({i, &1})) |> Enum.map(&elem(&1, 0)),
             rem(i, 2) == 0}

    plain =
      Enum.reduce(orders, 0.0, fn {order, first?}, acc ->
        acc + dot(weights, inputs(order, first?))
      end)

    more =
      if CardNet.on?(model),
        do: model |> CardNet.says({[], seen(orders)}) |> Enum.sum(),
        else: 0.0

    (plain + more) / n
  end

  defp weights(model), do: Enum.zip_with(model.all, model.own, &(&1 + &2))

  defp seen(orders), do: for({order, first?} <- orders, do: CardRows.shuffle(order, first?))

  defp dot(a, b), do: Enum.zip_reduce(a, b, 0.0, fn x, y, acc -> acc + x * y end)

  ## Fitting

  @doc """
  The models `models` (`%{type => model or nil}`) after the games `train`, judged on `held`: games are `%{ids: [first,
  second], decks: [names, names], won: 0 | 1, seed: s}` (`Doppelgang.WholeDeck.practice/5`), the first deck playing
  first. `{:ok, models, %{before:, after:, own:, train:, held:}}` or `{:skip, why}`; `before` is how well the models as
  they were say it. Options: `:min_train` (200), `:min_held` (40), `:margin`.
  """
  def fit(models, train, held, opts \\ []) do
    types = models |> Map.keys() |> Enum.sort()
    models = Map.new(models, fn {t, m} -> {t, m || new()} end)

    usable =
      &Enum.filter(&1, fn g -> g.won in [0, 1] and Enum.all?(g.ids, fn t -> models[t] end) end)

    {train, held} = {usable.(train), usable.(held)}

    if length(train) < Keyword.get(opts, :min_train, 200) or
         length(held) < Keyword.get(opts, :min_held, 40) do
      {:skip, "#{length(train)} training and #{length(held)} held-out games are too few"}
    else
      index = types |> Enum.with_index() |> Map.new()
      {tr, he} = {rows(train, index), rows(held, index)}
      # What the types know in common; its trust fades, as decks and play change.
      common = models |> Map.values() |> hd()

      start =
        [0.0 | List.duplicate(0.0, map_size(index))] ++
          common.all ++ Enum.flat_map(types, &models[&1].own)

      ridge = fn known, own ->
        [1.0e-3 | List.duplicate(1.0, map_size(index))] ++
          Enum.map(known, &(&1 + 0.01)) ++
          List.duplicate(own || 1.0e9, @width * map_size(index))
      end

      known = Enum.map(common.known, &(&1 * @keep))
      # As they were, but for the levels and who begins, which are only of these games.
      before = loss(newton(tr, start, ridge.(List.duplicate(1.0e9, @width), nil)), he)

      {own, after_} =
        @own
        |> Enum.map(&{&1, loss(newton(tr, start, ridge.(known, &1)), he)})
        |> Enum.min_by(&elem(&1, 1))

      if after_ < before - Keyword.get(opts, :margin, @margin) do
        rows = join(tr, he)
        found = newton(rows, start, ridge.(known, own))
        {_, found_} = Enum.split(Nx.to_flat_list(found), 1 + map_size(index))
        {all, owns} = Enum.split(found_, @width)
        known = Enum.zip_with(known, information(rows, found, 1 + map_size(index)), &(&1 + &2))

        models =
          types
          |> Enum.zip(Enum.chunk_every(owns, @width))
          |> Map.new(fn {t, own} -> {t, %{new() | all: all, own: own, known: known}} end)

        {:ok, models,
         %{before: before, after: after_, own: own, train: length(train), held: length(held)}}
      else
        {:skip, "held-out loss #{r(after_)} does not beat #{r(before)}"}
      end
      |> with_cards(models, {train, held}, {tr, index, ridge}, opts)
    end
  end

  # The part that reads the cards learns what the numbers don't say, the same for all types.
  defp with_cards(fitted, old, {train, held}, {rows, index, ridge}, opts) do
    new =
      case fitted do
        {:ok, new, _} -> Map.new(new, fn {t, m} -> {t, CardNet.carry(m, old[t])} end)
        _ -> old
      end

    types = Map.keys(index)
    one = fn models -> %{models: models} |> CardNet.carry(models |> Map.values() |> hd()) end

    # Who begins and how strong the types are in these games is no news about mana.
    levels = fn models ->
      start =
        [0.0 | List.duplicate(0.0, map_size(index))] ++
          (models |> Map.values() |> hd()).all ++ Enum.flat_map(Enum.sort(types), &models[&1].own)

      rows
      |> newton(start, ridge.(List.duplicate(1.0e9, @width), nil))
      |> Nx.to_flat_list()
      |> Enum.take(1 + map_size(index))
      |> List.to_tuple()
    end

    levels = %{old => levels.(old), new => levels.(new)}

    cases = fn games ->
      for g <- games do
        sides = Enum.zip([g.ids, shuffled(g.decks, g.seed), [true, false]])
        won = if(g.won == 0, do: 1.0, else: 0.0)

        %{
          sides: for({id, order, first?} <- sides, do: {id, inputs(order, first?), first?}),
          see: fn -> {[], seen(for {_, order, first?} <- sides, do: {order, first?})} end,
          target: [won, 1.0 - won],
          weight: 1.0
        }
      end
    end

    base = fn %{models: models}, rows ->
      level = levels[models]

      for r <- rows do
        for {id, x, first?} <- r.sides do
          dot(weights(models[id]), x) + elem(level, 1 + index[id]) +
            if(first?, do: elem(level, 0), else: 0.0)
        end
      end
    end

    {net, info} =
      CardNet.learn(
        one.(old),
        one.(new),
        {cases.(train), cases.(held)},
        base,
        :beats,
        [least_held: 40] ++ Keyword.take(opts, [:seed])
      )

    case {info, fitted} do
      {nil, {:ok, _, info}} ->
        {:ok, new, info}

      {nil, skipped} ->
        skipped

      {cards, {:ok, _, info}} ->
        {:ok, give(net), Map.put(info, :cards, cards)}

      {{before, now} = cards, _} ->
        {:ok, give(net),
         %{
           before: before,
           after: now,
           own: nil,
           train: length(train),
           held: length(held),
           cards: cards
         }}
    end
  end

  defp give(net), do: Map.new(net.models, fn {t, m} -> {t, CardNet.carry(m, net)} end)

  # A row a game: who begins, each side's type (a level of its own), its shuffle, and its shuffle once more in its
  # type's columns; the first side less the second.
  defp rows(games, index) do
    n = map_size(index)

    xs =
      for g <- games do
        [a, b] =
          for {order, i} <- g.decks |> shuffled(g.seed) |> Enum.with_index() do
            {index[Enum.at(g.ids, i)], inputs(order, i == 0)}
          end

        level = for t <- 0..(n - 1), do: at(a, t, 1.0) - at(b, t, 1.0)
        both = Enum.zip_with(elem(a, 1), elem(b, 1), &(&1 - &2))

        own =
          for t <- 0..(n - 1), k <- 0..(@width - 1) do
            at(a, t, Enum.at(elem(a, 1), k)) - at(b, t, Enum.at(elem(b, 1), k))
          end

        [1.0 | level] ++ both ++ own
      end

    {f64(xs), f64(Enum.map(games, &if(&1.won == 0, do: 1.0, else: 0.0)))}
  end

  defp at({t, _}, t, x), do: x
  defp at(_, _, _), do: 0.0

  defp join({x, y}, {hx, hy}), do: {Nx.concatenate([x, hx]), Nx.concatenate([y, hy])}

  # Newton's method on the logistic loss, each number pulled to where it started.
  defp newton({x, y}, start, ridge) do
    {xt, start, ridge} = {Nx.transpose(x), f64(start), f64(ridge)}

    Enum.reduce(1..6, start, fn _, d ->
      p = Nx.sigmoid(Nx.dot(x, d))
      w = Nx.multiply(p, Nx.subtract(1.0, p))
      h = Nx.add(Nx.dot(xt, Nx.multiply(x, Nx.new_axis(w, 1))), Nx.make_diagonal(ridge))
      pull = Nx.multiply(ridge, Nx.subtract(d, start))
      Nx.add(d, Nx.LinAlg.solve(h, Nx.subtract(Nx.dot(xt, Nx.subtract(y, p)), pull)))
    end)
  end

  # How much the games say of each number the types have in common.
  defp information({x, _}, d, from) do
    p = Nx.sigmoid(Nx.dot(x, d))
    w = Nx.multiply(p, Nx.subtract(1.0, p))
    x |> Nx.multiply(x) |> then(&Nx.dot(w, &1)) |> Nx.to_flat_list() |> Enum.slice(from, @width)
  end

  defp loss(d, {x, y}) do
    p = x |> Nx.dot(d) |> Nx.sigmoid() |> Nx.clip(1.0e-6, 1.0 - 1.0e-6)
    right = Nx.multiply(y, Nx.log(p))
    wrong = Nx.multiply(Nx.subtract(1.0, y), Nx.log(Nx.subtract(1.0, p)))
    right |> Nx.add(wrong) |> Nx.mean() |> Nx.negate() |> Nx.to_number()
  end

  defp f64(x), do: Nx.tensor(x, type: :f64)
  defp r(x), do: Float.round(x * 1.0, 4)
end
