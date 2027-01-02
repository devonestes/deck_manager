defmodule Doppelgang.Widen do
  @moduledoc """
  Brings a saved network up to today's shape without changing what it says: inputs it never read are
  added with weight 0, hidden units it never had with random inputs and an output weight of 0. So
  every deck of every environment has the same networks reading the same things, and those that don't
  use a new input yet can learn to.

  `Doppelgang.DeckSet.complete/4` does it to every network of every deck type, so an input added
  to a network's names reaches all of them.
  """

  alias Doppelgang.Net
  alias Doppelgang.Value.MLP

  @doc """
  A network (`Doppelgang.Net`, or its numbers as lists), reading `names` with at least `units` hidden units. Inputs of its own
  after the named ones stay behind them.
  """
  def lists(%{names: old} = model, names, units) do
    # What is not among today's names has no place any more; nothing has ever been taken out.
    [] = old -- names
    model = model |> Net.pack() |> Map.drop([:picks, :columns])
    model = if old == names, do: model, else: renamed(model, names)

    # An input that never changed in training has no spread to be measured by (`Doppelgang.Value.MLP.least_sd/0`).
    sd = for x <- Net.list(model.sd), do: if(x > MLP.least_sd(), do: x, else: 1.0)
    units(%{model | sd: Net.floats(sd)}, units)
  end

  defp renamed(%{names: old} = model, names) do
    model = Net.unpack(model)
    count = length(old)
    index = old |> Enum.with_index() |> Map.new()

    spread = fn row, fill ->
      {named, rest} = Enum.split(row, count)
      named = List.to_tuple(named)
      Enum.map(names, &if(i = index[&1], do: elem(named, i), else: fill)) ++ rest
    end

    model =
      Map.merge(model, %{
        names: names,
        mean: spread.(model.mean, 0.0),
        sd: spread.(model.sd, 1.0),
        w1: Enum.map(model.w1, &spread.(&1, 0.0))
      })

    Net.pack(if u = model[:u], do: %{model | u: spread.(u, 0.0)}, else: model)
  end

  @doc """
  The names of what `net` reads, of those a network of its kind reads today (`names`): a network says itself. Those
  saved before they did have as many inputs as there were then: today's without the traits added since
  (`Doppelgang.Traits.since/1`), which stand between others, up to their number.
  """
  def names(%{names: names}, _today), do: names

  def names(net, today) do
    width = Net.width(net)

    if width == length(today) do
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
      true = length(before) >= width
      Enum.take(before, width)
    end
  end

  defp units(model, units) do
    more = units - Net.units(model)

    if more <= 0 do
      model
    else
      zeros = :binary.copy(<<0.0::float-32-native>>, more)
      fresh = Net.spare(more, Net.width(model))
      %{model | w1: model.w1 <> fresh, b1: model.b1 <> zeros, w2: model.w2 <> zeros}
    end
  end

  @doc """
  Before a network learns from the rows `x`: inputs it doesn't use yet (weight 0 in every unit that counts) are measured
  by the rows' mean and spread, like those of a new network. It says what it said, but an input that runs to 30 no
  longer pushes thirty times as hard as one that runs to 1. From input `shares` on the spread has its floor
  (`Doppelgang.Value.MLP.least_share_sd/0`).
  """
  def settle(model, x, shares \\ nil)

  def settle(model, %Nx.Tensor{} = x, shares), do: settle(model, MLP.moments(x), shares)

  def settle(model, {means, spreads}, shares) do
    %{mean: mean, sd: sd} = model = Net.pack(model)
    {means, spreads} = {Net.list(means), Net.list(spreads)}
    # (What a network was made not to read it goes on not reading.)
    free = Enum.zip_with(free(model), Net.list(sd), &(&1 and not MLP.unread?(&2)))

    if Enum.any?(free) and length(means) == length(free) do
      spreads =
        for {s, i} <- Enum.with_index(spreads) do
          s = if s > MLP.least_sd(), do: s, else: 1.0
          if shares && i >= shares, do: max(s, MLP.least_share_sd()), else: s
        end

      pick = fn old, new ->
        [free, Net.list(old), new]
        |> Enum.zip_with(fn [free?, o, n] -> if(free?, do: n, else: o) end)
        |> Net.floats()
      end

      %{model | mean: pick.(mean, means), sd: pick.(sd, spreads)}
    else
      model
    end
  end

  # For each input whether no unit that counts reads it, nor the output itself.
  defp free(model) do
    k = Net.width(model)

    used =
      for {w, i} <- Enum.with_index(Net.list(model.w2)), w != 0.0 do
        model.w1 |> binary_part(4 * k * i, 4 * k) |> Net.list()
      end

    used = if u = model[:u], do: [Net.list(u) | used], else: used

    Enum.reduce(used, List.duplicate(true, k), fn row, free ->
      Enum.zip_with(free, row, fn f, x -> f and x == 0.0 end)
    end)
  end

  @doc "A fresh network (`Doppelgang.Net`, `kind: :mlp`) reading `names` with `units` hidden units: whatever it reads, it says 0."
  def fresh(names, units) do
    k = length(names)
    zeros = :binary.copy(<<0.0::float-32-native>>, units)

    %{
      kind: :mlp,
      names: names,
      mean: :binary.copy(<<0.0::float-32-native>>, k),
      sd: :binary.copy(<<1.0::float-32-native>>, k),
      w1: Net.spare(units, k),
      b1: zeros,
      w2: zeros,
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
