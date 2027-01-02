defmodule Doppelgang.State do
  @moduledoc """
  The whole game as data: every zone, the turn and step, who has priority,
  and any decision outside priority that is waiting on a player. The
  functions here are the zone moves the rules modules share.

  `pending` holds a non-priority decision:

    * `{:play_or_draw, player}`
    * `{:companion, [players still to choose]}`: which companion to reveal, if any (103.2b)
    * `{:mulligan, [players still to declare this round], [players who mulliganed]}`
    * `{:bottom, player, cards_left, continuation}`
    * `{:discard, player}`
    * `{:casting, player, spell_id, targets_left, cost_left}` (see `Doppelgang.Casting`)
    * `{:resolving, spell_id, choice, effects_left}`: a spell waiting on a
      choice while it resolves (see `Doppelgang.Resolution`)
    * `{:trigger_targets, player, ability_id, targets_left, then}`: targets
      for a triggered ability being put on the stack, `{:trigger_modes, player,
      ability_id, options, then}`: a modal one's mode (700.2), `{:trigger_divide,
      player, ability_id, amount_left, target_indices_left, then}`: how it divides
      among its targets (601.2d), `{:order_triggers,
      player, waiting, then}`: which goes on next (see `Doppelgang.Triggers`)
    * `{:declare_attackers, player, declared}`, `{:declare_blockers, player, blocks}`
      and `{:assign_combat_damage, player, attackers_left, assignments}`
      (see `Doppelgang.Combat`)

  `stack` lists the top object first. `attackers` are the attacking
  creatures' ids, and `attack_targets` the planeswalker each that attacks
  one attacks (506.3; the others attack the defending player); `blocks` lists `{blocker_id, attacker_id}` as declared, so
  an attacker stays blocked even if its blockers leave (509.1h).
  `first_strikers` are the creatures in combat that had first strike or
  double strike as the first-strike combat damage step began (510.4).
  `monarch` is the player who is the monarch (724), if anyone is; `initiative` the one who has the
  initiative (725).
  `day_night` is `:day` or `:night` once it has become either (731, `Doppelgang.DayNight`).
  `resume` is `{spell_id, effects}` while a card is being cast as part of a resolving spell or
  ability with more to do after it (`Doppelgang.Resolution.resume/1`).
  `extra_main_combats` is how many combat phases, each with a main phase after it, follow this
  main phase (`main_after` and `resuming`: the step that comes after such a main phase);
  `extra_combats` is how many additional combat phases follow this one
  (500.8: "after this phase, there is an additional combat phase");
  `extra_turns` lists the players who will take an extra turn, the next one first (500.7);
  `normal_turn` is the player whose turn was last taken in the regular turn order.
  `extra_end_steps` how many more end steps follow this one (500.8).
  `seen` is what an effect showed one player of a hidden zone, `%{player => [{owner,
  zone, card_name}]}`, newest first (what a revealed hand held is in `events`).

  `exiled_by` links a permanent to the cards its abilities exiled (607.2a),
  `%{source_id => %{cards: [{owner, id}], until: until}}`, so "return the
  exiled card" finds them, and cards exiled "until this leaves the
  battlefield" (`until: true`) come back when it does (610.3), those exiled until something
  else happens (`until: {:event, whens, player}`, as `Doppelgang.Triggers.happened/5` sees
  it) when that does.

  `activated` lists the `{permanent_id, ability_index}` of activated
  abilities activated this turn, for "activate only once each turn", and
  `{:triggered, permanent_id, trigger}` of abilities that "trigger only once
  each turn" and have;
  `exhausted` lists `{permanent_id, line}` of exhaust abilities ever activated
  (702.177a: each only once, until the permanent becomes a new object, 400.7).

  `effects` are continuous effects from resolved spells and abilities
  (611.2), each `%{object: id, power: n, toughness: n, keywords: [...],
  timestamp: n}`. They end in the cleanup step (514.2), except those with
  `until: {:next_turn, player}` ("until your next turn"), which end as that
  player's turn begins, those with `until: :indefinite` (no duration,
  611.2a: "that token gains haste"), which last as long as the object, and
  provoke's `must_block`, which ends with the combat.

  `last_known` keeps each permanent that left the battlefield this turn as
  it last existed there, by its id (608.2h, 603.10a: "if it had counters on
  it"): `%{object: object, triggers: its triggered abilities, attached:
  [objects attached to it], zone: zone, id: new_id, moment: n, attacking: whether it was
  attacking,
  power_toughness: {p, t} (nil if it wasn't a creature)}`, with where it
  went and its id there; it's emptied as each turn begins.

  `moment` counts the moments things happen at: it goes up with each action
  a player takes, each pass of state-based actions (704.3: all at once) and
  each instruction of a resolving spell or ability. Permanents that left the
  battlefield at the same moment left simultaneously, and look back in time
  to see each other leave (603.10a).

  `minimum_deck` is the least a deck may have (100.2: 40 cards in limited), which a companion's
  condition may ask about.
  `spending_on` is the spell whose cost is being worked out or paid, if any: mana that may
  be spent only on certain spells (`Doppelgang.Mana`) is only offered for one that fits.
  `hiding` is who may look at what the spell or ability resolving exiles face down (406.3): a
  list of players, or `:owner`; nil when it exiles face up (`face_down/3`).
  `miracle` is `{player, card_id}`, a card with miracle just drawn that its player may reveal.
  `events` is newest first; `Doppelgang.events/1` gives them in order.
  `event_count` counts them, and `trigger_mark` is how many had been
  checked for triggered abilities; `triggered` holds the abilities that
  have triggered and wait to be put on the stack (see
  `Doppelgang.Triggers`).
  """

  alias Doppelgang.{Card, Characteristics, Companion, Copy, Draws, Object, Player}

  defstruct players: %{},
            order: [],
            battlefield: [],
            layered: true,
            abilities_taken: true,
            types_changed: true,
            speaking: nil,
            statics: nil,
            moment: 0,
            most_turns: 120,
            stack: [],
            attackers: [],
            attack_targets: %{},
            blocks: [],
            first_strikers: [],
            effects: [],
            turn: 0,
            active: nil,
            step: nil,
            priority: nil,
            passed: MapSet.new(),
            pending: nil,
            result: nil,
            rng: nil,
            next_id: 1,
            events: [],
            event_count: 0,
            trigger_mark: 0,
            triggered: [],
            monarch: nil,
            initiative: nil,
            day_night: nil,
            paint: [],
            exiled_by: %{},
            seen: %{},
            phased_out: [],
            extra_end_steps: 0,
            extra_turns: [],
            normal_turn: nil,
            last_known: %{},
            activated: [],
            exhausted: [],
            extra_combats: 0,
            extra_main_combats: 0,
            # How many combat phases follow the second main phase, then the end step (`:now` in them).
            late_combats: 0,
            main_after: nil,
            resuming: nil,
            resume: nil,
            spending_on: nil,
            # What may be tapped to pay the cost being worked out (`Doppelgang.Casting.helping/3`).
            helping: [],
            hiding: nil,
            miracle: nil,
            loop_resolutions: 0,
            loop_log: nil,
            loop_offer: nil,
            minimum_deck: 40,
            worths: %{},
            environment: nil,
            # 723.1: who controls a player, `%{player => {by, :turn | :combat}}`.
            controlled: %{},
            # Cards just discarded to the top of a library that may go to the graveyard instead
            # (`player_has: :discards_to_library_top`), `{player, id}` each.
            on_top_for_now: [],
            # Damage prevented that's dealt back once all that's dealt at once is
            # (`Doppelgang.Damage`), `{source, target, n}` each.
            dealt_back: [],
            # 500.8: how many upkeep steps follow this one, and how many beginning phases follow this
            # main phase; and the step that comes after such a phase.
            extra_upkeeps: 0,
            # Upkeep steps to come once this phase is over (500.8), and the step they come after.
            later_upkeeps: 0,
            upkeeps_after: nil,
            extra_beginnings: 0,
            after_beginning: nil,
            # What the tokens an effect creates are: `:ask`, `:plain` or `{:copies, permanent_id}`
            # (`Doppelgang.Resolution`), nil when nothing changes them.
            token_choice: nil,
            # Whether cards off the battlefield have types given them (`repaint/1`).
            retyped: false,
            # What turned out this turn to have no target it needs, by id: cards that can't be cast and
            # permanents whose abilities aren't offered (`Doppelgang.Casting.continue/5`).
            impossible: [],
            # Where the spell is cast from for which it's being worked out what it would cost.
            casting_from: nil,
            # 727 (`Doppelgang.Restart`): the turns before the game was last restarted, and, until its
            # first turn begins, the ability that did it with what it still has to do.
            began: 0,
            restarted: nil

  @type t :: %__MODULE__{}

  # What a card changed during a game no longer has as printed.
  @printed [:name, :types, :subtypes, :mana_cost, :power, :toughness, :colours] ++
             [:original, :was, :bestowed, :prototyped, :impended, :reconfigured, :retyped] ++
             [:mutating, :face_down, :whole]

  @doc """
  A state saved by an older engine, made current: every engine struct inside it (the state,
  its objects, cards, players) gets the fields added since, at their defaults.
  """
  def upgrade(%{__struct__: __MODULE__} = state), do: do_upgrade(state)
  def upgrade(%{} = state), do: do_upgrade(Map.put(state, :__struct__, __MODULE__))

  @doc """
  `state` with its cards read anew: a card keeps the rules as the engine read them when the state
  was saved, in terms today's engine may not know any more. For old positions looked at again,
  not for a game going on. A card that isn't as printed (changed in the game, a token) stays.
  """
  def reread(%Card{name: name} = card) do
    now = is_binary(name) and Card.card?(name) and Card.get(name)
    if now && Enum.all?(@printed, &(Map.get(card, &1) == Map.get(now, &1))), do: now, else: card
  end

  def reread(%{__struct__: _} = struct),
    do: struct |> Map.from_struct() |> Map.new(&reread_field/1) |> then(&struct(struct, &1))

  def reread(%{} = map), do: Map.new(map, &reread_field/1)
  def reread([head | tail]), do: [reread(head) | reread(tail)]

  def reread(tuple) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> Enum.map(&reread/1) |> List.to_tuple()

  def reread(other), do: other

  defp reread_field({k, v}), do: {k, reread(v)}

  defp do_upgrade(%{__struct__: module} = struct) do
    if engine_module?(module) do
      fields = for {k, v} <- Map.delete(struct, :__struct__), into: %{}, do: {k, do_upgrade(v)}
      struct(module, fields)
    else
      struct
    end
  end

  defp do_upgrade(%{} = map), do: Map.new(map, fn {k, v} -> {k, do_upgrade(v)} end)
  # Not `Enum.map/2`: the random number generator's state is an improper list.
  defp do_upgrade([head | tail]), do: [do_upgrade(head) | do_upgrade(tail)]

  defp do_upgrade(tuple) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> Enum.map(&do_upgrade/1) |> List.to_tuple()

  defp do_upgrade(other), do: other

  defp engine_module?(module) do
    Code.ensure_loaded?(module) and function_exported?(module, :__struct__, 0) and
      String.starts_with?(Atom.to_string(module), "Elixir.Doppelgang.")
  end

  @doc """
  Players with their decks as libraries in the given order, not yet shuffled, and the companion
  a deck carries (`Doppelgang.Companion`) in their sideboard.
  """
  def new(decks, rng) do
    {players, next_id} =
      decks
      |> Enum.with_index()
      |> Enum.map_reduce(1, fn {deck, p}, id ->
        starting = Companion.starting(deck)
        outside = List.wrap(Companion.chosen(deck))

        objects =
          for {name, i} <- Enum.with_index(starting ++ outside) do
            %Object{id: id + i, card: Card.get(name), owner: p, controller: p}
          end

        {library, sideboard} = Enum.split(objects, length(starting))
        {{p, %Player{id: p, library: library, sideboard: sideboard}}, id + length(objects)}
      end)

    %__MODULE__{
      players: Map.new(players),
      order: Enum.map(players, &elem(&1, 0)),
      next_id: next_id,
      most_turns: Doppelgang.Turn.most_turns(decks),
      rng: rng
    }
  end

  # A player's view of the game (`Doppelgang.View`) has the same `players`, so the bots'
  # look-ahead can read it too.
  def player(%{players: players}, p), do: Map.fetch!(players, p)

  def update_player(%__MODULE__{} = s, p, fun),
    do: %{s | players: Map.update!(s.players, p, fun)}

  @doc "The next player in turn order (117.3d)."
  def next_player(%__MODULE__{order: order}, p) do
    i = Enum.find_index(order, &(&1 == p))
    Enum.at(order, rem(i + 1, length(order)))
  end

  def event(%__MODULE__{hiding: seers} = s, {:exiled_card, owner, id} = event) when seers != nil,
    do:
      face_down(
        %{s | events: [event | s.events], event_count: s.event_count + 1},
        id,
        if(seers == :owner, do: [owner], else: seers)
      )

  def event(%__MODULE__{} = s, event) do
    %{s | events: [event | s.events], event_count: s.event_count + 1}
    |> end_exiles(event)
    |> end_effects(event)
    |> changes_sides(event)
    |> enters_attacking(event)
  end

  # 506.4: what another player controls now is removed from combat.
  defp changes_sides(s, {:control_from, from, to, id}) when from != to,
    do: remove_from_combat(s, id)

  defp changes_sides(s, _event), do: s

  # 614.1c: "The next time one or more enchantment creatures you control enter this turn": this
  # was the time, for everything that enters at this moment (`entering_counters/3`).
  defp end_effects(%{effects: [_ | _]} = s, {kind, _, _, id})
       when kind in [:enters, :put_onto_battlefield, :create_token] do
    entered = fn requirement, p ->
      case permanent(s, id) do
        nil -> false
        o -> Doppelgang.Target.matches?(s, o, requirement, p)
      end
    end

    if Enum.any?(s.effects, &is_map_key(&1, :next_enter_with)),
      do: %{
        s
        | effects:
            for e <- s.effects do
              case e do
                %{next_enter_with: {requirement, _}, entered: nil, player: p} ->
                  if entered.(requirement, p), do: %{e | entered: s.moment}, else: e

                _ ->
                  e
              end
            end
      },
      else: s
  end

  # 611.2b: "for as long as you control ~" ends as another player gains control of it.
  defp end_effects(%{effects: [_ | _]} = s, {:gain_control, p, id}) do
    over? =
      &match?(
        %{until: {kind, ^id}, controlled_by: q} when q != p and kind in [:leaves, :while_tapped],
        &1
      )

    end_those(s, over?)
  end

  # "For as long as ~ remains tapped."
  defp end_effects(%{effects: [_ | _]} = s, {:becomes_untapped, id}) do
    end_those(s, &match?(%{until: {:while_tapped, ^id}}, &1))
  end

  # "For as long as it has a flood counter on it."
  defp end_effects(%{effects: [_ | _]} = s, {:remove_counters, id, kind, _}) do
    left = with %{counters: counters} <- permanent(s, id), do: Map.get(counters, kind, 0)
    over? = &match?(%{object: ^id, until: {:while_counter, ^kind}}, &1)

    if left == 0 and Enum.any?(s.effects, over?),
      do: %{s | effects: Enum.reject(s.effects, over?)},
      else: s
  end

  defp end_effects(s, _event), do: s

  # (Control one of them took goes back.)
  defp end_those(s, over?) do
    case Enum.split_with(s.effects, over?) do
      {[], _} ->
        s

      {ended, left} ->
        ended
        |> Enum.filter(&is_map_key(&1, :control))
        |> Enum.reduce(%{s | effects: left}, &give_back(&2, &1))
    end
  end

  # 614.1c, 508.4: "If a creature you control would enter while you control an attacking creature,
  # instead it enters tapped and attacking." (`player_has: :enters_attacking`): the player, or a
  # planeswalker or battle its controller chooses if there is one (`enters_choices`).
  defp enters_attacking(%{attackers: [_ | _]} = s, {kind, _, _, id})
       when kind in [:enters, :put_onto_battlefield, :create_token] do
    with %{controller: p} = o <- permanent(s, id),
         true <- id not in s.attackers and p == s.active,
         true <- player_has?(s, p, :enters_attacking) and Characteristics.creature?(s, o),
         true <- Enum.any?(s.attackers, &match?(%{controller: ^p}, permanent(s, &1))) do
      defender = next_player(s, p)

      other? =
        Doppelgang.Combat.planeswalkers(s, defender) ++ Doppelgang.Combat.battles(s, defender) !=
          []

      choice = if other?, do: [:attacked], else: []

      update_permanent(
        %{s | attackers: s.attackers ++ [id]},
        id,
        &%{&1 | tapped: true, enters_choices: &1.enters_choices ++ choice}
      )
    else
      _ -> s
    end
  end

  defp enters_attacking(s, _event), do: s

  @doc "Whether `p` plays with their hand revealed this turn."
  def hand_revealed?(s, p),
    do:
      Enum.any?(s.effects, &match?(%{hand_revealed: ^p}, &1)) or
        player_has?(s, p, :hand_revealed)

  @doc "701.9b: `n` cards of `p`'s hand, at random."
  def discard_random(s, p, n) do
    {keyed, rng} =
      Enum.map_reduce(hand(s, p), s.rng, fn o, rng ->
        {key, rng} = :rand.uniform_s(rng)
        {{key, o.id}, rng}
      end)

    for {_, id} <- keyed |> Enum.sort() |> Enum.take(n), reduce: %{s | rng: rng} do
      s -> s |> discard(p, id) |> elem(1)
    end
  end

  @doc "What `p` learns by looking at `q`'s hand (`seen`): nobody else does."
  def look_at_hand(s, p, q) do
    cards = for o <- hand(s, q), do: {q, :hand, o.card.name}
    seen = Map.update(s.seen, p, cards, &(cards ++ &1))
    event(%{s | seen: seen}, {:look, p, q, :hand})
  end

  @unseen "a face-down card"

  @doc """
  406.3: the card `id`, just exiled, is face down: only `seers` know what it is
  (`Doppelgang.View`), and the log of its exile doesn't say.
  """
  def face_down(s, id, seers) do
    name = Enum.find_value(s.order, &exiled_name(s, &1, id))

    # What told of it: the last few events.
    {told, earlier} = Enum.split(s.events, 4)

    told =
      for event <- told do
        if Enum.member?(
             [:to_exile, :exile_top, :search_to_exile, :exile_from_hand],
             elem(event, 0)
           ),
           do: put_unseen(event, name),
           else: event
      end

    update_card(%{s | events: told ++ earlier}, id, &%{&1 | seers: seers})
  end

  defp exiled_name(s, p, id),
    do: with(%{card: card} <- Enum.find(player(s, p).exile, &(&1.id == id)), do: card.name)

  defp put_unseen(event, name),
    do:
      event
      |> Tuple.to_list()
      |> Enum.map(&if(&1 == name, do: @unseen, else: &1))
      |> List.to_tuple()

  # 610.3: "exile ... until an opponent becomes the monarch": as that happens, what was
  # exiled comes back at once.
  defp end_exiles(%{exiled_by: exiled_by} = s, _event) when exiled_by == %{}, do: s

  defp end_exiles(%{exiled_by: exiled_by} = s, event) do
    for {source, %{until: {:event, whens, p}}} <- exiled_by,
        Doppelgang.Triggers.happened(s, whens, p, nil, [event]) > 0,
        reduce: s,
        do: (s -> return_exiled(s, source, true))
  end

  @doc "How many cards of those types (or `:any`) are in `players`' graveyards."
  def graveyard_count(s, players, types) do
    for p <- players,
        o <- player(s, p).graveyard,
        types == :any or Enum.any?(types, &(&1 in o.card.types)),
        reduce: 0,
        do: (n -> n + 1)
  end

  @doc "The cards of `types` (or `:any`) `player` owns in exile and in their graveyard."
  def exile_and_graveyard_count(s, player, types) do
    %{exile: exile, graveyard: graveyard} = player(s, player)
    count_owned(exile ++ graveyard, player, types)
  end

  @doc "How many cards of `types` (`:any`: whatever they are) `player` owns in exile."
  def exile_count(s, player, types), do: count_owned(player(s, player).exile, player, types)

  defp count_owned(cards, player, types) do
    Enum.count(cards, fn o ->
      o.owner == player and (types == :any or Enum.any?(types, &(&1 in o.card.types)))
    end)
  end

  @doc "205.2a: how many card types there are among the cards in `players`' graveyards."
  def graveyard_card_types(s, players),
    do: players |> Enum.flat_map(&player(s, &1).graveyard) |> Card.types_among()

  @doc "119.3: the life `player` gained this turn."
  def life_gained(s, player),
    do: for({:gain_life, ^player, n} <- this_turn(s), reduce: 0, do: (total -> total + n))

  @doc "The life `player` lost this turn: from damage, paying it or losing it."
  def life_lost(s, player) do
    for event <- this_turn(s), reduce: 0 do
      total ->
        case event do
          {kind, ^player, n} when kind in [:lose_life, :pay_life, :more_life_lost] -> total + n
          {kind, _, {:player, ^player}, n} when kind in [:damage, :combat_damage] -> total + n
          _ -> total
        end
    end
  end

  @doc "The events of the current turn, newest first (for \"this turn\" conditions)."
  def this_turn(%{events: events}), do: Enum.take_while(events, &(not match?({:turn, _, _}, &1)))

  @doc "The events of the current game, newest first: those since it was last restarted (727), if it was."
  def this_game(%{began: began, events: events}) when began > 0,
    do: Enum.take_while(events, &(not match?({:restart, _}, &1)))

  def this_game(%{events: events}), do: events

  @doc """
  701.9a: `p` discards card `id` from their hand: to their graveyard, or
  with madness (702.35a) into exile, where its madness ability triggers
  (`{:madness, p, name, exiled_id}`). Returns `{card, state}`.
  """
  def discard(s, p, id) do
    madness? = Enum.find(hand(s, p), &(&1.id == id)).card.madness != nil
    {object, s} = move(s, p, :hand, id, if(madness?, do: :exile, else: :graveyard))
    s = event(s, {:discard, p, object.card.name, object.id})
    s = if madness?, do: event(s, {:madness, p, object.card.name, object.id}), else: s
    {object, s}
  end

  @doc "The zone a card in `p`'s hand goes to when it's discarded."
  def discarded_to(s, p, object) do
    if object.card.madness != nil,
      do: :exile,
      else:
        s |> instead_of_graveyard(p, object, redirected_zone(object.card, :graveyard)) |> elem(0)
  end

  @doc "Discards the whole hand of `p` (as a cost)."
  def discard_hand(s, p),
    do: Enum.reduce(hand(s, p), s, fn card, s -> s |> discard(p, card.id) |> elem(1) end)

  @doc "701.43a: the permanent is exerted: it won't untap during its controller's next untap step."
  def exert(s, id),
    do: s |> update_permanent(id, &%{&1 | skip_untap: true}) |> event({:exert, id})

  @doc "Whether player `p` has `flag` (`Doppelgang.Card` `player_has`) from a permanent they control (113.6)."
  def player_has?(s, p, flag),
    do:
      flag in player(s, p).has or
        Enum.any?(s.effects, &match?(%{player_flag: ^flag, player: ^p}, &1)) or
        Enum.any?(
          Characteristics.saying(s, :player_has),
          &({:everyone, flag} in &1.card.player_has or
              ({:opponents, flag} in &1.card.player_has and &1.controller != p) or
              p == has_by(s, &1, flag))
        )

  @doc "309.7: a player completes the dungeon they're in, which leaves the game."
  def complete_dungeon(s, p) do
    s
    |> update_player(p, &%{&1 | dungeon: nil, dungeons_completed: &1.dungeons_completed + 1})
    |> event({:completed_dungeon, p})
  end

  @doc """
  704.5j: whether the "legend rule" applies to a permanent: not if its controller has it that it
  doesn't, to any of theirs or to such as this.
  """
  def legend_rule?(s, o) do
    not player_has?(s, o.controller, :no_legend_rule) and
      not Enum.any?(Characteristics.saying(s, :player_has), fn by ->
        by.controller == o.controller and
          Enum.any?(by.card.player_has, fn
            {:no_legend_rule, requirement} ->
              Doppelgang.Target.matches?(s, o, requirement, by.controller, by.id)

            _ ->
              false
          end)
      end)
  end

  @doc """
  701.23, 723.1: the opponent of `p` who has them exile what they find as they search their library, and
  may play it (`Card.player_has` `:takes_what_is_found`), or who controls them meanwhile
  (`:controls_searches`).
  """
  def searching_for(s, p, flag \\ :takes_what_is_found),
    do:
      Enum.find_value(Characteristics.saying(s, :player_has), fn by ->
        if by.controller != p and flag in by.card.player_has, do: by.controller
      end)

  @doc "How many of `p`'s permanents say that they have this (`player_has?/3`)."
  def count_player_has(s, p, flag),
    do: Enum.count(Characteristics.saying(s, :player_has), &(p == has_by(s, &1, flag)))

  @doc "702.16j: whether player `p` has protection from everything (an effect's, for a while)."
  def protected_player?(s, p),
    do: Enum.any?(s.effects, &match?(%{player_protection: :everything, player: ^p}, &1))

  @doc """
  702.16b-e: whether player `p` has protection from what player `by` controls: from everything,
  or "from each of your opponents" (a permanent's, `player_has: :protection_from_opponents`).
  """
  def protected_player?(s, p, by),
    do:
      protected_player?(s, p) or
        (by != nil and by != p and player_has?(s, p, :protection_from_opponents))

  @doc "104.2a: whether `p` can't win, as a permanent an opponent controls says their opponents can't."
  def cant_win?(s, p),
    do:
      Enum.any?(
        Characteristics.saying(s, :player_has),
        &(has_by(s, &1, :opponents_cant_win) not in [nil, p])
      ) or
        Enum.any?(s.effects, fn
          %{player_flag: :opponents_cant_win, player: q} -> q != p
          _ -> false
        end)

  @doc """
  Who has this by what a permanent says: its controller, or that of what it's attached to, which
  it gives the ability (`{:host, flag}`); nil if nobody.
  """
  def has_by(s, o, flag) do
    cond do
      flag in o.card.player_has ->
        o.controller

      {:host, flag} in o.card.player_has ->
        # (An Aura on a player: that player.)
        case o.attached_to do
          {:player, p} -> p
          id -> with %{controller: p} <- permanent(s, id), do: p
        end

      # Only while something holds.
      true ->
        Enum.find_value(o.card.player_has, fn
          {:if, condition, ^flag} ->
            if Doppelgang.Condition.holds?(s, condition, o.controller, o), do: o.controller

          _ ->
            nil
        end)
    end
  end

  @doc "119.4, 119.8: whether `p` can pay `n` life: they have it, and their life total can change."
  def can_pay_life?(_s, _p, n) when n <= 0, do: true

  def can_pay_life?(s, p, n) do
    # (Or that many cards from the library, as `Doppelgang.Events` pays it then.)
    (player(s, p).life >= n and not player_has?(s, p, :life_locked)) or
      (player_has?(s, p, :pays_life_with_library) and length(player(s, p).library) >= n)
  end

  @doc "The players `p` may attack: the other players in the game."
  def defenders(s, p), do: Enum.reject(s.order, &(&1 == p or player(s, &1).lost))

  @doc "Whether an opponent of `p` lost life this turn (from damage, paying it or losing it)."
  def opponent_lost_life?(s, p), do: Enum.any?(s.order, &(&1 != p and lost_life?(s, &1)))

  @doc "Whether `p` lost life this turn (from damage, paying it or losing it)."
  def lost_life?(s, p) do
    s
    |> this_turn()
    |> Enum.any?(fn
      {kind, ^p, n} when kind in [:lose_life, :pay_life] -> n > 0
      {kind, _, {:player, ^p}, n} when kind in [:damage, :combat_damage] -> n > 0
      _ -> false
    end)
  end

  def hand(s, p) do
    hand = player(s, p).hand
    if Enum.any?(hand, & &1.token), do: Enum.reject(hand, & &1.token), else: hand
  end

  def permanent(s, id), do: Enum.find(s.battlefield, &(&1.id == id))

  @doc """
  701.26a: taps a permanent. One that was untapped "becomes tapped"
  (`{:becomes_tapped, id}`, for "when enchanted creature becomes tapped").
  """
  def tap(s, id) do
    case permanent(s, id) do
      %{tapped: false} ->
        s |> update_permanent(id, &%{&1 | tapped: true}) |> event({:becomes_tapped, id})

      _ ->
        s
    end
  end

  def update_permanent(s, id, fun) do
    case permanent(s, id) do
      nil ->
        s

      old ->
        new = fun.(old)
        put = &replaced(&1, id, new)

        # With the same card (tapped, damaged, ...) what `put_battlefield/2` keeps stays as it is.
        if is_list(s.statics) and new.card == old.card,
          do: repaint(%{s | battlefield: put.(s.battlefield), statics: put.(s.statics)}),
          else: put_battlefield(s, put.(s.battlefield))
    end
  end

  # The permanents with `new` in the place of the one with this id, if it's among them.
  defp replaced([%{id: id} | rest], id, new), do: [new | rest]
  defp replaced([o | rest], id, new), do: [o | replaced(rest, id, new)]
  defp replaced([], _id, _new), do: []

  @doc """
  The game as it would be without these permanents: only taken away, for working out what could
  be paid without them.
  """
  def without(s, ids) do
    gone = &Enum.reject(&1, fn o -> o.id in ids end)

    if is_list(s.statics),
      do: repaint(%{s | battlefield: gone.(s.battlefield), statics: gone.(s.statics)}),
      else: put_battlefield(s, gone.(s.battlefield))
  end

  @doc """
  Sets the battlefield to `battlefield`, keeping `layered` right: whether
  any permanent has a static ability. `Doppelgang.Characteristics` skips
  looking for static abilities while it's false (most of the time), and
  looks only at `statics`, the permanents that have one (`abilities_taken` says whether one of
  those takes another's abilities away, `types_changed` whether one changes types), and
  `speaking` the ids of those with something to say about the game (`Characteristics.saying/2`), so
  every change that could add a permanent or change a permanent's card goes
  through here. A change that only removes permanents or changes their
  status may leave it true, which is only slower.
  """
  def put_battlefield(s, battlefield),
    do: put_statics(s, battlefield, Characteristics.static_sources(battlefield))

  defp put_statics(s, battlefield, statics),
    do:
      repaint(%{
        s
        | battlefield: battlefield,
          layered: statics != [],
          statics: statics,
          abilities_taken: Characteristics.abilities_taken?(statics),
          types_changed: Characteristics.types_changed?(statics),
          speaking: Characteristics.speaking(battlefield)
      })

  @doc """
  613.1e: "All cards that aren't on the battlefield, spells, and permanents are the chosen color
  in addition to their other colors": the colours `Doppelgang.Characteristics.paint/1` finds, kept
  in `paint` and on every card off the battlefield (`Card.painted`), so that whatever asks its
  colours sees them. (A permanent's come from `paint`.)
  """
  def repaint(%{layered: false, paint: [], retyped: false} = s), do: s
  def repaint(s), do: s |> paint_all() |> retype_all()

  # 613.1d: "The same is true for creature spells you control and creature cards you own that aren't on the
  # battlefield": the types are among the subtypes of the cards themselves, so that whatever asks for
  # those sees them.
  defp retype_all(s) do
    given = Map.new(s.order, &{&1, types_elsewhere(s, &1)})
    given? = Enum.any?(given, fn {_, types} -> types != [] end)

    if not given? and not s.retyped do
      s
    else
      typed = fn objects, types ->
        for o <- objects, do: %{o | card: Card.typed(o.card, types.(o))}
      end

      s = %{s | retyped: given?, stack: typed.(s.stack, &Map.get(given, &1.controller, []))}

      Enum.reduce(s.order, s, fn p, s ->
        update_player(s, p, fn player ->
          Enum.reduce([:hand, :library, :graveyard, :exile], player, fn zone, player ->
            Map.update!(player, zone, &typed.(&1, fn _ -> given[p] end))
          end)
        end)
      end)
    end
  end

  @doc "The creature types `p`'s creature cards off the battlefield and creature spells have besides."
  def types_elsewhere(%{statics: [_ | _] = statics}, p) do
    for %{controller: ^p, chosen_type: type, card: card} when type != nil <- statics,
        Enum.any?(card.statics, &(&1.affects == :creatures_elsewhere)),
        uniq: true,
        do: type
  end

  def types_elsewhere(_s, _p), do: []

  defp paint_all(%{layered: false, paint: []} = s), do: s

  defp paint_all(%{paint: paint} = s) do
    case Characteristics.paint(s) do
      ^paint ->
        s

      paint ->
        brush = fn objects ->
          for o <- objects, do: %{o | card: %{o.card | painted: paint}}
        end

        s = %{s | paint: paint, stack: brush.(s.stack)}

        Enum.reduce(s.order, s, fn p, s ->
          update_player(s, p, fn player ->
            Enum.reduce([:hand, :library, :graveyard, :exile], player, fn zone, player ->
              Map.update!(player, zone, brush)
            end)
          end)
        end)
    end
  end

  @doc """
  702.26: the permanent phases out, and whatever is attached to it with it
  (indirectly, 702.26g). A phased-out permanent is treated as though it
  doesn't exist (702.26b): it's kept aside in `phased_out`, as `{player,
  objects}`, until it phases in as that player's (its controller's) next
  untap step begins. It doesn't leave the battlefield (702.26d), and it's
  removed from combat (506.4).
  """
  def phase_out(s, id) do
    case permanent(s, id) do
      nil ->
        s

      o ->
        ids = [id | for(a <- s.battlefield, a.attached_to == id, do: a.id)]
        {out, rest} = Enum.split_with(s.battlefield, &(&1.id in ids))

        %{
          put_battlefield(s, rest)
          | phased_out: s.phased_out ++ [{o.controller, out}],
            attackers: s.attackers -- ids,
            blocks: Enum.reject(s.blocks, fn {b, a} -> b in ids or a in ids end)
        }
        |> event({:phase_out, id})
    end
  end

  @doc "702.26a: `p`'s phased-out permanents phase in (as their untap step begins)."
  def phase_in(s, p) do
    # "Permanents can't phase in."
    if s.phased_out != [] and player_has?(s, p, :no_phasing_in), do: s, else: do_phase_in(s, p)
  end

  defp do_phase_in(s, p) do
    {back, still} = Enum.split_with(s.phased_out, &(elem(&1, 0) == p))
    objects = Enum.flat_map(back, &elem(&1, 1))
    s = %{put_battlefield(s, s.battlefield ++ objects) | phased_out: still}
    Enum.reduce(objects, s, &event(&2, {:phases_in, &1.id}))
  end

  @doc "702.26a: as `p`'s untap step begins, theirs with phasing phase out as the others phase in."
  def phasing(s, p) do
    out =
      for o <- s.battlefield,
          o.controller == p,
          Doppelgang.Characteristics.has?(s, o, :phasing),
          do: o.id

    Enum.reduce(out, phase_in(s, p), &phase_out(&2, &1))
  end

  @doc """
  614.1a, 614.12a: the permanent `id`, which is only now found not to have entered ("if you
  don't, put it into its owner's graveyard"), goes there from the zone it came from, nothing
  having seen it enter (`Doppelgang.Turn.give_priority/2`: no triggered ability has looked yet).
  """
  def not_entered(s, id) do
    %{owner: owner, moved_from: from} = permanent(s, id)

    {seen, others} =
      Enum.split_with(s.events, fn
        {kind, _, _, ^id} when kind in [:enters, :play_land, :put_onto_battlefield] -> true
        _ -> false
      end)

    n = length(seen)
    s = %{s | events: others, event_count: s.event_count - n}
    {_, s} = move(s, owner, :battlefield, id, :graveyard)

    case s.events do
      [{:graveyard_card, :enter, ^owner, :battlefield, name} | earlier] ->
        %{s | events: [{:graveyard_card, :enter, owner, from, name} | earlier]}

      _ ->
        s
    end
  end

  @doc "Creatures `p` controls."
  def creatures(s, p), do: for(o <- Characteristics.creatures(s), o.controller == p, do: o)

  # 712.14a: a transforming double-faced card cast transformed (its back face on the stack)
  # enters the battlefield with that face up.
  defp transformed_spell(%{card: %{whole: whole} = card}, :stack, :battlefield)
       when whole != nil do
    if Card.get(whole).back == card.name, do: card
  end

  # 708.3: a spell cast face down is a face-down permanent.
  defp transformed_spell(%{card: %{face_down: true} = card}, :stack, :battlefield), do: card
  defp transformed_spell(_object, _from, _to), do: nil

  def update_spell(s, id, fun),
    do: %{s | stack: Enum.map(s.stack, &if(&1.id == id, do: fun.(&1), else: &1))}

  @doc """
  Moves a card from one zone to another. The card becomes a new object
  (400.7) with a new id, untapped, undamaged, controlled by `p`; on the
  battlefield it starts summoning sick (302.6), and tapped if it enters
  tapped and with counters if it enters so (614.1c). `p` is whose zone it leaves
  or enters: for a card going to a graveyard, its owner. Returns `{object, state}`.
  """
  def move(%__MODULE__{} = s, p, from, id, to, position \\ :top),
    do: move(s, p, from, id, to, position, nil)

  @doc """
  `move/6`, with the card entering its new zone with `face` up (712.2: a modal
  double-faced card's land face, played as a land), or its front face up if `face` is nil.
  """
  def move(%__MODULE__{} = s, p, from, id, to, position, face) do
    # 613.1f: a permanent that lost its abilities has nothing to say about where it goes.
    lost? = from == :battlefield and Characteristics.abilities_lost?(s, permanent(s, id))
    {object, s} = take(s, p, from, id)
    # 608.2h: a spell that leaves the stack is still copied ("copy this spell") as it was.
    s = if from == :stack, do: left_stack(s, object), else: s

    s = if from == :exile and to == :stack, do: cast_from_exile(s, id), else: s

    enters? = to == :battlefield
    to = entering_zone(s, object, face, from, to)
    # What's exiled instead isn't face down or transformed: that's how it would have entered.
    face = if enters? and to != :battlefield, do: nil, else: face
    {object, others} = unmerge(object)
    cast_as = object.card.name
    face = face || transformed_spell(object, from, to)
    # 702.145d: at night, a card with daybound enters transformed.
    face =
      if face == nil and to == :battlefield,
        do: Doppelgang.DayNight.face(s, object.card),
        else: face

    # 614.1a: "if ~ would be put into a graveyard from anywhere, reveal it and shuffle it
    # into its owner's library instead".
    own_zone = if lost?, do: to, else: redirected_zone(object.card, to)
    shuffled? = own_zone == :library and to != :library
    {to, put_with, exiler} = instead_of_graveyard(s, p, object, own_zone)
    to = if to == :graveyard and object.then_exile, do: :exile, else: to
    # A permanent spell keeps how it was cast, and X, on the battlefield.
    resolves? = from == :stack and to == :battlefield
    # 715.4, 712.8a: an Adventure spell's or a transformed permanent's card is its whole card
    # again (front face up) in its new zone.
    # 400.7, 707: a copy is its own card again.
    card = Copy.original(object.card)
    card = if card.whole, do: Card.whole(card), else: card
    # "As long as ~ isn't on the battlefield, it's a 1/1 Insect creature in addition to its
    # other types."
    in_zone = if to == :battlefield, do: &Card.on_battlefield/1, else: &Card.off_battlefield/1
    object = %{object | card: in_zone.(face || card)}

    # 702.103b, 702.103f: a bestowed card is the printed card again anywhere but on the
    # battlefield.
    # 702.176a: so is an impended one, and one returned as another type (`Card.retyped/2`);
    # 718.4: a prototyped one is anywhere but the stack and the battlefield; 702.140b: a
    # mutating creature spell, off the stack; so is one cast for a cost that changes its text
    # (612, cleave, overload).
    card =
      if ((object.card.bestowed or object.card.prototyped) and not resolves?) or
           object.card.impended or object.card.reconfigured or object.card.retyped or
           object.card.halved or object.card.mutating or object.spliced != [] or
           is_map_key(object.card.text_changed, object.cast_with),
         do: object.card.name |> Card.get_any() |> in_zone.(),
         else: object.card

    # 709.5d-f: a Room enters with the door of the half that was cast unlocked, if it was cast.
    card =
      if to == :battlefield and :room in card.subtypes and match?({:split, _}, card.spell_face),
        do: Card.room(card, if(resolves?, do: [cast_as], else: [])),
        else: card

    card = %{card | painted: s.paint}
    # (On the battlefield it has them of the static ability.)
    card = Card.typed(card, if(to == :battlefield, do: [], else: types_elsewhere(s, p)))

    object = %{
      object
      | id: s.next_id,
        card: card,
        tapped:
          to == :battlefield and enters_tapped?(s, p, object.card, (resolves? && object.x) || 0),
        controller: p,
        damage: 0,
        deathtouched: false,
        # 400.7: whatever it was attached to.
        attached_to: nil,
        attached_at: nil,
        counters:
          if(to == :battlefield,
            do: x_counters(card.enters_with, resolves? && object, s, p),
            else: put_with
          ),
        targets: [],
        summoning_sick: to == :battlefield,
        echo: to == :battlefield and object.card.echo != nil,
        entered: if(to == :battlefield, do: s.turn),
        entered_moment: if(to == :battlefield, do: s.moment),
        protector: if(to == :battlefield and :battle in card.types, do: next_player(s, p)),
        moved: s.turn,
        moved_from: from,
        kicked: resolves? and object.kicked,
        phyrexian_life: if(resolves?, do: object.phyrexian_life, else: 0),
        paid: if(resolves?, do: object.paid, else: %{}),
        delved: if(resolves?, do: object.delved, else: []),
        spent: if(resolves?, do: object.spent, else: %{}),
        mana_from: if(resolves?, do: object.mana_from, else: []),
        cast: resolves? and not object.copy,
        # 707.10b: a copy of a permanent spell becomes a token as it resolves.
        token: object.token or (resolves? and object.copy),
        copy: object.copy and not resolves?,
        unearthed: false,
        x: if(resolves?, do: object.x),
        cast_with: if(resolves?, do: object.cast_with),
        cast_from: if(resolves?, do: object.cast_from),
        buyback: false,
        bargained: resolves? and object.bargained,
        gifted: resolves? and object.gifted,
        replicated: 0,
        flashback: false,
        modes: nil,
        chosen: nil,
        # A spell that's sacrificed later as the permanent it becomes.
        sacrifice_at: if(resolves?, do: object.sacrifice_at),
        return_at: nil,
        division: nil,
        may_cast: nil,
        seers: nil,
        played_tapped: false,
        cast_by: nil,
        pay: :mana_cost,
        then_exile: false,
        max_mana_value: nil,
        target_reduced: false,
        one_of: nil,
        colour: nil,
        chosen_type: nil,
        chosen_permanent: nil,
        enters_choices: [],
        dealt_combat_damage: false,
        dealt_damage: false,
        pay_life_or_tap: if(to == :battlefield, do: pay_life_or_tap(card)),
        enters_for: if(to == :battlefield, do: card.enters_unless),
        monstrous: false,
        renowned: false,
        solved: false,
        suspected: false,
        secret: false,
        put_by: nil,
        spliced: [],
        choose_host: false,
        copy_until: nil,
        became: false,
        copied_over: nil,
        prepared: to == :battlefield and card.enters_prepared,
        exile_abilities: [],
        drawn: nil,
        paired_with: nil,
        suspended: false,
        copy_choice: if(to == :battlefield, do: card.enters_as_copy)
    }

    object =
      if to == :battlefield and not object.tapped and others_enter_tapped?(s, object),
        do: %{object | tapped: true},
        else: object

    object =
      if to == :battlefield,
        do: %{
          object
          | tapped: object.tapped and not others_enter_untapped?(s, object),
            enters_choices: enters_choices(s, object)
        },
        else: object

    s = put(%{s | next_id: s.next_id + 1}, p, to, object, position)
    s = if exiler, do: link_exile(s, exiler, p, object.id, false), else: s
    s = graveyard_event(s, p, from, to, object)
    s = if to == :library and not object.token, do: event(s, {:into_library, p}), else: s

    # "Whenever one or more cards are put into exile from your library and/or your graveyard.",
    # "... from graveyards and/or the battlefield": a token isn't a card (108.2b).
    s =
      if to == :exile and from in [:library, :graveyard, :hand, :battlefield] and
           not object.token,
         do: event(s, {:to_exile, p, from, object.card.name, object.id}),
         else: s

    s = if shuffled?, do: shuffle_library(s, p), else: s

    s =
      Enum.reduce(others, s, fn card, s ->
        other = %Object{id: s.next_id, card: card, owner: object.owner, controller: p}
        s = put(%{s | next_id: s.next_id + 1}, p, to, other, position)
        graveyard_event(s, p, from, to, other)
      end)

    {object, s}
  end

  @doc "611.2b: without the effects that last until the card `id` is cast from exile."
  def cast_from_exile(s, id) do
    if Enum.any?(s.effects, &(Map.get(&1, :until) == {:cast_from_exile, id})),
      do: %{s | effects: Enum.reject(s.effects, &(Map.get(&1, :until) == {:cast_from_exile, id}))},
      else: s
  end

  defp left_stack(s, object),
    do: %{s | last_known: Map.put_new(s.last_known, object.id, %{object: object})}

  # 614.1a: "If a nontoken creature would enter and it wasn't cast, exile it instead"
  # (`Card.uncast_exiled`): what enters is what it would be on the battlefield.
  defp entering_zone(s, object, face, from, :battlefield) do
    card = face || Card.on_battlefield(Card.whole(Copy.original(object.card)))

    if from != :stack and not object.token and Card.creature?(card) and
         Characteristics.saying(s, :uncast_exiled) != [],
       do: :exile,
       else: :battlefield
  end

  defp entering_zone(_s, _object, _face, _from, to), do: to

  @doc """
  Puts the card `id` of `owner`'s zone `from` onto the battlefield (not cast or played):
  the one way an effect does. Returns `{permanent, state}`, with nil for the permanent if it
  went somewhere else instead (614.1a). It enters (614.1c) under `:controller`'s control
  (its owner's by default), `:face` up (712.14a), `:tapped`, with `:counters` as well as
  those it always enters with, and as `:with` says (a function of the permanent: attached to
  something, as another card type). `:attached` says `:with` attaches it.
  """
  def put_onto_battlefield(s, owner, from, id, opts \\ []) do
    entering = opts[:face] || card_in(s, owner, from, id)
    p = entering_controller(s, entering, opts[:controller] || owner)
    aura? = unattached_aura?(s, owner, from, id, opts)

    # 303.4g: an Aura that nothing here could be enchanted by stays where it is.
    # 400.4a: and so does an instant or sorcery card (a double-faced one enters front face up).
    # 111.8: and a token that has left the battlefield can't come back.
    if (from != :stack and object_in(s, owner, from, id).token) or
         (aura? and enchantable(s, entering, p) == []) or
         not Card.permanent?(opts[:face] || whole_card_in(s, owner, from, id)),
       do: {nil, s},
       else: do_put_onto_battlefield(s, owner, from, id, p, aura?, opts)
  end

  @doc "110.2a: who controls a permanent that `p` puts onto the battlefield: them, unless it says otherwise."
  def entering_controller(s, %{enters_under: :opponent}, p), do: next_player(s, p)
  def entering_controller(_s, _card, p), do: p

  defp whole_card_in(s, owner, zone, id),
    do: s |> card_in(owner, zone, id) |> Copy.original() |> Card.whole()

  defp card_in(s, owner, zone, id), do: object_in(s, owner, zone, id).card

  defp object_in(s, owner, zone, id),
    do: Enum.find(Map.fetch!(player(s, owner), zone), &(&1.id == id))

  # 303.4f: an Aura entering other than as a spell, and not said to be attached to something: its
  # controller chooses what it enchants (`Doppelgang.Turn.give_priority/2`).
  defp unattached_aura?(s, owner, from, id, opts) do
    card = opts[:face] || card_in(s, owner, from, id)
    :aura in card.subtypes and not Keyword.has_key?(opts, :attached)
  end

  @doc "303.4f: what an Aura `card` could enchant (it doesn't target), for its controller `p`."
  def enchantable(s, %{enchant: requirement} = card, p) do
    permanents =
      for o <- s.battlefield,
          Doppelgang.Target.matches?(s, o, requirement, p),
          not Characteristics.protected_from?(s, o, card),
          do: {:permanent, o.id}

    others =
      case requirement do
        who when who in [:player, :opponent] ->
          for q <- s.order, who == :player or q != p, do: {:player, q}

        {zone, _} when zone in [:card_in_a_graveyard, :card_in_your_graveyard] ->
          Doppelgang.Target.candidates(s, requirement, p, nil)

        _ ->
          []
      end

    permanents ++ others
  end

  defp do_put_onto_battlefield(s, owner, from, id, p, aura?, opts) do
    {o, s} = move(s, owner, from, id, :battlefield, :top, opts[:face])

    if permanent(s, o.id) == nil do
      {nil, event(s, {:exiled_instead, owner, o.card.name, o.id})}
    else
      o = %{o | controller: p}

      tapped? =
        (opts[:tapped] == true or
           if(p == owner,
             do: o.tapped,
             else: enters_tapped?(s, p, o.card) or others_enter_tapped?(s, o)
           )) and not others_enter_untapped?(s, o)

      counters = entering_counters(s, o, opts[:counters] || %{})

      with_fun = opts[:with] || (& &1)

      s =
        s
        |> update_permanent(o.id, fn o ->
          with_fun.(%{
            o
            | controller: p,
              tapped: tapped?,
              choose_host: aura?,
              enters_choices: enters_choices(s, o),
              counters: Map.reject(counters, fn {_, n} -> n <= 0 end)
          })
        end)
        |> event({:put_onto_battlefield, p, o.card.name, o.id})
        # 701.3b: attached as it enters.
        |> then(
          &if(is_integer(o.attached_to),
            do: event(&1, {:becomes_attached, o.id, o.attached_to}),
            else: &1
          )
        )

      {permanent(s, o.id), s}
    end
  end

  # 614.1a: what would be put into `p`'s graveyard goes to exile instead: until end of turn
  # (`%{exile_instead_of_graveyard: p}` among the effects), or because of a permanent ("If a
  # card would be put into an opponent's graveyard from anywhere, instead exile it with a void
  # counter on it", `Card.graveyard_exiled`; a token isn't a card). Returns the zone and the
  # counters it's put there with. A permanent leaving at the same moment still counts.
  defp instead_of_graveyard(s, p, object, :graveyard) do
    by_permanent =
      Enum.find_value(Characteristics.saying(s, :graveyard_exiled) ++ just_left(s), fn o ->
        case o.card.graveyard_exiled do
          # "If a card or token": otherwise a token isn't one.
          %{whose: whose, counters: counters} = said ->
            # "A card you didn't control"; "exiled with ~" (607.2a), if it's to be told.
            if (whose == :any or whose == :opponent == (o.controller != p)) and
                 (not object.token or Map.get(said, :tokens, false)) and
                 (not Map.get(said, :not_controlled, false) or object.controller != o.controller),
               do: {counters, if(Map.get(said, :linked, false), do: o.id)}

          nil ->
            nil
        end
      end)

    cond do
      by_permanent -> {:exile, elem(by_permanent, 0), elem(by_permanent, 1)}
      graveyard_exiled?(s, p) -> {:exile, %{}, nil}
      true -> {:graveyard, %{}, nil}
    end
  end

  defp instead_of_graveyard(_s, _p, _object, to), do: {to, %{}, nil}

  defp just_left(%{last_known: known, moment: moment}),
    do: for({_, %{moment: ^moment, object: o}} <- known, do: o)

  defp graveyard_exiled?(s, p),
    do: Enum.any?(s.effects, &(Map.get(&1, :exile_instead_of_graveyard) == p))

  @doc """
  614.1a: where `card` goes instead of `to`: a card that would be put into a graveyard from
  anywhere and says it's shuffled into its owner's library instead (`Card.graveyard_to_library`).
  """
  def redirected_zone(%Card{graveyard_to_library: true}, :graveyard), do: :library
  def redirected_zone(%Card{graveyard_to_exile: true}, :graveyard), do: :exile
  def redirected_zone(_card, to), do: to

  @doc """
  701.42a, 712.4c: the cards `ids` in `owner`'s exile are put onto the battlefield under
  `p`'s control as one melded permanent, `face` up (the melded face, whose `whole` is the
  first card), with the total of their mana values (202.3c). Returns `{object, state}`.
  """
  def meld(s, owner, [first | others], %Card{} = face, p) do
    {o, s} = move(s, owner, :exile, first, :battlefield, :top, face)

    # 614.1a: exiled instead ("if a nontoken creature would enter and it wasn't cast").
    if permanent(s, o.id) == nil do
      {nil, s}
    else
      {cards, s} =
        Enum.map_reduce(others, s, fn id, s ->
          {o, s} = take(s, owner, :exile, id)
          {o.card, s}
        end)

      merged = for card <- [Card.get(face.whole) | cards], do: %{card: card, token: false}
      value = merged |> Enum.map(&Card.mana_value(&1.card)) |> Enum.sum()

      s =
        update_permanent(
          s,
          o.id,
          &%{&1 | controller: p, merged: merged, card: %{face | mana_value: value}}
        )

      {permanent(s, o.id), s}
    end
  end

  @doc """
  702.140c, 721.2: `card` (a token if `token`) becomes part of the permanent `id`, `:over`
  or `:under` its cards. It's the same object (summoning sickness, counters, Auras stay);
  its card is the top one's characteristics with every ability of the others
  (`Card.merged/2`).
  """
  def merge(s, id, %Card{} = card, token, where) when where in [:over, :under] do
    update_permanent(s, id, fn o ->
      own = o.merged || [%{card: o.card, token: o.token}]
      new = %{card: card, token: token}

      case where do
        :over -> %{o | merged: [new | own], token: token, card: Card.merged(card, [o.card])}
        :under -> %{o | merged: own ++ [new], card: Card.merged(o.card, [card])}
      end
    end)
  end

  # 712.4c, 721.3: a melded or merged permanent's cards each go to the zone it moves to,
  # the top one as the object moving (a token ceases to exist, 704.5d, 111.7).
  defp unmerge(%Object{merged: [top | rest]} = object),
    do:
      {%{object | card: top.card, token: top.token, merged: nil},
       for(%{token: false, card: card} <- rest, do: Card.whole(Copy.original(card)))}

  defp unmerge(object), do: {object, []}

  @doc """
  614.1c: whether another permanent has this one, a token or a copy too, enter tapped
  ("Creatures your opponents control enter tapped").
  """
  def others_enter_tapped?(s, object) do
    Enum.any?(Characteristics.saying(s, :others_enter_tapped), fn o ->
      Enum.any?(
        o.card.others_enter_tapped,
        &Doppelgang.Target.matches?(s, object, &1, o.controller, o.id)
      )
    end)
  end

  @doc "614.1c: whether a permanent has this one enter untapped (\"Lands you control enter untapped\")."
  def others_enter_untapped?(s, object) do
    Enum.any?(Characteristics.saying(s, :others_enter_untapped), fn o ->
      Enum.any?(
        o.card.others_enter_untapped,
        &Doppelgang.Target.matches?(s, object, &1, o.controller, o.id)
      )
    end)
  end

  @doc """
  What `object`'s controller chooses for it to enter with: its own choice, and what other
  permanents say (riot, 702.136).
  """
  def enters_choices(s, object) do
    others =
      for o <- Characteristics.saying(s, :others_enter_choosing),
          o.id != object.id,
          {requirement, choice} <- o.card.others_enter_choosing,
          Doppelgang.Target.matches?(s, object, requirement, o.controller, o.id),
          do: choice

    List.wrap(object.card.enters_choosing) ++ others
  end

  @doc "122.1: `by` gives player `p` `n` poison counters."
  def poison(s, _p, n, _by) when n <= 0, do: s

  def poison(s, p, n, by),
    do:
      s
      |> update_player(p, &%{&1 | poison: &1.poison + n})
      |> event({:player_counters, p, :poison, n, by})

  @doc "702.33: how often a cost of that kind was paid for it: each of its kickers counts."
  def times_paid(%{paid: paid}, kind) do
    case paid do
      %{^kind => n} -> n
      %{kickers: paid} when kind == :multikicker -> length(paid)
      _ -> 0
    end
  end

  @doc "122.1f: `p` pays n energy counters."
  def pay_energy(s, _p, 0), do: s

  def pay_energy(s, p, n),
    do: s |> update_player(p, &%{&1 | energy: &1.energy - n}) |> event({:energy, p, -n})

  @doc "708.8: `p` turns the face-down permanent `id` face up: it has its card's characteristics again."
  def turn_face_up(s, p, id, x \\ nil) do
    card = permanent(s, id).card.original
    s = update_permanent(s, id, &%{&1 | card: card, x: x || &1.x})
    o = permanent(s, id)

    # 614.1e: "as it's turned face up, put a counter on it".
    s =
      for {kind, n} <- x_counters(card.turned_up_with, o, s, o.controller), reduce: s do
        s -> add_counters(s, id, kind, n, o.controller)
      end

    event(s, {:turn_face_up, p, card.name, id})
  end

  @doc """
  701.60: the permanent `id` becomes suspected, with menace and unable to block for as long as it
  is (once: one that's suspected already, or can't be, stays as it is), or no longer is.
  """
  def suspect(s, id) do
    o = permanent(s, id)

    if o.suspected or Characteristics.has?(s, o, :cant_be_suspected),
      do: s,
      else:
        s
        |> update_permanent(id, &%{&1 | suspected: true})
        |> add_effect(id, %{
          keywords: [:menace, :cant_block],
          until: :indefinite,
          suspected: true
        })
  end

  def unsuspect(s, id) do
    s = update_permanent(s, id, &%{&1 | suspected: false})
    %{s | effects: Enum.reject(s.effects, &(&1.object == id and is_map_key(&1, :suspected)))}
  end

  @doc "402.2: `p`'s maximum hand size: seven, or what the latest permanent of theirs says."
  def max_hand_size(s, p) do
    own = for o <- Characteristics.saying(s, :max_hand_size), o.controller == p, do: o
    theirs = for o <- Characteristics.saying(s, :opponents_hand_size), o.controller != p, do: o

    case own ++ theirs do
      [] ->
        7

      saying ->
        o = Enum.max_by(saying, & &1.id)

        # "Each opponent's maximum hand size is equal to seven minus [an amount]", its controller's.
        case o.card do
          %{opponents_hand_size: {n, amount}} when o.controller != p ->
            max(n - Doppelgang.Resolution.amount_for(s, o.controller, o, amount), 0)

          card ->
            card.max_hand_size
        end
    end
  end

  @doc """
  613.1b: "You control enchanted creature" (`Card.controls_host`): the Aura's controller has
  control of what it's attached to from the moment it's attached (its timestamp: another effect
  may still take it later), and gives it back once it no longer is.
  """
  def host_control(%{speaking: [], effects: []} = s), do: s

  def host_control(s) do
    auras =
      for o <- Characteristics.saying(s, :controls_host),
          is_integer(o.attached_to),
          do: {o.id, o.controller, o.attached_to}

    held = for %{control_by: by} <- s.effects, do: by

    s = lost_equipment(s)

    if auras == held do
      s
    else
      s = Enum.reduce(held -- auras, s, &release_host(&2, &1))
      Enum.reduce(auras -- held, s, &hold_host(&2, &1))
    end
  end

  # "When you lose control of that Equipment this turn, if it's attached to a creature you control,
  # unattach it" (`%{lost_by: {p, turn}}`): control goes back as the turn ends.
  defp lost_equipment(s) do
    Enum.reduce(for(%{lost_by: _} = e <- s.effects, do: e), s, fn %{
                                                                    object: id,
                                                                    lost_by: {p, turn}
                                                                  } = e,
                                                                  s ->
      o = permanent(s, id)
      over = %{s | effects: List.delete(s.effects, e)}

      cond do
        o == nil or (o.controller == p and s.turn > turn) -> over
        o.controller == p -> s
        match?(%{controller: ^p}, permanent(s, o.attached_to)) -> set_attached(over, id, nil)
        true -> over
      end
    end)
  end

  defp hold_host(s, {aura, p, id} = by) do
    case permanent(s, id) do
      nil ->
        s

      o ->
        effect = %{object: id, control: o.controller, until: {:leaves, aura}, control_by: by}
        s = %{s | effects: s.effects ++ [effect]}

        if o.controller == p,
          do: s,
          else:
            s
            |> update_permanent(id, &Object.controlled_by(&1, p))
            |> event({:gain_control, p, id})
            |> event({:control_from, o.controller, p, id})
    end
  end

  defp release_host(s, by) do
    {ended, effects} = Enum.split_with(s.effects, &(Map.get(&1, :control_by) == by))
    Enum.reduce(ended, %{s | effects: effects}, &give_back(&2, &1))
  end

  # The control an effect took goes back as it ends.
  defp give_back(s, %{object: object, control: p}) do
    case permanent(s, object) do
      %{controller: c} when c != p ->
        s
        |> update_permanent(object, &Object.controlled_by(&1, p))
        |> event({:control_from, c, p, object})

      _ ->
        s
    end
  end

  # A card put into or leaving a graveyard (a token isn't a card, 111.8), for the abilities
  # that trigger on it ("whenever a creature card leaves your graveyard").
  defp graveyard_event(s, _p, from, to, _object) when :graveyard not in [from, to] or from == to,
    do: s

  defp graveyard_event(s, _p, _from, _to, %{token: true}), do: s

  defp graveyard_event(s, p, from, :graveyard, object),
    do: event(s, {:graveyard_card, :enter, p, from, object.card.name, object.id})

  defp graveyard_event(s, p, :graveyard, to, object),
    do: event(s, {:graveyard_card, :leave, p, to, object.card.name, object.id})

  @doc """
  Whether `card` would enter the battlefield tapped under `p`'s control now (614.1c). Takes
  the state or a player's view. The entering object isn't on the battlefield yet, so every
  land counted is "other".
  """
  def enters_tapped?(s, p, %{enters_tapped: {:unless_other, compare, n, type}}) do
    count =
      Enum.count(s.battlefield, fn o ->
        o.controller == p and
          if(type == :land,
            do: Card.land?(o.card),
            else: type in Characteristics.subtypes(s, o)
          )
      end)

    if compare == :at_least, do: count < n, else: count > n
  end

  # (Not cast, X is 0.)
  def enters_tapped?(_s, _p, %{enters_tapped: {:x_at_most, _}}), do: true

  # A shockland enters untapped; its controller then chooses to pay the life or tap it.
  def enters_tapped?(_s, _p, %{enters_tapped: {unless, _}})
      when unless in [:unless_pay_life, :unless_behold, :unless_reveal],
      do: false

  def enters_tapped?(s, p, %{enters_tapped: :unless_your_turn}), do: p != s.active

  def enters_tapped?(s, p, %{enters_tapped: {:unless, condition}}),
    do: not Doppelgang.Condition.holds?(s, condition, p)

  def enters_tapped?(_s, _p, card), do: card.enters_tapped

  @doc "The same of what entered with X as `x`: \"If X is 2 or less, it enters tapped.\""
  def enters_tapped?(_s, _p, %{enters_tapped: {:x_at_most, n}}, x), do: x <= n
  def enters_tapped?(s, p, card, _x), do: enters_tapped?(s, p, card)

  @doc "The life its controller may pay for it not to enter tapped (614.1c), if any."
  def pay_life_or_tap(%{enters_tapped: {:unless_pay_life, n}}), do: n
  def pay_life_or_tap(%{enters_tapped: {:unless_behold, subtype}}), do: {:behold, subtype}
  def pay_life_or_tap(%{enters_tapped: {:unless_reveal, filters}}), do: {:reveal, filters}
  def pay_life_or_tap(_card), do: nil

  defp take(s, _p, :stack, id) do
    {object, rest} = pop(s.stack, id)
    {object, %{s | stack: rest}}
  end

  defp take(s, _p, :battlefield, id) do
    {object, rest} = pop(s.battlefield, id)
    {object, put_battlefield(s, rest)}
  end

  # A card its owner knew leaves the top of the library: they know one fewer there.
  defp take(s, p, :library, id) do
    %{library: library, known_top: known} = player(s, p)
    {object, rest} = pop(library, id)
    known = if id in for(o <- Enum.take(library, known), do: o.id), do: known - 1, else: known
    {object, update_player(s, p, &%{&1 | library: rest, known_top: known})}
  end

  defp take(s, p, zone, id) do
    {object, rest} = s |> player(p) |> Map.fetch!(zone) |> pop(id)
    {object, update_player(s, p, &Map.put(&1, zone, rest))}
  end

  defp pop(list, id) do
    {[object], rest} = Enum.split_with(list, &(&1.id == id))
    {object, rest}
  end

  defp put(s, _p, :stack, object, _position), do: %{s | stack: [object | s.stack]}

  defp put(s, _p, :battlefield, object, _position),
    do: put_battlefield(s, s.battlefield ++ [object])

  defp put(s, p, zone, object, :top),
    do: update_player(s, p, &Map.update!(&1, zone, fn cards -> [object | cards] end))

  defp put(s, p, zone, object, :bottom),
    do: update_player(s, p, &Map.update!(&1, zone, fn cards -> cards ++ [object] end))

  # 401.4, 401.7: "third from the top", or on the bottom of a library with fewer cards; its
  # owner knows it if they knew the cards above it.
  defp put(s, p, :library, object, {:from_top, n}) do
    update_player(s, p, fn player ->
      known = if n - 1 <= player.known_top, do: player.known_top + 1, else: player.known_top
      library = List.insert_at(player.library, n - 1, object)
      %{player | library: library, known_top: min(known, length(library))}
    end)
  end

  @doc """
  121.1: the top card of the library goes to the hand. 121.4: drawing from
  an empty library does nothing now, but the player loses at the next
  state-based action check (704.5b). What permanents say happens instead of the
  draw, or that it can't happen, is `Doppelgang.Draws`.
  """
  def draw(s, p) do
    cond do
      not Draws.allowed?(s, p) -> s
      replaced = Draws.instead(s, p) -> Doppelgang.Resolution.instead(s, replaced)
      true -> draw_card(s, p)
    end
  end

  defp draw_card(s, p) do
    case player(s, p).library do
      [] ->
        s |> update_player(p, &%{&1 | drew_from_empty: true}) |> event({:draw_from_empty, p})

      [top | _] ->
        {drawn, s} = move(s, p, :library, top.id, :hand)

        s =
          s
          |> event({:draw, p})

        # 702.94a: a card with miracle may be revealed if it's the first its player has drawn
        # this turn (chosen at the next moment the game stops, `Doppelgang.Turn.give_priority/2`),
        # which triggers "you may cast it for its miracle cost".
        s = update_card(s, drawn.id, &%{&1 | drawn: s.turn})

        if s.step != nil and Doppelgang.Casting.miracle_cost(s, p, drawn.card) != nil and
             Enum.count(this_turn(s), &(&1 == {:draw, p})) == 1,
           do: %{s | miracle: {p, drawn.id}},
           else: s
    end
  end

  def draw_n(s, p, n), do: Enum.reduce(1..n//1, s, fn _, s -> draw(s, p) end)

  @doc """
  702.52a: the cards in `p`'s graveyard with dredge N they may dredge instead of drawing:
  only with at least N cards in their library, and only if they could draw (121.3).
  """
  def dredgeable(s, p) do
    library = length(player(s, p).library)

    case for(
           o <- player(s, p).graveyard,
           n = dredge_of(s, p, o),
           n != nil,
           n <= library,
           do: o.id
         ) do
      [] -> []
      ids -> if Draws.allowed?(s, p), do: ids, else: []
    end
  end

  # A card's own number, or that it's given in its owner's graveyard ("Land cards in your graveyard
  # have dredge 2").
  defp dredge_of(s, p, o) do
    given =
      for %{controller: ^p, card: %{graveyard_dredge: {types, n}}} <-
            Characteristics.saying(s, :graveyard_dredge),
          Enum.any?(types, &(&1 in o.card.types)),
          do: n

    Enum.min(List.wrap(o.card.dredge) ++ given, fn -> nil end)
  end

  @doc """
  701.13a: `p` mills `n` cards, the top cards of their library into their graveyard (as many
  as there are). The cards milled are logged (`{:milled, player, ids}`) for "from among them".
  """
  def mill(s, p, n) do
    {ids, s} =
      Enum.map_reduce(Enum.take(player(s, p).library, n), s, fn card, s ->
        {moved, s} = move(s, p, :library, card.id, :graveyard)
        {moved.id, event(s, {:mill, p, moved.card.name})}
      end)

    event(s, {:milled, p, ids})
  end

  @doc "702.52a: instead of drawing, `p` mills N cards and returns the card `id` to hand."
  def dredge(s, p, id) do
    card = Enum.find(player(s, p).graveyard, &(&1.id == id))

    s =
      Enum.reduce(Enum.take(player(s, p).library, dredge_of(s, p, card)), s, fn top, s ->
        {moved, s} = move(s, p, :library, top.id, :graveyard)

        s
        |> event({:mill, p, moved.card.name})
      end)

    {_, s} = move(s, p, :graveyard, id, :hand)
    event(s, {:dredge, p, card.card.name})
  end

  # Any creature, or only those of a player's opponents.
  defp exile_dying?(%{exile_dying: {:opponents_of, p}}, object), do: object.controller != p
  defp exile_dying?(effect, _object), do: Map.get(effect, :exile_dying, false)

  @doc """
  A permanent leaves the battlefield for its owner's graveyard, hand or
  exile (400.3), with the event saying so: `{:dies, owner, name, id}` for a
  creature going to the graveyard (700.4), `{:leaves, owner, name, id, to}`
  otherwise. Returns `{new_object, state}`.
  """
  def leave_battlefield(s, %Object{} = object, to, position \\ :top) do
    # 702.84a: an unearthed permanent is exiled instead of going anywhere else.
    triggers = Characteristics.triggers(s, object)
    creature? = Characteristics.creature?(s, object)
    abilities_lost? = Characteristics.abilities_lost?(s, object)
    # 614.1a: "if it would die this turn, exile it instead" (`:exile_if_dies`), or any creature
    # (`%{exile_dying: true}` among the effects).
    to =
      if to == :graveyard and creature? and
           (Characteristics.has?(s, object, :exile_if_dies) or
              Enum.any?(s.effects, &exile_dying?(&1, object))),
         do: :exile,
         else: to

    # 614.1a: "If a creature dealt damage this turn by a source you controlled would die, exile it
    # instead" (one leaving at the same moment still says so).
    dying = to == :graveyard and creature? && dying_exiled(s, object)
    to = if dying, do: :exile, else: to

    # 122.1h: a permanent with a finality counter on it is exiled instead.
    to =
      if to == :graveyard and Map.get(object.counters, :finality, 0) > 0, do: :exile, else: to

    own_zone =
      cond do
        object.unearthed -> :exile
        Characteristics.has?(s, object, :exiled_if_it_leaves) -> :exile
        abilities_lost? -> to
        true -> redirected_zone(object.card, to)
      end

    shuffled? = own_zone == :library and to != :library
    to = own_zone
    {to, put_with, exiler} = instead_of_graveyard(s, object.owner, object, to)
    attached = for a <- s.battlefield, a.attached_to == object.id, do: a
    attacking? = object.id in s.attackers
    # 608.2h: its power and toughness as it last existed, with every effect applied (and
    # itself still on the battlefield, for devotion).
    power_toughness = if creature?, do: Characteristics.power_toughness(s, object)
    name = Characteristics.name(s, object)
    seers = seers(s)
    {moved, s} = move(s, object.owner, :battlefield, object.id, to, position)
    s = if exiler, do: link_exile(s, exiler, object.owner, moved.id, false), else: s
    s = if put_with == %{}, do: s, else: update_card(s, moved.id, &%{&1 | counters: put_with})
    s = if shuffled? and to == :library, do: shuffle_library(s, object.owner), else: s

    known = %{
      object: object,
      name: name,
      attacking: attacking?,
      power_toughness: power_toughness,
      triggers: triggers,
      attached: attached,
      zone: to,
      id: moved.id,
      moment: s.moment,
      seers: seers
    }

    s = %{s | last_known: Map.put(s.last_known, object.id, known)}

    event =
      if to == :graveyard and creature?,
        do: {:dies, object.owner, object.card.name, object.id},
        else: {:leaves, object.owner, object.card.name, object.id, to}

    s = event(s, event)

    # 701.3d: an Equipment or Aura that leaves becomes unattached from what it was on.
    s =
      if is_integer(object.attached_to) and permanent(s, object.attached_to) != nil,
        do: event(s, {:becomes_unattached, object.id, object.attached_to}),
        else: s

    # 702.152a: a blitzed creature has "when this creature dies, draw a card", as long as it
    # has its abilities.
    s =
      if object.cast_with == :blitz and not abilities_lost? and elem(event, 0) == :dies,
        do: event(s, {:blitz_dies, object.controller, object.card.name, object.id}),
        else: s

    s =
      if match?(%{until: true}, s.exiled_by[object.id]),
        do: return_exiled(s, object.id, true),
        else: s

    # "Instead exile it and you gain 2 life": exiled with that permanent (607.2a).
    s =
      case dying do
        {:gaining, n, o} when to == :exile ->
          s
          |> link_exile(o.id, object.owner, moved.id, false)
          |> Doppelgang.Events.apply({:gain_life, o.controller, n})

        # 603.12: "When you do, ...".
        {:then, trigger, o} when to == :exile ->
          event(s, {:reflexive, o.controller, o.id, o.card.name, trigger})

        _ ->
          s
      end

    s =
      s
      |> end_while_on_battlefield(object.id)
      |> end_copies({:leaves, object.id})
      |> end_copies({:while_attached, object.id})

    {moved, s}
  end

  @doc "707.2: copy effects that last until now end; each copy is what it was before again."
  def end_copies(s, until) do
    if Enum.any?(s.battlefield, &(&1.copy_until == until)) do
      put_battlefield(
        s,
        Enum.map(s.battlefield, fn
          # What it was before: its own card, or what a copy effect with no end made it.
          %{copy_until: ^until} = o ->
            card = o.copied_over || Copy.original(o.card)
            %{o | card: card, copy_until: nil, copied_over: nil}

          o ->
            o
        end)
      )
    else
      s
    end
  end

  # Whether something says the creature is exiled instead of dying (`Card.dying_exiled`): true,
  # or `{:gaining, n, permanent}` if its controller gains life too.
  defp dying_exiled(s, object) do
    fits? = &Doppelgang.Target.matches?(s, object, &2, &1.controller, &1.id)

    for(o <- just_left(s), o.card.dying_exiled != [], do: o)
    |> Enum.concat(Characteristics.saying(s, :dying_exiled))
    |> Enum.find_value(false, fn o ->
      Enum.find_value(o.card.dying_exiled, fn
        {:gaining, n, requirement} -> if fits?.(o, requirement), do: {:gaining, n, o}
        {:then, trigger, requirement} -> if fits?.(o, requirement), do: {:then, trigger, o}
        requirement -> fits?.(o, requirement)
      end)
    end)
  end

  # 603.10a: the triggered abilities of the permanents that have some only while a condition
  # holds ("as long as there are seven or more cards in your graveyard, ... has"), as they are
  # before anything of this moment leaves: `%{id => triggers}`.
  defp seers(s) do
    granting = fn o ->
      Enum.any?(o.card.statics, fn static ->
        Map.get(static, :condition) != nil and Map.get(static, :triggers, []) != []
      end)
    end

    case Enum.filter(s.battlefield, granting) do
      [] ->
        %{}

      granting ->
        Enum.find_value(s.last_known, fn {_, known} ->
          if Map.get(known, :moment) == s.moment, do: Map.get(known, :seers)
        end) || Map.new(granting, &{&1.id, Characteristics.triggers(s, &1)})
    end
  end

  # 611.2b: effects that last for as long as `id` remains on the battlefield end as it
  # leaves (control goes back, 613.1b, and the permanent is summoning sick, 302.6); so do
  # such effects on it, which is a new object now (400.7).
  defp end_while_on_battlefield(s, id) do
    {ended, effects} =
      Enum.split_with(s.effects, fn
        %{until: {kind, source}} = e when kind in [:leaves, :while_tapped, :while_attached] ->
          source == id or e.object == id

        _ ->
          false
      end)

    ended
    |> Enum.filter(&match?(%{control: _}, &1))
    |> Enum.reduce(%{s | effects: effects}, &give_back(&2, &1))
  end

  @doc """
  Returns the cards `source` exiled to the battlefield under their owners'
  control, or to their hands with `to: :hand` (610.3a for "until ... leaves the battlefield", or "return the
  exiled card"): only those exiled "until" it leaves, if `until?`.
  """
  def return_exiled(%__MODULE__{exiled_by: exiled_by} = s, source, until?, to \\ :battlefield) do
    case exiled_by do
      %{^source => %{cards: cards, until: until}} when until != false or not until? ->
        s = %{s | exiled_by: Map.delete(exiled_by, source)}

        Enum.reduce(cards, s, fn {owner, id}, s ->
          cond do
            not Enum.any?(player(s, owner).exile, &(&1.id == id)) ->
              s

            # 610.3a: "until" it leaves, it goes back to the zone it came from.
            to == :hand or (until? and exiled_from?(s, owner, id, :hand)) ->
              {_, s} = move(s, owner, :exile, id, :hand)
              s

            true ->
              s |> put_onto_battlefield(owner, :exile, id) |> elem(1)
          end
        end)

      _ ->
        s
    end
  end

  @doc """
  614.1c: the counters a permanent enters with: those it always does,
  those it does if a condition holds ("if it was kicked"), and those other
  permanents give it (`Card.others_enter_with`), and `also`, those what puts it onto the
  battlefield says ("return it with a +1/+1 counter on it"), with the replacement
  effects on them (`counters_put/4`). What enters at the same moment isn't there yet
  (614.12): it neither counts nor gives counters.
  """
  def entering_counters(s, %Object{card: card} = object, also \\ %{}) do
    with_it = s
    s = before_entering(s, object)

    conditional =
      for {condition, counters} <- card.enters_with_if,
          Doppelgang.Condition.holds?(s, condition, object.controller, object),
          do: x_counters(counters, object, s, object.controller)

    # "Each other creature you control enters with an additional +1/+1 counter on it."
    others =
      for o <- Characteristics.saying(s, :others_enter_with),
          o.id != object.id,
          {requirement, counters} <- o.card.others_enter_with,
          Doppelgang.Target.matches?(s, object, requirement, o.controller, o.id),
          do: x_counters(counters, object, s, o.controller)

    # "The next time one or more enchantment creatures you control enter this turn, each enters
    # with two additional +1/+1 counters on it."
    next =
      for %{next_enter_with: {requirement, counters}, entered: at, player: p} <- s.effects,
          at in [nil, s.moment],
          Doppelgang.Target.matches?(s, object, requirement, p),
          do: counters

    counters =
      Enum.reduce(
        [also | conditional ++ others ++ next],
        x_counters(card.enters_with, object, s, object.controller),
        fn counters, acc -> Map.merge(acc, counters, fn _, a, b -> a + b end) end
      )

    counters
    |> Map.new(fn {kind, n} -> {kind, counters_put(with_it, object, kind, n)} end)
    |> compleated(object)
  end

  # 702.150a: compleated, two fewer loyalty counters for each Phyrexian mana symbol that was
  # paid for with life (after other replacement effects on them, 616.1).
  defp compleated(%{loyalty: n} = counters, %{card: card, phyrexian_life: paid})
       when n > 0 and paid > 0 do
    if :compleated in card.keywords,
      do: %{counters | loyalty: max(n - 2 * paid, 0)},
      else: counters
  end

  defp compleated(counters, _object), do: counters

  # What entered at the same moment is back where it came from, as far as anything counts it.
  defp before_entering(s, object) do
    case Enum.filter(
           s.battlefield,
           &(&1.entered_moment == s.moment and &1.id != object.id)
         ) do
      [] ->
        s

      others ->
        s = put_battlefield(s, s.battlefield -- others)

        for %{moved_from: :graveyard, token: false} = o <- others, reduce: s do
          s -> update_player(s, o.owner, &%{&1 | graveyard: [o | &1.graveyard]})
        end
    end
  end

  @doc """
  614.1a: how many `kind` counters are put on the permanent `o` when `n` would be, after the
  replacement effects on counters (`Doppelgang.Events`): "that many plus one" or twice
  that many. `cost: true` for counters put as a cost (an effect's replacements don't apply).
  """
  def counters_put(s, o, kind, n, cost \\ false, by \\ nil) do
    # "Can't have counters put on it" (101.2).
    if Characteristics.has?(s, o, :no_counters),
      do: 0,
      else:
        Doppelgang.Events.replace(s, :put_counters, o.controller, n,
          object: o,
          kind: kind,
          cost: cost,
          by: by || o.controller
        )
  end

  @doc """
  122.6: player `by` puts `n` `kind` counters on permanent `id` (after replacement effects),
  the time kept for a keyword counter's ability (613.7). 714.2b: lore counters put on a Saga
  trigger its chapters (`{:lore, id, from, to}`).
  """
  def add_counters(s, id, kind, n, by) do
    case counters_put(s, permanent(s, id), kind, n, false, by) do
      n when n > 0 -> do_add_counters(s, id, kind, n, by)
      # 122.6: putting no counters on it is nothing that happens.
      _ -> s
    end
  end

  defp do_add_counters(s, id, kind, n, by) do
    now = timestamp(s)
    from = Map.get(permanent(s, id).counters, kind, 0)

    s =
      s
      |> update_permanent(id, fn o ->
        %{
          o
          | counters: Map.update(o.counters, kind, n, &(&1 + n)),
            counters_at: Map.put(o.counters_at, kind, now)
        }
      end)
      |> event({:counters, id, kind, n, by})

    if kind == :lore, do: event(s, {:lore, id, from, from + n}), else: s
  end

  # "Enters with X +1/+1 counters": X as it was cast, or the mana spent to cast it (601.2h),
  # else 0 (107.3); converge, "a counter for each color of mana spent to cast it" (none if it
  # wasn't cast); "for each creature card in your graveyard", counted as it enters.
  defp x_counters(counters, object, s, p) do
    for {kind, n} <- counters,
        n = entering_amount(n, object, s, p),
        n > 0,
        into: %{},
        do: {kind, n}
  end

  @doc """
  Attaches the Aura or Equipment `id` to the permanent `host`, or unattaches it (`host`
  nil). 702.151b: an Equipment with reconfigure isn't a creature while attached; 301.5c: one
  that's a creature and has lost it can't be attached.
  """
  def set_attached(s, id, host) do
    o = permanent(s, id)

    if host != nil and o != nil and o.card.reconfigure and Characteristics.creature?(s, o) and
         Characteristics.abilities_lost?(s, o),
       do: s,
       else: do_set_attached(s, id, host)
  end

  # 611.2b: "for as long as ~ is attached to it".
  defp end_while_attached(s, id) do
    {ended, effects} = Enum.split_with(s.effects, &match?(%{until: {:while_attached, ^id}}, &1))

    ended
    |> Enum.filter(&match?(%{control: _}, &1))
    |> Enum.reduce(%{s | effects: effects}, &give_back(&2, &1))
    |> end_copies({:while_attached, id})
  end

  defp do_set_attached(s, id, host) do
    before = with %{attached_to: attached} <- permanent(s, id), do: attached
    was = match?(%{attached_to: was} when was != nil and was != host, permanent(s, id))
    old = was && permanent(s, id).attached_to

    s =
      update_permanent(s, id, fn o ->
        # 613.7e: attached anew, it has a new timestamp.
        at = if host in [nil, o.attached_to], do: o.attached_at, else: timestamp(s)
        %{o | attached_to: host, attached_at: at, card: Card.reconfigured(o.card, host != nil)}
      end)

    s = if host in [nil, before], do: s, else: no_creature_before(s, id)
    s = if was, do: s |> event({:becomes_unattached, id, old}) |> end_while_attached(id), else: s
    if host in [nil, before], do: s, else: event(s, {:becomes_attached, id, host})
  end

  # 702.151b, 613.7: attached, an Equipment with reconfigure stops being a creature from then
  # on, whatever made it one before (one that does so later makes it one again).
  defp no_creature_before(s, id) do
    if permanent(s, id).card.reconfigured do
      effects =
        for e <- s.effects do
          case e do
            %{object: ^id, add_types: types} -> %{e | add_types: List.delete(types, :creature)}
            _ -> e
          end
        end

      %{s | effects: effects}
    else
      s
    end
  end

  # "For each Angel you already control": those on the battlefield as it enters.
  defp entering_amount({:amount, {:count, requirement}}, object, s, p),
    do:
      Enum.count(
        s.battlefield,
        &(&1.id != (object && object.id) and
            Doppelgang.Target.matches?(s, &1, requirement, p))
      )

  # "For each land that entered the battlefield under your control this turn".
  defp entering_amount({:amount, {:happened_count, events}}, _object, s, p),
    do: Doppelgang.Triggers.happened(s, events, p, nil)

  # "For each opponent who lost life this turn": with two players, one if they did.
  defp entering_amount({:amount, {:if, condition, n}}, object, s, p),
    do: if(Doppelgang.Condition.holds?(s, condition, p, object), do: n, else: 0)

  defp entering_amount({:amount, {:plus, n, more}}, object, s, p),
    do: n + entering_amount({:amount, more}, object, s, p)

  defp entering_amount({:amount, {:times, n, more}}, object, s, p),
    do: n * entering_amount({:amount, more}, object, s, p)

  defp entering_amount({:amount, :greatest_exiled_mana_value}, _object, s, _p) do
    for {_, player} <- s.players, o <- player.exile, reduce: 0 do
      most -> max(most, Doppelgang.Card.mana_value(o.card))
    end
  end

  # "Equal to three minus X".
  defp entering_amount({:amount, {:less_x, n}}, object, _s, _p),
    do: max(n - ((object && object.x) || 0), 0)

  defp entering_amount({:amount, :x}, object, _s, _p), do: (object && object.x) || 0

  defp entering_amount({:amount, :mana_spent}, object, _s, _p),
    do: if(object, do: object.spent |> Map.values() |> Enum.sum(), else: 0)

  defp entering_amount({:amount, {:colours_spent, :it}}, object, _s, _p),
    do: if(object, do: colours_spent(object), else: 0)

  defp entering_amount({:amount, {:exiled_to_cast, types}}, object, _s, _p),
    do: if(object, do: Enum.count(object.delved, &Enum.any?(types, fn t -> t in &1 end)), else: 0)

  defp entering_amount({:amount, {:times_paid, kind}}, object, _s, _p),
    do: if(object, do: times_paid(object, kind), else: 0)

  # 614.12: counted just before it enters, so a card entering from that graveyard still counts
  # (as what enters from there with it does, `before_entering/2`).
  defp entering_amount({:amount, {:graveyard_cards, types}}, _object, s, p) do
    entering =
      for %{moved_from: :graveyard, owner: ^p} = o <- s.battlefield,
          o.entered_moment == s.moment,
          do: o

    Enum.count(
      entering ++ player(s, p).graveyard,
      &(types == :any or Enum.any?(types, fn t -> t in &1.card.types end))
    )
  end

  # Any other amount, of the game as it is before it enters.
  defp entering_amount({:amount, amount}, object, s, p),
    do: Doppelgang.Resolution.amount_for(s, p, object, amount)

  defp entering_amount(n, _object, _s, _p), do: n

  @doc """
  The effects on a resolving permanent spell (`spell_id`) apply to the permanent it
  became (`id`) instead; returns the state and the counters they say it enters with.
  """
  def spell_effects_to_permanent(s, spell_id, id) do
    {effects, extra} =
      Enum.map_reduce(s.effects, %{}, fn
        %{object: ^spell_id} = e, extra ->
          # A number, or what's counted now for a player ("for each Dog and/or Wolf you
          # control").
          with =
            Map.new(Map.get(e, :enters_with, %{}), fn
              {kind, {amount, p}} -> {kind, entering_amount(amount, permanent(s, id), s, p)}
              counter -> counter
            end)
            |> Map.reject(fn {_, n} -> n == 0 end)

          {%{e | object: id}, Map.merge(extra, with, fn _, a, b -> a + b end)}

        e, extra ->
          {e, extra}
      end)

    effects = Enum.map(effects, &Map.delete(&1, :enters_with))
    {%{s | effects: effects}, extra}
  end

  @doc "How many colours of mana were spent to cast a spell, or the permanent it became."
  def colours_spent(%Object{spent: spent}), do: Doppelgang.Mana.colours_spent(spent)

  defp exiled_from?(s, owner, id, zone),
    do: Enum.any?(player(s, owner).exile, &(&1.id == id and &1.moved_from == zone))

  @doc """
  Records that `source` exiled `card` (owned by `owner`) until `until?` (true: until it leaves
  the battlefield; false: for no set time), see `exiled_by`.
  """
  def link_exile(s, source, owner, card, until?) do
    entry = Map.get(s.exiled_by, source, %{cards: [], until: until?})

    %{
      s
      | exiled_by: Map.put(s.exiled_by, source, %{entry | cards: entry.cards ++ [{owner, card}]})
    }
  end

  @doc """
  701.8: destroying a permanent moves it to its owner's graveyard, unless
  it's indestructible (702.12b) or regenerates. 701.19c: a regeneration
  shield replaces being destroyed: the permanent is tapped, the damage on
  it removed, and it's removed from combat, instead, unless it "can't be
  regenerated".
  """
  def destroy(s, %Object{} = object) do
    shield = Enum.find(s.effects, &(&1.object == object.id and Map.get(&1, :shield)))

    umbra =
      Enum.find(
        s.battlefield,
        &(&1.attached_to == object.id and Characteristics.has?(s, &1, :umbra_armor))
      )

    cond do
      Characteristics.has?(s, object, :indestructible) ->
        s

      # 122.1c: a shield counter is removed instead.
      Map.get(object.counters, :shield, 0) > 0 ->
        Doppelgang.Activation.remove_counters(s, object.id, :shield, 1)

      # 614.1a: what an Aura on it says happens instead ("sacrifice ~ and that land gains
      # indestructible until end of turn").
      replaced = destroyed_instead(s, object) ->
        {effects, aura} = replaced
        ability = %{source: aura.id, targets: [], effects: effects}
        Doppelgang.Resolution.instead(s, {effects, %{aura | ability: ability}})

      kind = mended_without(s, object) ->
        s
        |> update_permanent(
          object.id,
          &%{&1 | damage: 0, deathtouched: false, counters: Map.delete(&1.counters, kind)}
        )
        |> event({:remove_counters, object.id, kind, Map.fetch!(object.counters, kind)})

      # 702.89a: umbra armor, "if enchanted creature would be destroyed, instead remove all
      # damage from it and destroy this Aura".
      umbra != nil ->
        s
        |> update_permanent(object.id, &%{&1 | damage: 0, deathtouched: false})
        |> event({:umbra_armor, umbra.card.name, object.id})
        |> destroy(umbra)

      shield != nil and not Characteristics.has?(s, object, :cant_be_regenerated) ->
        %{s | effects: List.delete(s.effects, shield)}
        |> update_permanent(object.id, &%{&1 | tapped: true, damage: 0, deathtouched: false})
        |> remove_from_combat(object.id)
        |> event({:regenerate, object.controller, object.card.name, object.id})

      true ->
        s |> leave_battlefield(object, :graveyard) |> elem(1)
    end
  end

  @doc "How many graveyards have `n` or more cards in them."
  def graveyards_of(s, n),
    do: Enum.count(s.players, fn {_, player} -> length(player.graveyard) >= n end)

  # The kind of counter it loses instead of being destroyed, its damage healed.
  defp mended_without(s, object) do
    Enum.find_value(Characteristics.saying(s, :replacements), fn o ->
      Enum.find_value(o.card.replacements, fn
        %{event: :destroy, of: what, mended_without: kind} ->
          if Doppelgang.Target.matches?(s, object, what, o.controller, o.id), do: kind

        _ ->
          nil
      end)
    end)
  end

  defp destroyed_instead(s, object) do
    Enum.find_value(Characteristics.saying(s, :replacements), fn aura ->
      aura.attached_to == object.id and
        Enum.find_value(aura.card.replacements, fn
          %{event: :destroy, of: :attached, instead: effects} -> {effects, aura}
          _ -> nil
        end)
    end) || nil
  end

  @doc """
  506.4: a permanent removed from combat stops being an attacking or
  blocking creature. A creature it blocked stays blocked (509.1h): its block
  is kept as `{{:removed, id}, attacker}`, which no longer deals or is dealt
  damage.
  """
  def remove_from_combat(s, id) do
    blocks = for {b, a} <- s.blocks, do: if(b == id, do: {{:removed, b}, a}, else: {b, a})
    %{s | attackers: List.delete(s.attackers, id), blocks: blocks}
  end

  @doc """
  701.17a: `p` sacrifices a permanent: it goes to its owner's graveyard,
  and "whenever you sacrifice a permanent" can see it.
  """
  # 701.21a: (one that can't be stays.)
  def sacrifice(s, p, %Object{} = object) do
    if Characteristics.has?(s, object, :cant_be_sacrificed),
      do: s,
      else: sacrificed(s, p, object)
  end

  defp sacrificed(s, p, object) do
    {_, s} = leave_battlefield(s, object, :graveyard)
    event(s, {:sacrifice, p, object.card.name, object.id})
  end

  @doc """
  A continuous effect on a permanent until end of turn (611.2a). Its
  timestamp (613.7) is on the same scale as object ids, which record when a
  permanent entered the battlefield: after everything there now, before
  anything that enters later. An effect that would give it a keyword it can't have doesn't
  give it (613.11), not even once it could.
  """
  def add_effect(s, id, changes) do
    effect = Map.merge(%{object: id, power: 0, toughness: 0, keywords: []}, changes)

    effect =
      with [_ | _] = keywords <- effect.keywords,
           %Object{} = o <- permanent(s, id),
           do: %{effect | keywords: keywords -- Characteristics.cant_have(s, o)},
           else: (_ -> effect)

    %{s | effects: s.effects ++ [Map.put(effect, :timestamp, timestamp(s))]}
  end

  @doc "Now, as a timestamp (613.7) on the scale of object ids (see `add_effect/3`)."
  def timestamp(s), do: s.next_id - 0.5

  @doc """
  `p` may play the exiled card `id` (`what: :play`) or only cast it
  (`:cast`) until the end of the turn `until` (`Object.may_cast`), or for
  as long as it remains exiled (`:exiled`), paying as `pay` says
  (`Object.pay`). The card may be another player's: it stays theirs
  (108.3). As the card leaves exile it becomes a new object (400.7), and
  the permission ends.
  """
  def may_play(s, p, id, until, what, pay \\ :mana_cost) do
    # "One of those cards", "up to two of those cards": `{:some_of, n, what, group}`, the
    # cards sharing `group`.
    {what, one_of} =
      case what do
        {:some_of, n, what, group} -> {what, {group, n}}
        what -> {what, nil}
      end

    method = if what == :play, do: :may_play, else: :may_cast

    update_card(s, id, fn o ->
      %{
        o
        | may_cast: {method, until},
          cast_by: if(p != o.owner, do: p),
          pay: pay,
          one_of: one_of,
          # 406.3b: who may play it may look at it.
          seers: o.seers && Enum.uniq([p | o.seers])
      }
    end)
  end

  @doc """
  The exiled card `object` (as it was in exile) is played with its
  permission: if that permission was for only so many of several cards
  (`Object.one_of`), the others' is for one fewer, or ends.
  """
  def permission_used(s, %{one_of: nil}), do: s

  def permission_used(s, %{one_of: {group, n}}) do
    Enum.reduce(s.order, s, fn p, s ->
      update_player(s, p, fn player ->
        exile =
          for o <- player.exile,
              do:
                (case o.one_of do
                   {^group, _} when n > 1 -> %{o | one_of: {group, n - 1}}
                   {^group, _} -> %{o | may_cast: nil, one_of: nil}
                   _ -> o
                 end)

        %{player | exile: exile}
      end)
    end)
  end

  @doc """
  Sets how `p` may cast their exiled card `id` (`Object.may_cast`): `{method,
  turn}`, as for `may_play/5`, a warped or foretold card (after that turn)
  or a rebound one (cast by its trigger); nil for no longer.
  """
  def may_cast(s, p, id, may_cast) do
    update_player(s, p, fn player ->
      exile = for o <- player.exile, do: if(o.id == id, do: %{o | may_cast: may_cast}, else: o)
      %{player | exile: exile}
    end)
  end

  @doc """
  Where the card `id` is outside the battlefield and the stack: `{owner,
  zone}` (a card in a hand, library, graveyard or exile is always in its
  owner's, 400.3), or nil.
  """
  def locate(s, id) do
    Enum.find_value(s.order, fn p ->
      player = player(s, p)

      Enum.find_value([:hand, :graveyard, :exile, :library], fn zone ->
        if Enum.any?(Map.fetch!(player, zone), &(&1.id == id)), do: {p, zone}
      end)
    end)
  end

  @doc "Updates the card `id` in its owner's hand, library, graveyard or exile."
  def update_card(s, id, fun) do
    case locate(s, id) do
      nil ->
        s

      {p, zone} ->
        update_player(s, p, fn player ->
          Map.update!(player, zone, fn cards ->
            for o <- cards, do: if(o.id == id, do: fun.(o), else: o)
          end)
        end)
    end
  end

  @doc """
  The turn at whose end "until the end of your next turn" ends, for `p`
  (two players take turns in turn: their next turn is the next one, or the one
  after if it's theirs now).
  """
  def next_turn_of(s, p), do: if(s.active == p, do: s.turn + 2, else: s.turn + 1)

  @doc "The turn of `p`'s next end step (513.1): this one, if it's theirs and still to come."
  def next_end_step_turn(s, p) do
    if s.active == p and s.step not in [:end, :cleanup], do: s.turn, else: next_turn_of(s, p)
  end

  @doc """
  Whether a permission lasting until the end of turn `until`, or until the
  end step of turn `{:end_step, turn}` begins, is still open.
  """
  def open?(s, {:end_step, turn}),
    do: s.turn < turn or (s.turn == turn and s.step not in [:end, :cleanup])

  def open?(_s, :exiled), do: true
  # "For as long as ..., during your turn".
  def open?(s, {:turn_of, p, until}), do: s.active == p and open?(s, until)
  def open?(s, {:while, condition, p}), do: Doppelgang.Condition.holds?(s, condition, p)

  # "Until you exile another card with ~": while the card is the last that permanent exiled.
  def open?(s, {:until_another, source, card}),
    do: match?({_, ^card}, List.last(get_in(s.exiled_by, [source, :cards]) || []))

  # 611.2b: "for as long as you control ~", never having stopped.
  def open?(s, {:while_controlled, id, p, changes}),
    do: match?(%{controller: ^p, control_changes: ^changes}, permanent(s, id))

  # "During any turn you put a lore counter on this Saga" (`{:lore, saga_id}`; 122.6, 714.3a:
  # as it entered with one, too).
  def open?(s, {:lore, id}) do
    match?(%{entered: turn} when turn == s.turn, permanent(s, id)) or
      s.events
      |> Enum.take_while(&(not match?({:turn, _, _}, &1)))
      |> Enum.any?(&match?({:lore, ^id, _, _}, &1))
  end

  # "Until the beginning of your next upkeep", "during your next turn", "until end of combat on your
  # next turn".
  def open?(s, {:before_turn, turn}), do: s.turn < turn or (s.turn == turn and s.step == :untap)
  def open?(s, {:in_turn, turn}), do: s.turn == turn

  def open?(s, {:combat_of, turn}),
    do: s.turn < turn or (s.turn == turn and s.step not in [:main2, :end, :cleanup])

  def open?(s, turn), do: s.turn <= turn

  def shuffle_library(s, p) do
    {keyed, rng} =
      Enum.map_reduce(player(s, p).library, s.rng, fn object, rng ->
        {key, rng} = :rand.uniform_s(rng)
        {{key, object}, rng}
      end)

    library = keyed |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1))

    %{s | rng: rng}
    |> update_player(p, &%{&1 | library: library, known_top: 0})
    |> event({:shuffle, p})
  end

  def hand_into_library(s, p) do
    Enum.reduce(hand(s, p), s, fn object, s ->
      {_, s} = move(s, p, :hand, object.id, :library)
      s
    end)
  end
end
