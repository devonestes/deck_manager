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
  much, each keyword adds what it tends to be worth in combat, and other
  abilities what they do (a pinger, a battle cry, a dies trigger that
  leaves something behind).
  """

  alias Doppelgang.{Card, Characteristics}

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

  @doc """
  What a creature is worth in a trade. Another permanent (an artifact, an
  enchantment, a land) is worth about half its mana value, a land 1 (and as a creature
  besides while an Aura makes it one); a planeswalker its mana value plus half its loyalty.
  """
  def value(game, %{card: card} = o) when card.power == nil do
    cond do
      animated?(game, o) or o.id in made_creatures(game) -> 1.0 + body_value(game, o)
      Card.land?(card) -> 1.0
      # A planeswalker: about its mana value, and more the more loyalty it has.
      :planeswalker in card.types -> max(Card.mana_value(card), 1) + 0.5 * loyalty(o)
      true -> max(0.5 * Card.mana_value(card), 0.5)
    end
  end

  def value(game, creature), do: body_value(game, creature)

  @doc "Whether a permanent that is no creature by its card is one because of an Aura on it."
  def animated?(game, %{id: id, card: card}) do
    card.power == nil and
      Enum.any?(game.battlefield, &(&1.attached_to == id and animates?(&1.card)))
  end

  @doc "Whether an Aura makes what it enchants a creature."
  def animates?(%{enchant: enchant, static: %{add_types: types}}) when enchant != nil,
    do: :creature in types

  def animates?(_card), do: false

  @doc """
  The creatures `p` controls: by their card, by an Aura on them, or by an effect that makes them one (a crewed
  Vehicle, 702.122; a land that became a creature for the turn).
  """
  def creatures(game, p) do
    made = made_creatures(game)

    for o <- game.battlefield,
        o.controller == p,
        Card.creature?(o.card) or animated?(game, o) or o.id in made,
        do: o
  end

  # The ids of the permanents an effect gives the creature type (most often none).
  defp made_creatures(%{effects: effects}) do
    for %{object: id} = effect <- effects,
        :creature in (Map.get(effect, :add_types) || Map.get(effect, :set_types) || []),
        do: id
  end

  defp made_creatures(_game), do: []

  defp body_value(game, creature) do
    power = Characteristics.power(game, creature)
    toughness = Characteristics.toughness(game, creature)
    keywords = Characteristics.keywords(game, creature)
    double = if :double_strike in keywords, do: power, else: 0
    defender = if :defender in keywords, do: power, else: 0

    base =
      0.5 + power + double - defender + 0.5 * toughness +
        Enum.sum(for k <- keywords, do: Map.get(@keyword_value, k, 0))

    max(
      base + abilities_value(creature.card, Map.get(game, :worth, false)) +
        engine_value(game, creature.card),
      0.25
    )
  end

  # With `view.engine` (`engine_worth: true` of `Doppelgang.Agents.Rules`): a creature that
  # triggers on its controller's spells is worth more the more of its deck is instants and
  # sorceries, and one with an ability that makes it bigger is worth more while mana is open.
  defp engine_value(%{engine: %{density: density, mana: mana}}, card) do
    spells =
      for %{when: {:cast, {:spell, filters}, _}, effects: effects} <- card.triggers,
          {:controller, :you} in filters,
          do: max(Enum.sum(for(e <- effects, do: effect_value(e))), 1.5) * 8 * density

    growth =
      for %{kind: :activated, cost: cost, effects: effects} <- card.abilities,
          :sacrifice not in cost,
          mana >= 2,
          Enum.any?(effects, &growth?/1),
          do: 1.5

    Enum.sum(spells) + Enum.sum(growth)
  end

  defp engine_value(_game, _card), do: 0.0

  defp growth?({:pump, _, _, :source}), do: true
  defp growth?({:put_counters, :p1p1, _, _}), do: true
  defp growth?(_), do: false

  # What its other abilities add: an ability it can use again and again is worth about
  # two uses, a sacrifice ability half of one (it's a trade it can make by itself). A
  # dies trigger is what it leaves behind, so it's taken off: a creature that becomes
  # something as good when it dies costs little to lose. Enters triggers have done their
  # work by the time it's on the battlefield.
  defp abilities_value(card, worth?) do
    activated =
      for ability <- card.abilities do
        case ability do
          %{kind: :mana} ->
            0.5

          %{kind: :activated, cost: cost, effects: effects} ->
            use = Enum.sum(for e <- effects, do: effect_value(e, worth?))
            if :sacrifice in cost, do: 0.5 * use, else: 2.0 * use
        end
      end

    triggered =
      for trigger <- card.triggers do
        case trigger do
          %{when: {:attacks, :self, _}, effects: effects} ->
            Enum.sum(for e <- effects, do: effect_value(e))

          %{when: {:cast, {:spell, filters}, _}, effects: effects} ->
            if {:controller, :you} in filters,
              do: Enum.sum(for e <- effects, do: effect_value(e)),
              else: 0.0

          %{when: {:dies, :self, _}, effects: effects} ->
            -Enum.sum(for e <- effects, do: effect_value(e))

          _ ->
            0.0
        end
      end

    Enum.sum(activated) + Enum.sum(triggered) + if(worth?, do: anthem_value(card), else: 0.0)
  end

  # A static boost to the controller's other creatures (a lord) is worth keeping alive.
  defp anthem_value(card) do
    if Enum.any?(card.statics, fn st ->
         is_map(st) and match?({:your_creatures, _}, st[:affects]) and
           (Map.get(st, :power, 0) > 0 or Map.get(st, :toughness, 0) > 0 or
              Map.get(st, :keywords, []) != [])
       end),
       do: 1.5,
       else: 0.0
  end

  @doc "What a creature's dies triggers leave behind (cards drawn count 1.5 each)."
  def leaves_behind(%{card: card}) do
    for %{when: {:dies, :self, _}, effects: effects} <- card.triggers,
        e <- effects,
        reduce: 0.0 do
      sum ->
        sum +
          case e do
            {:draw, n, :you} when is_integer(n) -> 1.5 * n
            _ -> effect_value(e)
          end
    end
  end

  # A change of what it is only counts with `tactics: [:worth]`.
  defp effect_value(effect, false) when elem(effect, 0) in [:if, :become], do: 0.0
  defp effect_value(effect, _worth?), do: effect_value(effect)

  # Amounts worked out as it resolves (X, counts) count as nothing here.
  defp effect_value({:damage, n, _}) when is_integer(n), do: 1.0 * n
  defp effect_value({:destroy, _}), do: 1.5

  defp effect_value({:pump, power, toughness, :source})
       when is_integer(power) and is_integer(toughness),
       do: 0.25 * (power + toughness)

  # "If it is a ..., it becomes ...": the branch taken.
  defp effect_value({:if, _condition, effects, _otherwise}) when is_list(effects),
    do: Enum.sum(for e <- effects, do: effect_value(e))

  # What it turns into: its new size and keywords, or a new ability.
  defp effect_value({:become, %{base: {p, t}} = change, :source})
       when is_integer(p) and is_integer(t),
       do: 0.25 * (p + t) + keywords_value(Map.get(change, :keywords, []))

  defp effect_value({:become, change, :source}) when is_map(change),
    do: 1.0 + keywords_value(Map.get(change, :keywords, []))

  defp effect_value({:pump_attackers, power, _toughness, _}) when is_integer(power),
    do: 1.0 * power

  defp effect_value({:create_tapped_tokens, n, name}), do: effect_value({:create_tokens, n, name})

  defp effect_value({:create_tokens, n, name}) when is_integer(n) do
    token = Doppelgang.Card.token(name)

    n *
      (0.5 + fixed(token.power) + 0.5 * fixed(token.toughness) +
         Enum.sum(for k <- token.keywords, do: Map.get(@keyword_value, k, 0)))
  end

  defp effect_value(_effect), do: 0.0

  defp keywords_value(keywords),
    do: Enum.sum(for k <- keywords, do: Map.get(@keyword_value, k, 0))

  # A token's power or toughness that's counted as the game goes (*/*) counts as nothing.
  defp fixed(n) when is_integer(n), do: n
  defp fixed(_), do: 0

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

  defp loyalty(%{counters: counters}), do: Map.get(counters, :loyalty, 0)
  defp loyalty(_), do: 0
end
