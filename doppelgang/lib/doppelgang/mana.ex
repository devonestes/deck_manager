defmodule Doppelgang.Mana do
  @moduledoc """
  Mana pools and costs. A pool is a map of colour to amount; a cost is a
  list of symbols (see `Doppelgang.Card`).
  """

  alias Doppelgang.{Activation, Card, State}

  def add(pool, mana), do: Map.merge(pool, mana, fn _, a, b -> a + b end)

  @doc "Which mana in the pool could pay part of this cost."
  def payable_colours(pool, cost) do
    for {colour, n} <- pool, n > 0, colour in cost or Enum.any?(cost, &is_integer/1), do: colour
  end

  @doc """
  Pays one mana of `colour` from the pool: a symbol of that colour if the
  cost has one, otherwise one generic. Returns `{pool, cost}`.
  """
  def pay(pool, cost, colour) do
    pool = Map.update!(pool, colour, &(&1 - 1))
    pool = if pool[colour] == 0, do: Map.delete(pool, colour), else: pool

    cost =
      if colour in cost do
        List.delete(cost, colour)
      else
        i = Enum.find_index(cost, &is_integer/1)
        n = Enum.at(cost, i)
        if n == 1, do: List.delete_at(cost, i), else: List.replace_at(cost, i, n - 1)
      end

    {pool, cost}
  end

  @doc "The cost with `n` of its generic mana taken off (as far as it has any)."
  def reduce_generic(cost, 0), do: cost

  def reduce_generic(cost, n) do
    case Enum.find_index(cost, &is_integer/1) do
      nil ->
        cost

      i ->
        m = Enum.at(cost, i)
        cost = if m <= n, do: List.delete_at(cost, i), else: List.replace_at(cost, i, m - n)
        reduce_generic(cost, max(n - m, 0))
    end
  end

  @doc """
  Untapped mana abilities `p` could activate: `{permanent_id, ability_index, ability}`.
  302.6: not a {T} ability of a creature while it's summoning sick (unless
  it has haste); one that only sacrifices it (an Eldrazi Spawn) is fine.
  """
  def sources(%State{} = s, p) do
    for object <- s.battlefield,
        object.controller == p,
        {ability, i} <- Enum.with_index(Card.abilities(object.card)),
        ability.kind == :mana,
        :tap not in ability.cost or (not object.tapped and not Activation.sick?(s, object)),
        do: {object.id, i, ability}
  end

  @doc """
  Whether `p` could pay `cost` from their pool plus their untapped mana
  sources, other than `except` (a permanent that taps or is sacrificed for
  the same ability, so can't also make mana for it).
  """
  def affordable?(%State{} = s, p, cost, except \\ nil),
    do:
      payable?(
        State.player(s, p).mana,
        units(s, p) |> Enum.reject(&(elem(&1, 0) == except)),
        cost
      )

  @doc """
  `p`'s untapped mana sources as `{permanent_id, colours}`: each unit can
  make one mana of any one of those colours. A dual land has two mana
  abilities (305.6) but tapping for one uses up the other, so it's one
  unit. A source with one ability that makes more than one mana, such as a
  bounceland's {W}{U}, is a unit for each mana, all with its id.
  """
  def units(%State{} = s, p) do
    s
    |> sources(p)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 2))
    |> Enum.flat_map(fn
      {id, [%{add: add}]} ->
        for {colour, n} <- add, _ <- 1..n, do: {id, [colour]}

      {id, abilities} ->
        [{id, abilities |> Enum.flat_map(&Map.keys(&1.add)) |> Enum.uniq()}]
    end)
  end

  @doc """
  Whether `cost` can be paid from `pool` plus `units` (see `units/2`).
  Each coloured symbol needs its own mana of that colour; generic symbols
  take whatever is left.
  """
  def payable?(pool, units, cost) do
    {coloured, generic} = Enum.split_with(cost, &is_atom/1)
    {fixed, flexible} = Enum.split_with(units, &match?({_, [_]}, &1))

    counts =
      Enum.reduce(fixed, pool, fn {_, [c]}, counts -> Map.update(counts, c, 1, &(&1 + 1)) end)

    # A coloured symbol takes mana that can only be that colour where there is some: that
    # mana could otherwise only pay generic, which any mana can, so it's never worse.
    {missing, left} =
      Enum.reduce(coloured, {[], counts}, fn c, {missing, counts} ->
        if Map.get(counts, c, 0) > 0,
          do: {missing, Map.update!(counts, c, &(&1 - 1))},
          else: {[c | missing], counts}
      end)

    flexible = Enum.map(flexible, &elem(&1, 1))

    Enum.sum(Map.values(left)) + length(flexible) - length(missing) >= Enum.sum(generic) and
      assign(missing, flexible)
  end

  # Each colour still missing from a different source that can make it.
  defp assign([], _units), do: true

  defp assign([c | rest], units) do
    units
    |> Enum.with_index()
    |> Enum.any?(fn {colours, i} -> c in colours and assign(rest, List.delete_at(units, i)) end)
  end
end
