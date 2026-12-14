defmodule Doppelgang.Agents.Fight do
  @moduledoc """
  Combat arithmetic for agents: how one attacker and the creatures blocking
  it would come out of combat damage, and what a creature is worth. This is
  the "if I block with this, what happens?" a player works out in their
  head before declaring.

  `resolve/3` plays out the combat damage steps (510) for one attacker:
  first strike and double strike (510.4), deathtouch, trample (excess goes
  to the player once each blocker has lethal damage), indestructible. The
  attacker's controller is assumed to divide its damage to kill as many
  blockers as it can, the smallest first. No tricks: nobody casts anything
  during combat.

  `value/2` scores a creature for trading purposes. The weights are a
  starting point written by hand: power counts most, toughness half as
  much, and each keyword adds what it tends to be worth in combat.
  """

  alias Doppelgang.Characteristics

  import Characteristics, only: [has?: 3]

  @keyword_value %{
    flying: 1.5,
    deathtouch: 1.5,
    lifelink: 0.75,
    first_strike: 0.75,
    double_strike: 1.0,
    trample: 0.5,
    indestructible: 2.5,
    vigilance: 0.5,
    menace: 0.75,
    hexproof: 0.75,
    haste: 0.25,
    reach: 0.25,
    flash: 0.25
  }

  @doc "What a creature is worth in a trade."
  def value(game, creature) do
    power = Characteristics.power(game, creature)
    toughness = Characteristics.toughness(game, creature)
    keywords = Characteristics.keywords(game, creature)
    double = if :double_strike in keywords, do: power, else: 0
    defender = if :defender in keywords, do: power, else: 0

    0.5 + power + double - defender + 0.5 * toughness +
      Enum.sum(for k <- keywords, do: Map.get(@keyword_value, k, 0))
  end

  @doc """
  The outcome of `attacker` being blocked by `blockers` (none: unblocked):
  `%{attacker_dies: boolean, dead: [blocker ids], to_player: damage}`.
  """
  def resolve(game, attacker, blockers) do
    a = fighter(game, attacker)
    bs = Enum.map(blockers, &fighter(game, &1))

    if bs == [] do
      %{attacker_dies: false, dead: [], to_player: a.power * if(a.double, do: 2, else: 1)}
    else
      {a, bs, first} = step(a, bs, :first_strike)
      {a, bs, regular} = step(a, bs, :regular)

      %{
        attacker_dies: dead?(a),
        dead: for(b <- bs, dead?(b), do: b.id),
        to_player: first + regular
      }
    end
  end

  defp fighter(game, o) do
    toughness = Characteristics.toughness(game, o)

    %{
      id: o.id,
      power: max(Characteristics.power(game, o), 0),
      left: toughness - o.damage,
      touched: o.deathtouched,
      deathtouch: has?(game, o, :deathtouch),
      first: has?(game, o, :first_strike) or has?(game, o, :double_strike),
      double: has?(game, o, :double_strike),
      trample: has?(game, o, :trample),
      indestructible: has?(game, o, :indestructible)
    }
  end

  defp dead?(f),
    do: (f.left <= 0 and not f.indestructible) or (f.touched and not f.indestructible)

  defp deals?(f, :first_strike), do: f.first and not dead?(f)
  defp deals?(f, :regular), do: (not f.first or f.double) and not dead?(f)

  # Everyone dealing damage in this step does so at once (510.2).
  defp step(a, bs, step) do
    alive = Enum.reject(bs, &dead?/1)

    {hits, to_player} =
      if deals?(a, step), do: assign(a, alive, bs != []), else: {%{}, 0}

    from_blockers = for b <- alive, deals?(b, step), do: b

    a =
      Enum.reduce(from_blockers, a, fn b, a ->
        hit(a, b.power, b.deathtouch)
      end)

    bs = for b <- bs, do: hit(b, Map.get(hits, b.id, 0), a.deathtouch)
    {a, bs, to_player}
  end

  defp hit(f, 0, _deathtouch), do: f
  defp hit(f, n, deathtouch), do: %{f | left: f.left - n, touched: f.touched or deathtouch}

  # Kill the blockers needing least damage first; the rest tramples over or piles on.
  defp assign(a, [], _blocked?), do: {%{}, if(a.trample, do: a.power, else: 0)}

  defp assign(a, alive, _blocked?) do
    sorted = Enum.sort_by(alive, &lethal(a, &1))

    {hits, left} =
      Enum.reduce(sorted, {%{}, a.power}, fn b, {hits, left} ->
        need = lethal(a, b)
        if left >= need, do: {Map.put(hits, b.id, need), left - need}, else: {hits, left}
      end)

    cond do
      left == 0 -> {hits, 0}
      a.trample and map_size(hits) == length(alive) -> {hits, left}
      true -> {Map.update(hits, hd(sorted).id, left, &(&1 + left)), 0}
    end
  end

  defp lethal(a, b), do: if(a.deathtouch, do: 1, else: max(b.left, 1))
end
