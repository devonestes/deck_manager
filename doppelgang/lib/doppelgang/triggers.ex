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

  113.6k: a card's `graveyard_triggers` (abilities that return it from the
  graveyard) trigger only while it's in its owner's graveyard, its owner
  controlling them.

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

  # The events of a permanent entering.
  @entering [:enters, :play_land, :create_token, :put_onto_battlefield]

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

    # Each new event with the events up to it, newest first (`nth/2`).
    count = length(new)

    entering =
      for {{kind, _p, _name, id}, i} <- Enum.with_index(new),
          kind in @entering,
          into: %{},
          do: {id, i}

    triggered =
      new
      |> Enum.with_index()
      |> Enum.flat_map(fn {event, i} ->
        past = Enum.drop(s.events, count - 1 - i)
        there = s |> there(listeners, entering, event, i) |> as_before(s, event)
        abilities = triggered(s, event) ++ generic(s, event, there, past)
        again(s, event, if(silent?(s, event), do: not_entering(abilities), else: abilities))
      end)
      |> merge_once()
      |> Kernel.++(states(s))
      |> Enum.filter(
        &condition_holds?(s, %{
          source: &1.source,
          controller: &1.controller,
          condition: Map.get(&1.trigger, :condition),
          subject: Map.get(&1, :subject),
          subjects: Map.get(&1, :subjects, []),
          amount: Map.get(&1, :amount),
          player: Map.get(&1, :player)
        })
      )

    {triggered, s} = once_each_turn(triggered, s)
    s = drop_fired(s, triggered)
    triggered = Enum.map(triggered, &Map.delete(&1, :delayed_group))
    if triggered == [], do: s, else: %{s | triggered: s.triggered ++ triggered}
  end

  # "Artifacts and creatures entering the battlefield don't cause abilities to trigger"
  # (`Card.entering_silent`), as it enters.
  defp silent?(s, {kind, _p, _name, id}) when kind in @entering do
    with [_ | _] = saying <- Characteristics.saying(s, :entering_silent),
         o when o != nil <- State.permanent(s, id) do
      Enum.any?(saying, fn source ->
        Enum.any?(
          source.card.entering_silent,
          &Target.matches?(s, o, &1, source.controller, source.id)
        )
      end)
    else
      _ -> false
    end
  end

  defp silent?(_s, _event), do: false

  defp not_entering(abilities),
    do: Enum.reject(abilities, &match?(%{trigger: %{when: {:enters, _, _}}}, &1))

  # 603.2, 603.10a: only what was there as it happened (the `i`th of the new events) sees it: not
  # what entered later, as part of the same resolution. What enters at one moment sees all of it
  # enter (603.6a), but not what leaves at that moment, exiled to return as itself.
  defp there(_s, listeners, entering, _event, _i) when entering == %{}, do: listeners

  defp there(s, listeners, _entering, {kind, _p, _name, id}, _i) when kind in @entering do
    case State.permanent(s, id) do
      %{entered_moment: moment} when moment != nil ->
        Enum.reject(listeners, &(&1.entered != nil and &1.entered > moment))

      _ ->
        listeners
    end
  end

  defp there(s, listeners, entering, event, i) do
    left =
      case event do
        {kind, _p, _name, id} when kind in [:dies, :sacrifice] -> moment_left(s, id)
        {:leaves, _p, _name, id, _to} -> moment_left(s, id)
        _ -> nil
      end

    Enum.reject(listeners, fn l ->
      Map.get(entering, l.id, -1) > i or
        (left != nil and is_map_key(entering, l.id) and l.entered == left)
    end)
  end

  # 603.10a: something leaving the battlefield is seen with the abilities there were before it
  # left (`seers`, of those that have abilities only while a condition holds).
  defp as_before(listeners, s, event) do
    id =
      case event do
        {kind, _p, _name, id} when kind in [:dies, :sacrifice] -> id
        {:leaves, _p, _name, id, _to} -> id
        _ -> nil
      end

    case s.last_known do
      %{^id => %{seers: seers}} when seers != %{} ->
        before =
          for o <- s.battlefield, triggers = seers[o.id], do: listener(o, triggers)

        Enum.reject(listeners, &is_map_key(seers, &1.id)) ++ before

      _ ->
        listeners
    end
  end

  defp moment_left(s, id) do
    case s.last_known do
      %{^id => %{moment: moment}} -> moment
      _ -> nil
    end
  end

  # 603.2d: "If a creature attacking causes a triggered ability of a permanent you control to
  # trigger, that ability triggers an additional time": once more for each permanent that says
  # so, the same ability, whose choices are made for each. Only one the permanent has: not a
  # delayed one it made. (One that "triggers only once each turn" isn't doubled either: this
  # "doesn't apply to other effects that affect how many times an ability triggers",
  # `once_each_turn/2`.)
  # `:own_and_equipments`: "As long as ~ is equipped, if a triggered ability of ~ or an Equipment
  # attached to it triggers, that ability triggers an additional time", whatever caused it.
  defp again(s, event, [_ | _] = triggered) do
    # "For as long as ~ remains tapped, if a triggered ability of that creature triggers, ...".
    given = for %{triggers_again: true, object: id} <- s.effects, do: id

    case Characteristics.saying(s, :triggers_again) do
      [] when given == [] ->
        triggered

      doubling ->
        Enum.flat_map(triggered, fn a ->
          own? = not is_map_key(a, :delayed_group)
          given = Enum.count(given, &(&1 == a.source))
          more = if own?, do: given + Enum.count(doubling, &again?(s, &1, event, a)), else: 0

          for i <- 0..more, do: another(a, i)
        end)
    end
  end

  defp again(_s, _event, triggered), do: triggered

  defp again?(s, %{card: %{triggers_again: :attacks}} = o, event, a),
    do:
      elem(event, 0) == :attack and o.controller == a.controller and
        State.permanent(s, a.source) != nil

  defp again?(s, %{card: %{triggers_again: :gain_life}} = o, event, a),
    do:
      match?({:gain_life, p, _} when p == o.controller, event) and
        o.controller == a.controller and State.permanent(s, a.source) != nil

  # (Its own dying, too: it looks back in time as what died does, 603.10a.)
  defp again?(s, %{card: %{triggers_again: {:dies, what}}} = o, {:dies, _p, _name, id}, a) do
    with %{object: dead} <- s.last_known[id] do
      o.controller == a.controller and
        (State.permanent(s, a.source) != nil or is_map_key(s.last_known, a.source)) and
        Target.matches?(s, dead, what, o.controller, o.id)
    else
      _ -> false
    end
  end

  defp again?(_s, %{card: %{triggers_again: {:dies, _}}}, _event, _a), do: false

  # "A triggered ability of a colorless spell you control or another colorless permanent you control."
  defp again?(s, %{card: %{triggers_again: {:of_spell_or, {_, filters} = what}}} = o, _event, a) do
    source = State.permanent(s, a.source) || get_in(s.last_known, [a.source, :object])
    spell = source == nil && Enum.find(s.stack, &(&1.id == a.source and &1.ability == nil))

    cond do
      a.controller != o.controller -> false
      source != nil -> Target.matches?(s, source, what, o.controller, o.id)
      spell -> Target.spell?(spell, filters -- [:another], o.controller, s)
      true -> false
    end
  end

  # Of the creature it's attached to, or of an emblem of that creature's controller.
  defp again?(
         s,
         %{card: %{triggers_again: {:dies_for_host, what}}, attached_to: host} = o,
         {:dies, _p, _name, id},
         a
       )
       when is_integer(host) do
    with %{object: dead} <- s.last_known[id],
         %{controller: p} <- permanent_or_known(s, host) do
      (a.source == host or (a.source == nil and a.controller == p)) and
        Target.matches?(s, dead, what, p, o.id)
    else
      _ -> false
    end
  end

  defp again?(_s, %{card: %{triggers_again: {:dies_for_host, _}}}, _event, _a), do: false

  defp again?(s, %{card: %{triggers_again: {:enters, what}}} = o, {kind, _p, _name, id}, a)
       when kind in @entering do
    entered = State.permanent(s, id)

    entered != nil and o.controller == a.controller and State.permanent(s, a.source) != nil and
      Target.matches?(s, entered, what, o.controller, o.id)
  end

  defp again?(_s, %{card: %{triggers_again: {:enters, _}}}, _event, _a), do: false

  defp again?(_s, %{card: %{triggers_again: {:of, :attached}}} = o, _event, a),
    do: o.attached_to != nil and a.source == o.attached_to

  defp again?(s, %{card: %{triggers_again: {:of, what}}} = o, _event, a) do
    source = State.permanent(s, a.source) || get_in(s.last_known, [a.source, :object])

    source != nil and o.controller == a.controller and
      Target.matches?(s, source, what, o.controller, o.id)
  end

  defp again?(s, %{card: %{triggers_again: :own_and_equipments}, id: id}, _event, a) do
    equipments =
      for %{attached_to: ^id, card: card} = e <- s.battlefield,
          :equipment in card.subtypes,
          do: e.id

    equipments != [] and a.source in [id | equipments]
  end

  defp again?(s, %{card: %{triggers_again: {:source, what}}} = o, _event, a) do
    source = State.permanent(s, a.source) || get_in(s.last_known, [a.source, :object])
    source != nil and Target.matches?(s, source, what, o.controller, o.id)
  end

  # One that triggers once for several things happening at once (`merge_once/1`) does so each
  # time.
  defp another(%{once: once} = a, i) when i > 0, do: %{a | once: {once, i}}
  defp another(a, _i), do: a

  # 603.8: state triggers ("when ~ has no ice counters on it"), which trigger as soon as the game
  # is so, and not again until the ability has left the stack.
  defp states(s) do
    # (Only what a card says itself triggers so.)
    for o <- Characteristics.speakers(s),
        trigger = %{when: {:state, condition}} <- Characteristics.triggers(s, o),
        Condition.holds?(s, condition, o.controller, o),
        not Enum.any?(s.triggered, &(&1.source == o.id and &1.trigger == trigger)),
        not Enum.any?(s.stack, fn on_stack ->
          match?(%{ability: %{state: ^condition}}, on_stack) and on_stack.ability.source == o.id
        end),
        do: ability(o.controller, o.id, o.card, trigger)
  end

  # "This ability triggers only once each turn": each such ability of each permanent (told
  # from another that reads the same by its `:place` on the card), remembered with the
  # abilities activated this turn.
  # "This ability triggers only once": ever, until the permanent becomes a new object (`exhausted`).
  defp once_each_turn(triggered, s) do
    Enum.flat_map_reduce(triggered, s, fn a, s ->
      ever = Map.get(a.trigger, :only_once, false) and {a.source, {:triggered, a.trigger.place}}

      # One ability, whichever of its events it triggered on ("an Equipment spell or a spell
      # that targets a creature you control").
      key = {:triggered, a.source, Map.delete(a.trigger, :when)}

      # "Only twice each turn": `times_each_turn`.
      limit =
        if Map.get(a.trigger, :once_each_turn, false),
          do: 1,
          else: Map.get(a.trigger, :times_each_turn)

      cond do
        ever && ever in s.exhausted -> {[], s}
        ever -> {[a], %{s | exhausted: [ever | s.exhausted]}}
        limit == nil -> {[a], s}
        Enum.count(s.activated, &(&1 == key)) >= limit -> {[], s}
        true -> {[a], %{s | activated: [key | s.activated]}}
      end
    end)
  end

  # One ability triggers once for several events at once (all combat damage is dealt at
  # once, 510.2), with "that much" their total.
  defp merge_once(triggered) do
    {merged, totals} =
      Enum.reduce(triggered, {[], %{}}, fn a, {merged, totals} ->
        case Map.get(a, :once) do
          nil ->
            {[a | merged], totals}

          key ->
            merged = if is_map_key(totals, key), do: merged, else: [a | merged]
            more = {Map.get(a, :amount, 0), Map.get(a, :subjects, [])}

            {merged,
             Map.update(totals, key, more, fn {n, subjects} ->
               {n + elem(more, 0), subjects ++ elem(more, 1)}
             end)}
        end
      end)

    merged
    |> Enum.reverse()
    |> Enum.map(fn a ->
      {amount, subjects} = Map.get(totals, Map.get(a, :once), {0, []})

      a =
        if Map.has_key?(a, :once) and Map.has_key?(a, :amount), do: %{a | amount: amount}, else: a

      if Map.has_key?(a, :subjects) and subjects != [], do: %{a | subjects: subjects}, else: a
    end)
  end

  defp triggered(s, {kind, _p, _name, id})
       when kind in @entering,
       do: evoke(s, id) ++ chapters_entering(s, id)

  # 714.2b: a chapter ability triggers as lore counters are put on a Saga, its count rising
  # to the chapter number or past it; 714.3a: so as it enters with one.
  defp triggered(s, {:lore, id, from, to}) do
    case State.permanent(s, id) do
      nil -> []
      o -> chapters(s, o, from, to)
    end
  end

  # 702.21a: ward, "whenever this becomes the target of a spell or ability an opponent
  # controls, counter it unless that player pays [cost]".
  defp triggered(s, {kind, p, stack_id, {:permanent, id}}) when kind in [:target, :new_target] do
    case State.permanent(s, id) do
      %{controller: q} = o when q != p ->
        case ward_cost(s, o) do
          nil ->
            []

          cost ->
            trigger = %{when: :ward, targets: [], effects: [{:ward, cost, stack_id}]}
            [ability(q, id, o.card, trigger)]
        end

      _ ->
        []
    end
  end

  # 702.147a: decayed, "when this creature attacks, sacrifice it at end of combat".
  defp triggered(s, {:attack, p, attackers}) do
    decayed =
      for {id, _name, _attacked} <- attackers,
          o = State.permanent(s, id),
          o != nil and :decayed in Characteristics.keywords(s, o) do
        effects = [{:sacrifice_at, :end_of_combat, :source}]
        ability(p, id, o.card, %{when: {:attacks, :self, %{}}, targets: [], effects: effects})
      end

    # "Whenever enchanted player is attacked": once for each attack on that player.
    attacked = Enum.filter(State.defenders(s, p), &attacked?(s, attackers, &1))

    enchanted =
      for o <- s.battlefield,
          %{attached_to: {:player, host}} <- [o],
          host in attacked,
          %{when: {:player_attacked, :enchanted, _}} = trigger <- o.card.triggers,
          do: ability(o.controller, o.id, o.card, trigger)

    decayed ++ enchanted
  end

  # 724.2: "Whenever a creature deals combat damage to the monarch, its controller becomes
  # the monarch."
  defp triggered(s, {:combat_damage_to_player, p, _id, player, _amount}) do
    monarch =
      if s.monarch == player and p != player,
        do: [monarch(p, %{when: :monarch, targets: [], effects: [{:become_monarch}]})],
        else: []

    # 725.2: "Whenever one or more creatures a player controls deal combat damage to the player
    # who has the initiative, the controller of those creatures takes the initiative."
    initiative =
      if s.initiative == player and p != player do
        trigger = %{when: :initiative, targets: [], effects: [{:take_initiative}]}
        [Map.put(initiative(p, trigger), :once, {:initiative, p})]
      else
        []
      end

    monarch ++ initiative
  end

  # 725.2: "Whenever a player takes the initiative, that player ventures into Undercity."
  defp triggered(_s, {:initiative, p}), do: [venture(p)]

  # 309.4c: a room's ability triggers as the player moves their venture marker into it.
  defp triggered(_s, {:room, p, room}),
    do: [ability(p, nil, %Card{name: Doppelgang.Dungeon.name(room)}, Card.room_ability(room))]

  # 702.84a: "exile it at the beginning of the next end step", for each unearthed permanent;
  # 702.152a: "sacrifice it at the beginning of the next end step" for a blitzed one;
  # 702.185a: warp, "exile it at the beginning of the next end step"; other delayed
  # triggered abilities (603.7). (A permanent's own "at the beginning of your end step" is
  # a `{:beginning, :end, _}` event, `generic/3`.)
  defp triggered(s, {:step, :end}) do
    delayed =
      for o <- s.battlefield, effect = end_step_effect(o), effect != nil do
        trigger = %{when: :end_step, targets: [], effects: [effect]}
        ability(o.controller, o.id, o.card, trigger)
      end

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
        trigger = %{
          when: {:beginning, :end, %{turn: :you}},
          targets: [],
          effects: [{:remove_time_counter}]
        }

        ability(o.controller, o.id, o.card, trigger)
      end

    # 603.7: "return it to the battlefield at the beginning of the next end step".
    returning =
      for p <- s.order,
          %{return_at: at} = o when is_tuple(at) and elem(at, 0) == :end <-
            State.player(s, p).exile do
        # (`{:end, player, :tapped}`: it comes back tapped; `{:end, player, %{counters: _}}`: with those.)
        how =
          case at do
            {:end, _, %{} = how} -> how
            at -> tuple_size(at) == 3
          end

        back = {:return_from_exile, o.id, how}
        trigger = %{when: :delayed, targets: [], effects: [back]}
        ability(elem(at, 1), o.id, o.card, trigger)
      end

    delayed ++ sacrifice_now(s, :end) ++ monarch ++ impending ++ returning
  end

  # 702.152a: a blitzed creature has "when this creature dies, draw a card".
  defp triggered(_s, {:blitz_dies, p, name, id}) do
    trigger = %{when: {:dies, :self, %{}}, targets: [], effects: [{:draw, 1, :you}]}
    [ability(p, id, Card.get_any(name), trigger)]
  end

  defp triggered(s, {:cast_complete, p, id}) do
    case Enum.find(s.stack, &(&1.id == id)) do
      %{ability: nil} = spell -> copied_for(p, spell) ++ replicate(p, spell) ++ storm(s, p, spell)
      _ -> []
    end
  end

  # Paradigm: "at the beginning of each of your first main phases", for each such spell its
  # controller has resolved.
  defp triggered(s, {:step, :main1}) do
    # 728.1.
    rad =
      if State.player(s, s.active).rad > 0,
        do: [
          ability(s.active, nil, %Card{name: "Rad counters"}, %{
            when: :rad,
            targets: [],
            effects: [{:rad}]
          })
        ],
        else: []

    rad ++ paradigms(s)
  end

  # 702.88a: rebound, "at the beginning of your next upkeep, you may cast this card from
  # exile without paying its mana cost".
  defp triggered(s, {:step, :upkeep}) do
    # 725.2: "At the beginning of the upkeep of the player who has the initiative, that player
    # ventures into Undercity."
    initiative = if s.initiative == s.active, do: [venture(s.active)], else: []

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

    # 702.62a: suspend, "at the beginning of your upkeep, if this card is suspended, remove a
    # time counter from it".
    suspended =
      for %{card: card, counters: %{time: n}} = o when n > 0 <- State.player(s, s.active).exile,
          card.suspend != nil or o.suspended do
        ability(s.active, o.id, o.card, %{when: :suspend, targets: [], effects: [{:suspend_tick}]})
      end

    echo ++ rebound ++ suspended ++ initiative
  end

  # A reflexive ability is about what the ability that made it was about; "when you discard
  # a card this way": that card's mana value.
  defp triggered(_s, {:reflexive, p, source, name, trigger}) do
    {subject, trigger} = Map.pop(trigger, :subject)
    # An emblem's isn't a card's (114.5).
    card = if Card.known?(name), do: Card.get_any(name), else: %Card{name: name}
    a = ability(p, source, card, Map.put(trigger, :when, :reflexive))
    a = if subject, do: Map.put(a, :subject, subject), else: a
    [if(n = trigger[:amount], do: Map.put(a, :amount, n), else: a)]
  end

  defp triggered(s, {:step, :end_of_combat}), do: sacrifice_now(s, :end_of_combat)

  # 702.94a: a card revealed as the first drawn this turn: "you may cast it by paying [cost]
  # rather than its mana cost".
  defp triggered(_s, {:miracle, p, name, id}) do
    cast = {:may, :you, [{:cast_card, {:card, id}, :miracle}], [], []}
    [ability(p, id, Card.get_any(name), %{when: :miracle, targets: [], effects: [cast]})]
  end

  # "Sacrifice it at the beginning of the next cleanup step".
  defp triggered(s, {:step, :cleanup}), do: sacrifice_now(s, :cleanup)

  # 702.35a: a card discarded with madness is exiled, and its madness ability triggers.
  defp triggered(_s, {:madness, p, name, id}) do
    trigger = %{when: :madness, targets: [], effects: [{:madness, id}]}
    [ability(p, id, Card.get_any(name), trigger)]
  end

  defp triggered(_s, _event), do: []

  # 702.21a: printed, or granted ("has ward {2}").
  # (`:exposed`: "Ward abilities of those creatures don't trigger.")
  defp ward_cost(s, o) do
    keywords = Characteristics.keywords(s, o)

    if :exposed not in keywords do
      (not Characteristics.abilities_lost?(s, o) && o.card.ward) ||
        Enum.find_value(keywords, fn
          {:ward, cost} -> cost
          _ -> nil
        end)
    end
  end

  ## Events happening to objects and players: `{event, subject, opts}`

  @doc """
  How many times this turn one of the events `whens` (`when:` terms, `{event, subject,
  opts}`) happened, as `player` sees it (and `source`, an object, its id or nil: "another
  creature"): "if a creature died this turn", "you've cast two or more spells this turn".
  A permanent that has left since is as it last existed. `events` are the ones to count
  (newest first), the turn's by default.
  """
  def happened(s, whens, player, source, events \\ nil)

  def happened(s, whens, player, source, events) when events != nil,
    do: count_happened(s, whens, player, source, events)

  def happened(s, whens, player, source, nil) do
    # Conditions ask this again and again of the same state (once per permanent they might
    # affect): the answer for the last state is kept per question, in the process.
    key =
      {:happened, whens, player, if(is_integer(source), do: source, else: source && source.id)}

    case Process.get(key) do
      {^s, n} ->
        n

      _ ->
        n = count_happened(s, whens, player, source, nil)
        remember(key, {s, n})
        n
    end
  end

  # A few dozen questions at most are kept, each with the state it was asked of.
  defp remember(key, value) do
    keys = Process.get(:happened_keys, [])

    keys =
      if key in keys or length(keys) < 24 do
        keys
      else
        Enum.each(keys, &Process.delete/1)
        []
      end

    Process.put(:happened_keys, if(key in keys, do: keys, else: [key | keys]))
    Process.put(key, value)
  end

  @doc "The objects (as they are or last were) that those of `whens` in `events` happened to."
  def happened_to(s, whens, player, source, events),
    do: for(o <- occurred(s, whens, player, source, events), do: o.object)

  # "Three or more creatures attacked this turn": each creature once, however often it did.
  defp count_happened(s, whens, player, source, events) do
    occurred = occurred(s, whens, player, source, events)

    if Enum.all?(whens, &match?({:attacks, _, _}, &1)),
      do: occurred |> Enum.uniq_by(& &1.id) |> length(),
      else: length(occurred)
  end

  defp occurred(s, whens, player, source, events) do
    # A player's view of the game (`Doppelgang.View`) as well as the game itself.
    s = if is_struct(s, State), do: s, else: struct(State, s)

    l = %{
      id: if(is_integer(source), do: source, else: source && source.id),
      controller: player,
      card: nil,
      triggers: [],
      attached_to: nil,
      only_self: false
    }

    (events || State.this_turn(s))
    |> Enum.flat_map(&occurrences(s, &1))
    |> Enum.map(&as_it_was(s, &1))
    |> Enum.filter(fn o -> Enum.any?(whens, &fires?(s, &1, o, l)) end)
  end

  defp as_it_was(s, %{object: nil, id: id} = occurrence) when id != nil do
    case s.last_known do
      %{^id => %{object: known}} -> %{occurrence | object: known}
      _ -> occurrence
    end
  end

  defp as_it_was(_s, occurrence), do: occurrence

  # Each permanent with a triggered ability on an event (`{event, subject, opts}`), as it
  # is now, looking for events.
  defp listeners(s) do
    for(
      o <- s.battlefield,
      triggers = Characteristics.triggers(s, o),
      Enum.any?(triggers, &generic?/1),
      do: listener(o, triggers)
    ) ++
      for(
        p <- s.order,
        o <- State.player(s, p).graveyard,
        Enum.any?(o.card.graveyard_triggers, &generic?/1),
        do: listener(%{o | controller: p}, o.card.graveyard_triggers)
      )
  end

  # 113.6: triggered abilities the spell has from its caster's permanents ("enchantment
  # spells you cast from your hand have cascade").
  defp granted(s, p, spell) do
    for o <- Characteristics.saying(s, :spells_have),
        o.controller == p,
        %{types: types, from: from, triggers: triggers} <- [o.card.spells_have],
        from == nil or from == spell.cast_from,
        types == :any or Enum.any?(types, &(&1 in spell.card.types)),
        trigger <- triggers,
        do: trigger
  end

  defp listener(%{id: id, controller: c, card: card} = o, triggers, only_self \\ false) do
    %{
      id: id,
      controller: c,
      card: card,
      triggers: triggers,
      attached_to: Map.get(o, :attached_to),
      chosen_type: Map.get(o, :chosen_type),
      colour: Map.get(o, :colour),
      entered: Map.get(o, :entered_moment),
      only_self: only_self
    }
  end

  defp generic?(%{when: {_event, _subject, %{}}}), do: true
  defp generic?(_trigger), do: false

  # 603.2: the abilities an event triggers: those whose event it is, of the permanents on
  # the battlefield, of those that look back in time (603.10a), of the object itself where
  # it says so ("when you cast this spell", "when you cycle this card"), and the delayed
  # triggered abilities waiting (603.7c).
  defp generic(s, event, listeners, past) do
    for occurrence <- event |> then(&occurrences(s, &1)) |> nth(event, past),
        l <- listeners ++ extra(occurrence.extra, listeners) ++ delayed(s),
        t <- l.triggers,
        generic?(t),
        not l.only_self or elem(t.when, 1) == :self,
        fires?(s, t.when, occurrence, l),
        do: fire(s, l, t, occurrence)
  end

  defp extra([], _listeners), do: []

  defp extra(extra, listeners),
    do: Enum.reject(extra, fn e -> Enum.any?(listeners, &(&1.id == e.id)) end)

  # 603.7c: "whenever a nontoken creature you control dies this turn", from a resolved
  # spell (`%{delayed: trigger}` in the state's effects).
  # A once-only one (603.7b) is gone once it triggers (see `detect/1`).
  defp delayed(s) do
    for %{delayed: t, player: player} = e <- s.effects do
      %{
        id: e.source,
        controller: player,
        card: e.card,
        triggers: [t],
        attached_to: nil,
        only_self: false,
        group: Map.get(e, :group)
      }
    end
  end

  # The groups of once-only delayed triggered abilities that triggered.
  defp drop_fired(s, triggered) do
    fired = for %{delayed_group: g} <- triggered, g != nil, into: MapSet.new(), do: g

    if MapSet.size(fired) == 0,
      do: s,
      else: %{s | effects: Enum.reject(s.effects, &(Map.get(&1, :group) in fired))}
  end

  # An ability about something other than what happened ("when ~ leaves the battlefield, that
  # creature's controller sacrifices it") has it as its `about`.
  defp fire(s, l, t, occurrence) do
    fired = fired(s, l, t, occurrence)
    if about = Map.get(t, :about), do: Map.put(fired, :subject, about), else: fired
  end

  defp fired(s, l, t, occurrence) do
    {event, _, opts} = t.when
    card = if is_binary(l.card), do: Card.get_any(l.card), else: l.card
    a = ability(l.controller, l.id, card, t)

    # The group of a delayed one (`delayed/1`): it's gone with it if it triggers once only.
    a =
      if is_map_key(l, :group),
        do: Map.put(a, :delayed_group, if(Map.get(t, :once), do: l.group)),
        else: a

    a = if subject = Map.get(t, :subject), do: Map.put(a, :subject, subject), else: a

    a =
      case Map.get(occurrence.info, :amount) do
        nil -> a
        n -> Map.put(a, :amount, n)
      end

    # "That spell or ability", which targets it.
    a =
      case occurrence.info do
        %{targeting: id} -> Map.put(a, :targeting, id)
        _ -> a
      end

    # The player the event was by ("that spell's controller").
    a =
      case {Map.get(occurrence.info, :player), t.when} do
        # "Whenever a player loses life, that player ...".
        {nil, {_, :player, _}} -> Map.put(a, :player, occurrence.player)
        # "Whenever a player casts a spell, ... that player".
        {nil, {:cast, _, _}} -> Map.put(a, :player, occurrence.player)
        {nil, _} -> a
        {p, _} -> Map.put(a, :player, p)
      end

    cond do
      # "One or more counters are put on a creature": once for each creature that got some, "it";
      # on "one or more creatures" (`batch: :all`), once for all of them.
      event == :counters_put and Map.get(opts, :batch) == true ->
        Map.merge(a, %{once: {:batch, l.id, t, occurrence.id}, subject: occurrence.id})

      # 603.2c: "one or more": once for all of them at once, "that much" their total.
      # "Those creatures" are the ones it happened to.
      Map.get(opts, :batch) ->
        a
        |> Map.put(
          :once,
          {:batch, l.id, t, if(event in [:into_library, :mill], do: occurrence.player)}
        )
        |> Map.put(:subjects, List.wrap(occurrence.id))

      # "Whenever you cast a spell that targets one or more permanents, ... those permanents".
      match?({:any_of, _}, Map.get(opts, :targets)) ->
        targeted = Enum.filter(occurrence.info.targets, &targeted?(s, &1, opts.targets, l))

        a
        |> Map.put(:subject, occurrence.id)
        |> Map.put(:subjects, for({:permanent, id} <- targeted, do: id))
        |> then(
          &if once = occurrence.info[:once],
            do: Map.put(&1, :once, {once, l.id, occurrence.id, t}),
            else: &1
        )

      # "Deals combat damage to a creature": once for each, "that creature".
      Map.get(opts, :to) == :creature ->
        Map.merge(a, %{
          subject: occurrence.info.recipient,
          once: {:deals, l.id, occurrence.info.recipient, t}
        })

      # "Blocks or becomes blocked by a creature": the other one, "that creature".
      event in [:blocks_one, :blocked_by] and elem(t.when, 1) in [:self, :attached] ->
        Map.put(a, :subject, occurrence.info.blocker)

      once = Map.get(occurrence.info, :once) ->
        Map.merge(a, %{subject: occurrence.id, once: {once, l.id, occurrence.id, t}})

      # "Whenever ~ becomes blocked by a creature, ... that creature": the blocker.
      blocker = Map.get(occurrence.info, :blocker) ->
        Map.put(a, :subject, blocker)

      # "Whenever this Equipment becomes unattached from a permanent, ... that permanent";
      # attached to a creature, that creature.
      # (And what was attached to it, for "as long as that Aura is attached to it".)
      host = Map.get(occurrence.info, :host) ->
        a |> Map.put(:subject, host) |> Map.put(:attached, occurrence.id)

      occurrence.id != nil ->
        Map.put(a, :subject, occurrence.id)

      true ->
        a
    end
  end

  defp fires?(s, {event, subject, opts}, occurrence, l) do
    event in occurrence.events and subject?(s, subject, event, occurrence, l) and
      opts?(s, opts, occurrence.info, l) and
      (not Map.get(opts, :undying, false) or :dies not in occurrence.events) and
      (Map.get(opts, :under) != :you or
         match?(%{controller: c} when c == l.controller, occurrence.object)) and
      nth?(s, Map.get(opts, :nth), subject, occurrence, l) and
      own_power?(s, opts, occurrence, l) and
      card_fits?(opts, occurrence.info) and
      (not Map.get(opts, :not_owned, false) or occurrence.object.owner != occurrence.player) and
      (not is_map_key(opts, :into) or
         Target.matches?(s, occurrence.object, opts.into, l.controller, l.id)) and
      greatest_power?(s, opts, occurrence) and
      (not Map.get(opts, :by_enchanted, false) or l.attached_to == {:player, occurrence.player}) and
      not excepted?(s, opts, occurrence) and
      at_least?(s, Map.get(opts, :at_least), subject, occurrence.info, l)
  end

  # What the card is besides its type ("a Lhurgoyf permanent card").
  defp card_fits?(%{fits: filters}, %{card: name}) do
    Card.known?(name) and
      Enum.all?(filters, &Target.card_holds?(Card.get_any(name), &1))
  end

  defp card_fits?(_opts, _info), do: true

  # "With mana value equal to ~'s power".
  defp own_power?(s, %{mana_value: :own_power}, %{object: %{} = spell}, l) do
    case permanent_or_known(s, l.id) do
      nil -> false
      o -> Target.mana_value(s, spell) == Characteristics.power(s, o)
    end
  end

  defp own_power?(_s, _opts, _occurrence, _l), do: true

  # "A creature with the greatest power among creatures that player controls dies": as they were before
  # it did, those that died with it too (603.10a).
  defp greatest_power?(s, %{greatest_power: true}, %{id: id, object: %{controller: p}}) do
    known = Map.get(s.last_known, id, %{})

    with {power, _} <- known[:power_toughness] do
      here =
        for o <- s.battlefield,
            o.controller == p and Characteristics.creature?(s, o),
            do: Characteristics.power(s, o)

      gone =
        for {_, %{moment: moment, object: %{controller: ^p}, power_toughness: {n, _}}} <-
              s.last_known,
            moment == known.moment,
            do: n

      Enum.all?(here ++ gone, &(&1 <= power))
    else
      _ -> false
    end
  end

  defp greatest_power?(_s, _opts, _occurrence), do: true

  # "Except the first one they draw in  # "Except the first one they draw in each of their draw steps".
  defp excepted?(s, %{except: :first_in_draw_step}, %{info: %{past: past}, player: p}),
    do: Doppelgang.Draws.first_in_draw_step?(past, p, s.active, 1)

  defp excepted?(_s, _opts, _occurrence), do: false

  # The nth this turn: "your second spell each turn" counts the spells of that kind cast
  # this turn; "your second card each turn", "attacks for the second time", the info's count.
  # "You attack with three or more creatures": as many of those attacking as there are.
  defp at_least?(_s, nil, _subject, _info, _l), do: true

  defp at_least?(s, n, requirement, info, l) do
    attacking =
      for id <- Map.get(info, :attackers, []),
          o = State.permanent(s, id),
          o != nil and Target.matches?(s, o, requirement, l.controller, l.id),
          do: id

    length(attacking) >= n
  end

  defp nth?(_s, nil, _subject, _occurrence, _l), do: true

  # "Other than your first spell that turn".
  defp nth?(
         s,
         {:over, n},
         {:spell, filters},
         %{events: [:cast | _], info: %{complete: false}} = o,
         l
       ) do
    casts = casts_this_turn(s, o.player, o.id)
    Enum.count(casts, &Target.spell?(&1, filters, l.controller)) > n
  end

  defp nth?(s, n, {:spell, filters}, %{events: [:cast | _], info: %{complete: false}} = o, l) do
    casts = casts_this_turn(s, o.player, o.id)
    Enum.count(casts, &Target.spell?(&1, filters, l.controller)) == n
  end

  defp nth?(_s, n, _subject, occurrence, _l), do: Map.get(occurrence.info, :nth) == n

  # "Your next main phase", whichever it is (505.1).
  defp subject?(_s, :main, :beginning, %{info: %{step: now}}, _l), do: now in [:main1, :main2]
  defp subject?(_s, step, :beginning, %{info: %{step: now}}, _l), do: step == now
  defp subject?(_s, :self, _event, %{id: id}, l), do: id != nil and id == l.id

  defp subject?(s, :chosen, _event, %{id: id}, l) do
    source = State.permanent(s, l.id)
    id != nil and source != nil and source.chosen_permanent == id
  end

  defp subject?(_s, :attached, _event, %{id: id}, l), do: id != nil and id == l.attached_to
  defp subject?(_s, :you, _event, %{player: p}, l), do: p == l.controller
  defp subject?(_s, :opponent, _event, %{player: p}, l), do: p != nil and p != l.controller
  defp subject?(_s, :player, _event, %{player: p}, _l), do: p != nil

  # (A permanent that becomes a target is no spell.)
  defp subject?(_s, {:spell, _}, :becomes_target, %{info: info}, _l)
       when not is_map_key(info, :spell),
       do: false

  # (Nor is a creature spell a creature.)
  defp subject?(_s, {kind, _}, :becomes_target, %{info: %{spell: true}}, _l)
       when kind != :spell,
       do: false

  defp subject?(_s, kind, :becomes_target, %{info: %{spell: true}}, _l) when is_atom(kind),
    do: false

  # "Whenever you cast a spell of the chosen type": the type its source chose as it entered. (Or "with
  # mana value, power, or toughness equal to the chosen number".)
  defp subject?(_s, {:spell, filters}, event, %{object: %Object{} = spell}, l)
       when event in [:cast, :cast_or_copy, :becomes_target] do
    filters =
      Enum.map(filters, fn
        :chosen_type -> {:subtypes, List.wrap(l.chosen_type)}
        :chosen_colour -> {:colours, List.wrap(l.colour)}
        :chosen -> l.chosen_type || {:any_of, []}
        :has_chosen_number -> chosen_number(l.chosen_type)
        filter -> filter
      end)

    Target.spell?(spell, filters, l.controller)
  end

  defp subject?(_s, {:spell, _}, _event, _occurrence, _l), do: false

  # A source of damage, a permanent or a spell, by its controller.
  defp subject?(_s, {:source, [{:controller, who}]}, _event, %{info: %{source_controller: p}}, l),
    do: if(who == :you, do: p == l.controller, else: p != l.controller)

  # 406.3a: a card exiled face down has no characteristics: it's a card, of no type.
  defp subject?(_s, {:cards, types}, _event, %{info: %{card: name}}, _l) do
    card = if Card.known?(name), do: Card.get_any(name)

    :any in types or
      (card != nil and
         Enum.any?(types, &(&1 in card.types or (&1 == :permanent and Card.permanent?(card)))))
  end

  # 700.4: what dies was a creature (but for a planeswalker that wasn't one); 508.1a: so was
  # what attacked, whatever it is now.
  defp subject?(_s, requirement, :dies, %{info: %{no_creature: true}}, _l)
       when requirement == :creature or elem(requirement, 0) == :creature,
       do: false

  defp subject?(s, requirement, event, %{object: %Object{} = o} = occurrence, l)
       when event in [:dies, :attacks] do
    requirement =
      if Map.get(occurrence.info, :no_creature, false),
        do: requirement,
        else: permanent(requirement)

    Target.matches?(s, o, requirement, l.controller, l.id)
  end

  defp subject?(s, requirement, _event, %{object: %Object{} = o}, l),
    do: Target.matches?(s, o, requirement, l.controller, l.id)

  defp subject?(_s, _subject, _event, _occurrence, _l), do: false

  defp permanent(:creature), do: {:permanent, []}
  defp permanent({:creature, filters}), do: {:permanent, filters}

  defp permanent({:permanent, filters}),
    do:
      {:permanent, Enum.reject(filters, &(match?({:types, _}, &1) and :creature in elem(&1, 1)))}

  defp permanent(requirement), do: requirement

  defp opts?(s, opts, info, l) do
    # "On your next turn": not the turn the delayed ability was made (`Resolution.delayed/5`).
    # ("... that isn't a mana ability": one that's on the stack.)
    graveyard?(opts, info, l) and
      (recipient?(Map.get(info, :to), Map.get(opts, :to), l) or
         (Map.get(opts, :to) == :creature and Map.get(info, :creature, false))) and
      Map.get(opts, :min, 0) <= Map.get(info, :amount, 0) and
      reaching?(Map.get(opts, :reaching), info) and
      (not Map.has_key?(opts, :player) or
         Map.get(info, :player) == l.controller == (opts.player == :you)) and
      (Map.get(opts, :control_from) != :you or Map.get(info, :control_from) == l.controller) and
      Map.get(opts, :after, -1) < s.turn and
      Map.get(opts, :level) in [nil, Map.get(info, :level)] and
      Map.get(opts, :door) in [nil, Map.get(info, :door)] and
      Map.get(opts, :won) in [nil, Map.get(info, :won)] and
      (not Map.get(opts, :face_down, false) or Map.get(info, :face_down, false)) and
      Map.get(opts, :ability) in [nil, Map.get(info, :ability)] and
      (not Map.get(opts, :copied, false) or Map.get(info, :stacked, false)) and
      (Map.get(opts, :of_type) == nil or opts.of_type in Map.get(info, :source_types, [])) and
      (Map.get(opts, :recipient_subtype) == nil or
         opts.recipient_subtype in Map.get(info, :recipient_subtypes, [])) and
      length(Map.get(info, :attackers, [])) > Map.get(opts, :accompanied, -1) and
      targets?(s, info, Map.get(opts, :targets), l) and
      attacked?(s, Map.get(opts, :attacked), info, l) and
      Map.get(opts, :explored) in [nil, Map.get(info, :explored)] and
      (not Map.get(opts, :crafting, false) or crafting?(s, l.controller)) and
      (Map.get(opts, :mana_from) != :self or paid_by?(s, info, l.id)) and
      (not Map.get(opts, :host_outvalued, false) or outvalued?(s, info)) and
      (not Map.get(opts, :equal_toughness, false) or
         Map.get(info, :amount) == Map.get(info, :toughness)) and
      damage?(Map.get(opts, :damage), Map.get(info, :combat)) and
      (not Map.get(opts, :untapped, false) or Map.get(info, :untapped, false)) and
      Map.get(opts, :counter) in [nil, Map.get(info, :counter)] and
      Map.get(opts, :first, false) in [false, first_step?(s, opts)] and
      (not Map.get(opts, :last, false) or Map.get(info, :last, false)) and
      attacks_with?(s, Map.get(opts, :with), info, l) and
      (Map.get(opts, :at) != :attached or Map.get(info, :attacked) == l.attached_to) and
      (not Map.get(opts, :alone, false) or length(Map.get(info, :attackers, [])) == 1) and
      blocker?(s, Map.get(opts, :blocker), info, l) and
      host?(s, Map.get(opts, :host), info, l) and
      by?(Map.get(opts, :by), Map.get(info, :by), l) and
      by_spell?(s, Map.get(opts, :spell), info, l) and
      card?(Map.get(opts, :card), Map.get(info, :card)) and
      (not Map.get(opts, :chosen_name, false) or
         Map.get(l, :chosen_type) == {:named, Map.get(info, :source_name)}) and
      from?(Map.get(opts, :entered_from), Map.get(info, :entered_from), l) and
      (not Map.has_key?(opts, :while) or
         Condition.holds?(
           s,
           opts.while,
           l.controller,
           # (Of what's gone, as it last existed: "dies while its power is 4 or greater".)
           State.permanent(s, l.id) || get_in(s.last_known, [l.id, :object])
         )) and
      if(opts[:turn] == :enchanted, do: l.attached_to == {:player, s.active}, else: true) and
      if(opts[:turn] == :host,
        do: match?(%{controller: c} when c == s.active, State.permanent(s, l.attached_to)),
        else: opts[:turn] == :enchanted or turn?(Map.get(opts, :turn), s.active, l.controller)
      )
  end

  # As it is, or was as it left the battlefield (608.2h).
  defp toughness(s, id) do
    case {State.permanent(s, id), s.last_known[id]} do
      {%{} = o, _} -> Characteristics.toughness(s, o)
      {nil, %{power_toughness: {_, toughness}}} -> toughness
      _ -> nil
    end
  end

  # 702.167a: with a craft ability on the stack, just activated.
  defp crafting?(s, p),
    do: match?([%{controller: ^p, ability: %{craft: true}} | _], s.stack)

  # 106.3: mana that permanent produced was spent on the spell.
  defp paid_by?(s, %{spell: id}, source) do
    spell = Enum.find(s.stack, &(&1.id == id))
    spell != nil and Enum.any?(spell.mana_from, &(elem(&1, 0) == source))
  end

  defp paid_by?(_s, _info, _source), do: false

  # 202.3: what an Aura is attached to has no greater mana value than it.
  defp outvalued?(s, %{host: host, attached: aura}) do
    with %{} = host <- permanent_or_known(s, host),
         %{} = aura <- permanent_or_known(s, aura),
         do: Target.mana_value(s, host) <= Target.mana_value(s, aura),
         else: (_ -> false)
  end

  defp outvalued?(_s, _info), do: false

  # "The first upkeep each turn": there may be more of them (500.8).
  defp first_step?(_s, opts) when not is_map_key(opts, :first), do: true

  defp first_step?(s, _opts),
    do: Enum.count(State.this_turn(s), &(&1 == {:step, s.step})) == 1

  # "When the twelfth hour counter is put on ~".
  defp reaching?(nil, _info), do: true
  defp reaching?(n, %{count: count, amount: put}), do: count >= n and count - put < n

  # Whose turn it is: "at the beginning of your upkeep" (`:you`), "during an opponent's
  # turn", "of each opponent's upkeep" (`:opponents`); every turn (nil).
  defp turn?(nil, _active, _controller), do: true
  defp turn?(:you, active, controller), do: active == controller
  defp turn?(:opponents, active, controller), do: active != controller

  # 702.149a: "attacks with another creature with greater power": another of the creatures
  # attacking with it meets the requirement.
  defp attacks_with?(_s, nil, _info, _l), do: true

  defp attacks_with?(s, requirement, info, l) do
    Enum.any?(Map.get(info, :attackers, []), fn id ->
      o = State.permanent(s, id)
      o != nil and Target.matches?(s, o, requirement, l.controller, l.id)
    end)
  end

  defp chosen_number({:mana_value, n}), do: {:any_number, n}
  defp chosen_number(_), do: {:any_of, []}

  defp blocker?(_s, nil, _info, _l), do: true

  defp blocker?(s, requirement, %{blocker: id}, l) do
    o = State.permanent(s, id)
    o != nil and Target.matches?(s, o, requirement, l.controller, l.id)
  end

  defp blocker?(_s, _requirement, _info, _l), do: false

  # What an Equipment became attached to meets the requirement.
  defp host?(_s, nil, _info, _l), do: true

  defp host?(s, requirement, %{host: id}, l) do
    o = permanent_or_known(s, id)
    o != nil and Target.matches?(s, o, requirement, l.controller, l.id)
  end

  defp host?(_s, _requirement, _info, _l), do: false

  # A card put into "your graveyard" or "a graveyard"; "from anywhere other than the
  # battlefield", a spell cast "from anywhere other than your hand": the zone it came from.
  defp graveyard?(opts, info, l) do
    (Map.get(opts, :not_from) == nil or
       (Map.get(info, :zone) || Map.get(info, :cast_from)) != opts.not_from) and
      (Map.get(opts, :from) == nil or Map.get(info, :zone) in opts.from) and
      (Map.get(opts, :whose) != :you or Map.get(info, :owner) == l.controller) and
      (Map.get(opts, :whose) != :opponent or Map.get(info, :owner) != l.controller)
  end

  # The kind of card it happened to: a card type, or `{:not, type}`.
  defp card?(nil, _name), do: true
  defp card?(_kind, nil), do: false
  defp card?({:not, type}, name), do: not card?(type, name)
  defp card?({:none_of, types}, name), do: not Enum.any?(types, &card?(&1, name))

  defp card?({:min_mana_value, n}, name),
    do: Card.known?(name) and Card.mana_value(Card.get_any(name)) >= n

  defp card?(type, name), do: Card.known?(name) and type in Card.get_any(name).types

  # "Enters from your graveyard": the zone it came from, and whose.
  defp from?(nil, _from, _l), do: true
  defp from?({:any, zone}, {zone, _p}, _l), do: true
  defp from?(zone, {zone, p}, l), do: p == l.controller
  defp from?(_zone, _from, _l), do: false

  # Who put the counters (122.6a).
  # "Becomes the target of an Aura spell."
  defp by_spell?(s, [_ | _] = filters, %{by: :spell, targeting: id}, l) do
    spell = Enum.find(s.stack, &(&1.id == id))
    spell != nil and Doppelgang.Target.spell?(spell, filters, l.controller, s)
  end

  defp by_spell?(_s, _filters, _info, _l), do: true

  defp by?(nil, _by, _l), do: true
  defp by?(:player, by, _l), do: by != nil
  defp by?(:you, by, l), do: by == l.controller
  defp by?(:opponent, by, l), do: by != nil and by != l.controller
  defp by?(:spell_or_ability, by, _l), do: by in [:spell, :ability]
  defp by?(wanted, by, _l), do: wanted == by

  # "Whenever this deals damage" sees all the damage it deals at once; "to a player" or "to
  # an opponent", the damage dealt to one.
  defp recipient?(nil, nil, _l), do: true
  defp recipient?({:player, _}, :player_or_planeswalker, _l), do: true
  defp recipient?({:planeswalker, _}, :player_or_planeswalker, _l), do: true
  defp recipient?({:player, _}, :player, _l), do: true
  defp recipient?({:player, p}, :opponent, l), do: p != l.controller
  defp recipient?({:player, p}, :you, l), do: p == l.controller
  defp recipient?({:permanent, c}, {:permanent, :you}, l), do: c == l.controller
  defp recipient?(to, {:any_of, wanted}, l), do: Enum.any?(wanted, &recipient?(to, &1, l))
  defp recipient?(_to, _wanted, _l), do: false

  # "Whenever you cast a spell that targets this creature" (heroic): once the spell is cast,
  # with its targets chosen (601.2i); the others as it's cast.
  defp targets?(_s, info, nil, _l), do: not Map.get(info, :complete, false)

  defp targets?(_s, info, :self, l),
    do: Map.get(info, :complete, false) and {:permanent, l.id} in info.targets

  defp targets?(s, info, {:any_of, _} = wanted, l),
    do: Map.get(info, :complete, false) and Enum.any?(info.targets, &targeted?(s, &1, wanted, l))

  defp targets?(s, info, {:only, wanted}, l),
    do:
      Map.get(info, :complete, false) and match?([_], info.targets) and
        targeted?(s, hd(info.targets), wanted, l)

  defp targeted?(s, {:permanent, id}, requirement, l) do
    o = State.permanent(s, id)
    o != nil and Target.matches?(s, o, requirement, l.controller, l.id)
  end

  defp targeted?(_s, {:player, p}, {:any_of, wanted}, l),
    do: :player in wanted or (p == l.controller and :you in wanted)

  defp targeted?(_s, _target, _requirement, _l), do: false

  # Whom a creature attacks: "one of your opponents", not a planeswalker of theirs.
  defp attacked?(_s, nil, _info, _l), do: true

  defp attacked?(s, :monarch, info, _l),
    do: s.monarch != nil and Map.get(info, :attacked) == {:player, s.monarch}

  defp attacked?(_s, :any_player, info, _l),
    do: match?({:player, _}, Map.get(info, :attacked))

  defp attacked?(_s, :opponent, info, l),
    do: match?({:player, p} when p != l.controller, Map.get(info, :attacked))

  defp attacked?(_s, :you, info, l),
    do: match?({:player, p} when p == l.controller, Map.get(info, :attacked))

  defp attacked?(s, :you_or_yours, info, l) do
    case Map.get(info, :attacked) do
      {:player, p} -> p == l.controller
      {:permanent, id} -> match?(%{controller: c} when c == l.controller, State.permanent(s, id))
      _ -> false
    end
  end

  defp damage?(nil, _combat), do: true
  defp damage?(:combat, combat), do: combat == true
  defp damage?(:noncombat, combat), do: combat == false

  # What each logged event is to the abilities that look for one: the `events` it is, the
  # object it happened to (`id`, and `object` as it is now, or as it last existed if it has
  # left the battlefield, 603.10a) or the player it happened to, details (`info`), and the
  # abilities that see it from off the battlefield (`extra`).
  defp occurrences(s, {kind, p, name, id})
       when kind in @entering do
    case State.permanent(s, id) do
      # "When this land enters untapped": triggers are collected before anyone could tap it.
      # 122.6, 122.6a: counters it enters with are put on it, by its controller.
      %{} = o ->
        events =
          case kind do
            :play_land -> [:enters, :play_land]
            :create_token -> [:enters, :created]
            _ -> [:enters]
          end

        [
          occurrence(events, o, %{
            untapped: not o.tapped,
            face_down: Card.face_down_name?(name),
            entered_from: {o.moved_from, o.owner},
            cast_from: o.moved_from
          })
        ] ++
          for {kind, n} <- o.counters,
              n > 0,
              do: occurrence([:counters_put], o, %{counter: kind, by: o.controller, amount: n})

      nil ->
        card = Card.get_any(name)
        self = listener(%{id: id, controller: p, card: card}, card.triggers, true)
        info = %{face_down: Card.face_down_name?(name)}
        [%{occurrence([:enters], nil, info) | id: id, extra: [self]}]
    end
  end

  # "When this dies", "whenever another creature you control dies", "when enchanted creature
  # dies", "when this leaves the battlefield": leaves-the-battlefield abilities look back in
  # time (603.10a), at it as it last existed, at its abilities then, controlled by whoever
  # controlled it (603.3a), and at the permanents that left with it.
  defp occurrences(s, {:dies, owner, name, id}),
    do: [left(s, id, name, owner, [:dies, :leaves, :put_into_graveyard], nil)]

  defp occurrences(s, {:leaves, owner, name, id, to}) do
    events =
      case to do
        :graveyard -> [:leaves, :put_into_graveyard]
        :exile -> [:leaves, :exiled]
        :hand -> [:leaves, :returned_to_hand]
        _ -> [:leaves]
      end

    left = left(s, id, name, owner, events, nil)

    # 700.4: a planeswalker put into a graveyard dies, too, creature or not (a creature's is
    # `{:dies, ...}`).
    if to == :graveyard and match?(%Object{}, left.object) and
         :planeswalker in left.object.card.types,
       do: [%{left | events: [:dies | events], info: Map.put(left.info, :no_creature, true)}],
       else: [left]
  end

  # "Whenever you sacrifice a permanent" (701.21a: its controller sacrifices it).
  defp occurrences(s, {:sacrifice, p, name, id}), do: [left(s, id, name, p, [:sacrifice], p)]

  # 508.3a: each attacking creature attacks.
  # `nth`: how many times this turn it has attacked, this one included.
  defp occurrences(s, {:attack, p, attackers}) do
    ids = Enum.map(attackers, &elem(&1, 0))
    attacks = for {:attack, _, declared} <- State.this_turn(s), {id, _, _} <- declared, do: id

    for {id, _name, attacked} <- attackers do
      o = State.permanent(s, id)

      # Asked about later ("if you attacked this turn"), it may have left, or changed sides:
      # it's the one who attacked with it that did.
      o = if o != nil and o.controller != p, do: %{o | controller: p}, else: o

      # (`amount`: one each, so "one or more ... attack" counts how many did.)
      info = %{
        amount: 1,
        attackers: ids,
        attacked: attacked,
        saddled: o != nil and o.saddled,
        nth: Enum.count(attacks, &(&1 == id))
      }

      %{occurrence([:attacks], o, info) | id: id}
    end
  end

  # What follows happened to a permanent, and triggers and counts (603.2) even if it has left
  # the battlefield since: it's as it last existed then (603.10).
  # 701.28: a permanent transforms into its other face (its abilities now those of that face).
  # A player gains control of a permanent another controlled (`from`).
  defp occurrences(s, {:control_from, from, to, id}) do
    for %{} = o <- [permanent_or_known(s, id)],
        do: %{occurrence([:gains_control], o, %{control_from: from}) | player: to}
  end

  defp occurrences(s, {:transform, id}) do
    for %{} = o <- [permanent_or_known(s, id)], do: occurrence([:transforms], o, %{})
  end

  # 701.31b, 716.2a.
  defp occurrences(s, {:becomes_monstrous, id}) do
    for %{} = o <- [permanent_or_known(s, id)], do: occurrence([:becomes_monstrous], o, %{})
  end

  # 702.112b, 702.140d, 702.26.
  defp occurrences(s, {kind, id}) when kind in [:becomes_renowned, :mutates, :phases_in] do
    for %{} = o <- [permanent_or_known(s, id)], do: occurrence([kind], o, %{})
  end

  defp occurrences(s, {:phase_out, id}) do
    phased = for {_, out} <- s.phased_out, o <- out, o.id == id, do: o

    for o <- phased,
        do: %{occurrence([:phases_out], o, %{}) | extra: [listener(o, o.card.triggers, true)]}
  end

  # 701.30b, 705.2, 706.7, 309.7, 731.1.
  defp occurrences(_s, {:clash, p, won?}),
    do: [%{occurrence([:clashes], nil, %{won: won?}) | player: p}]

  defp occurrences(_s, {:coin_flip, p, flip}),
    do: [%{occurrence([:flips], nil, %{won: flip == :won}) | player: p}]

  defp occurrences(_s, {:roll, p, _sides, result}),
    do: [%{occurrence([:rolls], nil, %{amount: result}) | player: p}]

  defp occurrences(_s, {:completed_dungeon, p}),
    do: [%{occurrence([:completes_dungeon], nil, %{}) | player: p}]

  defp occurrences(s, {:day_turns, _}),
    do: [%{occurrence([:day_turns], nil, %{}) | player: s.active}]

  defp occurrences(s, {:class_level, id, n}) do
    for %{} = o <- [permanent_or_known(s, id)], do: occurrence([:becomes_level], o, %{level: n})
  end

  # 115.1: a permanent becomes the target of an ability as it's chosen (once, however many of
  # the ability's targets it is). Of a spell: once it's cast (`{:cast_complete, ...}`), or as
  # its target is changed or a copy of it made (`{:new_target, ...}`).
  defp occurrences(s, {kind, p, stack_id, {:permanent, id} = target})
       when kind in [:target, :new_target] do
    crime = if kind == :target, do: crime(s, p, stack_id, target), else: []

    with %{ability: ability} when ability != nil or kind == :new_target <-
           Enum.find(s.stack, &(&1.id == stack_id)),
         %{} = o <- permanent_or_known(s, id) do
      by = if ability, do: :ability, else: :spell
      info = %{by: by, player: p, targeting: stack_id, once: {:target, stack_id}}
      [occurrence([:becomes_target], o, info) | crime]
    else
      _ -> crime
    end
  end

  # A spell on the stack.
  defp occurrences(s, {kind, p, stack_id, {:spell, id} = target})
       when kind in [:target, :new_target] do
    crime = if kind == :target, do: crime(s, p, stack_id, target), else: []

    with %{ability: ability} when ability != nil or kind == :new_target <-
           Enum.find(s.stack, &(&1.id == stack_id)),
         %{ability: nil} = spell <- Enum.find(s.stack, &(&1.id == id)) do
      by = if ability, do: :ability, else: :spell
      info = %{by: by, player: p, targeting: stack_id, once: {:target, stack_id}, spell: true}
      [occurrence([:becomes_target], spell, info) | crime]
    else
      _ -> crime
    end
  end

  # (A player, of an ability.)
  defp occurrences(s, {:target, p, stack_id, {:player, player} = target}) do
    ability? = Enum.any?(s.stack, &(&1.id == stack_id and &1.ability != nil))
    info = %{by: :ability, player: p, targeting: stack_id, once: {:target, stack_id}}

    if(ability?, do: [%{occurrence([:becomes_target], nil, info) | player: player}], else: []) ++
      crime(s, p, stack_id, target)
  end

  defp occurrences(s, {:target, p, stack_id, target}), do: crime(s, p, stack_id, target)

  # 702.149d: a creature trains as its training ability puts a counter on it.
  defp occurrences(s, {:trains, id}) do
    case permanent_or_known(s, id) do
      nil -> []
      o -> [occurrence([:trains], o, %{})]
    end
  end

  # 509.3c-d: "whenever this blocks" and "whenever this becomes blocked" trigger once each
  # combat, however many creatures it blocks or is blocked by.
  defp occurrences(s, {:block, _p, blocks}) do
    blockers = blocks |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
    blocked = blocks |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

    once =
      for {ids, event} <- [{blockers, :blocks}, {blocked, :becomes_blocked}],
          id <- ids,
          o = permanent_or_known(s, id),
          o != nil,
          do: occurrence([event], o, %{})

    # 509.3d: "whenever this becomes blocked by a creature", once for each blocker.
    each =
      for {blocker, attacker} <- Enum.uniq(blocks),
          o = permanent_or_known(s, attacker),
          o != nil,
          do: occurrence([:blocked_by], o, %{blocker: blocker})

    # 509.3c: "whenever this blocks a creature with flying", once for each it blocks.
    blocking =
      for {blocker, attacker} <- Enum.uniq(blocks),
          o = permanent_or_known(s, blocker),
          o != nil,
          do: occurrence([:blocks_one], o, %{blocker: attacker})

    # 509.1: each attacker of the player nobody blocked, "that player" being the one attacking.
    unblocked =
      for id <- s.attackers -- blocked,
          not is_map_key(s.attack_targets, id),
          o = permanent_or_known(s, id),
          o != nil,
          do: occurrence([:unblocked], o, %{player: o.controller})

    whomever =
      for id <- s.attackers -- blocked,
          o = permanent_or_known(s, id),
          o != nil,
          do: occurrence([:unblocked_attack], o, %{})

    once ++ each ++ blocking ++ unblocked ++ whomever
  end

  defp occurrences(s, {:teamwork, _p, id}) do
    for %{} = o <- [permanent_or_known(s, id)],
        do: occurrence([:tapped_for_teamwork], o, %{})
  end

  defp occurrences(s, {:becomes_tapped, id}) do
    case permanent_or_known(s, id) do
      nil -> []
      o -> [occurrence([:becomes_tapped], o, %{})]
    end
  end

  # 701.26a: a spell or ability of a player's taps an untapped permanent.
  defp occurrences(s, {:tapped_by, p, id}) do
    case permanent_or_known(s, id) do
      nil -> []
      o -> [occurrence([:tapped_by], o, %{by: p})]
    end
  end

  defp occurrences(s, {:becomes_unattached, id, host}) do
    case {State.permanent(s, id), s.last_known} do
      # 603.10a: it looks back in time if it became unattached by leaving.
      {nil, %{^id => %{object: o, triggers: triggers}}} ->
        [%{occurrence([:becomes_unattached], o, %{host: host}) | extra: [listener(o, triggers)]}]

      {nil, _} ->
        []

      {o, _} ->
        [occurrence([:becomes_unattached], o, %{host: host})]
    end
  end

  # 701.3a: "~ becomes attached to a creature, ... that creature".
  defp occurrences(s, {:becomes_attached, id, host}) do
    case State.permanent(s, id) do
      nil -> []
      o -> [occurrence([:becomes_attached], o, %{host: host, attached: id})]
    end
  end

  # 702.122e: a Vehicle becomes crewed as a crew ability of it resolves.
  defp occurrences(s, {:becomes_crewed, id} = event) do
    nth = s |> State.this_turn() |> Enum.count(&(&1 == event))
    for %{} = o <- [permanent_or_known(s, id)], do: occurrence([:becomes_crewed], o, %{nth: nth})
  end

  # 702.171b: a Mount becomes saddled as a saddle ability of it resolves.
  defp occurrences(s, {:saddled, id} = event) do
    nth = s |> State.this_turn() |> Enum.count(&(&1 == event))
    for %{} = o <- [permanent_or_known(s, id)], do: occurrence([:becomes_saddled], o, %{nth: nth})
  end

  defp occurrences(s, {:becomes_untapped, id}) do
    case permanent_or_known(s, id) do
      nil -> []
      o -> [occurrence([:becomes_untapped], o, %{})]
    end
  end

  # 603.2: a spell triggers abilities as it's cast, as it is on the stack (cast with bestow
  # it's an Aura spell, not a creature spell, 702.103b); "when you cast this spell" is the
  # spell's own. Opus: how much mana was spent to cast it (601.2h).
  defp occurrences(s, {:cast, p, name, id}) do
    {spell, own} =
      case Enum.find(s.stack, &(&1.id == id)) do
        %{ability: nil} = spell ->
          {spell, [listener(spell, spell.card.triggers ++ granted(s, p, spell), true)]}

        _ ->
          {%Object{id: id, owner: p, controller: p, card: Card.get_any(name)}, []}
      end

    info = %{amount: mana_spent(s, p, id), complete: false, cast_from: spell.cast_from, spell: id}
    [%{occurrence([:cast, :cast_or_copy], spell, info) | player: p, extra: own}]
  end

  # 602.2: an ability is activated ("whenever you activate a ninjutsu ability").
  defp occurrences(s, {:activate, p, name, id}) do
    ability = Enum.find(s.stack, &(&1.id == id))

    info =
      case ability do
        # 606.4: the loyalty counters removed to activate it (`amount`).
        %{ability: %{loyalty: cost}} when cost != nil ->
          %{ability: :loyalty, amount: loyalty_removed(cost, ability.x)}

        %{ability: %{exhaust: true}} ->
          %{ability: :exhaust, stacked: true}

        %{ability: %{power_up: true}} ->
          %{ability: :power_up}

        %{ability: %{effects: effects}} ->
          %{ability: if({:ninjutsu} in effects, do: :ninjutsu)}

        # It's no longer on the stack ("if you've activated a loyalty ability this turn").
        nil ->
          %{
            ability:
              cond do
                loyalty_event?(s, id) -> :loyalty
                {:exhaust_ability, id} in s.events -> :exhaust
                true -> nil
              end
          }

        _ ->
          %{ability: nil}
      end

    # "An ability of a creature": what its source is (or was).
    source = ability && ability.ability[:source]
    source = source && (State.permanent(s, source) || get_in(s.last_known, [source, :object]))
    types = if source, do: Characteristics.types(s, source), else: []
    # (The ability itself, for what's done with "it".)
    id = if info.ability == :exhaust and ability != nil, do: id
    info = Map.merge(info, %{source_types: types, source_name: name})
    # (`:activates_any`: about the ability on the stack, whatever it is.)
    any =
      if ability,
        do: [%{occurrence([:activates_any], nil, info) | player: p, id: ability.id}],
        else: []

    [%{occurrence([:activate], nil, info) | player: p, id: id} | any]
  end

  # (`id`: the ability's, for what's done with "that ability".)
  defp occurrences(s, {:attack_ability, source, id}),
    do: [%{occurrence([:attack_ability], permanent_or_known(s, source), %{}) | id: id}]

  # 702.177, 605.3b: an exhaust ability that's a mana ability never is on the stack.
  defp occurrences(_s, {:exhaust_mana, p}),
    do: [%{occurrence([:activate], nil, %{ability: :exhaust}) | player: p}]

  # 702.122c, 702.171c: a creature crews a Vehicle or saddles a Mount as it's tapped for the cost.
  defp occurrences(s, {kind, id, vehicle}) when kind in [:crewed, :saddled] do
    for %{} = o <- [permanent_or_known(s, id)], do: occurrence([:crews], o, %{host: vehicle})
  end

  # 707.10: a copy of a spell put on the stack isn't cast ("whenever you cast or copy").
  defp occurrences(s, {:copy, p, _name, id}) do
    case Enum.find(s.stack, &(&1.id == id)) do
      %{ability: nil} = spell -> [%{occurrence([:cast_or_copy], spell, %{}) | player: p}]
      _ -> []
    end
  end

  # 115.1, 601.2c: each permanent becomes the target of the spell as it's cast, "that
  # spell's controller" being its caster.
  defp occurrences(s, {:cast_complete, p, id}) do
    case Enum.find(s.stack, &(&1.id == id)) do
      %{ability: nil, targets: targets} = spell ->
        info = %{complete: true, targets: Enum.uniq(targets)}

        targeted =
          for {:permanent, target} <- Enum.uniq(targets),
              o = permanent_or_known(s, target),
              o != nil,
              do: occurrence([:becomes_target], o, %{by: :spell, player: p, targeting: id})

        spells =
          for {:spell, target} <- Enum.uniq(targets),
              o = Enum.find(s.stack, &(&1.id == target and &1.ability == nil)),
              do:
                occurrence([:becomes_target], o, %{
                  by: :spell,
                  player: p,
                  targeting: id,
                  spell: true
                })

        # 115.1: a player becomes the target of a spell, too.
        players =
          for {:player, target} <- Enum.uniq(targets) do
            info = %{by: :spell, player: p, targeting: id, once: {:target, id}}
            %{occurrence([:becomes_target], nil, info) | player: target}
          end

        [%{occurrence([:cast], spell, info) | player: p} | targeted ++ spells ++ players]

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

  # 701.57, 502.3.
  defp occurrences(_s, {:discover, p, n}),
    do: [%{occurrence([:discovers], nil, %{amount: n}) | player: p}]

  defp occurrences(_s, {:untap_step, p, n}),
    do: [%{occurrence([:untap_step], nil, %{amount: n}) | player: p}]

  # 701.44: what a creature explored: a land card, another, or none.
  defp occurrences(s, {:explored, id, kind}) do
    for %{} = o <- [permanent_or_known(s, id)],
        do: occurrence([:explores], o, %{explored: kind})
  end

  # 120.4a.
  defp occurrences(s, {:excess_damage, _source, {:permanent, id}, n}) do
    info = %{combat: s.step in [:first_strike_damage, :combat_damage], amount: n}
    for %{} = o <- [permanent_or_known(s, id)], do: occurrence([:dealt_excess], o, info)
  end

  # 702.170: "when this card becomes plotted", in exile.
  defp occurrences(s, {:plotted, p, id}) do
    for o <- State.player(s, p).exile, o.id == id do
      self = listener(%{id: id, controller: p, card: o.card}, o.card.triggers, true)
      %{events: [:becomes_plotted], id: id, object: nil, player: p, info: %{}, extra: [self]}
    end
  end

  # A spell that dealt the damage has left the stack by now: only who controlled it is
  # known ("a source you control", `source_controller`). A source dealing damage to
  # players and permanents at once triggers an ability once (`once`).
  defp occurrences(s, {kind, p, id, player, amount})
       when kind in [:combat_damage_to_player, :damage_to_player] do
    info = %{
      combat: kind == :combat_damage_to_player,
      to: {:player, player},
      amount: amount,
      source_controller: p,
      player: p,
      once: :deals
    }

    [occurrence([:deals_damage], permanent_or_known(s, id), info)]
  end

  # Damage to a permanent, by its controller then ("to a permanent you control"); a source
  # dealing damage to several of them at once triggers once (`once`).
  # 603.2: a permanent destroyed by a spell or ability (701.8), and whose that was.
  defp occurrences(s, {:destroyed_by, p, id}) do
    for %{} = o <- [permanent_or_known(s, id)],
        o.controller != p,
        do: occurrence([:destroyed_by_opponent], o, %{})
  end

  defp occurrences(s, {:spell_damage, p, amount}) when s != nil,
    do: [%{occurrence([:spell_damages_lone_target], nil, %{amount: amount}) | player: p}]

  defp occurrences(s, {:damage_to_permanent, p, id, target, controller, amount}) do
    damaged = permanent_or_known(s, target)

    info = %{
      combat: s.step in [:first_strike_damage, :combat_damage],
      to: {:permanent, controller},
      recipient: target,
      creature: damaged != nil and Characteristics.creature?(s, damaged),
      toughness: damaged && toughness(s, target),
      recipient_subtypes: if(damaged, do: Characteristics.subtypes(s, damaged), else: []),
      amount: amount,
      source_controller: p,
      player: p,
      once: :deals
    }

    [occurrence([:deals_damage], permanent_or_known(s, id), info)]
  end

  defp occurrences(s, {kind, p, id, walker, amount})
       when kind in [:combat_damage_to_planeswalker, :damage_to_planeswalker] do
    info = %{
      combat: kind == :combat_damage_to_planeswalker,
      to: {:planeswalker, walker},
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

  # "Whenever an opponent is dealt noncombat damage"; 120.3a: they lose that much life.
  defp occurrences(_s, {kind, _name, {:player, p}, amount})
       when kind in [:damage, :combat_damage] do
    info = %{combat: kind == :combat_damage, amount: amount}
    [%{occurrence([:dealt_damage, :lose_life], nil, info) | player: p}]
  end

  # 702.90b: damage that gives poison counters isn't life lost.
  defp occurrences(_s, {:infect_damage, _name, {:player, p}, amount, kind}),
    do: [
      %{
        occurrence([:dealt_damage], nil, %{combat: kind == :combat_damage, amount: amount})
        | player: p
      }
    ]

  # "Whenever you draw a card", "whenever an opponent draws a card": each card drawn (121.2).
  defp occurrences(_s, {:draw, p}), do: [%{occurrence([:draw], nil, %{}) | player: p}]

  # 119.9, 119.10: "whenever you gain life", "whenever an opponent loses life" (paying it,
  # 119.4, too), once for each time; "that much", how much.
  # (119.9: gaining or losing 0 life is none.)
  defp occurrences(_s, {kind, _p, n}) when kind in [:gain_life, :lose_life, :pay_life] and n < 1,
    do: []

  defp occurrences(_s, {kind, p, n}) when kind in [:gain_life, :lose_life, :pay_life],
    do: [%{occurrence([life_event(kind)], nil, %{amount: n}) | player: p}]

  # 701.22, 701.25: "whenever you scry", "whenever you surveil".
  defp occurrences(_s, {kind, p, _, _}) when kind in [:scry, :surveil],
    do: [%{occurrence([kind], nil, %{}) | player: p}]

  # 701.65-67, 702.189: "whenever you waterbend, earthbend, firebend, or airbend".
  defp occurrences(_s, {:bend, kind, p}), do: [%{occurrence([kind], nil, %{}) | player: p}]

  # 603.2c: "whenever you conjure one or more cards", once for the cards conjured together.
  defp occurrences(_s, {:conjure, p, _n}), do: [%{occurrence([:conjure], nil, %{}) | player: p}]

  # "Whenever you discard a card"; "one or more cards", "that many" their number.
  # The card itself sees that it was put there (603.6c: from anywhere).
  defp occurrences(s, {:graveyard_card, direction, p, zone, name, id}) do
    event = if direction == :enter, do: :to_graveyard, else: :leaves_graveyard

    extra =
      for %{id: ^id, card: %{triggers: [_ | _] = triggers}} = o <- State.player(s, p).graveyard,
          direction == :enter,
          do: listener(%{o | controller: p}, triggers, true)

    [
      %{
        occurrence([event], nil, %{card: name, zone: zone, owner: p})
        | player: p,
          id: id,
          extra: extra
      }
    ]
  end

  defp occurrences(_s, {:to_exile, p, zone, name, id}),
    do: [%{occurrence([:to_exile], nil, %{card: name, zone: zone, owner: p}) | player: p, id: id}]

  # 724.1: a player becomes the monarch.
  defp occurrences(_s, {:monarch, p}),
    do: [%{occurrence([:becomes_monarch], nil, %{}) | player: p}]

  # The card discarded, as it is in the graveyard ("you may exile that card").
  defp occurrences(s, {:discard, p, name, id}) do
    card = Enum.find(State.player(s, p).graveyard, &(&1.id == id))

    # "When you discard this card": the card itself, wherever it went.
    own =
      case Card.known?(name) && Card.get_any(name) do
        %{triggers: [_ | _]} = own ->
          [listener(%{id: id, controller: p, card: own}, own.triggers, true)]

        _ ->
          []
      end

    [%{occurrence([:discard], card, %{amount: 1, card: name}) | player: p, id: id, extra: own}]
  end

  defp occurrences(s, {:counters, id, kind, n, by}) when n > 0 do
    case permanent_or_known(s, id) do
      nil ->
        []

      o ->
        info = %{counter: kind, by: by, amount: n, count: Map.get(o.counters, kind, 0)}
        [occurrence([:counters_put], o, info)]
    end
  end

  # "When the last defense counter is removed from ~": the counters left are the permanent's now.
  defp occurrences(s, {:remove_counters, id, kind, n}) when n > 0 do
    case permanent_or_known(s, id) do
      # 702.62: a suspended card's own ability, which works in exile.
      nil ->
        for p <- s.order, o <- State.player(s, p).exile, o.id == id, kind == :time do
          last = Map.get(o.counters, :time, 0) == 0
          own = listener(%{o | controller: p}, o.card.triggers, true)
          %{occurrence([:time_off_exiled], o, %{last: last}) | extra: [own]}
        end

      o ->
        [
          occurrence([:counters_removed], o, %{
            counter: kind,
            last: Map.get(o.counters, kind, 0) == 0
          })
        ]
    end
  end

  # 702.72c: "when a [object] is championed with this creature".
  defp occurrences(s, {:championed, id}),
    do: for(%{} = o <- [permanent_or_known(s, id)], do: occurrence([:championed], o, %{}))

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

  # 503.1, 505.1, 507.1, 513.1: "at the beginning of your upkeep", "of each opponent's end
  # step", "of the next upkeep" (a delayed triggered ability, 603.7): the step, and the
  # player whose step it is ("that player").
  defp occurrences(s, {:step, step}),
    do: [%{occurrence([:beginning], nil, %{step: step, player: s.active}) | player: s.active}]

  # 708.8: turned face up, it has its own abilities.
  defp occurrences(s, {:turn_face_up, p, _name, id}) do
    for %{} = o <- [permanent_or_known(s, id)],
        do: %{occurrence([:turned_face_up, :turns_face_up], o, %{}) | player: p}
  end

  # 701.62: the card put into the graveyard is what's said of "a card put there this way".
  defp occurrences(_s, {:manifests_dread, p, id}),
    do: [%{occurrence([:manifests_dread], nil, %{}) | player: p, id: id}]

  # 122.1f: "you get one or more {E}".
  # 122.1: counters put on a player.
  defp occurrences(_s, {:player_counters, p, kind, n, by}),
    do: [%{occurrence([:player_counters], nil, %{counter: kind, amount: n, by: by}) | player: p}]

  # (Energy and experience are got by one's own doing: "you get {E}{E}".)
  defp occurrences(_s, {:experience, p, n}) when n > 0,
    do: [%{occurrence([:player_counters], nil, %{amount: n, by: p}) | player: p}]

  defp occurrences(_s, {:energy, p, n}) when n > 0,
    do: [%{occurrence([:get_energy, :player_counters], nil, %{amount: n, by: p}) | player: p}]

  # 700.14: each mana spent, `nth` of theirs this turn (`nth/3`).
  defp occurrences(_s, {kind, p, _}) when kind in [:pay, :pay_for_mana],
    do: [%{occurrence([:expend], nil, %{}) | player: p}]

  # 701.57, 702.174.
  defp occurrences(_s, {kind, p}) when kind in [:forages, :gives_gift, :collects_evidence],
    do: [%{occurrence([kind], nil, %{}) | player: p}]

  # 719.3b: a Case solved, by its controller.
  defp occurrences(s, {:solved, id}) do
    for %{} = o <- [permanent_or_known(s, id)],
        do: %{occurrence([:solves], nil, %{}) | player: o.controller}
  end

  # 709.5: a door of a Room unlocked.
  # (`fully_unlocks`: the other one was unlocked already.)
  defp occurrences(s, {:unlock_door, p, id, door}) do
    for %{} = o <- [permanent_or_known(s, id)] do
      full? = match?([^door, _ | _], o.card.doors)
      events = if full?, do: [:unlocks_door, :fully_unlocks], else: [:unlocks_door]
      %{occurrence(events, o, %{door: door}) | player: p}
    end
  end

  # 701.17a: a card milled.
  defp occurrences(_s, {:mill, p, name}),
    do: [%{occurrence([:mill], nil, %{card: name}) | player: p}]

  # 701.43d: "you may exert this creature as it attacks. When you do, ...".
  defp occurrences(s, {:exert, id}) do
    for %{} = o <- [permanent_or_known(s, id)], do: occurrence([:exerted], o, %{})
  end

  # 701.54: "whenever the Ring tempts you".
  defp occurrences(_s, {:searches, p}), do: [%{occurrence([:search], nil, %{}) | player: p}]

  defp occurrences(_s, {:into_library, p}),
    do: [%{occurrence([:into_library], nil, %{}) | player: p}]

  # 700.2: one or more modes chosen for a spell or ability ("you face a dilemma").
  defp occurrences(_s, {:modes, p, _id, [_ | _]}),
    do: [%{occurrence([:dilemma], nil, %{}) | player: p}]

  defp occurrences(_s, {:tempted, p}), do: [%{occurrence([:tempted], nil, %{}) | player: p}]

  defp occurrences(_s, _event), do: []

  # 602.2b: an activated ability with this target, once however many it has.
  defp activated_targeting(s, p, stack_id, target) do
    if Enum.any?(State.this_turn(s), &match?({:activate, _, _, ^stack_id}, &1)) do
      info = %{complete: true, targets: [target], once: {:activated, stack_id}}
      [%{occurrence([:activates_targeting], nil, info) | player: p, id: stack_id}]
    else
      []
    end
  end

  # 700.13a: a player commits a crime as they cast a spell, activate an ability or put a
  # triggered ability on the stack that targets an opponent, something an opponent controls or a
  # card in an opponent's graveyard: once, however many of its targets do (`once`). (And what
  # triggers on an ability's targets.)
  defp crime(s, p, stack_id, target) do
    theirs? =
      case target do
        {:player, q} -> q != p
        {:permanent, id} -> match?(%{controller: q} when q != p, permanent_or_known(s, id))
        {:spell, id} -> match?(%{controller: q} when q != p, Enum.find(s.stack, &(&1.id == id)))
        {:card, id} -> Enum.any?(s.order, &(&1 != p and in_graveyard?(s, &1, id)))
        _ -> false
      end

    crime =
      if theirs?,
        do: [%{occurrence([:crime], nil, %{once: {:crime, stack_id}}) | player: p}],
        else: []

    crime ++ activated_targeting(s, p, stack_id, target)
  end

  defp in_graveyard?(s, p, id), do: Enum.any?(State.player(s, p).graveyard, &(&1.id == id))

  defp loyalty_removed(cost, x) do
    Enum.sum(
      for {:remove_counters, :loyalty, n} <- cost do
        if n == :x, do: x || 0, else: n
      end
    )
  end

  defp loyalty_event?(s, id), do: {:loyalty_ability, id} in s.events

  # The spells `p` has cast this turn up to `id`, this one included, as they were cast
  # (their cards), for "your second spell each turn".
  defp casts_this_turn(s, p, id) do
    s
    |> State.this_turn()
    |> Enum.drop_while(&(not match?({:cast, _, _, ^id}, &1)))
    |> Enum.flat_map(fn
      {:cast, ^p, name, cast} ->
        [%Object{id: cast, owner: p, controller: p, card: Card.get_any(name)}]

      _ ->
        []
    end)
  end

  defp life_event(:gain_life), do: :gain_life
  defp life_event(_lose_or_pay), do: :lose_life

  # "Draws their second card each turn", "gains life for the first time each turn": how
  # many times it has happened this turn, this time too, from the events up to it (`past`;
  # others may have happened since).
  defp nth(occurrences, event, past) do
    case counted(event) do
      nil ->
        occurrences

      same? ->
        n = %{events: past} |> State.this_turn() |> Enum.count(same?)

        for o <- occurrences,
            do: %{o | info: Map.put_new(o.info, :nth, n) |> Map.put(:past, past)}
    end
  end

  # "The first time that creature has become tapped this turn".
  defp counted({:becomes_tapped, _} = event), do: &(&1 == event)

  defp counted({kind, p, _}) when kind in [:pay, :pay_for_mana],
    do: &(match?({:pay, ^p, _}, &1) or match?({:pay_for_mana, ^p, _}, &1))

  defp counted({:draw, p}), do: &(&1 == {:draw, p})
  defp counted({:gain_life, p, _}), do: &match?({:gain_life, ^p, _}, &1)

  defp counted({kind, p, _}) when kind in [:lose_life, :pay_life],
    do: &(life_lost(&1) == p)

  defp counted({kind, _name, {:player, p}, _}) when kind in [:damage, :combat_damage],
    do: &(life_lost(&1) == p)

  defp counted(_event), do: nil

  # Who lost life in an event, if anyone did.
  defp life_lost({kind, p, n}) when kind in [:lose_life, :pay_life] and n > 0, do: p

  defp life_lost({kind, _name, {:player, p}, n}) when kind in [:damage, :combat_damage] and n > 0,
    do: p

  defp life_lost(_event), do: nil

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
      info: %{graveyard_of: player},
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
      # 702.109a: dash, "return it to its owner's hand at the beginning of the next end step".
      o.cast_with == :dash -> {:return_to_hand, :source}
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
  # 702.153a, 702.78a: "when you do, copy the spell and you may choose new targets for the copy", each
  # time it was paid for.
  defp copied_for(p, spell) do
    trigger = %{when: :copied_for, targets: [], effects: [{:copy_spell, spell.id, 1}]}

    for _ <- 1..Map.get(spell.paid, :copy_for, 0)//1,
        do: ability(p, spell.id, spell.card, trigger)
  end

  defp replicate(_p, %{replicated: 0}), do: []

  defp replicate(p, spell) do
    trigger = %{
      when: :replicate,
      targets: [],
      effects: [{:copy_spell, spell.id, spell.replicated}]
    }

    [ability(p, spell.id, spell.card, trigger)]
  end

  # 702.40a: storm, "when you cast this spell, copy it for each spell cast before it this
  # turn".
  defp storm(s, p, %{card: %{keywords: keywords}} = spell) do
    before =
      s
      |> State.this_turn()
      |> Enum.drop_while(&(not match?({:cast, _, _, id} when id == spell.id, &1)))
      |> Enum.drop(1)
      |> Enum.count(&match?({:cast, _, _, _}, &1))

    if before > 0 and (:storm in keywords or Characteristics.spell_has?(s, spell, :storm)) do
      trigger = %{when: :storm, targets: [], effects: [{:copy_spell, spell.id, before}]}
      [ability(p, spell.id, spell.card, trigger)]
    else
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

  # The lore counters it entered with: those put on it since (`{:lore, id, from, to}`)
  # trigger their own chapters.
  defp chapters_entering(s, id) do
    since =
      for {:lore, ^id, from, to} <-
            Enum.take_while(s.events, &(not entering?(&1, id))),
          reduce: 0,
          do: (n -> n + to - from)

    case State.permanent(s, id) do
      # 702.155a: with read ahead, only of the chapter it starts from.
      %{counters: %{lore: n}, card: %{enters_choosing: :read_ahead}} = o when n - since > 0 ->
        chapters(s, o, n - since - 1, n - since)

      %{counters: %{lore: n}} = o when n - since > 0 ->
        chapters(s, o, 0, n - since)

      _ ->
        []
    end
  end

  defp entering?({kind, _p, _name, id}, id)
       when kind in @entering,
       do: true

  defp entering?(_event, _id), do: false

  defp chapters(s, o, from, to) do
    for %{when: {:chapter, n}} = t <- Characteristics.triggers(s, o),
        n > from and n <= to,
        do: ability(o.controller, o.id, o.card, t)
  end

  # The mana paid for the spell `id`: each `{:pay, ...}` since it was cast (`{:cast, ...}`).
  defp mana_spent(s, p, id) do
    s.events
    |> Enum.take_while(&(not match?({:cast, _, _, ^id}, &1)))
    |> Enum.count(&match?({:pay, ^p, _}, &1))
  end

  # 725.2: nor have those of the initiative.
  defp initiative(p, trigger), do: ability(p, nil, %Card{name: "The Initiative"}, trigger)

  defp venture(p),
    do: initiative(p, %{when: :venture, targets: [], effects: [{:venture}]})

  # 724.2: the monarch's triggered abilities have no source object.
  defp monarch(p, trigger), do: ability(p, nil, %Card{name: "The Monarch"}, trigger)

  defp ability(controller, source, card, trigger),
    do: %{controller: controller, source: source, card: card, trigger: trigger}

  @doc """
  603.4: whether a triggered ability's intervening "if" clause holds, for
  its controller and source (as it last existed, if it has left the
  battlefield; the spell, for "when you cast this spell").
  """
  def condition_holds?(_s, %{condition: nil}), do: true

  # (Each part may be of what the ability triggered on, as those below.)
  def condition_holds?(s, %{condition: {:not, condition}} = ability),
    do: not condition_holds?(s, %{ability | condition: condition})

  def condition_holds?(s, %{condition: {:all_of, conditions}} = ability),
    do: Enum.all?(conditions, &condition_holds?(s, %{ability | condition: &1}))

  def condition_holds?(s, %{condition: {:any_of, conditions}} = ability),
    do: Enum.any?(conditions, &condition_holds?(s, %{ability | condition: &1}))

  def condition_holds?(s, %{condition: {:subject_counters_at_least, _, _} = condition} = ability),
    do:
      Condition.holds?(s, condition, ability.controller, %{
        ability: Map.take(ability, [:subject])
      })

  # "If none of them were cast or no mana was spent to cast them", of those that entered.
  def condition_holds?(s, %{condition: :subjects_unpaid} = ability) do
    Enum.all?(Map.get(ability, :subjects, []), fn id ->
      o = permanent_or_known(s, id)

      o == nil or not o.cast or
        Condition.holds?(s, :nothing_spent_on, o.controller, o)
    end)
  end

  # 702.100a: evolve, "if that creature has greater power or toughness than this creature"
  # (702.100c: as it last existed, if it has left the battlefield).
  def condition_holds?(s, %{condition: :evolve, source: source, subject: entered}) do
    me = State.permanent(s, source)

    entered =
      case {State.permanent(s, entered), s.last_known} do
        {nil, %{^entered => %{power_toughness: size}}} -> size
        {nil, _} -> nil
        {it, _} -> Characteristics.power_toughness(s, it)
      end

    with %{} <- me, {power, toughness} <- entered do
      {my_power, my_toughness} = Characteristics.power_toughness(s, me)
      power > my_power or toughness > my_toughness
    else
      _ -> false
    end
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

  # "Whenever you activate a loyalty ability, if you removed two or more loyalty counters to
  # activate it": the event's amount.
  def condition_holds?(_s, %{condition: {:event_amount_at_least, n}} = ability),
    do: (Map.get(ability, :amount) || 0) >= n

  # "Whenever a nontoken creature you control enters, if you didn't cast it from your hand":
  # the permanent that entered (`cast_from`, kept from its spell).
  def condition_holds?(s, %{condition: :subject_not_cast_from_hand, subject: entered}) do
    case State.permanent(s, entered) do
      %{cast_from: :hand} -> false
      _ -> true
    end
  end

  # "If they entered or were cast from a graveyard"; "if the amount of mana spent to cast it was less
  # than its mana value".
  # (Of several at once, one that did is enough.)
  def condition_holds?(s, %{condition: condition} = ability)
      when condition in [:subject_from_graveyard, :underpaid, :nothing_spent_on] or
             condition in [{:subject_from_graveyard, :yours}, {:subjects_from, :exile}] do
    ids = List.wrap(Map.get(ability, :subject)) ++ Map.get(ability, :subjects, [])

    Enum.any?(
      ids,
      &Condition.holds?(s, condition, ability.controller, %{ability: %{subject: &1}})
    )
  end

  # "Whenever a player casts a spell, if it's not their turn": the player the event was by.
  def condition_holds?(s, %{condition: :not_their_turn, player: p}), do: p != s.active

  # The first counters of any kind put on the creature this turn: those that triggered it.
  def condition_holds?(s, %{condition: :first_counters_this_turn, subject: id}) do
    s
    |> State.this_turn()
    |> Enum.count(&match?({:counters, ^id, _, n, _} when n > 0, &1)) <= 1
  end

  # "Whenever an Aura you control enters, if you cast it".
  def condition_holds?(s, %{condition: :subject_cast, subject: entered}) do
    object = State.permanent(s, entered) || get_in(s.last_known, [entered, :object])
    object != nil and object.cast
  end

  def condition_holds?(s, %{condition: {:first_cast_of, kinds}, subject: id} = ability) do
    casts = casts_this_turn(s, ability.controller, id)
    source = State.permanent(s, ability.source)
    # (A spell named by a kind "other than ~": not the one its source was.)
    own = source && source.card.name

    case Enum.find(casts, &(&1.id == id)) do
      nil ->
        false

      cast ->
        Enum.any?(kinds, fn filters ->
          is? = fn spell ->
            Target.spell?(spell, List.delete(filters, :another), ability.controller) and
              not (:another in filters and spell.card.name == own)
          end

          is?.(cast) and Enum.count(casts, is?) == 1
        end)
    end
  end

  # The mana spent on the spell that triggered the ability (601.2h).
  def condition_holds?(s, %{condition: {kind, _} = condition} = ability)
      when kind in [:mana_spent_at_least, :creature_mana_spent, :treasure_mana_spent],
      do:
        Condition.holds?(s, condition, ability.controller, %{
          ability: Map.take(ability, [:amount, :subject])
        })

  # "If it had counters on it": the object the event is about, as it last existed (603.10a).
  def condition_holds?(s, %{condition: :had_counters, source: source} = ability) do
    id = Map.get(ability, :subject) || source

    object =
      case s.last_known do
        %{^id => %{object: o}} -> o
        _ -> State.permanent(s, id)
      end

    Condition.holds?(s, :had_counters, ability.controller, object)
  end

  def condition_holds?(s, %{condition: condition, source: source} = ability) do
    object =
      State.permanent(s, source) || Enum.find(s.stack, &(&1.id == source)) ||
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

    about =
      [:subject, :subject_card, :evolve, :lesser_than_subject, :shares_type_with_subject] ++
        [:not_subject]

    subject = if mentions?(trigger, about), do: Map.get(t, :subject)
    {t.card.name, trigger, subject, Map.get(t, :amount)}
  end

  defp mentions?(term, atoms) when is_atom(term), do: term in atoms
  defp mentions?(term, atoms) when is_list(term), do: Enum.any?(term, &mentions?(&1, atoms))
  defp mentions?(term, atoms) when is_tuple(term), do: mentions?(Tuple.to_list(term), atoms)

  defp mentions?(term, atoms) when is_map(term) and not is_struct(term),
    do: Enum.any?(term, fn {_, v} -> mentions?(v, atoms) end)

  defp mentions?(_term, _atoms), do: false

  defp put_one(s, t, rest, p) do
    # (As it last was, if it's gone: 603.10a.)
    source =
      t.source && (State.permanent(s, t.source) || get_in(s.last_known, [t.source, :object]))

    targets = x_targets(s, t, source)

    object = %Object{
      id: s.next_id,
      card: t.card,
      owner: t.controller,
      controller: t.controller,
      # 107.3m: X in an enters ability is the X its permanent was cast with.
      # (Or, turned face up for a cost with X in it, that X; 701.37c: the X it became monstrous with.)
      x:
        if(
          match?(
            {e, :self, _} when e in [:enters, :turned_face_up, :becomes_monstrous],
            t.trigger.when
          ),
          do: source && source.x
        ),
      ability: %{
        source: t.source,
        effects: t.trigger.effects,
        targets: targets,
        condition: Map.get(t.trigger, :condition),
        from: Map.get(t.trigger, :from),
        # 701.28f: when it was put on the stack, or when it was created if it's delayed.
        since: Map.get(t.trigger, :since, s.event_count),
        subject: Map.get(t, :subject),
        subjects: Map.get(t, :subjects, []),
        attached: Map.get(t, :attached),
        targeting: Map.get(t, :targeting),
        # 607.2: the cards a delayed one is about ("those cards that are still exiled").
        those: Map.get(t.trigger, :those, []),
        amount: Map.get(t, :amount),
        player: Map.get(t, :player),
        # What a state trigger triggered on.
        state: with({:state, condition} <- t.trigger[:when], do: condition, else: (_ -> nil)),
        modes: Map.get(t.trigger, :modes),
        modes_once: Map.get(t.trigger, :modes_once),
        choose: Map.get(t.trigger, :choose),
        random: Map.get(t.trigger, :random)
      }
    }

    s =
      %{s | stack: [object | s.stack], next_id: s.next_id + 1}
      |> State.event({:trigger, t.controller, t.card.name, object.id})
      |> attack_ability(t, object.id)

    case Map.get(t.trigger, :modes) do
      nil -> next_target(s, object, targets, {rest, p})
      modes -> choose_modes(s, object, modes, {rest, p})
    end
  end

  # "A creature attacking causes a triggered ability of that creature to trigger": seen as the ability
  # goes on the stack, for what's done with "that ability".
  defp attack_ability(s, %{trigger: %{when: {:attacks, _, _}}, source: source} = t, id)
       when source != nil do
    if Map.get(t, :subject) in [nil, source] and not Map.has_key?(t.trigger, :from),
      do: State.event(s, {:attack_ability, source, id}),
      else: s
  end

  defp attack_ability(s, _t, _id), do: s

  # 603.3d: X in what it targets: "artifact with mana value X or less", the X its source was
  # cast with; "up to X targets, where X is ...", worked out as it's put on the stack.
  defp x_targets(s, t, source) do
    x = (source && source.x) || 0

    Enum.flat_map(t.trigger.targets, fn
      # "Up to that many target creatures": no more than there are.
      {:x_times, r, {:amount, :event}} ->
        n = length(Target.candidates(s, r, t.controller, {:source, t.source}))
        List.duplicate(r, min(Map.get(t, :amount, 0), n))

      {:x_times, r, {:amount, amount}} ->
        List.duplicate(r, Doppelgang.Resolution.amount_for(s, t.controller, source, amount))

      {:x_times, r} ->
        List.duplicate(r, x)

      # 603.3d: "X damage divided ..., where X is the number of lands you control".
      {:divided, r, {:amount, amount}} ->
        case Doppelgang.Resolution.amount_for(s, t.controller, source, amount) do
          n when n > 0 -> [{:divided, r, n}]
          _ -> []
        end

      r ->
        [Target.with_x(r, x)]
    end)
    |> about_subject(s, t)
  end

  # "With lesser mana value", "other than that creature": than, or than being, the object the ability
  # triggered for.
  defp about_subject(targets, s, t) do
    if mentions?(targets, [:lesser_than_subject, :not_subject, :mana_value_of_subject]) do
      id = Map.get(t, :subject)

      o =
        State.permanent(s, id) || Enum.find(s.stack, &(&1.id == id)) ||
          get_in(s.last_known, [id, :object])

      value = if o, do: Target.mana_value(s, o), else: 0

      than = fn
        _, :lesser_than_subject ->
          {:max_mana_value, value - 1}

        _, :mana_value_of_subject ->
          {:mana_value, value}

        _, :not_subject ->
          {:not_ids, [id]}

        than, l when is_list(l) ->
          Enum.map(l, &than.(than, &1))

        than, r when is_tuple(r) ->
          r |> Tuple.to_list() |> Enum.map(&than.(than, &1)) |> List.to_tuple()

        _, r ->
          r
      end

      than.(than, targets)
    else
      targets
    end
  end

  # 700.2d: how few and how many modes are chosen, as the ability is put on the stack.
  defp modes_wanted(s, object, all) do
    case Map.get(object.ability, :choose) do
      {:if, condition, n, m} ->
        id = object.ability.source
        # (Of "when you cast this spell", the spell.)
        source = State.permanent(s, id) || Enum.find(s.stack, &(&1.id == id))
        if Condition.holds?(s, condition, object.controller, source), do: n, else: m

      choose ->
        choose
    end
    |> case do
      nil -> {1, 1}
      n when is_integer(n) -> {n, n}
      {n, :all} -> {n, all}
      {n, {:amount, amount}} -> {n, Doppelgang.Resolution.ability_amount(s, object, amount)}
      {n, m} -> {n, m}
    end
  end

  defp combinations(_, 0), do: [[]]
  defp combinations([], _n), do: []

  defp combinations([i | rest], n),
    do: for(more <- combinations(rest, n - 1), do: [i | more]) ++ combinations(rest, n)

  # 700.2, 603.3c: a modal triggered ability's controller chooses its mode as it's put on
  # the stack, among those whose targets can be chosen (700.2a); with none, it's removed.
  defp choose_modes(s, object, modes, {rest, p} = then) do
    # "Choose one that hasn't been chosen [this turn]": by this permanent's ability (a new
    # object if it left and came back, 400.7).
    chosen =
      case Map.get(object.ability, :modes_once) do
        nil ->
          []

        once ->
          events = if once == :turn, do: State.this_turn(s), else: s.events

          for {:modes_chosen, source, modes} <- events,
              source == object.ability.source,
              i <- modes,
              do: i
      end

    options =
      for {mode, i} <- Enum.with_index(modes),
          i not in chosen,
          Enum.all?(mode.targets, fn t ->
            requirement = Enum.at(object.ability.targets, t)
            Casting.target_options(s, object.controller, object.id, requirement) != []
          end),
          do: {:modes, [i]}

    # "Choose two": two different ones (or the one there is, 700.2b doesn't let it be: none).
    # "Choose up to one": or none. The most first.
    singles = for {:modes, [i]} <- options, do: i
    {least, most} = modes_wanted(s, object, length(modes))

    options =
      for n <- min(most, length(singles))..max(least, 1)//-1,
          chosen <- combinations(singles, n),
          do: {:modes, chosen}

    options = if options != [] and least == 0, do: options ++ [{:modes, []}], else: options

    cond do
      options == [] ->
        s = %{s | stack: Enum.reject(s.stack, &(&1.id == object.id)), pending: nil}
        s |> State.event({:removed, object.card.name, object.id}) |> put_on_stack(rest, p)

      # 706.2: "choose one at random".
      random?(s, object) ->
        {i, rng} = :rand.uniform_s(length(options), s.rng)

        s = %{
          s
          | rng: rng,
            pending: {:trigger_modes, object.controller, object.id, options, then}
        }

        __MODULE__.apply(s, Enum.at(options, i - 1))

      true ->
        %{
          s
          | pending: {:trigger_modes, object.controller, object.id, options, then},
            priority: nil
        }
    end
  end

  # "If you discarded a card this turn, you choose one instead."
  defp random?(s, object) do
    case Map.get(object.ability, :random) do
      nil ->
        false

      :always ->
        true

      {:unless, c} ->
        not Condition.holds?(s, c, object.controller, State.permanent(s, object.ability.source))
    end
  end

  defp next_target(s, object, [], then), do: divide(s, object.id, then)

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
        next_target(s, object, more, then)

      _ ->
        left = [{:divided, r, amount} | more]

        %{
          s
          | pending: {:trigger_targets, object.controller, object.id, left, then},
            priority: nil
        }
    end
  end

  # 601.2c: "any number of target ...": each different, as many as the controller likes,
  # none if there are no candidates.
  defp next_target(s, object, [{:any_number_of, r} | more] = left, then) do
    if any_number_options(s, object, r) == [],
      do: next_target(s, object, more, then),
      else: %{
        s
        | pending: {:trigger_targets, object.controller, object.id, left, then},
          priority: nil
      }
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

  # 601.2d, 603.3d: what an ability divides among its targets ("distribute two +1/+1
  # counters among one or two target creatures", "it deals 4 damage divided as you choose
  # among any number of target creatures") is divided as it's put on the stack, at least
  # one to each target chosen: `division` is each target's share, by target index.
  defp divide(s, id, {rest, p} = then) do
    object = Enum.find(s.stack, &(&1.id == id))

    case shares(object) do
      nil ->
        put_on_stack(%{s | pending: nil}, rest, p)

      {n, chosen} ->
        s = State.update_spell(s, id, &%{&1 | division: List.duplicate(nil, length(&1.targets))})

        case chosen do
          [] ->
            put_on_stack(%{s | pending: nil}, rest, p)

          [i] ->
            s |> share(id, i, n) |> put_on_stack(rest, p)

          _ ->
            %{
              s
              | pending: {:trigger_divide, object.controller, id, n, chosen, then},
                priority: nil
            }
        end
    end
  end

  defp share(s, id, i, n) do
    %{
      State.update_spell(s, id, &%{&1 | division: List.replace_at(&1.division, i, n)})
      | pending: nil
    }
  end

  # The amount divided and the indices of the targets it's divided among: an amount in the
  # effects for each target (`{:divided, n, i}`), or for the targets chosen for a
  # `{:divided, requirement, n}` target, each from its index on.
  defp shares(object) do
    case {divided(object.ability.effects),
          Enum.find_index(object.ability.targets, &match?({:divided, _, _}, &1))} do
      {[{n, _} | _] = shares, _} ->
        {n, for({_, i} <- shares, Enum.at(object.targets, i) != nil, do: i)}

      {[], nil} ->
        nil

      {[], j} ->
        {:divided, _, n} = Enum.at(object.ability.targets, j)
        {n, Enum.to_list(j..(length(object.targets) - 1)//1)}
    end
  end

  defp divided({:divided, n, i}) when is_integer(i), do: [{n, i}]
  defp divided(term) when is_tuple(term), do: term |> Tuple.to_list() |> divided()
  defp divided(list) when is_list(list), do: list |> Enum.flat_map(&divided/1) |> Enum.uniq()
  defp divided(_term), do: []

  def decision(%State{pending: {:trigger_divide, p, id, left, [i | more], _}} = s) do
    object = Enum.find(s.stack, &(&1.id == id))

    %Decision{
      player: p,
      kind: :divide,
      options: for(n <- 1..(left - length(more))//1, do: {:divide, n}),
      context: %{spell: id, target: Enum.at(object.targets, i)}
    }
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

  # 115.1: "of an opponent's choice".
  def decision(%State{pending: {:trigger_targets, p, id, [{:by_opponent, r} | left], then}} = s) do
    decision = decision(%{s | pending: {:trigger_targets, p, id, [r | left], then}})
    %{decision | player: State.next_player(s, p)}
  end

  def decision(%State{pending: {:trigger_targets, p, id, [{:divided, r, amount} | _], _}} = s) do
    object = Enum.find(s.stack, &(&1.id == id))
    done = if object.targets == [], do: [], else: [:done]

    %Decision{
      player: p,
      kind: :target,
      options: divided_options(s, object, r, amount) ++ done,
      context: %{spell: id, requirement: r, divided: amount}
    }
  end

  def decision(%State{pending: {:trigger_targets, p, id, [{:any_number_of, r} | _], _}} = s) do
    object = Enum.find(s.stack, &(&1.id == id))

    %Decision{
      player: p,
      kind: :target,
      options: any_number_options(s, object, r) ++ [:done],
      context: %{spell: id, requirement: r}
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

  defp any_number_options(s, object, r) do
    for t <- Casting.candidates(s, r, object.controller, object.id),
        t not in object.targets,
        Target.together?(s, r, object.targets, t),
        do: {:target, t}
  end

  defp divided_options(s, object, {:most, k, r}, amount) do
    if length(object.targets) >= k, do: [], else: divided_options(s, object, r, amount)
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

  defp unwrap({:up_to, requirement}), do: requirement
  defp unwrap(requirement), do: requirement

  def apply(%State{pending: {:order_triggers, _player, triggered, p}} = s, {:trigger_first, i}) do
    {t, rest} = List.pop_at(triggered, i)
    put_one(%{s | pending: nil}, t, rest, p)
  end

  # 603.3c: with no mode chosen, the ability is removed from the stack.
  def apply(%State{pending: {:trigger_modes, _, id, _, {rest, p}}} = s, {:modes, []}) do
    object = Enum.find(s.stack, &(&1.id == id))
    s = %{s | stack: Enum.reject(s.stack, &(&1.id == id)), pending: nil}
    s |> State.event({:removed, object.card.name, id}) |> put_on_stack(rest, p)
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
      if Map.get(object.ability, :modes_once),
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
      do: next_target(s, object, more, then),
      else: next_target(s, object, [{:divided, r, n} | more], then)
  end

  def apply(
        %State{pending: {:trigger_divide, p, id, left, [i | more], {rest, q} = then}} = s,
        {:divide, n}
      ) do
    s = share(s, id, i, n)

    case more do
      [last] -> s |> share(id, last, left - n) |> put_on_stack(rest, q)
      _ -> %{s | pending: {:trigger_divide, p, id, left - n, more, then}, priority: nil}
    end
  end

  def apply(
        %State{pending: {:trigger_targets, _p, id, [{:any_number_of, _} | left], then}} = s,
        :done
      ),
      do: next_target(s, Enum.find(s.stack, &(&1.id == id)), left, then)

  def apply(
        %State{pending: {:trigger_targets, p, id, [{:any_number_of, _} | _] = left, then}} = s,
        {:target, target}
      ) do
    s =
      s
      |> State.update_spell(id, &%{&1 | targets: &1.targets ++ [target]})
      |> State.event({:target, p, id, target})

    next_target(s, Enum.find(s.stack, &(&1.id == id)), left, then)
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

  # Whether any of the attackers attacks the players rather than a planeswalker.
  defp attacked?(_s, attackers, _player),
    do: Enum.any?(attackers, &match?({_, _, {:player, _}}, &1))

  defp paradigms(s) do
    for {:paradigm, p, name} <- Enum.uniq(State.this_game(s)), p == s.active do
      card = Card.get(name)
      source = Enum.find_value(State.player(s, p).exile, 0, &(&1.card.name == name && &1.id))
      ability(p, source, card, %{when: :paradigm, targets: [], effects: [{:cast_paradigm, name}]})
    end
  end
end
