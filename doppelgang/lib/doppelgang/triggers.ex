defmodule Doppelgang.Triggers do
  @moduledoc """
  Triggered abilities (603).

  An ability triggers when its event happens (603.2), but waits: the next
  time a player would receive priority, after state-based actions, every
  ability that triggered since the last time is put on the stack (603.3).
  The engine finds them by reading the events logged since then
  (`State.trigger_mark`), so any rule that logs an event can trigger
  abilities without knowing about them:

    * `{:enters, ...}`, `{:play_land, ...}`, `{:create_token, ...}`,
      `{:put_onto_battlefield, ...}`: "when this enters" (603.6a)
    * `{:dies, ...}`: "when this dies", a leaves-the-battlefield ability
      that looks back in time at the creature as it last existed (603.10a)
    * `{:attack, ...}`: "whenever this attacks" (508.3a)
    * `{:step, :upkeep}`: "at the beginning of your upkeep" (503.1)
    * `{:cast, ...}`: "whenever you cast a spell", "a noncreature spell",
      "an instant or sorcery spell" (601.2i)
    * `{:cycle, ...}`: "when you cycle this card" (702.29d)
    * `{:leaves, ...}`: "when this leaves the battlefield"; `{:dies, ...}`
      too, and "whenever this or another creature dies"
    * `{:target, ...}`: ward (702.21)
    * `{:combat_damage_to_player, ...}`: "whenever this deals combat damage
      to a player" (510.3a); with `{:damage_to_player, ...}`, "whenever this
      deals damage to an opponent"
    * `{:step, :end}`: unearth's "exile it at the beginning of the next end
      step" (702.84a), blitz's sacrifice (702.152a) and warp's exile (702.185a)
    * `{:blitz_dies, ...}`: a blitzed creature's "when this dies, draw a card"
    * `{:cast_complete, ...}`: "whenever you cast a spell that targets this
      creature" (heroic), and replicate (702.56a)

  603.3b: the active player puts all of theirs on the stack first, in the
  order they choose (here, the order they triggered), then the other
  player, so the non-active player's resolve first. 603.3d: targets are
  chosen as an ability is put on the stack; one that can't be given a
  legal target is removed instead.

  On the stack an ability is an `Doppelgang.Object` with `ability` set; it
  resolves like a spell (608.2) and then ceases to exist.
  """

  alias Doppelgang.{Card, Casting, Characteristics, Condition, Decision, Object, State, Turn}

  @doc """
  Abilities that triggered since the last check, in the order they go on
  the stack (603.3b), and the state with the check recorded.
  """
  def collect(%State{} = s) do
    new = s.events |> Enum.take(s.event_count - s.trigger_mark) |> Enum.reverse()
    s = %{s | trigger_mark: s.event_count}

    # 603.4: one with an intervening "if" clause triggers only if the condition holds.
    triggered =
      for event <- new,
          t <- triggered(s, event),
          condition_holds?(s, %{
            source: t.source,
            controller: t.controller,
            condition: Map.get(t.trigger, :condition)
          }),
          do: t

    {active, others} = Enum.split_with(triggered, &(&1.controller == s.active))
    {active ++ others, s}
  end

  defp triggered(s, {kind, p, name, id})
       when kind in [:enters, :play_land, :create_token, :put_onto_battlefield] do
    abilities(s, id, name, p, :enters) ++ another_enters(s, p, id) ++ evoke(s, id)
  end

  # "When this dies", and "whenever this or another creature dies" on it and on each other
  # permanent there. 603.10a: these look back in time, at its abilities as it last existed (`last_known`),
  # and at Auras attached to it then ("when enchanted creature dies").
  defp triggered(s, {:dies, owner, name, id}) do
    {card, own, attached} = last_known(s, id, name)

    for(
      t <- own,
      t.when in [:dies, :creature_dies, :leaves, :put_into_graveyard],
      do: ability(owner, id, card, t)
    ) ++
      for(
        a <- attached,
        t <- a.card.triggers,
        t.when == :enchanted_dies,
        do: a.controller |> ability(a.id, a.card, t) |> Map.put(:subject, id)
      ) ++
      for o <- s.battlefield,
          t <- triggers(s, o, :creature_dies),
          do: ability(o.controller, o.id, o.card, t)
  end

  # "Whenever you sacrifice a permanent" / "another permanent".
  defp triggered(s, {:sacrifice, p, _name, id}) do
    for o <- s.battlefield,
        o.controller == p,
        t <- Characteristics.triggers(s, o),
        t.when == :you_sacrifice or (t.when == :you_sacrifice_another and o.id != id),
        do: ability(p, o.id, o.card, t)
  end

  # "When this leaves the battlefield" (603.6c, 603.10a).
  defp triggered(s, {:leaves, owner, name, id, to}) do
    {card, own, _} = last_known(s, id, name)
    events = if to == :graveyard, do: [:leaves, :put_into_graveyard], else: [:leaves]
    for t <- own, t.when in events, do: ability(owner, id, card, t)
  end

  # 702.21a: ward, "whenever this becomes the target of a spell or ability an opponent
  # controls, counter it unless that player pays [cost]".
  defp triggered(s, {:target, p, stack_id, {:permanent, id}}) do
    case State.permanent(s, id) do
      %{controller: q, card: %{ward: cost}} = o when cost != nil and q != p ->
        trigger = %{when: :ward, targets: [], effects: [{:ward, cost, stack_id}]}
        [ability(q, id, o.card, trigger)]

      _ ->
        []
    end
  end

  # "When you cycle this card" (702.29d): the card is in the graveyard by now.
  defp triggered(_s, {:cycle, p, name, id}),
    do:
      for(
        t <- Card.get(name).triggers,
        t.when == :cycle,
        do: ability(p, id, Card.get(name), t)
      )

  # "Whenever this attacks", and "whenever equipped creature attacks" on what's attached.
  defp triggered(s, {:attack, p, attackers}) do
    Enum.flat_map(attackers, fn {id, name} ->
      abilities(s, id, name, p, :attacks) ++
        for a <- s.battlefield,
            a.attached_to == id,
            t <- triggers(s, a, :equipped_attacks),
            do: ability(a.controller, a.id, a.card, t)
    end)
  end

  # "Whenever you cast a spell", "a noncreature spell", "an instant or sorcery spell" (603.2:
  # it triggers as the spell is cast).
  defp triggered(s, {:cast, p, name, _id}) do
    card = Card.get_any(name)

    events =
      [:you_cast_spell] ++
        if(Card.creature?(card), do: [], else: [:you_cast_noncreature]) ++
        if Card.instant?(card) or Card.sorcery?(card),
          do: [:you_cast_instant_or_sorcery],
          else: []

    for o <- s.battlefield,
        o.controller == p,
        t <- Characteristics.triggers(s, o),
        t.when in events,
        do: ability(p, o.id, o.card, t)
  end

  defp triggered(s, {kind, p, id, player})
       when kind in [:combat_damage_to_player, :damage_to_player] do
    events =
      if(kind == :combat_damage_to_player, do: [:combat_damage_to_player], else: []) ++
        if player != p, do: [:damage_to_opponent], else: []

    case State.permanent(s, id) do
      nil ->
        []

      o ->
        for t <- Characteristics.triggers(s, o), t.when in events, do: ability(p, id, o.card, t)
    end
  end

  # 702.84a: "exile it at the beginning of the next end step", for each unearthed permanent;
  # 702.152a: "sacrifice it at the beginning of the next end step" for a blitzed one;
  # 702.185a: warp, "exile it at the beginning of the next end step".
  defp triggered(s, {:step, :end}) do
    for o <- s.battlefield, effect = end_step_effect(o), effect != nil do
      trigger = %{when: :end_step, targets: [], effects: [effect]}
      ability(o.controller, o.id, o.card, trigger)
    end
  end

  # 702.152a: a blitzed creature has "when this creature dies, draw a card".
  defp triggered(_s, {:blitz_dies, p, name, id}) do
    trigger = %{when: :dies, targets: [], effects: [{:draw, 1, :you}]}
    [ability(p, id, Card.get_any(name), trigger)]
  end

  # "Whenever you cast a spell that targets this creature" (heroic): once the spell is cast,
  # with its targets chosen (601.2i).
  defp triggered(s, {:cast_complete, p, id}) do
    case Enum.find(s.stack, &(&1.id == id)) do
      %{ability: nil, targets: targets} = spell ->
        for(
          {:permanent, t} <- Enum.uniq(targets),
          o = State.permanent(s, t),
          o != nil and o.controller == p,
          tr <- triggers(s, o, :targeted_by_your_spell),
          do: ability(p, t, o.card, tr)
        ) ++ replicate(p, spell)

      _ ->
        []
    end
  end

  # 702.88a: rebound, "at the beginning of your next upkeep, you may cast this card from
  # exile without paying its mana cost".
  defp triggered(s, {:step, :upkeep}) do
    rebound =
      for %{may_cast: {:rebound, _}} = o <- State.player(s, s.active).exile do
        ability(s.active, o.id, o.card, %{when: :rebound, targets: [], effects: [{:rebound}]})
      end

    for(
      o <- s.battlefield,
      o.controller == s.active,
      t <- triggers(s, o, :your_upkeep),
      do: ability(o.controller, o.id, o.card, t)
    ) ++ rebound
  end

  defp triggered(_s, _event), do: []

  defp end_step_effect(o) do
    cond do
      o.unearthed -> {:exile, :source}
      o.cast_with == :blitz -> {:sacrifice, :source}
      o.cast_with == :warp -> {:warp_exile, :source}
      true -> nil
    end
  end

  # 702.74a: evoke, "when this permanent enters, if its evoke cost was paid, its controller
  # sacrifices it". (Its controller would choose the order with its other enters abilities;
  # it goes on the stack last here, so it resolves first.)
  defp evoke(s, id) do
    case State.permanent(s, id) do
      %{cast_with: :evoke} = o ->
        trigger = %{when: :enters, targets: [], effects: [{:sacrifice, :source}]}
        [ability(o.controller, id, o.card, trigger)]

      _ ->
        []
    end
  end

  # 702.56a: replicate, "when you cast this spell, copy it for each time you paid its
  # replicate cost".
  defp replicate(_p, %{replicated: 0}), do: []

  defp replicate(p, spell) do
    trigger = %{
      when: :replicate,
      targets: [],
      effects: [{:copy_spell, spell.id, spell.replicated}]
    }

    [ability(p, spell.id, spell.card, trigger)]
  end

  # "Whenever another creature you control enters".
  defp another_enters(s, p, id) do
    case State.permanent(s, id) do
      %{} = entered ->
        if Characteristics.creature?(s, entered) do
          for o <- s.battlefield,
              o.controller == p,
              o.id != id,
              t <- triggers(s, o, :another_creature_enters),
              do: ability(p, o.id, o.card, t)
        else
          []
        end

      nil ->
        []
    end
  end

  defp last_known(s, id, name) do
    case s.last_known do
      %{^id => %{object: o, triggers: triggers, attached: attached}} ->
        {o.card, triggers, attached}

      _ ->
        {Card.get_any(name), Card.get_any(name).triggers, []}
    end
  end

  defp abilities(s, id, name, p, event) do
    case State.permanent(s, id) do
      nil ->
        card = Card.get_any(name)
        for t <- card.triggers, t.when == event, do: ability(p, id, card, t)

      object ->
        for t <- triggers(s, object, event), do: ability(p, id, object.card, t)
    end
  end

  defp triggers(s, object, event),
    do: for(t <- Characteristics.triggers(s, object), t.when == event, do: t)

  defp ability(controller, source, card, trigger),
    do: %{controller: controller, source: source, card: card, trigger: trigger}

  @doc """
  603.4: whether a triggered ability's intervening "if" clause holds, for
  its controller and source (as it last existed, if it has left the
  battlefield).
  """
  def condition_holds?(_s, %{condition: nil}), do: true

  def condition_holds?(s, %{condition: condition, source: source} = ability) do
    object =
      State.permanent(s, source) ||
        case s.last_known do
          %{^source => %{object: o}} -> o
          _ -> nil
        end

    Condition.holds?(s, condition, ability.controller, object)
  end

  def condition_holds?(_s, _ability), do: true

  @doc """
  Puts triggered abilities on the stack one at a time, asking for targets
  as each goes on, then gives priority to `p` (who would have received it).
  """
  def put_on_stack(s, [], p), do: Turn.give_priority(%{s | passed: MapSet.new()}, p)

  def put_on_stack(s, [t | rest], p) do
    object = %Object{
      id: s.next_id,
      card: t.card,
      owner: t.controller,
      controller: t.controller,
      ability: %{
        source: t.source,
        effects: t.trigger.effects,
        targets: t.trigger.targets,
        condition: Map.get(t.trigger, :condition),
        subject: Map.get(t, :subject)
      }
    }

    s =
      %{s | stack: [object | s.stack], next_id: s.next_id + 1}
      |> State.event({:trigger, t.controller, t.card.name, object.id})

    next_target(s, object, t.trigger.targets, {rest, p})
  end

  defp next_target(s, _object, [], {rest, p}), do: put_on_stack(%{s | pending: nil}, rest, p)

  defp next_target(s, object, [{:up_to_one, _} = requirement | more] = left, then) do
    if Casting.candidates(s, requirement, object.controller, object.id) == [] do
      s
      |> State.update_spell(object.id, &%{&1 | targets: &1.targets ++ [nil]})
      |> next_target(object, more, then)
    else
      %{
        s
        | pending: {:trigger_targets, object.controller, object.id, left, then},
          priority: nil
      }
    end
  end

  defp next_target(s, object, [requirement | _] = left, {rest, p} = then) do
    if Casting.candidates(s, requirement, object.controller, object.id) == [] do
      # 603.3d: no legal target, so the ability is removed from the stack.
      s = %{s | stack: Enum.reject(s.stack, &(&1.id == object.id)), pending: nil}
      s |> State.event({:removed, object.card.name, object.id}) |> put_on_stack(rest, p)
    else
      %{s | pending: {:trigger_targets, object.controller, object.id, left, then}, priority: nil}
    end
  end

  def decision(%State{pending: {:trigger_targets, p, id, [requirement | _], _}} = s) do
    options = for t <- Casting.candidates(s, requirement, p, id), do: {:target, t}

    options =
      if match?({:up_to_one, _}, requirement), do: options ++ [{:target, nil}], else: options

    %Decision{
      player: p,
      kind: :target,
      options: options,
      context: %{spell: id, requirement: requirement}
    }
  end

  def apply(%State{pending: {:trigger_targets, p, id, [_ | left], then}} = s, {:target, target}) do
    s =
      s
      |> State.update_spell(id, &%{&1 | targets: &1.targets ++ [target]})
      |> State.event({:target, p, id, target})

    next_target(s, Enum.find(s.stack, &(&1.id == id)), left, then)
  end
end
