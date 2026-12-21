defmodule Doppelgang.BuildStudent do
  @moduledoc """
  The build loop's small network (expert iteration): the chance that the slower teacher
  (`Doppelgang.BuildLoop`'s search over builder settings, judged by the deck value network) plays
  a card of a pool in its maindeck. It reads only what the card is (`Doppelgang.CardModel`
  attributes), its rating and how it sits in the pool (its colours' share of the pool's
  rating, its rank by rating, how many creatures the pool has), so it carries to any
  environment. A `Doppelgang.Builder` adds its score, times a weight, to the card's rating.
  """

  alias Doppelgang.{Card, CardModel, Cube}
  alias Doppelgang.Value.MLP

  @colours [:W, :U, :B, :R, :G]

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

    for card <- spells do
      v = Map.get(values, card.name, 0.0)
      cs = Cube.colours(card)

      colour_share =
        if cs == [], do: 1.0, else: Enum.sum(Enum.map(cs, &(share[&1] / total))) / length(cs)

      rank = Enum.count(ranked, &(&1 > v)) / n

      {card,
       CardModel.features(card) ++
         [v, v - top, colour_share, rank, creatures / 13, length(spells) / 23]}
    end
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
       Nx.tensor(Enum.map(rows, &if(elem(&1, 1), do: 1.0, else: 0.0)), type: :f32)}
    end

    {x, y} = tensor.(examples)

    MLP.fit(x, y,
      hidden: Keyword.get(opts, :hidden, 16),
      epochs: Keyword.get(opts, :epochs, 30),
      decay: 0.001,
      rate: Keyword.get(opts, :rate, 0.003),
      start: Keyword.get(opts, :start),
      seed: Keyword.get(opts, :seed, 1),
      validation: if(held == [], do: nil, else: tensor.(held))
    )
  end

  @doc "Held-out log loss of `model` on `rows` (`[{features, in_deck?}]`)."
  def log_loss(_model, []), do: 0.0

  def log_loss(model, rows) do
    Enum.sum(
      for {x, y} <- rows do
        p = model |> MLP.predict(x) |> min(1 - 1.0e-6) |> max(1.0e-6)
        if y, do: -:math.log(p), else: -:math.log(1 - p)
      end
    ) / length(rows)
  end

  @doc """
  `%{name => points}` to add to the ratings of `pool`'s spells: `weight` times the log-odds the
  model gives a card, less the pool's mean log-odds, limited to 3.
  """
  def bonus(model, pool, values, weight) do
    scored =
      for {%Card{} = card, x} <- rows(pool, values) do
        p = model |> MLP.predict(x) |> min(1 - 1.0e-4) |> max(1.0e-4)
        {card.name, :math.log(p / (1 - p))}
      end

    mean =
      if scored == [], do: 0.0, else: Enum.sum(Enum.map(scored, &elem(&1, 1))) / length(scored)

    Map.new(scored, fn {name, z} -> {name, weight * min(max(z - mean, -3.0), 3.0)} end)
  end
end
