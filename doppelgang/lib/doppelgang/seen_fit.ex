defmodule Doppelgang.SeenFit do
  @moduledoc """
  What each card is worth to each deck type, from the cards its players SAW in their games (`fit/4`).

  Which cards are in a deck is chosen, a few dozen decks a turn, all of them alike; which of them come to hand in a
  game is chance, for both players, in every game. So a game is read as played by the cards that showed up: a side's
  strength is the worth of the cards it saw, as if the whole deck were like them (each counts `deck size / cards seen`
  times, so a long game, which shows more cards, says no more of each), and the chance to win is
  `sigmoid(strength of the first - strength of the second + play)`. Beside the cards a side has a level of its type
  (what its other networks and its opponents do to its results), and what drawing more or fewer lands than its deck
  holds did (once and squared: too few and too many both lose).

  Every card's worth starts at what its type believes (`Doppelgang.CardModel.predict/2`: the network over what the
  card is, and the type's own correction of it) and moves by what the games say of that, in parts fitted together:

    * how far the beliefs hold: those of kinds and the corrections of single cards each times a number. Beliefs added up
      over many turns, each with its luck, promise more than they keep. What the other networks read of them
      (`Doppelgang.DeckNets.ratings/1`) keeps its spread (`Doppelgang.CardModel.spread_as/3`).
    * what being of a sort is worth that few cards are (a planeswalker, a Vehicle), and being scarce: a rare card is seen
      in too few games to show anything alone, all of them together are not. That goes straight into the networks, so a
      card never seen has it too.
    * what quick games said of the card (`quick/1`, `Doppelgang.QuickGames`), beside the other cards of its kind, times how far
      that holds in these games.
    * the card in whatever deck (all types' games teach it) and the card in this type; each pulled towards nothing, by as
      much as predicts games held out best, and the more the more games have already spoken for what is believed of it
      (`known/2`): a well-known card moves little, a new one quickly.

  Then each type's network over what cards are learns the new worths (`Doppelgang.CardModel.toward/5`), so that it
  says of a kind of card what the games said of such cards; and a card's own correction counts by how many games it
  was seen in (`known`, older turns fading): a card seen little is worth what its kind is, one seen a lot what it
  showed. By how much is, again, what predicts the held-out games best.
  """

  alias Doppelgang.{Card, CardModel}

  @pooled [300.0, 1000.0]
  @own [1000.0, 3000.0]
  # Games seen at which a card's own correction counts half, tried in turn; none: the correction counts whole.
  @doubts [nil, 10.0, 40.0]
  @margin 0.0005
  @keep 0.7
  # What a game a card was seen in before adds to the pull towards what is believed of it.
  @firm 1.0
  # The pulls of what a sort of card is worth, and of how far the beliefs hold (towards: whole). A sort few cards are is seen
  # in a hundred games or two a turn, in a handful of decks: it moves by a part of what they say, turn by turn.
  @sort_pull 1000.0
  @belief_pull 10.0
  @quick_pull 100.0
  # What being played in quick games counts for beside real ones.
  @quick_known 40.0
  # What a correction from before games were counted is taken to rest on.
  @legacy 20.0

  @doc """
  How many games a type has seen `name` in, older turns fading (`model` its card values). A type that hasn't counted
  yet takes its share of the games the card was drawn in by any deck of its environment (`Doppelgang.CardStats.games/2`:
  a card of one colour is four pairs' card), or #{round(@legacy)} where nobody counted.
  """
  def known(model, name) do
    case Map.get(model, :known) do
      nil -> legacy(model, name)
      known -> Map.get(known, name, 0.0)
    end
  end

  defp legacy(model, name) do
    with {environment, _} <- model[:place],
         games when games != nil <- Doppelgang.CardStats.games(environment, name),
         true <- Card.card?(name) do
      games / decks_playing(Card.get(name))
    else
      _ -> @legacy
    end
  end

  # How many decks of two colours a card fits.
  defp decks_playing(card) do
    case length(Card.colours(card)) do
      0 -> 10
      1 -> 4
      _ -> 1
    end
  end

  @doc """
  The card values `models` (`%{type => Doppelgang.CardModel}`, the type's cards as its `offsets`) after the games `train`,
  judged on `held`: games are `%{ids: [first, second], decks: [names, names], shown: %{0 => %{seen: %{name => copies}}, 1 =>
  ...}, won: 0 | 1}` (`Doppelgang.WholeDeck.practice/5`), the first deck playing first. `{:ok, models, %{before:, after:,
  train:, held:, pooled:, own:, doubt:}}` or `{:skip, why}`. Options: `:min_train` (200), `:min_held` (40), `:margin`.
  """
  def fit(models, train, held, opts \\ []) do
    types = models |> Map.keys() |> Enum.sort()
    {train, held} = {usable(train, models), usable(held, models)}

    if length(train) < Keyword.get(opts, :min_train, 200) or
         length(held) < Keyword.get(opts, :min_held, 40) do
      {:skip, "#{length(train)} training and #{length(held)} held-out games are too few"}
    else
      {tr, he} = {Enum.map(train, &row/1), Enum.map(held, &row/1)}

      spells =
        (tr ++ he) |> Enum.flat_map(fn r -> Enum.flat_map(r.x, &Map.keys/1) end) |> Enum.uniq()

      worths = Map.new(types, &{&1, worth(models[&1], spells)})
      quick = around(Keyword.get(opts, :quick) || %{})
      layout = layout(types, spells, models, quick)
      {x, off, y} = tensors(tr, layout, worths)
      held_out = tensors(he, layout, worths)

      ridge = fn pooled, own -> ridge(layout, pooled, own) end
      solve = fn r -> newton(x, off, y, r) end
      none = solve.(ridge.(nil, nil))
      before = loss(none, held_out)

      {pooled, _} =
        @pooled
        |> Enum.map(&{&1, loss(solve.(ridge.(&1, nil)), held_out)})
        |> Enum.min_by(&elem(&1, 1))

      {own, after_} =
        [nil | @own]
        |> Enum.map(&{&1, loss(solve.(ridge.(pooled, &1)), held_out)})
        |> Enum.min_by(&elem(&1, 1))

      if after_ < before - Keyword.get(opts, :margin, @margin) do
        # Chosen on the games held out, fitted on all of them: a fifth more to learn from.
        nuisance = fn d -> Enum.take(d, layout.lands + 2) end

        {doubt, _} =
          solve.(ridge.(pooled, own))
          |> Nx.to_flat_list()
          |> then(fn d ->
            learned = learn_kinds(models, moved(d, layout, models), seen(tr))

            for doubt <- @doubts do
              worths = Map.new(with_doubt(learned, doubt), fn {t, m} -> {t, worth(m, spells)} end)
              {doubt, level_loss(nuisance.(d), layout, tensors(he, layout, worths))}
            end
          end)
          |> Enum.min_by(&elem(&1, 1))

        {xa, offa, ya} = tensors(tr ++ he, layout, worths)
        d = newton(xa, offa, ya, ridge.(pooled, own)) |> Nx.to_flat_list()

        learned =
          models
          |> learn_kinds(moved(d, layout, models), seen(tr ++ he))
          |> with_doubt(doubt)

        # The other networks read ratings of the spread they learned from, whatever became of the worths.
        models =
          Map.new(learned, fn {t, m} -> {t, CardModel.spread_as(m, models[t], spells(m))} end)

        {:ok, models,
         %{
           before: before,
           after: after_,
           train: length(tr),
           held: length(he),
           pooled: pooled,
           own: own,
           doubt: doubt,
           quick: Enum.at(d, layout.scales + 2)
         }}
      else
        {:skip, "held-out loss #{r(after_)} does not beat #{r(before)}"}
      end
    end
  end

  @doc """
  What each card did in quick games (`Doppelgang.QuickGames`), of the same form as those of `fit/4`: `%{name => log-odds}`, by
  whatever deck. How far that holds in games played properly is for `fit/4` to find (its option `:quick`).
  """
  def quick(games) do
    rows = for %{won: won} = g <- games, won in [0, 1], do: row(g)

    names =
      rows
      |> Enum.flat_map(fn r -> Enum.flat_map(r.x, &Map.keys/1) end)
      |> Enum.uniq()
      |> Enum.sort()

    column = names |> Enum.with_index(3) |> Map.new()

    cells =
      for {r, i} <- Enum.with_index(rows), {j, v} <- quick_cells(r, column), do: {[i, j], v}

    if cells == [] do
      %{}
    else
      f64 = &Nx.tensor(&1, type: :f64)

      x =
        Nx.indexed_add(
          Nx.broadcast(f64.(0.0), {length(rows), map_size(column) + 3}),
          Nx.tensor(Enum.map(cells, &elem(&1, 0))),
          f64.(Enum.map(cells, &elem(&1, 1)))
        )

      off = Nx.broadcast(f64.(0.0), {length(rows)})
      ridge = f64.([1.0e-3, 1.0e-3, 1.0e-3] ++ List.duplicate(@quick_pull, map_size(column)))
      d = x |> newton(off, f64.(Enum.map(rows, & &1.y)), ridge) |> Nx.to_flat_list()
      names |> Enum.zip(Enum.drop(d, 3)) |> Map.new()
    end
  end

  defp quick_cells(r, column) do
    lands = Enum.zip_with(r.lands, [1.0, -1.0], &(&1 * &2)) |> Enum.sum()
    squares = Enum.zip_with(r.lands, [1.0, -1.0], &(&1 * &1 * &2)) |> Enum.sum()

    [{0, 1.0}, {1, lands}, {2, squares}] ++
      for {side, sign} <- Enum.zip(r.x, [1.0, -1.0]),
          {name, k} <- side,
          do: {column[name], sign * k}
  end

  # Each card beside the average one of its kind. Without a look ahead creatures play themselves, and removal, instants
  # and planeswalkers don't: quick games tell cards of a kind apart, what a kind is worth the proper games have to say.
  defp around(worths) do
    worths
    |> Enum.filter(fn {n, _} -> Card.card?(n) end)
    |> Enum.group_by(fn {n, _} -> kind(Card.get(n)) end)
    |> Enum.flat_map(fn {_, cards} ->
      mean = Enum.sum(Enum.map(cards, &elem(&1, 1))) / length(cards)
      for {n, w} <- cards, do: {n, w - mean}
    end)
    |> Map.new()
  end

  defp kind(card) do
    cond do
      Card.creature?(card) -> :creature
      :planeswalker in card.types -> :planeswalker
      Card.instant?(card) or Card.sorcery?(card) -> :spell
      true -> :permanent
    end
  end

  @doc """
  How well `models` say how `games` went from the cards seen in them: the loss, with the types' levels, lands and playing
  first fitted on these games, so that only what the cards are believed to be worth is measured. With `whole: true` every
  card of a deck counts as seen: what the values say of decks before a game.
  """
  def judge(models, games, opts \\ []) do
    games = usable(games, models)

    games =
      if opts[:whole],
        do:
          for(
            g <- games,
            do: %{
              g
              | shown: Map.new([0, 1], &{&1, %{seen: Enum.frequencies(Enum.at(g.decks, &1))}})
            }
          ),
        else: games

    rows = Enum.map(games, &row/1)
    spells = rows |> Enum.flat_map(fn r -> Enum.flat_map(r.x, &Map.keys/1) end) |> Enum.uniq()
    layout = layout(Enum.sort(Map.keys(models)), spells, models)
    {x, off, y} = tensors(rows, layout, Map.new(models, fn {t, m} -> {t, worth(m, spells)} end))
    loss(newton(x, off, y, ridge(layout, nil, nil)), {x, off, y})
  end

  defp usable(games, models) do
    for %{won: won, shown: %{0 => %{seen: a}, 1 => %{seen: b}}, ids: ids} = g <- games,
        won in [0, 1],
        map_size(a) > 0 and map_size(b) > 0,
        Enum.all?(ids, &Map.has_key?(models, &1)),
        do: g
  end

  # A game as both sides' cards seen, each scaled to its deck, and their lands seen beyond what the deck promises.
  defp row(g) do
    sides =
      for {deck, s} <- Enum.with_index(g.decks) do
        seen = g.shown[s].seen
        scale = length(deck) / max(Enum.sum(Map.values(seen)), 1)
        {lands, spells} = Enum.split_with(seen, fn {name, _} -> land?(name) end)

        {Map.new(spells, fn {name, k} -> {name, k * scale} end),
         Enum.sum(for({_, k} <- lands, do: k * scale)) - Enum.count(deck, &land?/1)}
      end

    %{
      ids: g.ids,
      x: Enum.map(sides, &elem(&1, 0)),
      lands: Enum.map(sides, &elem(&1, 1)),
      y: if(g.won == 0, do: 1.0, else: 0.0)
    }
  end

  defp land?(name), do: Card.card?(name) and Card.land?(Card.get(name))

  defp worth(model, names) do
    cards = for n <- names, Card.card?(n), do: Card.get(n)

    if cards == [],
      do: %{},
      else:
        cards
        |> Enum.map(& &1.name)
        |> Enum.zip(model |> CardModel.predict(cards) |> Nx.to_flat_list())
        |> Map.new()
  end

  defp spells(model), do: for(n <- own_names(model), Card.card?(n), do: Card.get(n))

  defp own_names(model), do: for({name, _} <- model.offsets, not land?(name), do: name)

  # What sort of permanent a card is. Of a sort that only a few cards are, no single card is seen in enough games, and the
  # networks, which learn from each card by how much it was seen, hear little of it: so what being one is worth is found
  # from the games of all of them together. What many cards are, the networks can tell.
  @sorts Enum.map(~w(artifact enchantment planeswalker equipment aura vehicle), &"trait: #{&1}")
  @few_cards 0.1
  # How many of it a draft has: a card printed less is often a stronger one, and is seen less for the same reason.
  @scarcity "among: copies"

  # The columns: play, each type's level, lands and lands squared, how far what was believed holds (of kinds, of single
  # cards), what sort of permanent a card is (the same for all types), each card anywhere, each card in each type.
  defp layout(types, spells, models, quick \\ %{}) do
    level = types |> Enum.with_index(1) |> Map.new()
    scales = length(types) + 3
    kinds = scales + 3
    cards = for n <- spells, Card.card?(n), do: Card.get(n)

    inputs =
      Map.new(types, fn t ->
        {t, cards |> Enum.map(& &1.name) |> Enum.zip(CardModel.inputs(models[t], cards))}
      end)

    names = models |> Map.values() |> hd() |> Map.fetch!(:names)
    spread = spread(names, for({_, rows} <- inputs, {_, xs} <- rows, do: xs))

    traits =
      Map.new(inputs, fn {t, rows} ->
        {t, Map.new(rows, fn {name, xs} -> {name, standard(xs, spread)} end)}
      end)

    first = kinds + length(spread)
    pooled = spells |> Enum.sort() |> Enum.with_index(first) |> Map.new()
    seen = MapSet.new(spells)

    own =
      for(t <- types, name <- Enum.sort(own_names(models[t])), name in seen, do: {t, name})
      |> Enum.with_index(first + map_size(pooled))
      |> Map.new()

    known = Map.new(own, fn {{t, name}, _} -> {{t, name}, known(models[t], name)} end)

    anywhere =
      Enum.reduce(known, %{}, fn {{_, n}, k}, acc -> Map.update(acc, n, k, &(&1 + k)) end)

    %{
      level: level,
      lands: length(types) + 1,
      scales: scales,
      kinds: kinds,
      spread: spread,
      traits: traits,
      quick: quick,
      believed: Map.new(types, &{&1, halves(models[&1], spells)}),
      known: known,
      known_anywhere: anywhere,
      pooled: pooled,
      own: own,
      columns: first + map_size(pooled) + map_size(own)
    }
  end

  # Those of them (places in `names`) that differ between spells: `{index, mean, by how much}`. A trait few cards have may be
  # worth as much as one many have, so what is rare is not blown up: an input counts by what it differs by, at least by a half.
  defp spread(names, rows) do
    n = max(length(rows), 1)
    rows = Enum.map(rows, &List.to_tuple/1)

    for {name, i} <- Enum.with_index(names), name in [@scarcity | @sorts] do
      xs = Enum.map(rows, &elem(&1, i))
      mean = Enum.sum(xs) / n
      {name, i, mean, :math.sqrt(Enum.sum(Enum.map(xs, &((&1 - mean) ** 2))) / n)}
    end
    |> Enum.filter(fn {name, _, mean, sd} ->
      sd > 1.0e-3 and (name == @scarcity or mean <= @few_cards)
    end)
    |> Enum.map(fn {_, i, mean, sd} -> {i, mean, max(sd, 0.5)} end)
  end

  defp standard(xs, spread) do
    xs = List.to_tuple(xs)
    for {i, mean, by} <- spread, do: (elem(xs, i) - mean) / by
  end

  # What a type believes of each card, as its two halves: what the kind is worth (around the average card) and the card's own correction.
  defp halves(model, names) do
    kind = worth(%{model | offsets: %{}}, names)
    mean = Enum.sum(Map.values(kind)) / max(map_size(kind), 1)
    Map.new(kind, fn {n, k} -> {n, {k - mean, Map.get(model.offsets, n, 0.0)}} end)
  end

  defp ridge(layout, pooled, own) do
    # A parameter that isn't fitted is held at nothing.
    off = 1.0e9
    fitted = pooled != nil or own != nil
    by_place = fn map -> map |> Enum.sort_by(&elem(&1, 1)) |> Enum.map(&elem(&1, 0)) end
    # What many games have said of a card already, one turn's games move less.
    pull = fn
      nil, _ -> off
      base, known -> base + @firm * known
    end

    Nx.tensor(
      [1.0e-3] ++
        List.duplicate(1.0, map_size(layout.level)) ++
        [1.0e-3, 1.0e-3] ++
        List.duplicate(if(fitted, do: @belief_pull, else: off), 3) ++
        List.duplicate(
          if(fitted, do: @sort_pull, else: off),
          length(layout.spread)
        ) ++
        for(
          n <- by_place.(layout.pooled),
          do: pull.(pooled, Map.get(layout.known_anywhere, n, 0.0))
        ) ++
        for(k <- by_place.(layout.own), do: pull.(own, layout.known[k])),
      type: :f64
    )
  end

  defp entries(rows, layout) do
    for {r, i} <- Enum.with_index(rows),
        {{id, x, lands}, sign} <- Enum.zip(Enum.zip([r.ids, r.x, r.lands]), [1.0, -1.0]),
        {column, value} <-
          [{layout.level[id], 1.0}, {layout.lands, lands}, {layout.lands + 1, lands * lands}] ++
            believed(x, layout, id) ++
            Enum.flat_map(x, fn {name, k} ->
              [{layout.pooled[name], k}] ++ if(j = layout.own[{id, name}], do: [{j, k}], else: [])
            end),
        do: {[i, column], sign * value}
  end

  # The side's sums of what its cards were believed to be worth and of what its cards are.
  defp believed(x, layout, id) do
    halves = layout.believed[id]
    sum = fn i -> Enum.sum(for {n, k} <- x, h = halves[n], do: k * elem(h, i)) end
    width = length(layout.spread)

    traits =
      for {n, k} <- x, t = layout.traits[id][n], reduce: List.duplicate(0.0, width) do
        acc -> Enum.zip_with(acc, t, &(&1 + k * &2))
      end

    quick = Enum.sum(for {n, k} <- x, do: k * Map.get(layout.quick, n, 0.0))

    [{layout.scales, sum.(0)}, {layout.scales + 1, sum.(1)}, {layout.scales + 2, quick}] ++
      Enum.zip(layout.kinds..(layout.kinds + width - 1)//1, traits)
  end

  defp tensors(rows, layout, worths) do
    f64 = &Nx.tensor(&1, type: :f64)

    cells =
      [{[0, 0], 0.0} | entries(rows, layout)] ++
        for(i <- 0..(length(rows) - 1), do: {[i, 0], 1.0})

    x =
      Nx.indexed_add(
        Nx.broadcast(Nx.tensor(0.0, type: :f64), {length(rows), layout.columns}),
        Nx.tensor(Enum.map(cells, &elem(&1, 0))),
        f64.(Enum.map(cells, &elem(&1, 1)))
      )

    {x, f64.(Enum.map(rows, &promised(&1, worths))), f64.(Enum.map(rows, & &1.y))}
  end

  # What the cards seen promise by what the types believe of them.
  defp promised(r, worths) do
    [a, b] =
      for {id, x} <- Enum.zip(r.ids, r.x) do
        Enum.sum(for({name, k} <- x, do: k * Map.get(worths[id], name, 0.0)))
      end

    a - b
  end

  # Newton's method on the penalised logistic loss, each parameter with its own pull. A step solves a system of a
  # thousand unknowns and more, which is mostly its diagonal (the pulls are strong): by conjugate gradients, which
  # only ever multiply by the games.
  defp newton(x, off, y, ridge) do
    n = Nx.axis_size(x, 1)
    xt = Nx.transpose(x)
    squares = Nx.multiply(x, x)

    Enum.reduce(1..6, Nx.broadcast(Nx.tensor(0.0, type: :f64), {n}), fn _, d ->
      p = Nx.sigmoid(Nx.add(off, Nx.dot(x, d)))
      w = Nx.multiply(p, Nx.subtract(1.0, p))
      slope = Nx.subtract(Nx.dot(xt, Nx.subtract(y, p)), Nx.multiply(d, ridge))
      times = fn v -> Nx.add(Nx.dot(xt, Nx.multiply(w, Nx.dot(x, v))), Nx.multiply(ridge, v)) end
      Nx.add(d, solve(times, slope, Nx.add(Nx.dot(w, squares), ridge)))
    end)
  end

  @steps 60

  # `times.(z) = slope` for z, the matrix known only by what it does to a vector and by its `diagonal`.
  defp solve(times, slope, diagonal) do
    zero = Nx.multiply(slope, 0.0)
    first = Nx.divide(slope, diagonal)
    start = {zero, slope, first, Nx.to_number(Nx.dot(slope, first))}

    {z, _, _, _} =
      Enum.reduce_while(1..@steps, start, fn _, {z, left, way, size} ->
        if size < 1.0e-18 do
          {:halt, {z, left, way, size}}
        else
          along = times.(way)
          by = size / Nx.to_number(Nx.dot(way, along))
          z = Nx.add(z, Nx.multiply(way, by))
          left = Nx.subtract(left, Nx.multiply(along, by))
          scaled = Nx.divide(left, diagonal)
          now = Nx.to_number(Nx.dot(left, scaled))
          {:cont, {z, left, Nx.add(scaled, Nx.multiply(way, now / size)), now}}
        end
      end)

    z
  end

  defp loss(d, {x, off, y}) do
    p = off |> Nx.add(Nx.dot(x, d)) |> Nx.sigmoid() |> Nx.clip(1.0e-6, 1.0 - 1.0e-6)
    right = Nx.multiply(y, Nx.log(p))
    wrong = Nx.multiply(Nx.subtract(1.0, y), Nx.log(Nx.subtract(1.0, p)))
    right |> Nx.add(wrong) |> Nx.mean() |> Nx.negate() |> Nx.to_number()
  end

  # In how many games each type saw each card.
  defp seen(rows) do
    for r <- rows, {id, x} <- Enum.zip(r.ids, r.x), {name, _} <- x, reduce: %{} do
      acc -> Map.update(acc, {id, name}, 1.0, &(&1 + 1.0))
    end
  end

  # What was learned of each type: how far its kinds and its corrections hold, what being what they are is worth to
  # cards beyond that (an input's worth each, for `Doppelgang.CardModel.more/4`), and by how much each card moved beside
  # it: what it did anywhere and what it did in this type.
  defp moved(d, layout, models) do
    d = List.to_tuple(d)
    # However a turn's games went, what was believed doesn't turn into its opposite.
    hold = fn i -> (1.0 + elem(d, i)) |> max(0.2) |> min(3.0) end

    traits =
      for {{i, _, by}, k} <- Enum.with_index(layout.spread),
          into: %{},
          do: {i, elem(d, layout.kinds + k) / by}

    Map.new(models, fn {t, model} ->
      {t,
       %{
         kinds: hold.(layout.scales),
         corrections: hold.(layout.scales + 1),
         traits: traits,
         quick: Map.new(layout.quick, fn {n, q} -> {n, q * elem(d, layout.scales + 2)} end),
         cards:
           for name <- own_names(model), i = layout.pooled[name], into: %{} do
             {name, elem(d, i) + if(j = layout.own[{t, name}], do: elem(d, j), else: 0.0)}
           end
       }}
    end)
  end

  # Each type's network learns the worths its cards now have (`moved` from what they were), and how much each card was
  # seen is counted.
  defp learn_kinds(models, moved, seen) do
    Map.new(models, fn {t, model} ->
      m = moved[t]
      cards = for n <- own_names(model), Card.card?(n), do: Card.get(n)
      names = Enum.map(cards, & &1.name)

      offsets =
        Map.new(model.offsets, fn {n, x} ->
          {n, if(land?(n), do: m.kinds * x, else: m.corrections * x)}
        end)

      model = %{CardModel.more(model, m.traits, m.kinds, cards) | offsets: offsets}

      now =
        Map.new(worth(model, names), fn {n, v} ->
          {n, v + Map.get(m.cards, n, 0.0) + Map.get(m.quick, n, 0.0)}
        end)

      known =
        Map.new(model.offsets, fn {n, _} ->
          {n, @keep * known(model, n) + Map.get(seen, {t, n}, 0.0)}
        end)

      net =
        CardModel.toward(
          model,
          cards,
          Enum.map(names, &now[&1]),
          Enum.map(names, &(known[&1] + 1.0))
        )

      {t,
       %{
         model: Map.put(net, :known, known),
         now: now,
         kind: worth(%{net | offsets: %{}}, names),
         quick: m.quick
       }}
    end)
  end

  # A card's own correction is what is left of its worth beside its kind's, by how much it was seen (all of it without
  # `doubt`).
  defp with_doubt(learned, doubt) do
    Map.new(learned, fn {t, l} ->
      own =
        Map.new(l.now, fn {n, w} ->
          known = l.model.known[n] + if(Map.has_key?(l.quick, n), do: @quick_known, else: 0.0)
          share = if doubt, do: known / (known + doubt), else: 1.0
          {n, share * (w - l.kind[n])}
        end)

      {t, %{l.model | offsets: Map.merge(l.model.offsets, own)}}
    end)
  end

  # The loss with the levels and lands as fitted and nothing else moved: only what the cards are believed worth differs.
  defp level_loss(nuisance, layout, data) do
    d = nuisance ++ List.duplicate(0.0, layout.columns - length(nuisance))
    loss(Nx.tensor(d, type: :f64), data)
  end

  defp r(x), do: Float.round(x * 1.0, 4)
end
