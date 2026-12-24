defmodule Doppelgang.Widen do
  @moduledoc """
  Brings a saved network up to today's shape without changing what it says: inputs it never read are
  added with weight 0, hidden units it never had with random inputs and an output weight of 0. So
  every deck of every environment has the same networks reading the same things, and those that don't
  use a new input yet can learn to.

  `Doppelgang.DeckSet.complete/4` does it to every network of every deck type, so an input added
  to a network's names reaches all of them.
  """

  @doc """
  A network kept as lists (`names`, `mean`, `sd`, `w1` a row for each hidden unit, `b1`, `w2` and,
  if it has one, `u`, weights straight from input to output), reading `names` with at least `units` hidden units.
  Inputs of its own after the named ones stay behind them.
  """
  def lists(%{names: old} = model, names, units) do
    count = length(old)
    index = old |> Enum.with_index() |> Map.new()
    # What is not among today's names has no place any more; nothing has ever been taken out.
    [] = old -- names

    spread = fn row, fill ->
      {named, rest} = Enum.split(row, count)
      named = List.to_tuple(named)
      Enum.map(names, &if(i = index[&1], do: elem(named, i), else: fill)) ++ rest
    end

    model =
      model
      |> Map.merge(%{
        names: names,
        mean: spread.(model.mean, 0.0),
        sd: spread.(model.sd, 1.0),
        w1: Enum.map(model.w1, &spread.(&1, 0.0))
      })
      |> Map.drop([:picks, :columns])

    model = if u = model[:u], do: %{model | u: spread.(u, 0.0)}, else: model
    units(model, units)
  end

  defp normals(rows, k, seed) do
    rng = :rand.seed_s(:exsss, {k, rows, seed})

    {fresh, _} =
      Enum.map_reduce(1..rows, rng, fn _, rng ->
        Enum.map_reduce(1..k, rng, fn _, rng ->
          {x, rng} = :rand.normal_s(rng)
          {x * :math.sqrt(2 / k), rng}
        end)
      end)

    fresh
  end

  defp units(%{w1: w1} = model, units) when length(w1) >= units, do: model

  defp units(%{w1: w1} = model, units) do
    more = units - length(w1)
    k = length(hd(w1))
    fresh = normals(more, k, 43)
    zeros = List.duplicate(0.0, more)
    %{model | w1: w1 ++ fresh, b1: model.b1 ++ zeros, w2: model.w2 ++ zeros}
  end

  @doc "A fresh network (as `lists/3` keeps them, `kind: :mlp`) reading `names` with `units` hidden units: whatever it reads, it says 0."
  def fresh(names, units, seed \\ 1) do
    k = length(names)

    %{
      kind: :mlp,
      mean: List.duplicate(0.0, k),
      sd: List.duplicate(1.0, k),
      w1: normals(units, k, seed),
      b1: List.duplicate(0.0, units),
      w2: List.duplicate(0.0, units),
      b2: 0.0
    }
  end

  @doc "The tensor `t` with rows (of a vector: numbers) for `names` in place of `old`, `fill` for the new ones."
  def tensor(t, old, names, fill) do
    [] = old -- names
    index = old |> Enum.with_index() |> Map.new()

    blank =
      Nx.broadcast(
        Nx.tensor(fill, type: Nx.type(t)),
        t |> Nx.slice_along_axis(0, 1) |> Nx.shape()
      )

    names
    |> Enum.map(&if(i = index[&1], do: Nx.slice_along_axis(t, i, 1), else: blank))
    |> Nx.concatenate()
  end
end
