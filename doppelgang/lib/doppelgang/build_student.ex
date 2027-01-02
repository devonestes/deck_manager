defmodule Doppelgang.BuildStudent do
  @moduledoc """
  The build loop's small network (expert iteration): the chance that the slower teacher
  (`Doppelgang.BuildLoop`'s search over builder settings, judged by the deck value network) plays
  a card of a pool in its maindeck. It reads only what the card is (`Doppelgang.CardModel`
  attributes), its rating and how it sits in the pool (its colours' share of the pool's
  rating, its rank by rating, how many creatures the pool has), so it carries to any
  environment. Its part (`Doppelgang.CardNet`) reads every card of the pool by itself. A `Doppelgang.Builder` adds its score, times a weight, to the card's rating.
  """

  alias Doppelgang.{Card, CardModel, CardNet, CardRows, Cube, NetSizes, Synergy, Traits}
  alias Doppelgang.Value.MLP

  @colours [:W, :U, :B, :R, :G]

  @first Enum.map(CardModel.names(), & &1) ++
           ~w(worth worth_over_top colour_share rank creatures_in_pool spells_in_pool)

  # The card in this pool, then all the pool's playable cards together.
  @names @first ++
           Enum.map(Traits.names(), &"card: #{&1}") ++
           ~w(rank_at_cost rank_among_role playables_in_colours playables_over_23 copies copies_better same_cost
              same_cost_cheaper creatures_better removal_better lands_for_colours fixing_for_colours in_main_colours
              one_colour_off worth_over_23rd worth_over_pool worth_over_same_cost worth_over_same_role) ++
           Enum.map(Traits.names(), &"pool: #{&1}") ++
           Enum.map(Synergy.fit_names(), &"with the pool: #{&1}") ++
           Enum.map(Synergy.fit_names(), &"with its colours: #{&1}")

  @doc "The names of a row's inputs. New ones go at the end."
  def names, do: @names

  @doc "A network that likes every card alike, to start from."
  def fresh, do: Doppelgang.Widen.fresh(@names, NetSizes.units(:build))

  @doc "As `fresh/0`, for an environment that begins from nothing: it reads the pool's cards, not the inputs above."
  def raw, do: Map.put(fresh(), :raw, true)

  @doc "The log-odds `model` gives a card with these inputs, without its part."
  def plain(%{raw: true}, _x), do: 0.0

  def plain(model, x) do
    p = model |> MLP.predict(x) |> min(1 - 1.0e-4) |> max(1.0e-4)
    :math.log(p / (1 - p))
  end

  @doc "What the part of `model` adds for each of `asked` (names), the spells of `pool` (names) in order."
  def added(model, pool, asked),
    do: CardNet.says(model, CardRows.pool(pool, asked, CardNet.about(model)))

  @doc "`model` reading all of `names/0`, saying what it said (`Doppelgang.Widen`)."
  def widen(model) do
    model
    |> Map.put(:names, Doppelgang.Widen.names(model, @names))
    |> Doppelgang.Widen.lists(@names, NetSizes.units(:build))
  end

  @doc "The rows of the cards of `pool` (cards), in order: `[features]`."
  def rows(pool, values) do
    spells = Enum.reject(pool, &Cube.land?/1)
    ranked = spells |> Enum.map(&Map.get(values, &1.name, 0.0)) |> Enum.sort(:desc)
    n = max(length(ranked), 1)
    top = ranked |> Enum.take(23) |> then(&(Enum.sum(&1) / max(length(&1), 1)))
    creatures = Enum.count(spells, &Cube.creature?/1)

    share =
      for c <- @colours, into: %{} do
        {c,
         Enum.sum(
           for s <- spells, c in Cube.colours(s), do: max(Map.get(values, s.name, 0.0), 0.0)
         )}
      end

    total = max(Enum.sum(Map.values(share)), 1.0e-6)
    worth = &Map.get(values, &1.name, 0.0)
    main = share |> Enum.sort_by(&(-elem(&1, 1))) |> Enum.take(2) |> Enum.map(&elem(&1, 0))
    known = Enum.map(spells, &{&1, Traits.of(&1), worth.(&1)})
    playable = for {c, _, w} <- known, Cube.colours(c) -- main == [], do: w
    in_main = for {c, _, _} <- known, Cube.colours(c) -- main == [], do: c
    last = playable |> Enum.sort(:desc) |> Enum.at(22, 0.0)
    whole = Traits.total(spells)
    lands = Enum.filter(pool, &Cube.land?/1)

    average = fn
      [] -> 0.0
      xs -> Enum.sum(xs) / length(xs)
    end

    middle = average.(Enum.map(known, &elem(&1, 2)))
    role = fn t -> {t.creature, t.removal, t.counterspell, t.draws} end

    for card <- spells do
      v = Map.get(values, card.name, 0.0)
      cs = Cube.colours(card)

      colour_share =
        if cs == [], do: 1.0, else: Enum.sum(Enum.map(cs, &(share[&1] / total))) / length(cs)

      rank = Enum.count(ranked, &(&1 > v)) / n

      {card,
       CardModel.features(card) ++
         [v, v - top, colour_share, rank, creatures / 13, length(spells) / 23] ++
         in_pool(card, v, known, {main, playable, last, middle, lands}, average, role) ++
         Enum.map(whole, &(&1 / n)) ++
         Synergy.fit(card, List.delete(spells, card)) ++
         Synergy.fit(card, List.delete(in_main, card))}
    end
  end

  defp in_pool(card, v, known, {main, playable, last, middle, lands}, average, role) do
    t = Traits.of(card)
    same_cost = for {_, o, w} <- known, o.mv == t.mv, do: w
    same_role = for {_, o, w} <- known, role.(o) == role.(t), do: w
    better = fn keep? -> Enum.count(known, fn {_, o, w} -> keep?.(o) and w > v end) end
    colours = Cube.colours(card)
    copies = for {c, _, w} <- known, c.name == card.name, do: w

    (Traits.vector(card) ++
       [
         Enum.count(same_cost, &(&1 > v)) / max(length(same_cost), 1),
         Enum.count(same_role, &(&1 > v)) / max(length(same_role), 1),
         length(playable) / 23,
         (length(playable) - 23) / 10,
         length(copies),
         better.(fn _ -> true end) / 23,
         length(same_cost) / 5,
         Enum.count(known, fn {_, o, _} -> o.mv < t.mv end) / 23,
         better.(& &1.creature) / 13,
         better.(& &1.removal) / 5,
         Enum.count(lands, &(Cube.fixing(&1) -- Cube.fixing(&1) -- colours != [])) / 5,
         Enum.count(lands, &(length(Cube.fixing(&1)) > 1)) / 5,
         if(colours -- main == [], do: 1.0, else: 0.0),
         if(length(colours -- main) == 1, do: 1.0, else: 0.0),
         v - last,
         v - middle,
         v - average.(same_cost),
         v - average.(same_role)
       ])
    |> Enum.map(&(&1 * 1.0))
  end

  @doc """
  Trains on `examples`: `[{features, in_deck?}]` with `held` to choose the epoch by. Options:
  `:start` (a model to carry on from, which is also what the epoch choice starts from, so the
  result predicts `held` at least as well as it), `:rate`, `:epochs`, `:hidden`, `:seed`. Returns
  the model (`Doppelgang.Value.MLP`).
  """
  def train(examples, held, opts \\ []) do
    tensor = fn rows ->
      {Nx.tensor(Enum.map(rows, &elem(&1, 0)), type: :f32),
       Nx.tensor(Enum.map(rows, &share(elem(&1, 1))), type: :f32)}
    end

    {x, y} = tensor.(examples)

    MLP.fit(x, y,
      hidden: Keyword.get(opts, :hidden, NetSizes.units(:build)),
      epochs: Keyword.get(opts, :epochs, 30),
      decay: [0.1, 1.0],
      rate: Keyword.get(opts, :rate, 0.001),
      start: Keyword.get(opts, :start),
      seed: Keyword.get(opts, :seed, 1),
      validation: if(held == [], do: nil, else: tensor.(held))
    )
  end

  # In the deck or not, or how much so.
  defp share(true), do: 1.0
  defp share(false), do: 0.0
  defp share(y), do: y

  @doc "Held-out log loss of `model` on `rows` (`[{features, in_deck?}]`)."
  def log_loss(_model, []), do: 0.0

  def log_loss(model, rows) do
    Enum.sum(
      for {x, y} <- rows do
        p = model |> MLP.predict(x) |> min(1 - 1.0e-6) |> max(1.0e-6)
        y = share(y)
        -(y * :math.log(p) + (1 - y) * :math.log(1 - p))
      end
    ) / length(rows)
  end

  @doc """
  `%{name => points}` to add to the ratings of `pool`'s spells: `weight` times the log-odds the
  model gives a card, less the pool's mean log-odds, limited to 3.
  """
  def bonus(model, pool, values, weight) do
    rows = rows(pool, values)

    added =
      if CardNet.on?(model),
        do: added(model, Enum.map(pool, & &1.name), Enum.map(rows, fn {c, _} -> c.name end)),
        else: Enum.map(rows, fn _ -> 0.0 end)

    scored =
      for {{%Card{} = card, x}, more} <- Enum.zip(rows, added),
          do: {card.name, plain(model, x) + more}

    mean =
      if scored == [], do: 0.0, else: Enum.sum(Enum.map(scored, &elem(&1, 1))) / length(scored)

    Map.new(scored, fn {name, z} -> {name, weight * min(max(z - mean, -3.0), 3.0)} end)
  end
end
