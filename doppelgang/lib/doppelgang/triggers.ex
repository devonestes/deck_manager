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

    * `{:enters, ...}`, `{:play_land, ...}`, `{:create_token, ...}`,
      `{:put_onto_battlefield, ...}`: "when this enters" (603.6a)
    * `{:dies, ...}`: "when this dies", a leaves-the-battlefield ability
      that looks back in time at the creature as it last existed (603.10a)
    * `{:attack, ...}`: "whenever this attacks" (508.3a)
    * `{:step, :upkeep}`: "at the beginning of your upkeep" (503.1);
      `{:step, :beginning_of_combat}`: "at the beginning of combat on your
      turn" (507.1)
    * `{:lore, ...}`: a Saga's chapter abilities (714.2b), and as it enters
      with lore counters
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
    triggered =
      new
      |> Enum.flat_map(&triggered(s, &1))
      |> merge_once()
      |> Enum.filter(
        &condition_holds?(s, %{
          source: &1.source,
          controller: &1.controller,
          condition: Map.get(&1.trigger, :condition),
          subject: Map.get(&1, :subject)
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

  defp triggered(s, {kind, p, name, id})
       when kind in [:enters, :play_land, :create_token, :put_onto_battlefield] do
    abilities(s, id, name, p, :enters) ++
      entered_untapped(s, id, name, p) ++
      another_enters(s, p, id) ++
      evoke(s, id) ++
      chapters_entering(s, id)
  end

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

  # "When this dies", and "whenever this or another creature dies" on it and on each other
  # permanent there. 603.10a: these look back in time, at its abilities as it last existed (`last_known`),
  # and at Auras attached to it then ("when enchanted creature dies"). 603.3a: its own
  # abilities are controlled by whoever controlled it as it last existed.
  defp triggered(s, {:dies, owner, name, id}) do
    {card, own, attached} = last_known(s, id, name)
    controller = dead_controller(s, id, owner)

    for(
      t <- own,
      t.when in [:dies, :creature_dies, :leaves, :put_into_graveyard],
      do: ability(controller, id, card, t)
    ) ++
      for(
        a <- attached,
        t <- a.card.triggers,
        t.when == :enchanted_dies,
        do: a.controller |> ability(a.id, a.card, t) |> Map.put(:subject, id)
      ) ++
      for(
        o <- s.battlefield,
        t <- Characteristics.triggers(s, o),
        another_dies?(t.when, o, controller),
        do: ability(o.controller, o.id, o.card, t)
      ) ++
      for(
        %{object: o, triggers: triggers} <- left_with(s, id),
        t <- triggers,
        another_dies?(t.when, o, controller),
        do: ability(o.controller, o.id, o.card, t)
      ) ++ delayed_dies(s, id, owner)
  end

  # "Whenever you sacrifice a permanent" / "another permanent".
  defp triggered(s, {:sacrifice, p, name, id}) do
    sacrificed = Card.get_any(name)

    for o <- s.battlefield,
        o.controller == p,
        t <- Characteristics.triggers(s, o),
        sacrificed?(t.when, sacrificed, o.id != id),
        do: ability(p, o.id, o.card, t)
  end

  # "When this leaves the battlefield" (603.6c, 603.10a), controlled by whoever controlled
  # it as it last existed (603.3a).
  defp triggered(s, {:leaves, owner, name, id, to}) do
    {card, own, _} = last_known(s, id, name)
    events = if to == :graveyard, do: [:leaves, :put_into_graveyard], else: [:leaves]
    controller = dead_controller(s, id, owner)
    for t <- own, t.when in events, do: ability(controller, id, card, t)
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

      attacker = State.permanent(s, id)

      abilities(s, id, name, p, :attacks) ++
        decayed ++
        for(
          o <- s.battlefield,
          o.controller == p,
          attacker != nil,
          t <- Characteristics.triggers(s, o),
          your_attacker?(s, t.when, attacker),
          do: ability(p, o.id, o.card, t)
        ) ++
        for a <- s.battlefield,
            a.attached_to == id,
            t <- triggers(s, a, :equipped_attacks),
            do: ability(a.controller, a.id, a.card, t)
    end)
  end

  # 509.3c-d: "whenever this blocks" and "whenever this becomes blocked" trigger once each
  # combat, however many creatures it blocks or is blocked by.
  defp triggered(s, {:block, _p, blocks}) do
    blockers = blocks |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
    blocked = blocks |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

    for {ids, event} <- [{blockers, :blocks}, {blocked, :becomes_blocked}],
        id <- ids,
        o = State.permanent(s, id),
        o != nil,
        t <- triggers(s, o, event),
        do: ability(o.controller, id, o.card, t)
  end

  # "Whenever you cast a spell", "a noncreature spell", "an instant or sorcery spell" (603.2:
  # it triggers as the spell is cast). The spell as it is on the stack: cast with bestow it's
  # an Aura spell, not a creature spell (702.103b).
  defp triggered(s, {:cast, p, name, id}) do
    card =
      case Enum.find(s.stack, &(&1.id == id)) do
        %{card: card} -> card
        nil -> Card.get_any(name)
      end

    events =
      [:you_cast_spell] ++
        if(s.active != p, do: [:you_cast_spell_opponents_turn], else: []) ++
        if(Card.creature?(card), do: [], else: [:you_cast_noncreature]) ++
        if Card.instant?(card) or Card.sorcery?(card),
          do: [:you_cast_instant_or_sorcery],
          else: []

    # "When you cast this spell": the spell itself, on the stack.
    own =
      case Enum.find(s.stack, &(&1.id == id)) do
        %{ability: nil} = spell ->
          for t <- spell.card.triggers, t.when == :cast_self, do: ability(p, id, spell.card, t)

        _ ->
          []
      end

    # Opus: how much mana was spent to cast it (601.2h), for "if five or more mana was
    # spent to cast that spell".
    spent = mana_spent(s, p, id)

    own ++
      for o <- s.battlefield,
          o.controller == p,
          t <- Characteristics.triggers(s, o),
          t.when in events,
          do: p |> ability(o.id, o.card, t) |> Map.merge(%{subject: id, amount: spent})
  end

  defp triggered(s, {kind, p, id, player})
       when kind in [:combat_damage_to_player, :damage_to_player] do
    events =
      if(kind == :combat_damage_to_player, do: [:combat_damage_to_player], else: []) ++
        if player != p, do: [:damage_to_opponent], else: []

    own =
      case State.permanent(s, id) do
        nil ->
          []

        o ->
          for(
            t <- Characteristics.triggers(s, o),
            t.when in events,
            do: ability(p, id, o.card, t)
          ) ++
            if kind == :combat_damage_to_player, do: yours_dealt_combat_damage(s, p, o), else: []
      end

    # 724.2: "Whenever a creature deals combat damage to the monarch, its controller becomes
    # the monarch."
    if kind == :combat_damage_to_player and s.monarch == player and p != player,
      do: own ++ [monarch(p, %{when: :monarch, targets: [], effects: [{:become_monarch}]})],
      else: own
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

    delayed ++ sacrifice_now(s, :end) ++ your_end ++ monarch ++ impending ++ returning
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

  defp triggered(_s, {:reflexive, p, source, name, trigger}),
    do: [ability(p, source, Card.get_any(name), Map.put(trigger, :when, :reflexive))]

  defp triggered(s, {:counters, id, :p1p1, n}) when n > 0 do
    case State.permanent(s, id) do
      nil -> []
      o -> for t <- triggers(s, o, :p1p1_counters_put), do: ability(o.controller, id, o.card, t)
    end
  end

  # Enrage, looking back at the creature if the damage destroyed it, and "when enchanted
  # creature is dealt damage"; once for all the combat damage dealt to it at once (510.2).
  defp triggered(s, {:dealt_damage, p, name, id, amount}) do
    card = Card.get_any(name)

    own = for t <- triggers(card, :dealt_damage), do: ability(p, id, card, t)

    enchanting =
      for a <- attached(s, id),
          t <- triggers(a.card, :enchanted_dealt_damage),
          do: a.controller |> ability(a.id, a.card, t) |> Map.put(:subject, id)

    for a <- own ++ enchanting do
      a = Map.put(a, :amount, amount)

      if s.step in [:first_strike_damage, :combat_damage],
        do: Map.put(a, :once, {:damage, a.source, id, a.trigger}),
        else: a
    end
  end

  # "Whenever enchanted creature deals damage": once for all the damage it deals at once.
  defp triggered(s, {:deals_damage, source, amount}) do
    for a <- attached(s, source), t <- triggers(a.card, :enchanted_deals_damage) do
      a.controller
      |> ability(a.id, a.card, t)
      |> Map.merge(%{subject: source, amount: amount, once: {:deals, a.id, source, t}})
    end
  end

  # "When enchanted creature becomes tapped".
  defp triggered(s, {:becomes_tapped, id}) do
    for a <- s.battlefield,
        a.attached_to == id,
        t <- triggers(a.card, :enchanted_becomes_tapped),
        do: a.controller |> ability(a.id, a.card, t) |> Map.put(:subject, id)
  end

  # "Whenever an opponent is dealt noncombat damage".
  defp triggered(s, {:damage, _name, {:player, p}, amount}) do
    for o <- s.battlefield,
        o.controller != p,
        t <- triggers(s, o, :opponent_dealt_noncombat_damage),
        do: o.controller |> ability(o.id, o.card, t) |> Map.put(:amount, amount)
  end

  defp triggered(s, {:step, :end_of_combat}), do: sacrifice_now(s, :end_of_combat)

  # "Whenever you discard a card", "whenever you cycle or discard another card" (cycling
  # discards it, 702.29a, so that's one trigger).
  # "Whenever you discard one or more cards": once for the cards discarded since the last
  # look, "that much" their number (`merge_once/1`).
  defp triggered(s, {:discard, p, _name}) do
    for o <- s.battlefield,
        o.controller == p,
        kind <- [:you_discard, :you_discard_one_or_more],
        t <- triggers(s, o, kind) do
      a = ability(p, o.id, o.card, t)

      if kind == :you_discard,
        do: a,
        else: Map.merge(a, %{once: {:one_or_more, o.id, t}, amount: 1})
    end
  end

  # "Whenever you draw a card", "whenever an opponent draws a card": each card drawn (121.2).
  defp triggered(s, {:draw, p}) do
    for o <- s.battlefield,
        t <- triggers(s, o, if(o.controller == p, do: :you_draw, else: :opponent_draws)),
        do: ability(o.controller, o.id, o.card, t)
  end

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

  # "Whenever an artifact creature you control deals combat damage to a player", for a
  # creature still on the battlefield.
  # "Whenever one or more creatures you control deal combat damage to a player": once for
  # all the combat damage dealt at once (`merge_once/1`).
  defp yours_dealt_combat_damage(s, p, dealer) do
    for o <- s.battlefield,
        o.controller == p,
        %{when: {kind, requirement}} = t <- Characteristics.triggers(s, o),
        kind in [
          :yours_deal_combat_damage_to_player,
          :one_or_more_yours_deal_combat_damage_to_player
        ],
        Target.matches?(s, dealer, requirement, p) do
      a = ability(p, o.id, o.card, t)

      if kind == :yours_deal_combat_damage_to_player,
        do: Map.put(a, :subject, dealer.id),
        else: Map.put(a, :once, {:one_or_more, o.id, t})
    end
  end

  # "Whenever another creature you control enters", "another artifact you control", and
  # landfall, "whenever a land you control enters".
  defp another_enters(s, p, id) do
    case State.permanent(s, id) do
      %{} = entered ->
        creature? = Characteristics.creature?(s, entered)

        for o <- s.battlefield,
            o.controller == p,
            t <- Characteristics.triggers(s, o),
            o.id != id or match?({:yours_enters, _}, t.when),
            another_enters?(s, t.when, entered, creature?),
            do: p |> ability(o.id, o.card, t) |> Map.put(:subject, id)

      nil ->
        []
    end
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

  # "Whenever this or another creature dies", "another creature", "another creature you
  # control".
  defp another_dies?(:creature_dies, _o, _controller), do: true
  defp another_dies?(:another_creature_dies, _o, _controller), do: true

  defp another_dies?(:another_creature_you_control_dies, o, controller),
    do: o.controller == controller

  defp another_dies?(:opponent_creature_dies, o, controller), do: o.controller != controller

  defp another_dies?(_when, _o, _controller), do: false

  defp dead_controller(s, id, owner) do
    case s.last_known do
      %{^id => %{object: o}} -> o.controller
      _ -> owner
    end
  end

  # 603.7c: a delayed triggered ability from a resolved spell, "whenever a nontoken creature
  # you control dies this turn" (`%{delayed: trigger}` in the state's effects).
  defp delayed_dies(s, id, owner) do
    controller = dead_controller(s, id, owner)

    token? =
      case s.last_known do
        %{^id => %{object: o}} -> o.token
        _ -> false
      end

    for %{delayed: %{when: event} = t, player: player} = e <- s.effects,
        delayed_dies?(event, player == controller, token?),
        do: ability(player, e.source, Card.get_any(e.card), t)
  end

  defp delayed_dies?({:creature_you_control_dies, :nontoken}, yours?, token?),
    do: yours? and not token?

  defp delayed_dies?(:creature_dies, _yours?, _token?), do: true
  defp delayed_dies?(_event, _yours?, _token?), do: false

  defp another_enters?(_s, :another_creature_enters, _entered, creature?), do: creature?

  defp another_enters?(s, {:another_creature_enters, {:max_power, n}}, entered, creature?),
    do: creature? and Characteristics.power(s, entered) <= n

  # "Whenever this creature or another Dragon you control enters".
  defp another_enters?(s, {:another_creature_enters, {:subtype, subtype}}, entered, creature?),
    do: creature? and subtype in Characteristics.subtypes(s, entered)

  defp another_enters?(s, {:another_enters, types}, entered, _creature?),
    do: Enum.any?(types, &(&1 in Characteristics.types(s, entered)))

  # Landfall, "whenever a land you control enters": a land creature's own entering too.
  defp another_enters?(s, {:yours_enters, types}, entered, creature?),
    do: another_enters?(s, {:another_enters, types}, entered, creature?)

  defp another_enters?(_s, _when, _entered, _creature?), do: false

  # "Whenever a creature you control with power 2 or less attacks".
  defp your_attacker?(s, {:your_creature_attacks, {:max_power, n}}, attacker),
    do: Characteristics.power(s, attacker) <= n

  defp your_attacker?(_s, _when, _attacker), do: false

  defp sacrificed?(:you_sacrifice, _card, _other?), do: true
  defp sacrificed?({:you_sacrifice, {:subtype, type}}, card, _other?), do: type in card.subtypes
  defp sacrificed?(:you_sacrifice_another, _card, other?), do: other?

  defp sacrificed?({:you_sacrifice_another, {:subtype, type}}, card, other?),
    do: other? and type in card.subtypes

  defp sacrificed?(_when, _card, _other?), do: false

  # The Auras attached to a permanent, or as it last existed if it has left the battlefield
  # (603.10a: as when the damage that destroyed it was dealt).
  defp attached(s, id) do
    case Enum.filter(s.battlefield, &(&1.attached_to == id)) do
      [] ->
        case s.last_known do
          %{^id => %{attached: attached}} -> attached
          _ -> []
        end

      attached ->
        attached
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

  # A card's printed ones (one no longer on the battlefield).
  defp triggers(%Card{} = card, event), do: for(t <- card.triggers, t.when == event, do: t)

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

  # "When this land enters untapped": triggers are collected before anyone could tap it.
  defp entered_untapped(s, id, name, p) do
    case State.permanent(s, id) do
      %{tapped: false} -> abilities(s, id, name, p, :enters_untapped)
      _ -> []
    end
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
    |> Enum.uniq_by(fn {t, _} ->
      {t.card.name, t.trigger, Map.get(t, :subject), Map.get(t, :amount)}
    end)
    |> Enum.map(&elem(&1, 1))
  end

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
        modes: Map.get(t.trigger, :modes)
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
    options =
      for {mode, i} <- Enum.with_index(modes),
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

    next_target(s, Enum.find(s.stack, &(&1.id == id)), requirements, then)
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
