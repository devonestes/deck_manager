defmodule Doppelgang.Triggers do
  @moduledoc """
  Triggered abilities (603).

  An ability triggers when its event happens (603.2), but waits: the next
  time a player would receive priority, after state-based actions, every
  ability that triggered since the last time is put on the stack (603.3).
  The engine finds them by reading the events logged since it last looked
  (`State.trigger_mark`), so any rule that logs an event can trigger
  abilities without knowing about them. It looks before each round of
  state-based actions (`detect/1`), so an ability triggers from the game as
  it was when its event happened, even if the actions then take its source
  away; the abilities wait in `State.triggered`.

  Most abilities trigger on something happening to an object or a player,
  `{event, subject, opts}` (`Doppelgang.Oracle.Trigger`): each logged event
  is read as what happened to which object (`occurrences/2`: `{:attack,
  ...}` is each attacker attacking), and an ability triggers if the object
  meets its subject's requirement from its controller's point of view
  (`Doppelgang.Target.matches?/5`). Leaves-the-battlefield abilities look
  back in time (603.10a): the object as it last existed (`last_known`), and
  the abilities of the permanents that left with it. "One or more"
  (603.2c) triggers once for all the events seen at once (`merge_once/1`).
  Delayed triggered abilities from resolved spells ("whenever a creature
  dies this turn", 603.7c) look the same way.

  Times trigger from `{:step, ...}`: "at the beginning of your upkeep"
  (503.1), "of combat on your turn" (507.1), "of your end step" (513.1);
  with them the engine's own delayed abilities (unearth, blitz, warp,
  echo, rebound, 603.7), Saga chapters (`{:lore, ...}`, 714.2b), ward
  (`{:target, ...}`, 702.21), the monarch (724.2), replicate (702.56a) and
  reflexive abilities (`{:reflexive, ...}`, 603.12).

  603.4: a triggered ability with an intervening "if" clause (`condition`
  in the trigger, `Doppelgang.Condition`) triggers only if the condition
  holds, and does nothing as it resolves unless it still does.

  603.3b: the active player puts all of theirs on the stack first, in the
  order they choose (here, the order they triggered), then the other
  player, so the non-active player's resolve first. 603.3d: targets are
  chosen as an ability is put on the stack; one that can't be given a
  legal target is removed instead.

  On the stack an ability is an `Doppelgang.Object` with `ability` set; it
  resolves like a spell (608.2) and then ceases to exist.
  """

  alias Doppelgang.{
    Card,
    Casting,
    Characteristics,
    Condition,
    Decision,
    Object,
    State,
    Target,
    Turn
  }

  @doc """
  Abilities that have triggered and wait to go on the stack, in the order
  they go on it (603.3b), and the state with none waiting.
  """
  def collect(%State{} = s) do
    s = detect(s)
    {active, others} = Enum.split_with(s.triggered, &(&1.controller == s.active))
    {active ++ others, %{s | triggered: []}}
  end

  @doc """
  Finds the abilities that the events logged since the last look triggered
  (603.2), from the game as it is now, and adds them to those waiting.
  """
  def detect(%State{event_count: n, trigger_mark: n} = s), do: s

  def detect(%State{} = s) do
    new = s.events |> Enum.take(s.event_count - s.trigger_mark) |> Enum.reverse()
    s = %{s | trigger_mark: s.event_count}

    # 603.4: one with an intervening "if" clause triggers only if the condition holds.
    listeners = listeners(s)

    triggered =
      new
      |> Enum.flat_map(&(triggered(s, &1) ++ generic(s, &1, listeners)))
      |> merge_once()
      |> Enum.filter(
        &condition_holds?(s, %{
          source: &1.source,
          controller: &1.controller,
          condition: Map.get(&1.trigger, :condition),
          subject: Map.get(&1, :subject),
          amount: Map.get(&1, :amount)
        })
      )

    if triggered == [], do: s, else: %{s | triggered: s.triggered ++ triggered}
  end

  # One ability triggers once for several events at once (all combat damage is dealt at
  # once, 510.2), with "that much" their total.
  defp merge_once(triggered) do
    {merged, totals} =
      Enum.reduce(triggered, {[], %{}}, fn a, {merged, totals} ->
        case Map.get(a, :once) do
          nil ->
            {[a | merged], totals}

          key when is_map_key(totals, key) ->
            {merged, Map.update!(totals, key, &(&1 + Map.get(a, :amount, 0)))}

          key ->
            {[a | merged], Map.put(totals, key, Map.get(a, :amount, 0))}
        end
      end)

    merged
    |> Enum.reverse()
    |> Enum.map(fn a ->
      if Map.has_key?(a, :once) and Map.has_key?(a, :amount),
        do: %{a | amount: totals[a.once]},
        else: a
    end)
  end

  defp triggered(s, {kind, _p, _name, id})
       when kind in [:enters, :play_land, :create_token, :put_onto_battlefield],
       do: evoke(s, id) ++ chapters_entering(s, id)

  # 714.2b: a chapter ability triggers as lore counters are put on a Saga, its count rising
  # to the chapter number or past it; 714.3a: so as it enters with one.
  defp triggered(s, {:lore, id, from, to}) do
    case State.permanent(s, id) do
      nil -> []
      o -> chapters(o, from, to)
    end
  end

  # 507.1: "at the beginning of combat on your turn".
  defp triggered(s, {:step, :beginning_of_combat}) do
    for o <- s.battlefield,
        o.controller == s.active,
        t <- triggers(s, o, :your_beginning_of_combat),
        do: ability(o.controller, o.id, o.card, t)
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

  # 702.147a: decayed, "when this creature attacks, sacrifice it at end of combat".
  defp triggered(s, {:attack, p, attackers}) do
    for {id, _name} <- attackers,
        o = State.permanent(s, id),
        o != nil and :decayed in Characteristics.keywords(s, o) do
      effects = [{:sacrifice_at, :end_of_combat}]
      ability(p, id, o.card, %{when: {:attacks, :self, %{}}, targets: [], effects: effects})
    end
  end

  # 724.2: "Whenever a creature deals combat damage to the monarch, its controller becomes
  # the monarch."
  defp triggered(s, {:combat_damage_to_player, p, _id, player, _amount}) do
    if s.monarch == player and p != player,
      do: [monarch(p, %{when: :monarch, targets: [], effects: [{:become_monarch}]})],
      else: []
  end

  # 702.84a: "exile it at the beginning of the next end step", for each unearthed permanent;
  # 702.152a: "sacrifice it at the beginning of the next end step" for a blitzed one;
  # 702.185a: warp, "exile it at the beginning of the next end step"; other delayed
  # triggered abilities (603.7); "at the beginning of your end step"; "at the beginning of
  # the end step", every end step, whoever's turn it is (513.1).
  defp triggered(s, {:step, :end}) do
    delayed =
      for o <- s.battlefield, effect = end_step_effect(o), effect != nil do
        trigger = %{when: :end_step, targets: [], effects: [effect]}
        ability(o.controller, o.id, o.card, trigger)
      end

    your_end =
      for o <- s.battlefield,
          t <- Characteristics.triggers(s, o),
          t.when == :end_step or (t.when == :your_end_step and o.controller == s.active),
          do: ability(o.controller, o.id, o.card, t)

    # 724.2: "At the beginning of the monarch's end step, that player draws a card."
    monarch =
      if s.monarch != nil and s.monarch == s.active,
        do: [monarch(s.active, %{when: :end_step, targets: [], effects: [{:draw, 1, :you}]})],
        else: []

    # 702.176a: "at the beginning of your end step, if this permanent's impending cost was
    # paid and it has a time counter on it, remove a time counter from it".
    impending =
      for o <- s.battlefield,
          o.card.impended,
          o.controller == s.active,
          Map.get(o.counters, :time, 0) > 0 do
        trigger = %{when: :your_end_step, targets: [], effects: [{:remove_time_counter}]}
        ability(o.controller, o.id, o.card, trigger)
      end

    # 603.7: "return it to the battlefield at the beginning of the next end step".
    returning =
      for p <- s.order,
          %{return_at: {:end, controller}} = o <- State.player(s, p).exile do
        trigger = %{when: :delayed, targets: [], effects: [{:return_from_exile, o.id}]}
        ability(controller, o.id, o.card, trigger)
      end

    # 603.7: delayed triggered abilities for a permanent ("sacrifice it at the beginning of
    # the next end step"), which trigger once.
    for_it =
      for o <- s.battlefield, effects <- o.at_end do
        trigger = %{when: :delayed, targets: [], effects: [{:end_delayed} | effects]}
        ability(o.controller, o.id, o.card, trigger)
      end

    delayed ++
      sacrifice_now(s, :end) ++ for_it ++ your_end ++ monarch ++ impending ++ returning
  end

  # 702.152a: a blitzed creature has "when this creature dies, draw a card".
  defp triggered(_s, {:blitz_dies, p, name, id}) do
    trigger = %{when: {:dies, :self, %{}}, targets: [], effects: [{:draw, 1, :you}]}
    [ability(p, id, Card.get_any(name), trigger)]
  end

  defp triggered(s, {:cast_complete, p, id}) do
    case Enum.find(s.stack, &(&1.id == id)) do
      %{ability: nil} = spell -> replicate(p, spell)
      _ -> []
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
      t <- triggers(s, o, :your_upkeep),
      do: ability(o.controller, o.id, o.card, t)
    ) ++
      for(
        o <- s.battlefield,
        t <- triggers(s, o, :upkeep),
        do: ability(o.controller, o.id, o.card, t)
      ) ++
      echo ++ rebound
  end

  # A reflexive ability is about what the ability that made it was about.
  defp triggered(_s, {:reflexive, p, source, name, trigger}) do
    {subject, trigger} = Map.pop(trigger, :subject)
    a = ability(p, source, Card.get_any(name), Map.put(trigger, :when, :reflexive))
    [if(subject, do: Map.put(a, :subject, subject), else: a)]
  end

  defp triggered(s, {:step, :end_of_combat}), do: sacrifice_now(s, :end_of_combat)

  # 702.35a: a card discarded with madness is exiled, and its madness ability triggers.
  defp triggered(_s, {:madness, p, name, id}) do
    trigger = %{when: :madness, targets: [], effects: [{:madness, id}]}
    [ability(p, id, Card.get_any(name), trigger)]
  end

  # "At the beginning of each player's draw step", that player being the active player.
  defp triggered(s, {:step, :draw}) do
    for o <- s.battlefield,
        t <- triggers(s, o, :draw_step),
        do: o.controller |> ability(o.id, o.card, t) |> Map.put(:player, s.active)
  end

  defp triggered(_s, _event), do: []

  ## Events happening to objects and players: `{event, subject, opts}`

  # Each permanent with a triggered ability on an event (`{event, subject, opts}`), as it
  # is now, looking for events.
  defp listeners(s) do
    for o <- s.battlefield,
        triggers = Characteristics.triggers(s, o),
        Enum.any?(triggers, &generic?/1),
        do: listener(o, triggers)
  end

  defp listener(%{id: id, controller: c, card: card} = o, triggers, only_self \\ false) do
    %{
      id: id,
      controller: c,
      card: card,
      triggers: triggers,
      attached_to: Map.get(o, :attached_to),
      only_self: only_self
    }
  end

  defp generic?(%{when: {_event, _subject, %{}}}), do: true
  defp generic?(_trigger), do: false

  # 603.2: the abilities an event triggers: those whose event it is, of the permanents on
  # the battlefield, of those that look back in time (603.10a), of the object itself where
  # it says so ("when you cast this spell", "when you cycle this card"), and the delayed
  # triggered abilities waiting (603.7c).
  defp generic(s, event, listeners) do
    for occurrence <- occurrences(s, event),
        l <- listeners ++ extra(occurrence.extra, listeners) ++ delayed(s),
        t <- l.triggers,
        generic?(t),
        not l.only_self or elem(t.when, 1) == :self,
        fires?(s, t.when, occurrence, l),
        do: fire(l, t, occurrence)
  end

  defp extra([], _listeners), do: []

  defp extra(extra, listeners),
    do: Enum.reject(extra, fn e -> Enum.any?(listeners, &(&1.id == e.id)) end)

  # 603.7c: "whenever a nontoken creature you control dies this turn", from a resolved
  # spell (`%{delayed: trigger}` in the state's effects).
  defp delayed(s) do
    for %{delayed: t, player: player} = e <- s.effects do
      %{
        id: e.source,
        controller: player,
        card: e.card,
        triggers: [t],
        attached_to: nil,
        only_self: false
      }
    end
  end

  defp fire(l, t, occurrence) do
    {_, _, opts} = t.when
    card = if is_binary(l.card), do: Card.get_any(l.card), else: l.card
    a = ability(l.controller, l.id, card, t)

    a =
      case Map.get(occurrence.info, :amount) do
        nil -> a
        n -> Map.put(a, :amount, n)
      end

    # The player the event was by ("that spell's controller").
    a =
      case Map.get(occurrence.info, :player) do
        nil -> a
        p -> Map.put(a, :player, p)
      end

    cond do
      # 603.2c: "one or more": once for all of them at once, "that much" their total.
      Map.get(opts, :batch) ->
        Map.put(a, :once, {:batch, l.id, t})

      once = Map.get(occurrence.info, :once) ->
        Map.merge(a, %{subject: occurrence.id, once: {once, l.id, occurrence.id, t}})

      occurrence.id != nil ->
        Map.put(a, :subject, occurrence.id)

      true ->
        a
    end
  end

  defp fires?(s, {event, subject, opts}, occurrence, l) do
    event in occurrence.events and subject?(s, subject, event, occurrence, l) and
      opts?(s, opts, occurrence.info, l)
  end

  defp subject?(_s, :self, _event, %{id: id}, l), do: id != nil and id == l.id
  defp subject?(_s, :attached, _event, %{id: id}, l), do: id != nil and id == l.attached_to
  defp subject?(_s, :you, _event, %{player: p}, l), do: p == l.controller
  defp subject?(_s, :opponent, _event, %{player: p}, l), do: p != nil and p != l.controller
  defp subject?(_s, :player, _event, %{player: p}, _l), do: p != nil

  defp subject?(_s, {:spell, filters}, :cast, %{object: %Object{} = spell}, l),
    do: Target.spell?(spell, filters, l.controller)

  defp subject?(_s, {:spell, _}, _event, _occurrence, _l), do: false

  # A source of damage, a permanent or a spell, by its controller.
  defp subject?(_s, {:source, [{:controller, who}]}, _event, %{info: %{source_controller: p}}, l),
    do: if(who == :you, do: p == l.controller, else: p != l.controller)

  # 700.4: what dies was a creature.
  defp subject?(s, requirement, :dies, %{object: %Object{} = o}, l),
    do: Target.matches?(s, o, permanent(requirement), l.controller, l.id)

  defp subject?(s, requirement, _event, %{object: %Object{} = o}, l),
    do: Target.matches?(s, o, requirement, l.controller, l.id)

  defp subject?(_s, _subject, _event, _occurrence, _l), do: false

  defp permanent(:creature), do: {:permanent, []}
  defp permanent({:creature, filters}), do: {:permanent, filters}
  defp permanent(requirement), do: requirement

  defp opts?(s, opts, info, l) do
    recipient?(Map.get(info, :to), Map.get(opts, :to), l) and
      targets?(info, Map.get(opts, :targets), l) and
      damage?(Map.get(opts, :damage), Map.get(info, :combat)) and
      (not Map.get(opts, :untapped, false) or Map.get(info, :untapped, false)) and
      Map.get(opts, :counter) in [nil, Map.get(info, :counter)] and
      attacks_with?(s, Map.get(opts, :with), info, l) and
      (not Map.get(opts, :saddled, false) or Map.get(info, :saddled, false)) and
      Map.get(opts, :nth) in [nil, Map.get(info, :nth)] and
      Map.get(opts, :by) in [nil, Map.get(info, :by)] and
      (Map.get(opts, :turn) != :opponents or s.active != l.controller) and
      Map.get(opts, :not_from, :none) != Map.get(info, :cast_from)
  end

  # 702.149a: "attacks with another creature with greater power": another of the creatures
  # attacking with it meets the requirement.
  defp attacks_with?(_s, nil, _info, _l), do: true

  defp attacks_with?(s, requirement, info, l) do
    Enum.any?(Map.get(info, :attackers, []), fn id ->
      o = State.permanent(s, id)
      o != nil and Target.matches?(s, o, requirement, l.controller, l.id)
    end)
  end

  # "Whenever this deals damage" sees all the damage it deals at once; "to a player" or "to
  # an opponent", the damage dealt to one.
  defp recipient?(nil, nil, _l), do: true
  defp recipient?({:player, _}, :player, _l), do: true
  defp recipient?({:player, p}, :opponent, l), do: p != l.controller
  defp recipient?(_to, _wanted, _l), do: false

  # "Whenever you cast a spell that targets this creature" (heroic): once the spell is cast,
  # with its targets chosen (601.2i); the others as it's cast.
  defp targets?(info, nil, _l), do: not Map.get(info, :complete, false)

  defp targets?(info, :self, l),
    do: Map.get(info, :complete, false) and {:permanent, l.id} in info.targets

  defp damage?(nil, _combat), do: true
  defp damage?(:combat, combat), do: combat == true
  defp damage?(:noncombat, combat), do: combat == false

  # What each logged event is to the abilities that look for one: the `events` it is, the
  # object it happened to (`id`, and `object` as it is now, or as it last existed if it has
  # left the battlefield, 603.10a) or the player it happened to, details (`info`), and the
  # abilities that see it from off the battlefield (`extra`).
  defp occurrences(s, {kind, p, name, id})
       when kind in [:enters, :play_land, :create_token, :put_onto_battlefield] do
    case State.permanent(s, id) do
      # "When this land enters untapped": triggers are collected before anyone could tap it.
      %{} = o ->
        [occurrence([:enters], o, %{untapped: not o.tapped})]

      nil ->
        card = Card.get_any(name)
        self = listener(%{id: id, controller: p, card: card}, card.triggers, true)
        [%{occurrence([:enters], nil, %{}) | id: id, extra: [self]}]
    end
  end

  # "When this dies", "whenever another creature you control dies", "when enchanted creature
  # dies", "when this leaves the battlefield": leaves-the-battlefield abilities look back in
  # time (603.10a), at it as it last existed, at its abilities then, controlled by whoever
  # controlled it (603.3a), and at the permanents that left with it.
  defp occurrences(s, {:dies, owner, name, id}),
    do: [left(s, id, name, owner, [:dies, :leaves, :put_into_graveyard], nil)]

  defp occurrences(s, {:leaves, owner, name, id, to}) do
    events = if to == :graveyard, do: [:leaves, :put_into_graveyard], else: [:leaves]
    [left(s, id, name, owner, events, nil)]
  end

  # "Whenever you sacrifice a permanent" (701.21a: its controller sacrifices it).
  defp occurrences(s, {:sacrifice, p, name, id}), do: [left(s, id, name, p, [:sacrifice], p)]

  # 508.3a: each attacking creature attacks.
  # `nth`: how many times this turn it has attacked, this one included.
  defp occurrences(s, {:attack, _p, attackers}) do
    ids = Enum.map(attackers, &elem(&1, 0))
    attacks = for {:attack, _, declared} <- State.this_turn(s), {id, _} <- declared, do: id

    for {id, _name} <- attackers,
        o = State.permanent(s, id),
        o != nil,
        do:
          occurrence([:attacks], o, %{
            attackers: ids,
            saddled: o.saddled,
            nth: Enum.count(attacks, &(&1 == id))
          })
  end

  # 702.149d: a creature trains as its training ability puts a counter on it.
  defp occurrences(s, {:trains, id}) do
    case State.permanent(s, id) do
      nil -> []
      o -> [occurrence([:trains], o, %{})]
    end
  end

  # 509.3c-d: "whenever this blocks" and "whenever this becomes blocked" trigger once each
  # combat, however many creatures it blocks or is blocked by.
  defp occurrences(s, {:block, _p, blocks}) do
    blockers = blocks |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
    blocked = blocks |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

    for {ids, event} <- [{blockers, :blocks}, {blocked, :becomes_blocked}],
        id <- ids,
        o = State.permanent(s, id),
        o != nil,
        do: occurrence([event], o, %{})
  end

  defp occurrences(s, {:becomes_tapped, id}) do
    case State.permanent(s, id) do
      nil -> []
      o -> [occurrence([:becomes_tapped], o, %{})]
    end
  end

  # 603.2: a spell triggers abilities as it's cast, as it is on the stack (cast with bestow
  # it's an Aura spell, not a creature spell, 702.103b); "when you cast this spell" is the
  # spell's own. Opus: how much mana was spent to cast it (601.2h).
  defp occurrences(s, {:cast, p, name, id}) do
    {spell, own} =
      case Enum.find(s.stack, &(&1.id == id)) do
        %{ability: nil} = spell -> {spell, [listener(spell, spell.card.triggers, true)]}
        _ -> {%Object{id: id, owner: p, controller: p, card: Card.get_any(name)}, []}
      end

    info = %{amount: mana_spent(s, p, id), complete: false, cast_from: spell.cast_from}
    [%{occurrence([:cast], spell, info) | player: p, extra: own}]
  end

  # 115.1, 601.2c: each permanent becomes the target of the spell as it's cast, "that
  # spell's controller" being its caster.
  defp occurrences(s, {:cast_complete, p, id}) do
    case Enum.find(s.stack, &(&1.id == id)) do
      %{ability: nil, targets: targets} = spell ->
        info = %{complete: true, targets: Enum.uniq(targets)}

        targeted =
          for {:permanent, target} <- Enum.uniq(targets),
              o = State.permanent(s, target),
              o != nil,
              do: occurrence([:becomes_target], o, %{by: :spell, player: p})

        [%{occurrence([:cast], spell, info) | player: p} | targeted]

      _ ->
        []
    end
  end

  # "When you cycle this card" (702.29d): the card is in the graveyard by now.
  defp occurrences(_s, {:cycle, p, name, id}) do
    card = Card.get(name)
    self = listener(%{id: id, controller: p, card: card}, card.triggers, true)
    [%{events: [:cycle], id: id, object: nil, player: p, info: %{}, extra: [self]}]
  end

  # A spell that dealt the damage has left the stack by now: only who controlled it is
  # known ("a source you control", `source_controller`).
  defp occurrences(s, {kind, p, id, player, amount})
       when kind in [:combat_damage_to_player, :damage_to_player] do
    info = %{
      combat: kind == :combat_damage_to_player,
      to: {:player, player},
      amount: amount,
      source_controller: p
    }

    [occurrence([:deals_damage], permanent_or_known(s, id), info)]
  end

  # "Whenever this deals damage": once for all the damage it deals at once.
  defp occurrences(s, {:deals_damage, id, total, kind}) do
    case permanent_or_known(s, id) do
      nil ->
        []

      o ->
        info = %{combat: kind == :combat_damage, amount: total, once: :deals}
        [occurrence([:deals_damage], o, info)]
    end
  end

  # Enrage, "whenever this creature is dealt damage", even if the damage destroys it; once
  # for all the combat damage dealt to it at once (510.2).
  defp occurrences(s, {:dealt_damage, c, name, id, amount, kind}) do
    combat = kind == :combat_damage
    info = %{combat: combat, amount: amount}
    info = if combat, do: Map.put(info, :once, :damage), else: info

    case permanent_or_known(s, id) do
      nil ->
        card = Card.get_any(name)
        self = listener(%{id: id, controller: c, card: card}, card.triggers, true)
        [%{occurrence([:dealt_damage], nil, info) | id: id, extra: [self]}]

      o ->
        [occurrence([:dealt_damage], o, info)]
    end
  end

  # "Whenever an opponent is dealt noncombat damage".
  defp occurrences(_s, {kind, _name, {:player, p}, amount})
       when kind in [:damage, :combat_damage] do
    info = %{combat: kind == :combat_damage, amount: amount}
    [%{occurrence([:dealt_damage], nil, info) | player: p}]
  end

  # "Whenever you draw a card", "whenever an opponent draws a card": each card drawn (121.2).
  # "Draws their second card each turn": how many they've drawn this turn, this one too.
  defp occurrences(s, {:draw, p}) do
    nth = s |> State.this_turn() |> Enum.count(&(&1 == {:draw, p}))
    [%{occurrence([:draw], nil, %{nth: nth}) | player: p}]
  end

  # "Whenever you discard a card"; "one or more cards", "that many" their number.
  defp occurrences(_s, {:discard, p, _name}),
    do: [%{occurrence([:discard], nil, %{amount: 1}) | player: p}]

  defp occurrences(s, {:counters, id, kind, n}) when n > 0 do
    case State.permanent(s, id) do
      nil -> []
      o -> [occurrence([:counters_put], o, %{counter: kind})]
    end
  end

  # "When this creature exploits a creature" (702.110b), even if it exploited itself.
  defp occurrences(s, {:exploit, p, source, name}) do
    case State.permanent(s, source) do
      %{} = o ->
        [occurrence([:exploits], o, %{})]

      nil ->
        card = Card.get_any(name)
        self = listener(%{id: source, controller: p, card: card}, card.triggers, true)
        [%{occurrence([:exploits], nil, %{}) | id: source, extra: [self]}]
    end
  end

  defp occurrences(_s, _event), do: []

  defp occurrence(events, object, info) do
    %{
      events: events,
      id: object && object.id,
      object: object,
      player: nil,
      info: info,
      extra: []
    }
  end

  defp left(s, id, name, player, events, p) do
    {object, own} =
      case s.last_known do
        %{^id => %{object: o, triggers: triggers}} ->
          {o, listener(o, triggers)}

        _ ->
          card = Card.get_any(name)
          {nil, listener(%{id: id, controller: player, card: card}, card.triggers)}
      end

    others = for known <- left_with(s, id), do: listener(known.object, known.triggers)

    # The Auras and Equipment that were attached to it, if they're gone too.
    attached =
      case s.last_known do
        %{^id => %{attached: attached}} ->
          for a <- attached, State.permanent(s, a.id) == nil, do: listener(a, a.card.triggers)

        _ ->
          []
      end

    %{
      events: events,
      id: id,
      object: object,
      player: p,
      info: %{},
      extra: Enum.uniq_by([own | others] ++ attached, & &1.id)
    }
  end

  defp permanent_or_known(s, id) do
    case State.permanent(s, id) do
      nil ->
        case s.last_known do
          %{^id => %{object: o}} -> o
          _ -> nil
        end

      o ->
        o
    end
  end

  # 603.7: delayed triggered abilities that sacrifice what they're for.
  defp sacrifice_now(s, at) do
    for o <- s.battlefield, o.sacrifice_at == at do
      trigger = %{when: :delayed, targets: [], effects: [{:sacrifice, :source}]}
      ability(o.controller, o.id, o.card, trigger)
    end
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
        trigger = %{when: {:enters, :self, %{}}, targets: [], effects: [{:sacrifice, :source}]}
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

  # 603.10a: the other permanents that left the battlefield at the same moment as `id`, as
  # they last existed there: they look back in time, and see it leave.
  defp left_with(s, id) do
    case s.last_known do
      %{^id => %{moment: moment}} ->
        for {other, %{moment: ^moment} = known} <- s.last_known, other != id, do: known

      _ ->
        []
    end
  end

  defp triggers(s, object, event),
    do: for(t <- Characteristics.triggers(s, object), t.when == event, do: t)

  defp chapters_entering(s, id) do
    case State.permanent(s, id) do
      %{counters: %{lore: n}} = o when n > 0 -> chapters(o, 0, n)
      _ -> []
    end
  end

  defp chapters(o, from, to) do
    for %{when: {:chapter, n}} = t <- o.card.triggers,
        n > from and n <= to,
        do: ability(o.controller, o.id, o.card, t)
  end

  # The mana paid for the spell `id`: each `{:pay, ...}` since it was cast (`{:cast, ...}`).
  defp mana_spent(s, p, id) do
    s.events
    |> Enum.take_while(&(not match?({:cast, _, _, ^id}, &1)))
    |> Enum.count(&match?({:pay, ^p, _}, &1))
  end

  # 724.2: the monarch's triggered abilities have no source object.
  defp monarch(p, trigger), do: ability(p, nil, %Card{name: "The Monarch"}, trigger)

  defp ability(controller, source, card, trigger),
    do: %{controller: controller, source: source, card: card, trigger: trigger}

  @doc """
  603.4: whether a triggered ability's intervening "if" clause holds, for
  its controller and source (as it last existed, if it has left the
  battlefield).
  """
  def condition_holds?(_s, %{condition: nil}), do: true

  # 702.100a: evolve, "if that creature has greater power or toughness than this creature"
  # (702.100c: as it last existed, if it has left the battlefield).
  def condition_holds?(s, %{condition: :evolve, source: source, subject: entered}) do
    me = State.permanent(s, source)

    it =
      State.permanent(s, entered) ||
        case s.last_known do
          %{^entered => %{object: o}} -> o
          _ -> nil
        end

    me != nil and it != nil and
      (Characteristics.power(s, it) > Characteristics.power(s, me) or
         Characteristics.toughness(s, it) > Characteristics.toughness(s, me))
  end

  # Increment: "if the amount of mana you spent is greater than this creature's power or
  # toughness".
  def condition_holds?(s, %{condition: {:spent_more_than, :power_or_toughness}} = ability) do
    case State.permanent(s, ability.source) do
      nil ->
        false

      me ->
        n = Map.get(ability, :amount) || 0
        n > Characteristics.power(s, me) or n > Characteristics.toughness(s, me)
    end
  end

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

  # 603.3b: each player puts theirs on the stack in any order they choose (the active
  # player's first): the player picks the next to go on, among abilities that differ.
  def put_on_stack(s, [t | rest] = triggered, p) do
    case orderable(triggered, t.controller) do
      [_, _ | _] -> %{s | pending: {:order_triggers, t.controller, triggered, p}, priority: nil}
      _ -> put_one(s, t, rest, p)
    end
  end

  # The player's abilities waiting, one index for each that differs from the others.
  defp orderable(triggered, player) do
    triggered
    |> Enum.with_index()
    |> Enum.take_while(fn {t, _} -> t.controller == player end)
    |> Enum.uniq_by(fn {t, _} -> interchangeable(t) end)
    |> Enum.map(&elem(&1, 1))
  end

  # Abilities that do the same thing, whatever event they triggered on ("whenever this or
  # another creature dies"), and about the same object if they look at it.
  defp interchangeable(t) do
    trigger = Map.delete(t.trigger, :when)
    subject = if mentions?(trigger, [:subject, :subject_card, :evolve]), do: Map.get(t, :subject)
    {t.card.name, trigger, subject, Map.get(t, :amount)}
  end

  defp mentions?(term, atoms) when is_atom(term), do: term in atoms
  defp mentions?(term, atoms) when is_list(term), do: Enum.any?(term, &mentions?(&1, atoms))
  defp mentions?(term, atoms) when is_tuple(term), do: mentions?(Tuple.to_list(term), atoms)

  defp mentions?(term, atoms) when is_map(term) and not is_struct(term),
    do: Enum.any?(term, fn {_, v} -> mentions?(v, atoms) end)

  defp mentions?(_term, _atoms), do: false

  defp put_one(s, t, rest, p) do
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
        subject: Map.get(t, :subject),
        amount: Map.get(t, :amount),
        player: Map.get(t, :player),
        modes: Map.get(t.trigger, :modes),
        modes_once_each_turn: Map.get(t.trigger, :modes_once_each_turn, false)
      }
    }

    s =
      %{s | stack: [object | s.stack], next_id: s.next_id + 1}
      |> State.event({:trigger, t.controller, t.card.name, object.id})

    case Map.get(t.trigger, :modes) do
      nil -> next_target(s, object, t.trigger.targets, {rest, p})
      modes -> choose_modes(s, object, modes, {rest, p})
    end
  end

  # 700.2, 603.3c: a modal triggered ability's controller chooses its mode as it's put on
  # the stack, among those whose targets can be chosen (700.2a); with none, it's removed.
  defp choose_modes(s, object, modes, {rest, p} = then) do
    # "Choose one that hasn't been chosen this turn".
    chosen =
      if Map.get(object.ability, :modes_once_each_turn, false),
        do:
          for(
            {:modes_chosen, source, modes} <- State.this_turn(s),
            source == object.ability.source,
            i <- modes,
            do: i
          ),
        else: []

    options =
      for {mode, i} <- Enum.with_index(modes),
          i not in chosen,
          Enum.all?(mode.targets, fn t ->
            requirement = Enum.at(object.ability.targets, t)
            Casting.target_options(s, object.controller, object.id, requirement) != []
          end),
          do: {:modes, [i]}

    if options == [] do
      s = %{s | stack: Enum.reject(s.stack, &(&1.id == object.id)), pending: nil}
      s |> State.event({:removed, object.card.name, object.id}) |> put_on_stack(rest, p)
    else
      %{s | pending: {:trigger_modes, object.controller, object.id, options, then}, priority: nil}
    end
  end

  defp next_target(s, _object, [], {rest, p}), do: put_on_stack(%{s | pending: nil}, rest, p)

  # A target of a mode not chosen.
  defp next_target(s, object, [:unchosen | more], then) do
    s = State.update_spell(s, object.id, &%{&1 | targets: &1.targets ++ [nil]})
    next_target(s, object, more, then)
  end

  # 601.2d, 603.3d: damage divided among any number of targets, up to the amount, each
  # different; then how much each gets (at least 1; with one target, all of it).
  defp next_target(s, object, [{:divided, r, amount} | more], {rest, p} = then) do
    case divided_options(s, object, r, amount) do
      [] when object.targets == [] ->
        s = %{s | stack: Enum.reject(s.stack, &(&1.id == object.id)), pending: nil}
        s |> State.event({:removed, object.card.name, object.id}) |> put_on_stack(rest, p)

      [] ->
        divide(s, object, amount, more, then)

      _ ->
        left = [{:divided, r, amount} | more]

        %{
          s
          | pending: {:trigger_targets, object.controller, object.id, left, then},
            priority: nil
        }
    end
  end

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

  def decision(%State{pending: {:order_triggers, player, triggered, _p}}) do
    indices = orderable(triggered, player)

    %Decision{
      player: player,
      kind: :order_triggers,
      options: for(i <- indices, do: {:trigger_first, i}),
      context: %{triggers: for(i <- indices, do: Enum.at(triggered, i).card.name)}
    }
  end

  def decision(%State{pending: {:trigger_modes, p, id, options, _}}),
    do: %Decision{player: p, kind: :choose_modes, options: options, context: %{ability: id}}

  def decision(%State{pending: {:trigger_targets, p, id, [{:divided, r, amount} | _], _}} = s) do
    object = Enum.find(s.stack, &(&1.id == id))
    done = if object.targets == [], do: [], else: [:done]

    %Decision{
      player: p,
      kind: :target,
      options: divided_options(s, object, r, amount) ++ done,
      context: %{spell: id, requirement: r}
    }
  end

  def decision(%State{pending: {:trigger_divide, p, id, left, _, _}} = s) do
    object = Enum.find(s.stack, &(&1.id == id))
    after_this = length(object.targets) - length(object.division) - 1

    %Decision{
      player: p,
      kind: :divide,
      options: for(n <- 1..(left - after_this)//1, do: {:divide, n}),
      context: %{spell: id, target: Enum.at(object.targets, length(object.division))}
    }
  end

  def decision(%State{pending: {:trigger_targets, p, id, [requirement | _], _}} = s) do
    %Decision{
      player: p,
      kind: :target,
      options: Casting.target_options(s, p, id, requirement),
      context: %{spell: id, requirement: unwrap(requirement)}
    }
  end

  # Who or what else could be one of the targets damage is divided among.
  defp divided_options(s, object, r, amount) do
    if length(object.targets) >= amount,
      do: [],
      else:
        for(
          {:target, t} <- Casting.target_options(s, object.controller, object.id, r),
          t not in object.targets,
          do: {:target, t}
        )
  end

  # With one target it gets all the damage; with more, its controller divides it.
  defp divide(s, object, amount, more, then) do
    case object.targets do
      [_] ->
        s = State.update_spell(s, object.id, &%{&1 | division: [amount]})
        next_target(s, Enum.find(s.stack, &(&1.id == object.id)), more, then)

      _ ->
        s = State.update_spell(s, object.id, &%{&1 | division: []})

        %{
          s
          | pending: {:trigger_divide, object.controller, object.id, amount, more, then},
            priority: nil
        }
    end
  end

  defp unwrap({:up_to, requirement}), do: requirement
  defp unwrap(requirement), do: requirement

  def apply(%State{pending: {:order_triggers, _player, triggered, p}} = s, {:trigger_first, i}) do
    {t, rest} = List.pop_at(triggered, i)
    put_one(%{s | pending: nil}, t, rest, p)
  end

  # Only the chosen modes' effects happen, and only their targets are chosen.
  def apply(%State{pending: {:trigger_modes, p, id, _, then}} = s, {:modes, chosen}) do
    object = Enum.find(s.stack, &(&1.id == id))
    modes = Enum.map(chosen, &Enum.at(object.ability.modes, &1))
    effects = Enum.flat_map(modes, & &1.effects)
    targets = Enum.flat_map(modes, & &1.targets)

    requirements =
      for {requirement, i} <- Enum.with_index(object.ability.targets),
          do: if(i in targets, do: requirement, else: :unchosen)

    s =
      s
      |> State.update_spell(id, &%{&1 | modes: chosen, ability: %{&1.ability | effects: effects}})
      |> State.event({:modes, p, id, chosen})

    s =
      if Map.get(object.ability, :modes_once_each_turn, false),
        do: State.event(s, {:modes_chosen, object.ability.source, chosen}),
        else: s

    next_target(s, Enum.find(s.stack, &(&1.id == id)), requirements, then)
  end

  def apply(
        %State{pending: {:trigger_targets, p, id, [{:divided, r, n} | more], then}} = s,
        choice
      ) do
    s =
      case choice do
        {:target, target} ->
          s
          |> State.update_spell(id, &%{&1 | targets: &1.targets ++ [target]})
          |> State.event({:target, p, id, target})

        :done ->
          s
      end

    object = Enum.find(s.stack, &(&1.id == id))

    if choice == :done or length(object.targets) >= n,
      do: divide(s, object, n, more, then),
      else: next_target(s, object, [{:divided, r, n} | more], then)
  end

  def apply(%State{pending: {:trigger_divide, p, id, left, more, then}} = s, {:divide, n}) do
    s = State.update_spell(s, id, &%{&1 | division: &1.division ++ [n]})
    object = Enum.find(s.stack, &(&1.id == id))

    if length(object.division) == length(object.targets) - 1 do
      s = State.update_spell(s, id, &%{&1 | division: &1.division ++ [left - n]})
      next_target(s, Enum.find(s.stack, &(&1.id == id)), more, then)
    else
      %{s | pending: {:trigger_divide, p, id, left - n, more, then}}
    end
  end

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
