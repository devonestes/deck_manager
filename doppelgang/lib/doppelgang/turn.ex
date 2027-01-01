defmodule Doppelgang.Turn do
  @moduledoc """
  Turn structure (rules 500–514): the steps in order, the turn-based
  actions at the start of each, and who gets priority. When a step ends
  this runs on through steps nobody acts in until a player has a decision
  to make or the game is over.
  """

  alias Doppelgang.{Card, Characteristics, Combat, Mana, Object, State, Target, Triggers}

  @steps [
    :untap,
    :upkeep,
    :draw,
    :main1,
    :beginning_of_combat,
    :declare_attackers,
    :declare_blockers,
    :first_strike_damage,
    :combat_damage,
    :end_of_combat,
    :main2,
    :end,
    :cleanup
  ]

  # A game this long is one neither player can win any more ("you can't lose the game and your
  # opponents can't win the game" on both sides, with empty libraries): the players agree on
  # a draw, as they may in a tournament. It ends here, not in what drives the game, so that
  # every driver sees it: self-play has its own loop, and such games went on past turn 5000.
  # Two turns for each card of the largest deck: everything has been drawn well before (80 turns
  # with 40 cards). `Doppelgang.Stalemate` ends most such games much sooner.
  @turns_a_card 2

  # With so many permanents, tokens that copy themselves every turn, nobody could go on playing by hand either, and a turn
  # takes minutes: a draw too.
  @most_permanents 400

  def steps, do: @steps

  def begin_turn(%State{} = s, player), do: begin_turn(s, player, false)

  # 500.7: an extra turn doesn't change whose turn comes next in the regular order.
  defp begin_turn(%State{} = s, player, extra?) do
    turn = s.turn + 1
    s = if extra?, do: s, else: %{s | normal_turn: player}

    s =
      Enum.reduce(s.order, s, fn p, s -> State.update_player(s, p, &%{&1 | lands_played: 0}) end)

    s = end_copies(%{s | activated: []}, {:next_turn, player})
    s = begin_control(%{s | controlled: %{}}, player, :turn)

    # 302.6: from now on the active player has controlled their permanents
    # continuously since their most recent turn began.
    battlefield =
      for o <- s.battlefield do
        if o.controller == player, do: %{o | summoning_sick: false}, else: o
      end

    # 611.2b: "until your next turn" ends as that turn begins.
    effects = Enum.reject(s.effects, &match?(%{until: {:next_turn, ^player}}, &1))

    %{
      s
      | turn: turn,
        active: player,
        effects: effects,
        battlefield: battlefield,
        attackers: [],
        blocks: [],
        first_strikers: [],
        extra_combats: 0,
        extra_main_combats: 0,
        late_combats: 0,
        main_after: nil,
        extra_upkeeps: 0,
        later_upkeeps: 0,
        upkeeps_after: nil,
        extra_beginnings: 0,
        after_beginning: nil,
        impossible: [],
        resuming: nil,
        last_known: %{}
    }
    |> State.event({:turn, turn, player})
    |> enter(:untap)
  end

  # 723.1: "You control target opponent during their next turn", or their next combat phase: from
  # now on, the last to say so. They see what that player sees.
  defp begin_control(s, p, span) do
    {begun, effects} =
      Enum.split_with(s.effects, &match?(%{control_next: ^span, player: ^p}, &1))

    case List.last(begun) do
      nil ->
        s

      %{by: by} ->
        s = %{s | effects: effects, controlled: Map.put_new(s.controlled, p, {by, span})}
        s |> State.look_at_hand(by, p) |> State.event({:controlled, p, by, span})
    end
  end

  defp end_control(%{controlled: controlled} = s, span) do
    if controlled == %{},
      do: s,
      else: %{s | controlled: Map.reject(controlled, fn {_, {_, until}} -> until == span end)}
  end

  # 511.3: as the end of combat step ends, creatures are removed from combat; and provoke's
  # "block it if able" (702.39a) was for this combat only.
  defp end_combat(s) do
    s = s |> Combat.remove_from_combat() |> end_control(:combat)
    # "Attacks that player this combat if able" ends with it.
    over? = &(Map.has_key?(&1, :must_block) or Map.get(&1, :until) == :end_of_combat)

    # (Who may attack in the next one: that's this one's end.)
    effects =
      for e <- s.effects, not over?.(e) do
        case e do
          %{next_combat_only: which} ->
            e
            |> Map.delete(:next_combat_only)
            |> Map.merge(%{combat_only: which, until: :end_of_combat})

          e ->
            e
        end
      end

    %{s | effects: effects}
  end

  @doc """
  Ends the current step. 500.4: mana empties from every pool at the end of
  each step and phase.
  """
  def end_step(%State{} = s) do
    s = Mana.empty_pools(s)
    s = if s.step == :end_of_combat, do: end_combat(s), else: s

    # What the last additional main phase came before is what follows it.
    next = if s.step in [:main1, :main2] and s.resuming, do: s.resuming, else: next_step(s)

    case next do
      # 514.3a: players had priority in the cleanup step, so another one follows.
      _ when s.step == :cleanup ->
        enter(s, :cleanup)

      # 500.8: an additional upkeep step after this one.
      _ when s.step == :upkeep and s.extra_upkeeps > 0 ->
        enter(%{s | extra_upkeeps: s.extra_upkeeps - 1}, :upkeep)

      # Upkeep steps after this combat phase, and then what follows it.
      _ when s.step == :end_of_combat and s.later_upkeeps > 0 ->
        n = s.later_upkeeps - 1
        s = %{s | later_upkeeps: 0, extra_upkeeps: n, upkeeps_after: :end_of_combat}
        enter(s, :upkeep)

      _ when s.step == :upkeep and s.upkeeps_after != nil ->
        end_step(%{s | step: s.upkeeps_after, upkeeps_after: nil})

      # An additional beginning phase after this main phase (the last to be said comes first), and
      # what would have followed this phase after it.
      _ when s.step == :main2 and s.extra_beginnings > 0 ->
        after_it = s.after_beginning || next || :next_turn
        n = s.extra_beginnings - 1
        enter(%{s | extra_beginnings: n, after_beginning: after_it, resuming: nil}, :untap)

      _
      when s.after_beginning != nil and
             (s.step == :draw or (s.step == :upkeep and next == :main1)) ->
        after_it = s.after_beginning
        s = %{s | after_beginning: nil}

        cond do
          s.extra_beginnings > 0 ->
            n = s.extra_beginnings - 1
            enter(%{s | extra_beginnings: n, after_beginning: after_it}, :untap)

          after_it == :next_turn ->
            next_turn(s)

          true ->
            if after_it == :end,
              do: s |> end_copies(:end_step) |> enter(:end),
              else: enter(s, after_it)
        end

      # 500.8: an additional combat phase after this main phase, and a main phase after that.

      next when s.step in [:main1, :main2] and s.extra_main_combats > 0 ->
        n = s.extra_main_combats - 1
        enter(%{s | extra_main_combats: n, main_after: next, resuming: nil}, :beginning_of_combat)

      # Combat phases after the second main phase, and then the end step (no main phase between).
      _ when s.step == :main2 and is_integer(s.late_combats) and s.late_combats > 0 ->
        more = s.extra_combats + s.late_combats - 1
        enter(%{s | extra_combats: more, late_combats: :now}, :beginning_of_combat)

      _ when s.step == :end_of_combat and s.extra_combats == 0 and s.late_combats == :now ->
        enter(%{s | late_combats: 0}, :end)

      _ when s.step == :end_of_combat and s.extra_combats == 0 and s.main_after != nil ->
        enter(%{s | main_after: nil, resuming: s.main_after}, :main2)

      # 500.8: an additional combat phase directly after this one.
      _ when s.step == :end_of_combat and s.extra_combats > 0 ->
        enter(%{s | extra_combats: s.extra_combats - 1}, :beginning_of_combat)

      # 500.8: an additional end step after this one.
      _ when s.step == :end and s.extra_end_steps > 0 ->
        enter(%{s | extra_end_steps: s.extra_end_steps - 1}, :end)

      nil ->
        next_turn(s)

      :end ->
        %{s | resuming: nil} |> end_copies(:end_step) |> enter(:end)

      step ->
        enter(%{s | resuming: nil}, step)
    end
  end

  @doc """
  723.1: the turn ends: the current phase or step ends at once, creatures leave combat,
  and the game goes to the cleanup step; abilities that triggered earlier don't go on the
  stack.
  """
  def end_the_turn(%State{} = s) do
    s = Combat.remove_from_combat(s)
    s = Mana.empty_pools(s)
    enter(%{s | triggered: [], trigger_mark: s.event_count}, :cleanup)
  end

  defp end_copies(s, until), do: State.end_copies(s, until)

  defp next_step(s) do
    @steps
    |> Enum.drop_while(&(&1 != s.step))
    |> tl()
    |> Enum.find(&(not skipped?(s, &1)))
  end

  # 508.8: if no creatures attack, the declare blockers and combat damage steps are skipped.
  # 510.4: there's a first-strike combat damage step only if, as combat damage begins, an
  # attacking or blocking creature has first strike or double strike.
  defp skipped?(s, step) when step in [:declare_blockers, :combat_damage], do: s.attackers == []

  defp skipped?(s, :first_strike_damage),
    do: s.attackers == [] or Combat.first_strikers(s) == []

  # 103.8a: in a two-player game the player who plays first skips the draw step of their first
  # turn: nothing happens at its beginning either.
  # 500.10: "Skip your draw step."
  defp skipped?(s, :draw),
    do: s.turn == s.began + 1 or State.player_has?(s, s.active, :no_draw_step)

  # 500.11, 506.1: a turn whose combat phases are skipped has none of their steps.
  defp skipped?(s, step)
       when step in [:beginning_of_combat, :declare_attackers, :end_of_combat],
       do: skips_combat?(s)

  defp skipped?(_s, _step), do: false

  defp skips_combat?(s) do
    p = s.active
    Enum.any?(s.effects, &(match?(%{skip_combat_of: ^p}, &1) and &1.since < s.turn))
  end

  # 500.11: a step or phase someone skips ("{:skip_next, step, who}"): nothing of it happens, what
  # was to be skipped is, and the next one is there.
  defp enter(s, step) do
    case Enum.find(s.effects, &(Map.get(&1, :skips) == {s.active, step})) do
      nil ->
        entered(s, step)

      skip ->
        step = if step == :beginning_of_combat, do: :end_of_combat, else: step
        end_step(%{s | step: step, effects: List.delete(s.effects, skip)})
    end
  end

  defp entered(s, step) do
    %{s | step: step, passed: MapSet.new(), priority: nil}
    |> State.event({:step, step})
    |> start(step)
  end

  # 502.3: the active player's permanents untap. 502.4: nobody gets priority.
  # 122.1d: a permanent with a stun counter that would untap loses a stun counter instead.
  # "Doesn't untap during its controller's untap step" (Weakstone's Subjugation).
  defp start(s, :untap) do
    # 502.1: phasing first, then day and night (502.2), then untapping.
    s = s |> State.phasing(s.active) |> Doppelgang.DayNight.turn() |> Doppelgang.DayNight.check()
    untap_step(s, [])
  end

  # 504.1: the active player draws.
  defp start(s, :draw), do: draw_step(s, s.active, Doppelgang.Draws.number(s, s.active, 1))

  # 508.1, 509.1, 510.1: the turn-based actions of the combat steps.
  defp start(s, :declare_attackers), do: Combat.start_attackers(s)
  defp start(s, :declare_blockers), do: Combat.start_blockers(s)
  defp start(s, :first_strike_damage), do: Combat.start_damage(s, :first_strike)
  defp start(s, :combat_damage), do: Combat.start_damage(s, :regular)

  # 514.1: the active player discards down to their maximum hand size (402.2: seven).
  defp start(s, :cleanup) do
    if length(State.hand(s, s.active)) > State.max_hand_size(s, s.active) and
         not State.player_has?(s, s.active, :no_max_hand_size),
       do: %{s | pending: {:discard, s.active}},
       else: finish_cleanup(s)
  end

  # 714.3b: as the active player's precombat main phase begins, they put a lore counter on
  # each Saga they control (a turn-based action).
  defp start(s, :main1) do
    s
    |> Map.fetch!(:battlefield)
    |> Enum.filter(&(&1.controller == s.active and :saga in &1.card.subtypes))
    |> Enum.reduce(s, fn o, s ->
      n = Map.get(o.counters, :lore, 0)

      s
      |> State.update_permanent(o.id, &%{&1 | counters: Map.put(&1.counters, :lore, n + 1)})
      |> State.event({:lore, o.id, n, n + 1})
    end)
    |> give_priority(s.active)
  end

  defp start(s, :beginning_of_combat),
    do: s |> begin_control(s.active, :combat) |> give_priority(s.active)

  defp start(s, _step), do: give_priority(s, s.active)

  @doc """
  502.3: the active player's permanents untap, but those in `kept`. First they choose which don't
  ("you may choose not to untap ~", "players can't untap more than one nonbasic land"), one
  question at a time (`{:untap_step, player, question, kept}`, `Doppelgang.Rules`).
  """
  def untap_step(s, kept) do
    case untap_question(s, kept) do
      nil -> untap_all(s, kept)
      question -> %{s | pending: {:untap_step, s.active, question, kept}, priority: nil}
    end
  end

  defp untap_question(s, kept) do
    staying =
      Enum.find(s.battlefield, fn o ->
        o.tapped and :may_stay_tapped in o.card.keywords and {:asked, o.id} not in kept and
          untapping?(s, o, kept) and Characteristics.has?(s, o, :may_stay_tapped)
      end)

    case staying do
      nil -> one_untaps(s, kept)
      o -> {:stay, o.id}
    end
  end

  # "Players can't untap more than one nonbasic land during their untap steps.": which one does.
  defp one_untaps(s, kept) do
    Enum.find_value(Characteristics.saying(s, :player_has), fn o ->
      Enum.find_value(o.card.player_has, fn
        {:untaps_one, requirement} ->
          ids =
            for u <- s.battlefield,
                untapping?(s, u, kept),
                Target.matches?(s, u, requirement, o.controller),
                do: u.id

          if length(ids) > 1, do: {:one, ids}

        _ ->
          nil
      end)
    end)
  end

  defp untapping?(s, o, kept),
    do: o.tapped and not o.skip_untap and o.id not in kept and untaps_now?(s, o)

  defp untaps_now?(s, object),
    do:
      untaps?(s, object) and
        not (object.tapped and
               (Characteristics.has?(s, object, :doesnt_untap) or
                  Characteristics.has?(s, object, :cant_untap)))

  # How many of their own the active player untapped.
  defp untap_event(s, untapped) do
    own = Enum.count(untapped, &(State.permanent(s, &1).controller == s.active))
    {:untap_step, s.active, own}
  end

  defp untap_all(s, kept) do
    battlefield =
      for object <- s.battlefield do
        cond do
          object.id in kept -> %{object | skip_untap: false}
          untaps_now?(s, object) -> untap(object)
          true -> object
        end
      end

    # 603.2: "whenever equipped creature becomes untapped".
    untapped =
      for {before, after_} <- Enum.zip(s.battlefield, battlefield),
          before.tapped and not after_.tapped,
          do: before.id

    untapped
    |> Enum.reduce(
      State.put_battlefield(s, battlefield),
      &State.event(&2, {:becomes_untapped, &1})
    )
    |> then(&if(untapped == [], do: &1, else: State.event(&1, untap_event(s, untapped))))
    |> end_step()
  end

  @doc """
  504.1: `p` draws `n` more cards for the draw step (one, unless something says more), and
  then receives priority. 702.52a: a card with dredge may replace each draw.
  """
  def draw_step(s, p, n) when n <= 0, do: give_priority(s, p)

  def draw_step(s, p, n) do
    case State.dredgeable(s, p) do
      [] -> s |> State.draw(p) |> draw_step(p, n - 1)
      ids -> %{s | pending: {:dredge, p, ids, n}, priority: nil}
    end
  end

  # "Untap all green and/or blue creatures you control during each other player's untap step"
  # (`Card.untapping`).
  defp untaps?(s, %{controller: p} = o) do
    p == s.active or
      Enum.any?(Characteristics.saying(s, :untapping), fn source ->
        source.controller == p and
          Enum.any?(source.card.untapping, fn
            # "Untap this artifact during each other player's untap step."
            :source -> source.id == o.id
            which -> Doppelgang.Target.matches?(s, o, which, p, source.id)
          end)
      end)
  end

  # 502.3: an effect may stop it untapping during the untap step.
  defp untap(%{skip_untap: true} = object), do: %{object | skip_untap: false}
  defp untap(object), do: untap_permanent(object)

  @doc "Untapping a permanent (701.26b), unless a stun counter stops it (122.1d)."
  def untap_permanent(%{tapped: true, counters: %{stun: n}} = object) do
    counters =
      if n == 1, do: Map.delete(object.counters, :stun), else: %{object.counters | stun: n - 1}

    %{object | counters: counters}
  end

  def untap_permanent(object), do: %{object | tapped: false}

  @doc """
  514.2: after discarding, damage marked on permanents wears off and
  "until end of turn" effects end, at the same time. 514.3: normally
  nobody gets priority in the cleanup step, so the turn ends. 514.3a: but
  if that leaves state-based actions to perform or abilities that
  triggered, they happen and the active player gets priority; once
  everyone passes, there's another cleanup step.
  """
  #
  # Damage isn't removed from a permanent with `:keeps_damage`.
  # Effects that last "until your next turn" (detain) stay until that turn begins, those
  # that last while their source remains on the battlefield until it leaves. Control
  # gained until end of turn goes back (layer 2): the permanent's controller changes, so
  # it's summoning sick until its controller's next turn (302.6).
  def finish_cleanup(%State{} = s) do
    s = end_copies(s, :end_of_turn)

    battlefield =
      for o <- s.battlefield do
        if Characteristics.has?(s, o, :keeps_damage),
          do: %{o | saddled: false},
          else: %{o | damage: 0, deathtouched: false, saddled: false}
      end

    returned = for %{control: p, object: id} = e <- s.effects, not lasting?(s, e), do: {id, p}

    # (Who gains control of what from whom, for what triggers on it.)
    regained =
      for o <- battlefield,
          {_, p} <- [List.keyfind(returned, o.id, 0)],
          p != o.controller,
          do: {:control_from, o.controller, p, o.id}

    battlefield =
      for o <- battlefield do
        case List.keyfind(returned, o.id, 0) do
          {_, p} when p != o.controller -> Object.controlled_by(o, p)
          _ -> o
        end
      end

    # 514.2: "until end of turn" and "this turn" effects end; others last longer: "until your
    # next turn", those with no duration (611.2), and once-only delayed triggered abilities
    # still waiting (603.7b).
    # (A flashback cost given for the turn: the card's own again.)
    s =
      for %{flashback_given: id} <- s.effects, reduce: s do
        s ->
          State.update_card(s, id, fn o ->
            %{o | card: %{o.card | flashback: Card.get_any(o.card.name).flashback}}
          end)
      end

    effects = Enum.filter(s.effects, &lasting?(s, &1))
    s = %{State.put_battlefield(s, battlefield) | effects: effects, pending: nil}
    s = Enum.reduce(regained, s, &State.event(&2, &1))
    before = s.event_count

    s =
      s
      |> Doppelgang.DayNight.check()
      |> part_pairs()
      |> Triggers.detect()
      |> check_state_based_actions()

    cond do
      s.result != nil -> s
      s.triggered == [] and s.event_count == before -> end_turn(s)
      true -> give_priority(s, s.active)
    end
  end

  # Effects that outlast the turn: "until your next turn", and those that last while their
  # source remains on the battlefield (611.2b).
  defp end_turn(s) do
    s =
      Enum.reduce(s.order, s, fn p, s ->
        State.update_player(
          s,
          p,
          &%{
            &1
            | mana: %{},
              kept_mana: %{},
              combat_mana: %{},
              creature_mana: %{},
              treasure_mana: %{}
          }
        )
      end)

    next_turn(s)
  end

  defp next_turn(s) do
    endless? = s.turn >= s.most_turns or length(s.battlefield) > @most_permanents

    case if(endless?, do: :draw, else: Doppelgang.Stalemate.settled(s)) do
      nil -> follow(s)
      :draw -> %{s | priority: nil, result: %{winner: nil, losers: %{}, turn: s.turn}}
      {:win, p} -> won(s, p, :no_way_out)
    end
  end

  @doc "How many turns a game with these decks may last."
  def most_turns(decks),
    do: @turns_a_card * (decks |> Enum.map(&length/1) |> Enum.max(fn -> 60 end))

  # 500.7: extra turns come first, the most recently created before the others.
  # 500.7, 614.10: one an opponent says is skipped.
  defp follow(%State{extra_turns: [p | rest]} = s) do
    skipped? =
      Enum.any?(Characteristics.saying(s, :player_has), fn o ->
        o.controller != p and :opponents_skip_extra_turns in o.card.player_has
      end)

    s = %{s | extra_turns: rest}

    # 500.11: "target opponent skips their next X turns": an extra one, too.
    skip = Enum.find_index(s.effects, &match?(%{skip_turn: true, player: ^p}, &1))
    s = if skip, do: %{s | effects: List.delete_at(s.effects, skip)}, else: s

    if skipped? or skip != nil,
      do: follow(s),
      else: s |> begin_turn(p, true) |> State.event({:extra_turn, p})
  end

  # 500.11: a turn that's skipped is as though it had been taken.
  defp follow(s) do
    p = State.next_player(s, s.normal_turn || s.active)

    case Enum.find_index(s.effects, &match?(%{skip_turn: true, player: ^p}, &1)) do
      nil ->
        begin_turn(s, p, false)

      i ->
        %{s | effects: List.delete_at(s.effects, i), normal_turn: p}
        |> State.event({:skip_turn, p})
        |> follow()
    end
  end

  @doc """
  117.5: state-based actions are checked whenever a player would receive
  priority; if that ends the game nobody gets priority. 603.3: then
  abilities that have triggered go on the stack, and the checks repeat.
  """
  def give_priority(%State{} = s, p) do
    s = s |> State.repaint() |> State.host_control()

    if s.miracle != nil or Enum.any?(s.battlefield, &to_choose?/1),
      do: choose_first(s, p),
      else: after_choices(s, p)
  end

  # Whether there may be something to choose for a permanent that has just entered.
  defp to_choose?(%{
         enters_for: nil,
         copy_choice: nil,
         choose_host: false,
         pay_life_or_tap: nil,
         enters_choices: [],
         card: %{choose_colour: false, choose_type: false, choose_permanent: nil}
       }),
       do: false

  defp to_choose?(_permanent), do: true

  defp choose_first(s, p) do
    # 614.12: "As this enters, choose a color." The colour is chosen here, the first
    # moment the game stops after it entered: before state-based actions, before
    # triggered abilities go on the stack and before anyone can make mana. The colour is
    # only ever the colour of mana it makes (Night Market, Utopia Sprawl), so choosing it
    # here is the same as choosing it as it enters.
    # 614.12, 614.1c: a shockland's "you may pay 2 life. If you don't, it enters tapped" is
    # chosen at the same moment, for the same reason: nothing has seen it untapped yet. One
    # that entered tapped anyway, or whose controller can't pay (119.4), stays or is tapped.
    # 707.9, 614.1c: "You may have this creature enter as a copy of ..." is chosen at the
    # same moment, for the same reason: nothing has seen it as itself yet.
    # 614.12a: "If ~ would enter, you may discard a land card instead. ..." likewise.
    unpaid = Enum.find(s.battlefield, &(&1.enters_for != nil))
    copy = Enum.find(s.battlefield, &(&1.copy_choice != nil))
    aura = Enum.find(s.battlefield, & &1.choose_host)

    colour =
      Enum.find(
        s.battlefield,
        &(&1.colour == nil and &1.card.choose_colour != false and not &1.became)
      )

    type =
      Enum.find(s.battlefield, &(&1.chosen_type == nil and &1.card.choose_type && not &1.became))

    shock = Enum.find(s.battlefield, &(&1.pay_life_or_tap != nil))
    enters_with = Enum.find(s.battlefield, &(&1.enters_choices != []))

    chosen =
      Enum.find(
        s.battlefield,
        &(&1.chosen_permanent == nil and &1.card.choose_permanent != nil and not &1.became)
      )

    cond do
      s.miracle ->
        reveal_miracle(s, p)

      unpaid && not Doppelgang.Casting.can_pay?(s, unpaid.controller, [unpaid.enters_for], nil) ->
        s |> State.not_entered(unpaid.id) |> give_priority(p)

      unpaid ->
        %{s | pending: {:enters_for, unpaid.controller, unpaid.id, p}, priority: nil}

      copy ->
        %{s | pending: {:enter_as_copy, copy.controller, copy.id, p}, priority: nil}

      # 303.4f: what an Aura that wasn't cast enchants.
      aura ->
        %{s | pending: {:choose_host, aura.controller, aura.id, p}, priority: nil}

      colour ->
        %{s | pending: {:choose_colour, colour.controller, colour.id, p}, priority: nil}

      enters_with ->
        as_enters(s, :with, enters_with, p)

      chosen ->
        as_enters(s, :permanent, chosen, p)

      type && match?({:anchor, _}, type.card.choose_type) ->
        as_enters(s, :anchor, type, p)

      type && type.card.choose_type == :card_type ->
        as_enters(s, :card_type, type, p)

      # A name, a number or a quality (what's looked at first is known from now on).
      type && match?({:choose, _}, type.card.choose_type) ->
        {:choose, kind} = type.card.choose_type

        s =
          if match?({_, _, :look_at_hand}, kind),
            do: State.look_at_hand(s, type.controller, State.next_player(s, type.controller)),
            else: s

        as_enters(s, {:choose, kind}, type, p)

      type && match?({:one_of, _}, type.card.choose_type) ->
        pending = {:choose_type, type.controller, type.id, type.card.choose_type, p}
        %{s | pending: pending, priority: nil}

      type && type.card.choose_type == :basic_land ->
        pending = {:choose_type, type.controller, type.id, :basic_land, p}
        %{s | pending: pending, priority: nil}

      type ->
        %{s | pending: {:choose_type, type.controller, type.id, p}, priority: nil}

      shock == nil ->
        after_choices(s, p)

      shock.tapped or cant_pay?(s, shock) ->
        s
        |> State.update_permanent(shock.id, &%{&1 | tapped: true, pay_life_or_tap: nil})
        |> give_priority(p)

      true ->
        %{s | pending: {:pay_life_or_tap, shock.controller, shock.id, p}, priority: nil}
    end
  end

  # 702.104a: an opponent chooses whether to pay tribute.
  defp as_enters(s, :with, %{enters_choices: [%{tribute: _} | _]} = o, p) do
    opponent = Enum.find(s.order, &(&1 != o.controller))
    %{s | pending: {:as_enters, :with, opponent, o.id, p}, priority: nil}
  end

  defp as_enters(s, what, o, p),
    do: %{s | pending: {:as_enters, what, o.controller, o.id, p}, priority: nil}

  defp cant_pay?(s, %{pay_life_or_tap: {kind, _} = behold} = o) when kind in [:behold, :reveal],
    do: Doppelgang.Casting.beholdable(s, o.controller, behold) == []

  defp cant_pay?(s, o), do: State.player(s, o.controller).life < o.pay_life_or_tap

  # 702.94a: "You may reveal this card from your hand as you draw it if it's the first card
  # you've drawn this turn": if it's still there.
  defp reveal_miracle(%{miracle: {owner, id}} = s, p) do
    s = %{s | miracle: nil}

    if Enum.any?(State.hand(s, owner), &(&1.id == id)),
      do: %{s | pending: {:reveal_miracle, owner, id, p}, priority: nil},
      else: give_priority(s, p)
  end

  # 727.5: nobody has priority before the first turn of a game that was restarted.
  defp after_choices(%State{restarted: %{}} = s, _p),
    do: begin_turn(%{s | restarted: nil}, hd(s.order))

  defp after_choices(s, p) do
    s =
      s
      |> Doppelgang.DayNight.check()
      |> part_pairs()
      |> Triggers.detect()
      |> check_state_based_actions()

    cond do
      s.result != nil ->
        s

      legends = s.result == nil && legend_rule(s) ->
        {owner, ids} = legends
        %{s | pending: {:legend_rule, owner, ids, p}, priority: nil}

      s.event_count == s.trigger_mark and s.triggered == [] ->
        %{s | priority: p}

      true ->
        case Triggers.collect(s) do
          {[], s} -> %{s | priority: p}
          {triggered, s} -> Triggers.put_on_stack(%{s | priority: nil}, triggered, p)
        end
    end
  end

  # 704.3: state-based actions happen all at once, and are checked again until none apply.
  defp check_state_based_actions(s) do
    s = no_creatures_in_combat(%{s | moment: s.moment + 1})

    with {[], s} <- destroy_creatures(s),
         {[], s} <- zero_loyalty(s),
         {[], s} <- world_rule(s),
         {[], s} <- zero_defense(s),
         {[], s} <- detach(s),
         {[], s} <- extra_roles(s),
         {[], s} <- finish_sagas(s),
         {[], s} <- complete_dungeons(s) do
      s |> remove_tokens() |> annihilate_counters() |> speed() |> ascend() |> check_players()
    else
      # 603.2: what these actions did triggers abilities from the game as it is now.
      {_changed, s} -> s |> Triggers.detect() |> check_state_based_actions()
    end
  end

  # 702.95: paired for as long as both are creatures on the battlefield under the player's
  # control.
  defp part_pairs(s) do
    for %{paired_with: other} = o when other != nil <- s.battlefield,
        not Characteristics.paired?(s, o),
        reduce: s,
        do: (s -> State.update_permanent(s, o.id, &%{&1 | paired_with: nil}))
  end

  # 704.5y: of several Roles a player controls on one permanent, all but the newest go to the
  # graveyard.
  defp extra_roles(s) do
    extra =
      s.battlefield
      |> Enum.filter(&(:role in &1.card.subtypes and &1.attached_to != nil))
      |> Enum.group_by(&{&1.controller, &1.attached_to})
      |> Enum.flat_map(fn {_, roles} -> roles |> Enum.sort_by(& &1.id, :desc) |> tl() end)

    {extra, Enum.reduce(extra, s, &(&2 |> State.leave_battlefield(&1, :graveyard) |> elem(1)))}
  end

  # 506.4: an attacking or blocking creature that stops being a creature is removed from combat.
  defp no_creatures_in_combat(%{attackers: []} = s), do: s

  defp no_creatures_in_combat(s) do
    for id <- s.attackers ++ Enum.map(s.blocks, &elem(&1, 0)),
        is_integer(id),
        o = State.permanent(s, id),
        not Characteristics.creature?(s, o),
        reduce: s,
        do: (s -> State.remove_from_combat(s, id))
  end

  # 704.5j: a player who controls two or more legendary permanents with the same name
  # chooses one, and the rest go to their owners' graveyards (`Doppelgang.Rules`): the first
  # such player and their permanents' ids, or nil.
  defp legend_rule(s) do
    legends =
      for o <- s.battlefield,
          :legendary in Characteristics.supertypes(s, o),
          State.legend_rule?(s, o),
          do: o

    if length(legends) > 1 do
      legends
      |> Enum.group_by(&{&1.controller, Characteristics.name(s, &1)}, & &1.id)
      |> Enum.find_value(fn
        {{p, _}, [_, _ | _] = ids} -> {p, ids}
        _ -> nil
      end)
    end
  end

  # 704.5i: a planeswalker with 0 loyalty goes to its owner's graveyard (not destroyed), unless
  # something lets it stay (`:zero_loyalty_stays`).
  defp zero_loyalty(s) do
    gone =
      for o <- s.battlefield,
          :planeswalker in o.card.types,
          Map.get(o.counters, :loyalty, 0) == 0,
          :planeswalker in Characteristics.types(s, o),
          not Characteristics.has?(s, o, :zero_loyalty_stays),
          do: o

    {gone, Enum.reduce(gone, s, &(&2 |> State.leave_battlefield(&1, :graveyard) |> elem(1)))}
  end

  # 704.5k: of two or more world permanents, all but the one that has been one for the shortest time
  # go (all of them, if none has).
  defp world_rule(s) do
    case for o <- s.battlefield, :world in o.card.supertypes, do: o do
      [_, _ | _] = worlds ->
        newest = worlds |> Enum.map(& &1.entered_moment) |> Enum.max()
        stay = for o <- worlds, o.entered_moment == newest, do: o
        gone = if match?([_], stay), do: worlds -- stay, else: worlds
        {gone, Enum.reduce(gone, s, &(&2 |> State.leave_battlefield(&1, :graveyard) |> elem(1)))}

      _ ->
        {[], s}
    end
  end

  # 704.5v: a battle with 0 defense that isn't the source of an ability that has triggered but
  # not yet left the stack (a Siege's, 310.11b) goes to its owner's graveyard.
  defp zero_defense(s) do
    gone =
      for o <- s.battlefield,
          :battle in o.card.types,
          Map.get(o.counters, :defense, 0) == 0,
          :battle in Characteristics.types(s, o),
          s.event_count == s.trigger_mark and s.triggered == [],
          not Enum.any?(s.stack, &(&1.ability != nil and &1.ability.source == o.id)),
          do: o

    {gone, Enum.reduce(gone, s, &(&2 |> State.leave_battlefield(&1, :graveyard) |> elem(1)))}
  end

  # 704.5t, 309.6-7: a player in the last room of a dungeon has completed it once no room ability of it that
  # has triggered is still to leave the stack.
  defp complete_dungeons(s) do
    done =
      for p <- s.order,
          room = State.player(s, p).dungeon,
          Doppelgang.Dungeon.last?(room),
          s.event_count == s.trigger_mark and s.triggered == [],
          not Enum.any?(
            s.stack,
            &(&1.ability != nil and &1.controller == p and
                &1.card.name == Doppelgang.Dungeon.name(room))
          ),
          do: p

    {done, Enum.reduce(done, s, &State.complete_dungeon(&2, &1))}
  end

  # 714.4: a Saga with chapter abilities and as many lore counters as the last's number, that isn't the
  # source of a chapter ability that has triggered but not yet left the stack, is
  # sacrificed. (Not while abilities that may have triggered wait to be put on the stack.)
  defp finish_sagas(s) do
    done =
      for o <- s.battlefield,
          :saga in o.card.subtypes,
          :saga in Characteristics.subtypes(s, o),
          final = final_chapter(Characteristics.triggers(s, o)),
          final > 0 and Map.get(o.counters, :lore, 0) >= final,
          s.event_count == s.trigger_mark and s.triggered == [],
          not Enum.any?(s.stack, &(&1.ability != nil and &1.ability.source == o.id)),
          do: o

    {done, Enum.reduce(done, s, &State.sacrifice(&2, &1.controller, &1))}
  end

  defp final_chapter(triggers),
    do: for(%{when: {:chapter, n}} <- triggers, reduce: 0, do: (m -> max(m, n)))

  # 704.5m: an Aura attached to nothing, or to something it couldn't enchant, goes to its
  # owner's graveyard. 704.5n: an Equipment attached to something that isn't a creature
  # becomes unattached and stays on the battlefield, and 704.5p: so does what's attached and
  # is no Aura or Equipment (any more).
  defp detach(s) do
    wrong =
      for o <- s.battlefield,
          o.attached_to != nil or :aura in o.card.subtypes,
          not attached_legally?(s, o),
          do: o

    s =
      Enum.reduce(wrong, s, fn o, s ->
        cond do
          # 702.103f: an unattached bestowed Aura becomes the enchantment creature again.
          o.card.bestowed ->
            State.update_permanent(
              s,
              o.id,
              &%{&1 | card: Card.as_it_was(o.card), attached_to: nil}
            )

          true ->
            detach_wrong(s, o)
        end
      end)

    {wrong, s}
  end

  defp detach_wrong(s, o) do
    if :aura in o.card.subtypes,
      do: s |> State.leave_battlefield(o, :graveyard) |> elem(1),
      else: State.set_attached(s, o.id, nil)
  end

  # 303.4: an Aura on a card in a graveyard, while it's there and one the Aura can enchant.
  defp attached_legally?(s, %{attached_to: {:card, _} = card} = o),
    do: card in State.enchantable(s, o.card, o.controller)

  # An Aura on a player is attached as long as the player is in the game.
  defp attached_legally?(s, %{attached_to: {:player, p}} = o),
    do:
      :aura in o.card.subtypes and p in s.order and not State.player(s, p).lost and
        not State.protected_player?(s, p, o.controller)

  defp attached_legally?(s, o) do
    host = o.attached_to && State.permanent(s, o.attached_to)

    cond do
      host == nil ->
        false

      :aura in o.card.subtypes ->
        Target.matches?(s, host, o.card.enchant, o.controller, o.id) and
          not removed?(s, host, o)

      # 301.5c: an Equipment that's also a creature can't be attached to one (with reconfigure
      # it isn't a creature while it is).
      true ->
        :equipment in Characteristics.subtypes(s, o) and
          Characteristics.creature?(s, host) and not Characteristics.creature?(s, o) and
          not removed?(s, host, o)
    end
  end

  # 702.16d-e: by its host's protection from it, unless what gives that says it doesn't remove it
  # (`Card.stays_attached`).
  defp removed?(s, host, o) do
    keeps? = fn a ->
      case a.card.stays_attached do
        nil -> false
        :self -> a.id == o.id
        :auras -> :aura in o.card.subtypes
        :yours -> a.controller == o.controller
      end
    end

    Characteristics.protected_from?(s, host, o) and
      case Enum.split_with(Characteristics.static_sources(s), keeps?) do
        {[], _} -> true
        {_, others} -> Characteristics.protected_from?(%{s | statics: others}, host, o)
      end
  end

  # 704.5q: a permanent with both +1/+1 and -1/-1 counters on it loses N of each, N the
  # smaller number. (It can't change toughness, so nothing else needs checking again.)
  defp annihilate_counters(s) do
    if Enum.any?(s.battlefield, &match?(%{counters: %{p1p1: _, m1m1: _}}, &1)) do
      battlefield =
        for o <- s.battlefield do
          case o.counters do
            %{p1p1: a, m1m1: b} ->
              n = min(a, b)
              counters = %{o.counters | p1p1: a - n, m1m1: b - n}
              %{o | counters: :maps.filter(fn _, v -> v > 0 end, counters)}

            _ ->
              o
          end
        end

      State.put_battlefield(s, battlefield)
    else
      s
    end
  end

  # 704.5d: a token in a zone other than the battlefield ceases to exist.
  defp remove_tokens(s) do
    Enum.reduce(s.order, s, fn p, s ->
      player = State.player(s, p)

      if Enum.any?([player.hand, player.graveyard, player.exile, player.library], fn zone ->
           Enum.any?(zone, & &1.token)
         end) do
        State.update_player(s, p, fn player ->
          %{
            player
            | hand: Enum.reject(player.hand, & &1.token),
              graveyard: Enum.reject(player.graveyard, & &1.token),
              exile: Enum.reject(player.exile, & &1.token),
              library: Enum.reject(player.library, & &1.token)
          }
        end)
      else
        s
      end
    end)
  end

  # 704.5f: a creature with toughness 0 or less goes to its owner's graveyard. 704.5g: one
  # with damage marked on it at least equal to its toughness is destroyed, and 704.5h: so is
  # one dealt damage by a source with deathtouch. 702.12b: indestructible ones aren't destroyed.
  defp destroy_creatures(s) do
    dying = for o <- Characteristics.creatures(s), dies?(s, o), do: o

    # 704.5f isn't destruction, so regeneration can't replace it.
    s =
      Enum.reduce(dying, s, fn o, s ->
        if Characteristics.toughness(s, o) <= 0,
          do: s |> State.leave_battlefield(o, :graveyard) |> elem(1),
          else: State.destroy(s, o)
      end)

    {dying, s}
  end

  defp dies?(s, o) do
    toughness = Characteristics.toughness(s, o)

    toughness <= 0 or
      ((o.damage >= toughness or o.deathtouched) and
         not Characteristics.has?(s, o, :indestructible))
  end

  @doc """
  702.131c: a player controlling a permanent with ascend and ten or more permanents has the
  city's blessing for the rest of the game.
  """
  def ascend(s) do
    s = storied(s)

    Enum.reduce(s.battlefield, s, fn o, s ->
      if :ascend in o.card.keywords and not State.player(s, o.controller).blessing and
           Enum.count(s.battlefield, &(&1.controller == o.controller)) >= 10,
         do: State.update_player(s, o.controller, &%{&1 | blessing: true}),
         else: s
    end)
  end

  @doc "702.131: the city's blessing for a player with ten or more permanents."
  def blessed(s, p) do
    if Enum.count(s.battlefield, &(&1.controller == p)) >= 10,
      do: State.update_player(s, p, &%{&1 | blessing: true}),
      else: s
  end

  # Storied, in the same way: three or more artifacts, legendaries, and/or Sagas.
  defp storied(s) do
    for o <- s.battlefield,
        :storied in o.card.keywords,
        p = o.controller,
        :enduring_story not in State.player(s, p).has,
        told =
          Enum.count(s.battlefield, fn q ->
            q.controller == p and
              (:artifact in Characteristics.types(s, q) or
                 :legendary in Characteristics.supertypes(s, q) or
                 :saga in Characteristics.subtypes(s, q))
          end),
        told >= 3,
        reduce: s do
      s -> State.update_player(s, p, &%{&1 | has: Enum.uniq([:enduring_story | &1.has])})
    end
  end

  # 702.179a: "Start your engines!": a player with no speed who controls a permanent with it
  # has speed 1. 702.179c (taken as done at once rather than as a triggered ability):
  # "whenever one or more opponents lose life during your turn, if your speed is less than
  # 4, your speed increases by 1. This ability triggers only once each turn."
  defp speed(s) do
    s =
      Enum.reduce(s.battlefield, s, fn o, s ->
        if :start_your_engines in o.card.keywords and State.player(s, o.controller).speed == nil,
          do: State.update_player(s, o.controller, &%{&1 | speed: 1}),
          else: s
      end)

    active = State.player(s, s.active)

    if active.speed in 1..3 and active.speed_turn != s.turn and
         State.opponent_lost_life?(s, s.active),
       do: State.update_player(s, s.active, &%{&1 | speed: &1.speed + 1, speed_turn: s.turn}),
       else: s
  end

  # 704.5a: a player with 0 or less life loses. 704.5b: a player who drew from an empty
  # library since the last check loses. 104.4a: if all players lose at once, it's a draw.
  # 104.2b: an effect said a player wins the game.
  defp check_players(s) do
    case Enum.find(s.order, &State.player(s, &1).won) do
      nil -> check_losers(s)
      winner -> won(s, winner)
    end
  end

  defp won(s, winner, reason \\ :effect) do
    losers = for p <- s.order, p != winner, do: {p, reason}
    s = Enum.reduce(losers, s, fn {p, reason}, s -> State.event(s, {:loses, p, reason}) end)
    %{s | priority: nil, result: %{winner: winner, losers: Map.new(losers), turn: s.turn}}
  end

  defp check_losers(s) do
    losers =
      for p <- s.order,
          player = State.player(s, p),
          (player.life <= 0 and not State.player_has?(s, p, :lives_at_zero)) or
            player.drew_from_empty or player.lost or player.poison >= 10,
          not State.player_has?(s, p, :cant_lose),
          do: {p, loss(player)}

    lost = Enum.map(losers, &elem(&1, 0))

    winner =
      case s.order -- lost do
        [winner] when lost != [] -> winner
        _ -> nil
      end

    cond do
      losers == [] ->
        checked(s)

      # 104.2a: a player who can't win doesn't, so the game goes on until the effect ends.
      winner != nil and State.cant_win?(s, winner) ->
        checked(s)

      true ->
        s = Enum.reduce(losers, s, fn {p, reason}, s -> State.event(s, {:loses, p, reason}) end)
        result = %{winner: winner, losers: Map.new(losers), turn: s.turn}
        %{s | priority: nil, result: result}
    end
  end

  # 704.5b, 104.3e: drawing from an empty library, or an effect saying they lose, counts at this
  # check only: a player it didn't make lose (they can't) doesn't lose for it later.
  defp checked(s) do
    Enum.reduce(s.order, s, fn p, s ->
      player = State.player(s, p)

      if player.drew_from_empty or player.lost,
        do: State.update_player(s, p, &%{&1 | drew_from_empty: false, lost: false}),
        else: s
    end)
  end

  defp loss(%{life: life}) when life <= 0, do: :life
  defp loss(%{drew_from_empty: true}), do: :drew_from_empty_library
  # 704.5c.
  defp loss(%{poison: n}) when n >= 10, do: :poison
  defp loss(_player), do: :effect

  # "Until the end of your next turn."
  defp lasting?(s, %{until: {:end_of_turn, turn}}), do: s.turn < turn
  defp lasting?(_s, %{until: {:next_turn, _}}), do: true
  # Until it's skipped.
  defp lasting?(_s, %{skips: _}), do: true
  # Until the turn whose combat phases they are is over.
  defp lasting?(s, %{skip_combat_of: p, since: turn}), do: not (s.active == p and s.turn > turn)
  # Until a permanent leaves the battlefield (it ends as it does, `State`).
  defp lasting?(_s, %{until: {kind, _}}) when kind in [:while_tapped, :while_attached], do: true
  defp lasting?(_s, %{until: {:leaves, _}}), do: true

  defp lasting?(s, %{until: {:while_counter, _}, object: id}), do: State.permanent(s, id) != nil
  # Until a card is cast from exile (`State.move/7`).
  defp lasting?(s, %{until: {:cast_from_exile, _}, object: id}), do: State.permanent(s, id) != nil
  # 114.4: an emblem's abilities, for the rest of the game.
  defp lasting?(_s, %{until: :game}), do: true
  # 400.7: one on a permanent that has left the battlefield is over.
  defp lasting?(s, %{until: :indefinite, object: id}), do: State.permanent(s, id) != nil
  # 603.7b: a delayed triggered ability with no stated duration waits until it triggers
  # (`until: :triggered`); one waiting for something to happen to a permanent that's gone
  # never will.
  defp lasting?(s, %{delayed: %{when: {_, :self, _}}, until: :triggered, source: id}),
    do: State.permanent(s, id) != nil

  defp lasting?(_s, %{until: :triggered}), do: true
  defp lasting?(_s, _effect), do: false
end
