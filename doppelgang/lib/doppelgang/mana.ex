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

  @doc """
  Untapped mana abilities `p` could activate: `{permanent_id, ability_index, ability}`.
  302.6: not a creature's while it's summoning sick (unless it has haste).
  """
  def sources(%State{} = s, p) do
    for object <- s.battlefield,
        object.controller == p,
        not object.tapped,
        not Activation.sick?(s, object),
        {ability, i} <- Enum.with_index(Card.abilities(object.card)),
        ability.kind == :mana,
        do: {object.id, i, ability}
  end

  @doc """
  Whether `p` could pay `cost` from their pool plus their untapped mana
  sources. Each source makes one fixed mana, which is true of basic lands;
  sources with a choice of colour will need a proper matching.
  """
  def affordable?(%State{} = s, p, cost) do
    available =
      s
      |> sources(p)
      |> Enum.reduce(State.player(s, p).mana, fn {_, _, ability}, pool ->
        add(pool, ability.add)
      end)

    {coloured, generic} = Enum.split_with(cost, &is_atom/1)

    Enum.reduce_while(coloured, available, fn colour, pool ->
      if Map.get(pool, colour, 0) > 0,
        do: {:cont, Map.update!(pool, colour, &(&1 - 1))},
        else: {:halt, nil}
    end)
    |> case do
      nil -> false
      left -> Enum.sum(Map.values(left)) >= Enum.sum(generic)
    end
  end
end
