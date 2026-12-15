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
    * `{:cast, ...}` also: "when you cast this spell" (`:cast_self`), from the
      spell on the stack
    * `{:reflexive, ...}`: "when you do, ..." (603.12)
    * `{:counters, ...}`: "whenever one or more +1/+1 counters are put on this
      creature"
    * `{:dealt_damage, ...}`: "whenever this creature is dealt damage" (enrage);
      combat damage is dealt all at once (510.2), so it triggers once for it
    * `{:step, :end}`, `{:step, :end_of_combat}`: delayed triggered abilities that
      sacrifice a permanent (`Object.sacrifice_at`, 603.7), and "at the beginning
      of your end step"
    * `{:exploit, ...}`: "when this creature exploits a creature" (702.110b)

  603.4: a triggered ability with an intervening "if" clause (`if` in the
  trigger) triggers only if the condition holds, and checks it again as it
  resolves (`{:only_if, condition}`, first among its effects).

  603.3b: the active player puts all of theirs on the stack first, in the
  order they choose (here, the order they triggered), then the other
  player, so the non-active player's resolve first. 603.3d: targets are
  chosen as an ability is put on the stack; one that can't be given a
  legal target is removed instead.

  On the stack an ability is an `Doppelgang.Object` with `ability` set; it
  resolves like a spell (608.2) and then ceases to exist.
  """

  alias Doppelgang.{Card, Casting, Characteristics, Decision, Object, State, Turn}

  @doc """
  Abilities that triggered since the last check, in the order they go on
  the stack (603.3b), and the state with the check recorded.
  """
  def collect(%State{} = s) do
    new = s.events |> Enum.take(s.event_count - s.trigger_mark) |> Enum.reverse()
    s = %{s | trigger_mark: s.event_count}

    triggered =
      new
      |> Enum.flat_map(&triggered(s, &1))
      |> Enum.uniq_by(&(Map.get(&1, :once) || make_ref()))
      |> Enum.filter(&condition?(s, &1))

    {active, others} = Enum.split_with(triggered, &(&1.controller == s.active))
    {active ++ others, s}
  end

  defp triggered(s, {kind, p, name, id})
       when kind in [:enters, :play_land, :create_token, :put_onto_battlefield] do
    abilities(s, id, name, p, :enters) ++
      entered_untapped(s, id, name, p) ++ another_enters(s, p, id) ++ evoke(s, id)
  end

  # "When this dies", and "whenever this or another creature dies" on it and on each other
  # permanent there.
  defp triggered(s, {:dies, owner, name, id}) do
    card = Card.get_any(name)

    for(
      t <- card.triggers,
      t.when in [:dies, :creature_dies, :leaves],
      do: ability(owner, id, card, t)
    ) ++
      for o <- s.battlefield,
          t <- triggers(o.card, :creature_dies),
          do: ability(o.controller, o.id, o.card, t)
  end

  # "Whenever you sacrifice a permanent" / "another permanent".
  defp triggered(s, {:sacrifice, p, name, id}) do
    sacrificed = Card.get_any(name)

    for o <- s.battlefield,
        o.controller == p,
        t <- o.card.triggers,
        sacrificed?(t.when, sacrificed, o.id != id),
        do: ability(p, o.id, o.card, t)
  end

  # "When this leaves the battlefield" (603.6c, 603.10a).
  defp triggered(_s, {:leaves, owner, name, id, _to}) do
    card = Card.get_any(name)
    for t <- triggers(card, :leaves), do: ability(owner, id, card, t)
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
    do: for(t <- triggers(Card.get(name), :cycle), do: ability(p, id, Card.get(name), t))

  # 702.147a: decayed, "when this creature attacks, sacrifice it at end of combat".
  defp triggered(s, {:attack, p, attackers}) do
    Enum.flat_map(attackers, fn {id, name} ->
      decayed =
        case State.permanent(s, id) do
          %{} = o ->
            if :decayed in Characteristics.keywords(s, o) do
              effects = [{:sacrifice_at, :end_of_combat}]
              [ability(p, id, o.card, %{when: :attacks, targets: [], effects: effects})]
            else
              []
            end

          nil ->
            []
        end

      abilities(s, id, name, p, :attacks) ++ decayed
    end)
  end

  # "Whenever you cast a spell", "a noncreature spell", "an instant or sorcery spell" (603.2:
  # it triggers as the spell is cast).
  defp triggered(s, {:cast, p, name, id}) do
    card = Card.get_any(name)

    events =
      [:you_cast_spell] ++
        if(Card.creature?(card), do: [], else: [:you_cast_noncreature]) ++
        if Card.instant?(card) or Card.sorcery?(card),
          do: [:you_cast_instant_or_sorcery],
          else: []

    # "When you cast this spell": the spell itself, on the stack.
    own =
      case Enum.find(s.stack, &(&1.id == id)) do
        %{ability: nil} = spell ->
          for t <- triggers(spell.card, :cast_self), do: ability(p, id, spell.card, t)

        _ ->
          []
      end

    own ++
      for o <- s.battlefield,
          o.controller == p,
          t <- o.card.triggers,
          t.when in events,
          do: ability(p, o.id, o.card, t)
  end

  defp triggered(s, {kind, p, id, player})
       when kind in [:combat_damage_to_player, :damage_to_player] do
    events =
      if(kind == :combat_damage_to_player, do: [:combat_damage_to_player], else: []) ++
        if player != p, do: [:damage_to_opponent], else: []

    case State.permanent(s, id) do
      nil -> []
      o -> for t <- o.card.triggers, t.when in events, do: ability(p, id, o.card, t)
    end
  end

  # 702.84a: "exile it at the beginning of the next end step", for each unearthed permanent;
  # 702.152a: "sacrifice it at the beginning of the next end step" for a blitzed one;
  # 702.185a: warp, "exile it at the beginning of the next end step"; other delayed
  # triggered abilities (603.7); "at the beginning of your end step".
  defp triggered(s, {:step, :end}) do
    delayed =
      for o <- s.battlefield, effect = end_step_effect(o), effect != nil do
        trigger = %{when: :end_step, targets: [], effects: [effect]}
        ability(o.controller, o.id, o.card, trigger)
      end

    your_end =
      for o <- s.battlefield,
          o.controller == s.active,
          t <- triggers(o.card, :your_end_step),
          do: ability(o.controller, o.id, o.card, t)

    delayed ++ sacrifice_now(s, :end) ++ your_end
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
          tr <- triggers(o.card, :targeted_by_your_spell),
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

    # 702.30a: echo, "at the beginning of your upkeep, if this came under your control
    # since the beginning of your last upkeep, sacrifice it unless you pay its echo cost".
    echo =
      for o <- s.battlefield, o.controller == s.active, o.echo do
        ability(o.controller, o.id, o.card, %{
          when: :echo,
          targets: [],
          effects: [{:echo, o.card.echo}]
        })
      end

    for(
      o <- s.battlefield,
      o.controller == s.active,
      t <- triggers(o.card, :your_upkeep),
      do: ability(o.controller, o.id, o.card, t)
    ) ++ echo ++ rebound
  end

  defp triggered(_s, {:reflexive, p, source, name, trigger}),
    do: [ability(p, source, Card.get_any(name), Map.put(trigger, :when, :reflexive))]

  defp triggered(s, {:counters, id, :p1p1, n}) when n > 0 do
    case State.permanent(s, id) do
      nil -> []
      o -> for t <- triggers(o.card, :p1p1_counters_put), do: ability(o.controller, id, o.card, t)
    end
  end

  # Enrage, looking back at the creature if the damage destroyed it; once for all the
  # combat damage dealt to it at once (510.2).
  defp triggered(s, {:dealt_damage, p, name, id}) do
    card = Card.get_any(name)

    for t <- triggers(card, :dealt_damage) do
      a = ability(p, id, card, t)

      if s.step in [:first_strike_damage, :combat_damage],
        do: Map.put(a, :once, {:damage, id}),
        else: a
    end
  end

  defp triggered(s, {:step, :end_of_combat}), do: sacrifice_now(s, :end_of_combat)

  defp triggered(_s, {:exploit, p, source, name}) do
    card = Card.get_any(name)
    for(t <- triggers(card, :exploits), do: ability(p, source, card, t))
  end

  defp triggered(_s, _event), do: []

  # 603.7: delayed triggered abilities that sacrifice what they're for.
  defp sacrifice_now(s, at) do
    for o <- s.battlefield, o.sacrifice_at == at do
      trigger = %{when: :delayed, targets: [], effects: [{:sacrifice, :source}]}
      ability(o.controller, o.id, o.card, trigger)
    end
  end

  # 603.4: an intervening "if" clause.
  defp condition?(s, %{trigger: %{if: condition}} = a),
    do: holds?(s, condition, a.controller, a.source)

  defp condition?(_s, _ability), do: true

  @doc "Whether an intervening \"if\" condition holds for `p`'s ability from `source`."
  def holds?(s, :another_creature_entered_this_turn, p, source) do
    s.events
    |> Enum.take_while(&(not match?({:turn, _, _}, &1)))
    |> Enum.any?(fn
      {kind, ^p, name, id} when kind in [:enters, :create_token, :put_onto_battlefield] ->
        id != source and Card.creature?(Card.get_any(name))

      _ ->
        false
    end)
  end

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
      %{card: card} ->
        if Card.creature?(card) do
          entered = State.permanent(s, id)

          for o <- s.battlefield,
              o.controller == p,
              o.id != id,
              t <- o.card.triggers,
              another_enters?(s, t.when, entered),
              do: ability(p, o.id, o.card, t)
        else
          []
        end

      nil ->
        []
    end
  end

  defp another_enters?(_s, :another_creature_enters, _entered), do: true

  defp another_enters?(s, {:another_creature_enters, {:max_power, n}}, entered),
    do: Characteristics.power(s, entered) <= n

  defp another_enters?(_s, _when, _entered), do: false

  defp sacrificed?(:you_sacrifice, _card, _other?), do: true
  defp sacrificed?(:you_sacrifice_another, _card, other?), do: other?

  defp sacrificed?({:you_sacrifice_another, {:subtype, type}}, card, other?),
    do: other? and type in card.subtypes

  defp sacrificed?(_when, _card, _other?), do: false

  defp abilities(s, id, name, p, event) do
    card =
      case State.permanent(s, id) do
        nil -> Card.get_any(name)
        object -> object.card
      end

    for t <- triggers(card, event), do: ability(p, id, card, t)
  end

  defp triggers(card, event), do: for(t <- card.triggers, t.when == event, do: t)

  # "When this land enters untapped": triggers are collected before anyone could tap it.
  defp entered_untapped(s, id, name, p) do
    case State.permanent(s, id) do
      %{tapped: false} -> abilities(s, id, name, p, :enters_untapped)
      _ -> []
    end
  end

  defp ability(controller, source, card, trigger),
    do: %{controller: controller, source: source, card: card, trigger: trigger}

  defp effects(%{if: condition, effects: effects}), do: [{:only_if, condition} | effects]
  defp effects(%{effects: effects}), do: effects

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
        effects: effects(t.trigger),
        targets: t.trigger.targets,
        # The turn the source entered the battlefield, as it last existed (608.2h), for
        # "unless this creature entered this turn".
        source_entered: source_entered(s, t.source)
      }
    }

    s =
      %{s | stack: [object | s.stack], next_id: s.next_id + 1}
      |> State.event({:trigger, t.controller, t.card.name, object.id})

    next_target(s, object, t.trigger.targets, {rest, p})
  end

  defp source_entered(s, id) do
    case State.permanent(s, id) do
      %{entered: turn} -> turn
      nil -> nil
    end
  end

  defp next_target(s, _object, [], {rest, p}), do: put_on_stack(%{s | pending: nil}, rest, p)

  defp next_target(s, object, [requirement | more] = left, {rest, p} = then) do
    options = Casting.target_options(s, object.controller, object.id, requirement)

    cond do
      # 601.2c: an "up to" target with nothing to choose is left out.
      options == [:no_target] ->
        s = State.update_spell(s, object.id, &%{&1 | targets: &1.targets ++ [nil]})
        next_target(s, object, more, then)

      options == [] ->
        # 603.3d: no legal target, so the ability is removed from the stack.
        s = %{s | stack: Enum.reject(s.stack, &(&1.id == object.id)), pending: nil}
        s |> State.event({:removed, object.card.name, object.id}) |> put_on_stack(rest, p)

      true ->
        %{
          s
          | pending: {:trigger_targets, object.controller, object.id, left, then},
            priority: nil
        }
    end
  end

  def decision(%State{pending: {:trigger_targets, p, id, [requirement | _], _}} = s) do
    %Decision{
      player: p,
      kind: :target,
      options: Casting.target_options(s, p, id, requirement),
      context: %{spell: id, requirement: unwrap(requirement)}
    }
  end

  defp unwrap({:up_to, requirement}), do: requirement
  defp unwrap(requirement), do: requirement

  def apply(%State{pending: {:trigger_targets, _p, id, [_ | left], then}} = s, :no_target) do
    s = State.update_spell(s, id, &%{&1 | targets: &1.targets ++ [nil]})
    next_target(s, Enum.find(s.stack, &(&1.id == id)), left, then)
  end

  def apply(%State{pending: {:trigger_targets, p, id, [_ | left], then}} = s, {:target, target}) do
    s =
      s
      |> State.update_spell(id, &%{&1 | targets: &1.targets ++ [target]})
      |> State.event({:target, p, id, target})

    next_target(s, Enum.find(s.stack, &(&1.id == id)), left, then)
  end
end
