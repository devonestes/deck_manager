defmodule Doppelgang.Value do
  @moduledoc """
  "How likely am I to win from here?" A logistic regression over a full
  position, measured for both players: life, cards in hand by what they do
  (creatures, removal, burn, counter spells, discard, lands), lands and
  untapped lands, creatures on the battlefield (how many, their power and
  toughness as they are now, how many are untapped, what they're worth by
  their keywords, power the other side can't block, lifelink), permanents
  with abilities, what's left in the library, what they could cast right
  now, and whether their burn and creatures add up to lethal; plus whose
  turn it is and the turn number.

  Features describe what cards do, never which cards they are, so a model
  trained on some decks judges positions with any card the engine knows.

  It reads hidden cards, so it scores a position as it really is. A player
  who can't see the opponent's hand gets their chance of winning by
  averaging it over the hands the opponent might hold, weighted by how
  likely each is: that's what `Doppelgang.Agents.Exchange` does.

  It's trained on positions from finished games, each labelled with whether
  that player went on to win, so it estimates the chance of winning if both
  players keep playing the way the games were played.

  `features/2` describes a position, `train/2` fits a model, `predict/2`
  gives the chance of winning, and `save/2` and `load/1` keep a model on disk.
  """

  alias Doppelgang.{Card, Characteristics, State}
  alias Doppelgang.Agents.Fight

  # Each feature is measured for both players, "my" and "their" versions. They describe
  # what cards do (their role, keywords and abilities), not which cards they are, so a
  # model trained on some decks can judge positions with any cards the engine knows.
  @side [
    "life",
    "cards in hand",
    "creatures in hand",
    "removal in hand",
    "burn spells in hand",
    "counter spells in hand",
    "discard spells in hand",
    "lands in hand",
    "lands",
    "untapped lands",
    "creatures",
    "creature power",
    "creature toughness",
    "untapped creatures",
    "creature value",
    "evasive power",
    "lifelink power",
    "permanents with abilities",
    "removal left in library",
    "creatures left in library",
    "cards left in library",
    "counter spells castable now",
    "removal castable now",
    "burn spells the opponent can't counter now",
    "burn in hand and creatures are lethal",
    "removal in hand with a creature to hit",
    "counter spells in hand × spells among the opponent's hidden cards"
  ]

  @names Enum.map(@side, &"my #{&1}") ++ Enum.map(@side, &"their #{&1}") ++ ["my turn", "turn"]

  @doc "The names of the features, in order."
  def names, do: @names

  @doc "The features of the position in `state`, from player `me`'s side."
  @spec features(State.t(), non_neg_integer) :: [float]
  def features(%State{} = state, me) do
    them = State.next_player(state, me)
    mine = side(state, me, them)
    theirs = side(state, them, me)

    # Burn that gets through what the other side could counter with the blue they have open.
    mine = Map.put(mine, :burn_through, max(mine.burn_now - theirs.counters_now, 0))
    theirs = Map.put(theirs, :burn_through, max(theirs.burn_now - mine.counters_now, 0))

    # What a card in hand is worth depends on what it has to answer: removal needs a
    # creature, counter spells need spells among the opponent's hidden cards.
    mine = Map.merge(mine, against(mine, theirs))
    theirs = Map.merge(theirs, against(theirs, mine))

    # Evasion counts only against what the other side could block with.
    mine = Map.put(mine, :evasive, evasive_power(state, mine.creature_objects, theirs))
    theirs = Map.put(theirs, :evasive, evasive_power(state, theirs.creature_objects, mine))

    mine = Map.put(mine, :lethal, mine.face_damage + mine.power >= theirs.life)
    theirs = Map.put(theirs, :lethal, theirs.face_damage + theirs.power >= mine.life)

    (values(mine) ++ values(theirs) ++ [if(state.active == me, do: 1, else: 0), state.turn])
    |> Enum.map(&(&1 * 1.0))
  end

  defp side(state, p, _opponent) do
    player = State.player(state, p)
    hand = roles(player.hand)
    library = roles(player.library)
    {lands, others} = state.battlefield |> Enum.filter(&(&1.controller == p)) |> split_lands()
    untapped = Enum.reject(lands, & &1.tapped)
    creatures = Enum.filter(others, &Card.creature?(&1.card))
    untapped_of = fn colour -> Enum.count(untapped, &(colour in colours(&1))) end
    power = creatures |> Enum.map(&max(Characteristics.power(state, &1), 0)) |> Enum.sum()
    burn = for o <- player.hand, Card.role(o.card) == :burn, do: o.card

    %{
      life: player.life,
      hand: hand,
      hand_size: length(player.hand),
      lands: length(lands),
      untapped_lands: length(untapped),
      creatures: length(creatures),
      creature_objects: creatures,
      power: power,
      toughness: creatures |> Enum.map(&Characteristics.toughness(state, &1)) |> Enum.sum(),
      untapped_creatures: Enum.count(creatures, &(not &1.tapped)),
      creature_value: creatures |> Enum.map(&Fight.value(state, &1)) |> Enum.sum(),
      lifelink:
        creatures
        |> Enum.filter(&Characteristics.has?(state, &1, :lifelink))
        |> Enum.map(&max(Characteristics.power(state, &1), 0))
        |> Enum.sum(),
      with_abilities: Enum.count(others, &abilities?(&1.card)),
      library: library,
      library_size: length(player.library),
      hidden: roles(player.hand ++ player.library),
      counters_now: min(hand.counter, div(untapped_of.(:U), 2)),
      burn_now: min(length(burn), untapped_of.(:R)),
      removal_now: castable(removal(player.hand), untapped),
      face_damage: burn |> Enum.filter(&face?/1) |> Enum.map(&damage/1) |> Enum.sum()
    }
  end

  defp split_lands(objects), do: Enum.split_with(objects, &Card.land?(&1.card))

  defp abilities?(card),
    do: card.triggers != [] or Enum.any?(card.abilities, &(&1.kind == :activated))

  defp removal(hand), do: for(o <- hand, Card.role(o.card) in [:burn, :removal], do: o.card)

  # How many of these spells the untapped lands could pay for, cheapest first, one colour
  # symbol at a time.
  defp castable(cards, untapped) do
    pool = untapped |> Enum.flat_map(&Enum.take(colours(&1), 1)) |> Enum.frequencies()

    cards
    |> Enum.sort_by(&Card.mana_value/1)
    |> Enum.reduce_while({0, pool, length(untapped)}, fn card, {n, pool, left} ->
      colours = Card.coloured_symbols(card)
      needed = Enum.frequencies(colours)
      cost = Card.mana_value(card)

      if cost <= left and Enum.all?(needed, fn {c, k} -> Map.get(pool, c, 0) >= k end) do
        pool = Enum.reduce(needed, pool, fn {c, k}, pool -> Map.update!(pool, c, &(&1 - k)) end)
        {:cont, {n + 1, pool, left - cost}}
      else
        {:halt, {n, pool, left}}
      end
    end)
    |> elem(0)
  end

  defp face?(card), do: Enum.any?(card.spell.targets, &(&1 in [:any, :player, :opponent]))
  defp damage(card), do: Enum.sum(for {:damage, n, _} <- card.spell.effects, is_integer(n), do: n)

  # Power the other side couldn't block: fliers when they have no untapped flier or
  # reach creature.
  defp evasive_power(state, creatures, other) do
    blockers = Enum.reject(other.creature_objects, & &1.tapped)

    can_block_fliers? =
      Enum.any?(blockers, fn b ->
        Characteristics.has?(state, b, :flying) or Characteristics.has?(state, b, :reach)
      end)

    creatures
    |> Enum.filter(fn c ->
      blockers == [] or (Characteristics.has?(state, c, :flying) and not can_block_fliers?)
    end)
    |> Enum.map(&max(Characteristics.power(state, &1), 0))
    |> Enum.sum()
  end

  defp against(side, opponent) do
    hidden = opponent.hidden
    total = max(Enum.sum(Map.values(hidden)), 1)
    spells = total - hidden.land
    removal = side.hand.burn + side.hand.removal

    %{
      removal_with_target: min(removal, opponent.creatures),
      counters_vs_spells: side.hand.counter * spells / total
    }
  end

  defp values(side) do
    [
      side.life,
      side.hand_size,
      side.hand.creature,
      side.hand.burn + side.hand.removal,
      side.hand.burn,
      side.hand.counter,
      side.hand.discard,
      side.hand.land,
      side.lands,
      side.untapped_lands,
      side.creatures,
      side.power,
      side.toughness,
      side.untapped_creatures,
      side.creature_value,
      side.evasive,
      side.lifelink,
      side.with_abilities,
      side.library.burn + side.library.removal,
      side.library.creature,
      side.library_size,
      side.counters_now,
      side.removal_now,
      side.burn_through,
      if(side.lethal, do: 1, else: 0),
      side.removal_with_target,
      side.counters_vs_spells
    ]
  end

  @roles %{land: 0, creature: 0, counter: 0, burn: 0, removal: 0, discard: 0, other: 0}

  defp roles(objects) do
    objects
    |> Enum.map(
      &(&1.card
        |> Card.role()
        |> then(fn r -> if Map.has_key?(@roles, r), do: r, else: :other end))
    )
    |> Enum.frequencies()
    |> then(&Map.merge(@roles, &1))
  end

  defp colours(object),
    do: for(%{kind: :mana, add: add} <- Card.abilities(object.card), c <- Map.keys(add), do: c)

  ## Model

  @doc "The chance of winning, given a model and a position's features."
  def predict(model, features) do
    z =
      Enum.zip([features, model.mean, model.sd, tl(model.weights)])
      |> Enum.reduce(hd(model.weights), fn {x, m, s, w}, acc -> acc + w * (x - m) / s end)

    sigmoid(z)
  end

  @doc """
  Fits a model to `rows` of `{features, won?}` by L2-regularised logistic
  regression (Newton's method on standardised features). `lambda:` sets the
  penalty (default 1.0).
  """
  def train(rows, opts \\ []) do
    lambda = Keyword.get(opts, :lambda, 1.0)
    xs = Enum.map(rows, &elem(&1, 0))
    ys = Enum.map(rows, fn {_, won?} -> if won?, do: 1.0, else: 0.0 end)
    n = length(xs)
    k = length(hd(xs))

    mean = xs |> Enum.zip_with(& &1) |> Enum.map(&(Enum.sum(&1) / n))

    sd =
      xs
      |> Enum.zip_with(& &1)
      |> Enum.zip(mean)
      |> Enum.map(fn {col, m} ->
        s = :math.sqrt(Enum.sum(for x <- col, do: (x - m) * (x - m)) / n)
        if s > 0, do: s, else: 1.0
      end)

    # Standardised, with a leading 1 for the intercept.
    zs =
      Enum.map(xs, fn x ->
        [1.0 | Enum.zip_with([x, mean, sd], fn [v, m, s] -> (v - m) / s end)]
      end)

    weights = newton(zs, ys, List.duplicate(0.0, k + 1), lambda, 0)
    %{names: @names, mean: mean, sd: sd, weights: weights, lambda: lambda}
  end

  defp newton(_zs, _ys, w, _lambda, 30), do: w

  defp newton(zs, ys, w, lambda, iteration) do
    size = length(w)
    zero = List.duplicate(0.0, size)

    {gradient, hessian} =
      Enum.zip(zs, ys)
      |> Enum.reduce({zero, List.duplicate(zero, size)}, fn {z, y}, {g, h} ->
        p = sigmoid(dot(z, w))
        g = Enum.zip_with(g, z, &(&1 + (p - y) * &2))
        c = p * (1 - p)
        h = Enum.zip_with(h, z, fn row, zi -> Enum.zip_with(row, z, &(&1 + c * zi * &2)) end)
        {g, h}
      end)

    # Penalise every weight but the intercept.
    gradient = [hd(gradient) | Enum.zip_with(tl(gradient), tl(w), &(&1 + lambda * &2))]

    hessian =
      for {row, i} <- Enum.with_index(hessian) do
        for {v, j} <- Enum.with_index(row), do: if(i == j and i > 0, do: v + lambda, else: v)
      end

    step = solve(hessian, gradient)
    w = Enum.zip_with(w, step, &(&1 - &2))

    if Enum.max(Enum.map(step, &abs/1)) < 1.0e-8,
      do: w,
      else: newton(zs, ys, w, lambda, iteration + 1)
  end

  # Gaussian elimination with partial pivoting: solves a · x = b.
  defp solve(a, b) do
    rows = Enum.zip_with(a, b, fn row, v -> row ++ [v] end)
    size = length(b)

    reduced =
      Enum.reduce(0..(size - 1), rows, fn col, rows ->
        {done, rest} = Enum.split(rows, col)
        pivot = Enum.max_by(rest, &abs(Enum.at(&1, col)))
        rest = List.delete(rest, pivot)
        p = Enum.at(pivot, col)

        rest =
          for row <- rest do
            f = Enum.at(row, col) / p
            Enum.zip_with(row, pivot, &(&1 - f * &2))
          end

        done ++ [pivot | rest]
      end)

    reduced
    |> Enum.with_index()
    |> Enum.reverse()
    |> Enum.reduce(%{}, fn {row, i}, x ->
      known = Enum.sum(for j <- (i + 1)..(size - 1)//1, do: Enum.at(row, j) * x[j])
      Map.put(x, i, (List.last(row) - known) / Enum.at(row, i))
    end)
    |> then(fn x -> for i <- 0..(size - 1), do: x[i] end)
  end

  defp dot(a, b), do: Enum.zip_with(a, b, &(&1 * &2)) |> Enum.sum()

  defp sigmoid(z) when z >= 0, do: 1 / (1 + :math.exp(-z))
  defp sigmoid(z), do: :math.exp(z) / (1 + :math.exp(z))

  ## Evaluation

  @doc """
  How well `model` predicts `rows`: log loss, Brier score, accuracy, the log
  loss of always predicting the average, and a calibration table of
  `{predicted, actual, count}` by tenths of predicted chance.
  """
  def evaluate(model, rows) do
    scored = for {x, won?} <- rows, do: {predict(model, x), if(won?, do: 1.0, else: 0.0)}
    n = length(scored)
    base = Enum.sum(for {_, y} <- scored, do: y) / n
    clip = fn p -> min(max(p, 1.0e-9), 1 - 1.0e-9) end
    loss = fn p, y -> -(y * :math.log(clip.(p)) + (1 - y) * :math.log(1 - clip.(p))) end

    calibration =
      scored
      |> Enum.group_by(fn {p, _} -> min(trunc(p * 10), 9) end)
      |> Enum.sort()
      |> Enum.map(fn {_, group} ->
        m = length(group)
        {Enum.sum(for {p, _} <- group, do: p) / m, Enum.sum(for {_, y} <- group, do: y) / m, m}
      end)

    %{
      log_loss: Enum.sum(for {p, y} <- scored, do: loss.(p, y)) / n,
      baseline_log_loss: Enum.sum(for {_, y} <- scored, do: loss.(base, y)) / n,
      brier: Enum.sum(for {p, y} <- scored, do: (p - y) * (p - y)) / n,
      accuracy:
        Enum.count(scored, fn {p, y} -> (p >= 0.5 and y == 1.0) or (p < 0.5 and y == 0.0) end) / n,
      calibration: calibration
    }
  end

  @doc """
  Each feature's effect in log-odds per unit, and in life points: how much
  life one more of it is worth, judged against the weight on your own life.
  """
  def effects(model) do
    per_unit = Enum.zip_with([tl(model.weights), model.sd], fn [w, s] -> w / s end)
    life = hd(per_unit)
    Enum.zip_with([model.names, per_unit], fn [name, w] -> {name, w, w / life} end)
  end

  ## Storage

  @doc "Saves a model to the project's `priv/value_model.etf` (or `path`)."
  def save(model, path \\ "priv/value_model.etf") do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, :erlang.term_to_binary(model))
  end

  @doc "Loads the saved model (or the one at `path`)."
  def load(path \\ nil) do
    (path || Path.join(:code.priv_dir(:doppelgang), "value_model.etf"))
    |> File.read!()
    |> :erlang.binary_to_term()
  end
end
