defmodule Doppelgang.Mana do
  @moduledoc """
  Mana pools and costs. A pool is a map of colour to amount; a cost is a
  list of symbols (see `Doppelgang.Card`).
  """

  alias Doppelgang.{Activation, Card, State}

  def add(pool, mana), do: Map.merge(pool, mana, fn _, a, b -> a + b end)

  @doc "Which mana in the pool could pay part of this cost."
  def payable_colours(pool, cost) do
    for {colour, n} <- pool, n > 0, Enum.any?(cost, &pays?(colour, &1)), do: colour
  end

  defp pays?(_colour, n) when is_integer(n), do: true
  defp pays?(colour, {:hybrid, a, b}), do: colour in [a, b]
  defp pays?(colour, {:phyrexian, c}), do: colour == c
  defp pays?(colour, symbol), do: colour == symbol

  @doc """
  Pays one mana of `colour` from the pool: a symbol of that colour if the
  cost has one, else a hybrid symbol with that colour (107.4e), otherwise
  one generic. Returns `{pool, cost}`.
  """
  def pay(pool, cost, colour) do
    pool = Map.update!(pool, colour, &(&1 - 1))
    pool = if pool[colour] == 0, do: Map.delete(pool, colour), else: pool

    cost =
      cond do
        colour in cost ->
          List.delete(cost, colour)

        hybrid = Enum.find(cost, &(is_tuple(&1) and pays?(colour, &1))) ->
          List.delete(cost, hybrid)

        true ->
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
  The permanents an attached Aura stops activating abilities: one of these
  restrictions (`Doppelgang.Card`) is among its static abilities.
  """
  def restricted(%State{battlefield: battlefield}, restrictions) do
    for a <- battlefield,
        a.attached_to != nil,
        a.card.static != nil,
        Enum.any?(restrictions, &(&1 in a.card.static.keywords)),
        do: a.attached_to
  end

  @doc """
  Untapped mana abilities `p` could activate: `{permanent_id, ability_index, ability}`.
  302.6: not a {T} ability of a creature while it's summoning sick (unless
  it has haste); one that only sacrifices it (an Eldrazi Spawn) is fine.
  """
  def sources(%State{} = s, p) do
    restricted = restricted(s, [:cant_activate])

    for object <- s.battlefield,
        object.controller == p,
        {ability, i} <- Enum.with_index(Card.abilities(object.card)),
        ability.kind == :mana,
        object.id not in restricted,
        :tap not in ability.cost or (not object.tapped and not Activation.sick?(s, object)),
        do: {object.id, i, ability}
  end

  @doc """
  605.3a: `p` activates the mana ability `index` of permanent `id`: pays its
  cost ({T}, sacrificing it) and adds its mana to their pool.
  """
  def activate(%State{} = s, p, id, index) do
    object = State.permanent(s, id)
    ability = Enum.at(Card.abilities(object.card), index)

    ability.cost
    |> Enum.reduce(s, fn
      :tap, s ->
        State.update_permanent(s, id, &%{&1 | tapped: true})

      # 701.17a: sacrificing it moves it to its owner's graveyard.
      :sacrifice, s ->
        State.sacrifice(s, p, State.permanent(s, id))
    end)
    |> State.update_player(p, &%{&1 | mana: add(&1.mana, ability.add)})
    |> State.event({:add_mana, p, object.card.name, ability.add})
  end

  @doc """
  The next steps `p` could take towards paying `cost` (601.2g–h): spending
  a mana from their pool, `{:pay, colour}`, or activating a mana ability,
  `{:activate, permanent_id, index}`. Only steps that leave the rest
  payable are offered: tapping a dual land for the wrong colour could
  otherwise strand a cost halfway paid (the rules would let a player try
  and then undo it all, 728; offering only what works skips that).
  `reduce` is what can pay the cost besides mana (delve), applied to what's
  left before checking it.
  """
  def payment_options(%State{} = s, p, cost, reduce \\ & &1) do
    pool = State.player(s, p).mana
    units = units(s, p)

    pay =
      for colour <- payable_colours(pool, cost),
          {pool, cost} = pay(pool, cost, colour),
          payable?(pool, units, reduce.(cost)),
          do: {:pay, colour}

    activate =
      for {source, i, ability} <- sources(s, p),
          rest = Enum.reject(units, &(elem(&1, 0) == source)),
          payable?(add(pool, ability.add), rest, reduce.(cost)),
          do: {:activate, source, i}

    pay ++ activate
  end

  @doc """
  Whether `p` could pay `cost` from their pool plus their untapped mana
  sources, other than `except` (a permanent that taps or is sacrificed for
  the same ability, so can't also make mana for it).
  """
  def affordable?(%State{} = s, p, cost, except \\ nil) do
    pool = State.player(s, p).mana
    units = units(s, p) |> Enum.reject(&(elem(&1, 0) == except))

    payable?(pool, units, cost) or phyrexian_with_life?(s, p, pool, units, cost)
  end

  # 107.4f: Phyrexian symbols paid with 2 life each (the first so many of them, all
  # alike in the costs there are).
  defp phyrexian_with_life?(s, p, pool, units, cost) do
    phyrexian = for {:phyrexian, _} = symbol <- cost, do: symbol
    life = State.player(s, p).life

    Enum.any?(1..length(phyrexian)//1, fn k ->
      life >= 2 * k and payable?(pool, units, cost -- Enum.take(phyrexian, k))
    end)
  end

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
    case Enum.split_with(cost, &is_tuple/1) do
      {[], cost} ->
        payable_plain?(pool, units, cost)

      # 107.4e: each hybrid symbol is paid with one of its colours: payable if some choice is.
      {[{:hybrid, a, b} | hybrids], rest} ->
        payable?(pool, units, [a | hybrids ++ rest]) or
          payable?(pool, units, [b | hybrids ++ rest])

      # 107.4f: with mana, a Phyrexian symbol is one of its colour (`affordable?/4` also
      # considers paying life).
      {[{:phyrexian, c} | others], rest} ->
        payable?(pool, units, [c | others ++ rest])
    end
  end

  defp payable_plain?(pool, units, cost) do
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
