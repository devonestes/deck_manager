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

    least = Doppelgang.Value.MLP.least_sd()

    model =
      model
      |> Map.merge(%{
        names: names,
        mean: spread.(model.mean, 0.0),
        # An input that never changed in training has no spread to be measured by (`Doppelgang.Value.MLP.least_sd/0`).
        sd: model.sd |> spread.(1.0) |> Enum.map(&if(&1 > least, do: &1, else: 1.0)),
        w1: Enum.map(model.w1, &spread.(&1, 0.0))
      })
      |> Map.drop([:picks, :columns])

    model = if u = model[:u], do: %{model | u: spread.(u, 0.0)}, else: model
    units(model, units)
  end

  @doc """
  The names of what `net` reads, of those a network of its kind reads today (`names`): a network says itself. Those
  saved before they did have as many inputs as there were then: today's without the traits added since
  (`Doppelgang.Traits.since/1`), which stand between others, up to their number.
  """
  def names(%{names: names}, _today), do: names

  def names(%{mean: mean}, today) do
    if length(mean) == length(today) do
      today
    else
      new = MapSet.new(Doppelgang.Traits.since(:named_networks), &to_string/1)

      # (Other blocks have names of their own that sound the same.)
      added? = fn name ->
        case name |> to_string() |> String.split(": ") do
          [block, trait] when block in ~w(option card pool hand) -> MapSet.member?(new, trait)
          _ -> false
        end
      end

      before = Enum.reject(today, added?)
      true = length(before) >= length(mean)
      Enum.take(before, length(mean))
    end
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

  @doc """
  Before a network learns from the rows `x`: inputs it doesn't use yet (weight 0 in every unit that counts) are measured
  by the rows' mean and spread, like those of a new network. It says what it said, but an input that runs to 30 no
  longer pushes thirty times as hard as one that runs to 1. From input `shares` on the spread has its floor
  (`Doppelgang.Value.MLP.least_share_sd/0`).
  """
  def settle(%{mean: mean, sd: sd, w1: w1, w2: w2} = model, x, shares \\ nil) do
    k = length(mean)
    used = for {row, w} <- Enum.zip(w1, w2), w != 0.0, do: row
    used = if u = model[:u], do: [u | used], else: used

    free =
      if used == [],
        do: List.duplicate(true, k),
        else: Enum.zip_with(used, fn column -> Enum.all?(column, &(&1 == 0.0)) end)

    if Enum.any?(free) and Nx.axis_size(x, 1) == k do
      x = Nx.as_type(x, :f32)
      means = x |> Nx.mean(axes: [0]) |> Nx.to_flat_list()
      spreads = x |> Nx.standard_deviation(axes: [0]) |> Nx.to_flat_list()

      spreads =
        for {s, i} <- Enum.with_index(spreads) do
          s = if s > Doppelgang.Value.MLP.least_sd(), do: s, else: 1.0
          if shares && i >= shares, do: max(s, Doppelgang.Value.MLP.least_share_sd()), else: s
        end

      pick = fn old, new ->
        Enum.zip_with([free, old, new], fn [free?, o, n] -> if(free?, do: n, else: o) end)
      end

      %{model | mean: pick.(mean, means), sd: pick.(sd, spreads)}
    else
      model
    end
  end

  @doc "A fresh network (as `lists/3` keeps them, `kind: :mlp`) reading `names` with `units` hidden units: whatever it reads, it says 0."
  def fresh(names, units, seed \\ 1) do
    k = length(names)

    %{
      kind: :mlp,
      names: names,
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
