defmodule Doppelgang.Casting do
  @moduledoc """
  Casting a spell (601.2) as a series of decisions. Casting starts with the
  `{:cast, card_id}` priority action, which puts the card on the stack
  (601.2a). Then the caster chooses each target (601.2c, kind `:target`)
  and pays the cost (601.2g–h, kind `:pay`): they may activate mana
  abilities, and spend mana from their pool one symbol at a time. Once the
  cost is paid the spell is cast and the caster receives priority (117.3c).

  Pending state while casting: `{:casting, player, spell_id, targets_left, cost_left}`.
  """

  alias Doppelgang.{Activation, Card, Decision, Mana, Resolution, State, Turn}

  @doc """
  Cards `p` may start casting now. 117.1a: instants, and spells with
  flash (702.8a), whenever they have priority. 302.1, 307.1: creatures and
  sorceries only in a main phase of their own turn with an empty stack. 601.2c and 601.2h: only if they can
  choose every target and pay.
  """
  def options(%State{} = s, p) do
    sorcery_speed? = p == s.active and s.step in [:main1, :main2] and s.stack == []

    for object <- State.hand(s, p),
        not Card.land?(object.card),
        Card.instant?(object.card) or sorcery_speed? or :flash in object.card.keywords,
        Enum.all?(Card.targets(object.card), &(candidates(s, &1, p, nil) != [])),
        Mana.affordable?(s, p, object.card.mana_cost),
        do: {:cast, object.id}
  end

  def decision(%State{pending: {:casting, p, id, [requirement | _], _cost}} = s) do
    options = for target <- candidates(s, requirement, p, id), do: {:target, target}

    %Decision{
      player: p,
      kind: :target,
      options: options,
      context: %{spell: id, requirement: requirement}
    }
  end

  # Only steps that leave the rest of the cost payable are offered: tapping a dual land for
  # the wrong colour could otherwise strand a cost halfway paid. (The rules would let a
  # player try and then undo the whole cast, 728; offering only what works skips that.)
  def decision(%State{pending: {:casting, p, id, [], cost}} = s) do
    pool = State.player(s, p).mana
    units = Mana.units(s, p)

    pay =
      for colour <- Mana.payable_colours(pool, cost),
          {pool, cost} = Mana.pay(pool, cost, colour),
          Mana.payable?(pool, units, cost),
          do: {:pay, colour}

    activate =
      for {source, i, ability} <- Mana.sources(s, p),
          rest = Enum.reject(units, &(elem(&1, 0) == source)),
          Mana.payable?(Mana.add(pool, ability.add), rest, cost),
          do: {:activate, source, i}

    %Decision{player: p, kind: :pay, options: pay ++ activate, context: %{spell: id, cost: cost}}
  end

  @doc """
  What could be chosen for a target requirement by `caster`. `casting` is
  the spell being cast, if it's already on the stack: 115.5, a spell can't
  target itself.
  """
  # 115.4: "any target" is a creature, player, planeswalker or battle; there are no
  # planeswalkers or battles yet. 702.11b: not an opponent's creature with hexproof.
  def candidates(%State{} = s, :any, caster, _casting) do
    creatures =
      for o <- s.battlefield,
          Card.creature?(o.card),
          Resolution.targetable?(s, o, caster),
          do: {:permanent, o.id}

    for(p <- s.order, do: {:player, p}) ++ creatures
  end

  def candidates(%State{} = s, :creature, caster, _casting) do
    for o <- s.battlefield,
        Card.creature?(o.card),
        Resolution.targetable?(s, o, caster),
        do: {:permanent, o.id}
  end

  def candidates(%State{} = s, :player, _caster, _casting),
    do: for(p <- s.order, do: {:player, p})

  # 113.7, 701.6: abilities on the stack aren't spells.
  def candidates(%State{} = s, :spell, _caster, casting),
    do: for(spell <- s.stack, spell.id != casting, spell.ability == nil, do: {:spell, spell.id})

  def candidates(%State{} = s, :tapped_creature, caster, _casting) do
    for o <- s.battlefield,
        Card.creature?(o.card),
        o.tapped,
        Resolution.targetable?(s, o, caster),
        do: {:permanent, o.id}
  end

  def candidates(%State{} = s, :creature_card_in_your_graveyard, caster, _casting) do
    for o <- State.player(s, caster).graveyard, Card.creature?(o.card), do: {:card, o.id}
  end

  def candidates(%State{} = s, :opponent, caster, _casting),
    do: for(p <- s.order, p != caster, do: {:player, p})

  def start(%State{priority: p} = s, id) do
    {spell, s} = State.move(s, p, :hand, id, :stack)

    %{s | pending: {:casting, p, spell.id, Card.targets(spell.card), spell.card.mana_cost}}
    |> State.event({:cast, p, spell.card.name, spell.id})
  end

  def apply(%State{pending: {:casting, p, id, [_ | rest], cost}} = s, {:target, target}) do
    s
    |> State.update_spell(id, &%{&1 | targets: &1.targets ++ [target]})
    |> State.event({:target, p, id, target})
    |> continue(p, id, rest, cost)
  end

  def apply(%State{pending: {:casting, p, id, [], cost}} = s, {:pay, colour}) do
    {pool, cost} = Mana.pay(State.player(s, p).mana, cost, colour)

    s
    |> State.update_player(p, &%{&1 | mana: pool})
    |> State.event({:pay, p, colour})
    |> continue(p, id, [], cost)
  end

  @doc """
  Moves casting (or activating, see `Doppelgang.Activation`) on: the next
  target, then the costs, then the player receives priority.
  """
  def continue(s, p, id, [], cost) do
    s = Activation.pay_other_costs(s, id)

    if cost == [] do
      %{s | pending: nil, passed: MapSet.new()}
      |> State.event({:cast_complete, p, id})
      |> Turn.give_priority(p)
    else
      %{s | pending: {:casting, p, id, [], cost}}
    end
  end

  def continue(s, p, id, targets, cost), do: %{s | pending: {:casting, p, id, targets, cost}}
end
