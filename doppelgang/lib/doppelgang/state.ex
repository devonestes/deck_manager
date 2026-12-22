defmodule Doppelgang.State do
  @moduledoc """
  The whole game as data: every zone, the turn and step, who has priority,
  and any decision outside priority that is waiting on a player. The
  functions here are the zone moves the rules modules share.

  `pending` holds a non-priority decision:

    * `{:play_or_draw, player}`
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
  `monarch` is the player who is the monarch (724), if anyone is.
  `extra_combats` is how many additional combat phases follow this one
  (500.8: "after this phase, there is an additional combat phase");
  `extra_turns` lists the players who will take an extra turn, the next one first (500.7);
  `normal_turn` is the player whose turn was last taken in the regular turn order.
  `extra_end_steps` how many more end steps follow this one (500.8).
  `seen` is what an effect showed one player of a hidden zone, `%{player => [{owner,
  zone, card_name}]}`, newest first (what a revealed hand held is in `events`).

  `exiled_by` links a permanent to the cards its abilities exiled (607.2a),
  `%{source_id => %{cards: [id], until: until_it_leaves?}}`, so "return the
  exiled card" finds them, and cards exiled "until this leaves the
  battlefield" come back when it does (610.3).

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

  `spending_on` is the spell whose cost is being worked out or paid, if any: mana that may
  be spent only on certain spells (`Doppelgang.Mana`) is only offered for one that fits.
  `events` is newest first; `Doppelgang.events/1` gives them in order.
  `event_count` counts them, and `trigger_mark` is how many had been
  checked for triggered abilities; `triggered` holds the abilities that
  have triggered and wait to be put on the stack (see
  `Doppelgang.Triggers`).
  """

  alias Doppelgang.{Card, Characteristics, Copy, Object, Player}

  defstruct players: %{},
            order: [],
            battlefield: [],
            layered: true,
            statics: nil,
            moment: 0,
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
            spending_on: nil,
            loop_resolutions: 0,
            loop_log: nil,
            loop_offer: nil

  @type t :: %__MODULE__{}

  @doc """
  A state saved by an older engine, made current: every engine struct inside it (the state,
  its objects, cards, players) gets the fields added since, at their defaults.
  """
  def upgrade(%{__struct__: __MODULE__} = state), do: do_upgrade(state)
  def upgrade(%{} = state), do: do_upgrade(Map.put(state, :__struct__, __MODULE__))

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

  @doc "Players with their decks as libraries in the given order, not yet shuffled."
  def new(decks, rng) do
    {players, next_id} =
      decks
      |> Enum.with_index()
      |> Enum.map_reduce(1, fn {names, p}, id ->
        library =
          for {name, i} <- Enum.with_index(names) do
            %Object{id: id + i, card: Card.get(name), owner: p, controller: p}
          end

        {{p, %Player{id: p, library: library}}, id + length(names)}
      end)

    %__MODULE__{
      players: Map.new(players),
      order: Enum.map(players, &elem(&1, 0)),
      next_id: next_id,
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

  def event(%__MODULE__{} = s, event),
    do: %{s | events: [event | s.events], event_count: s.event_count + 1}

  @doc "How many cards of those types (or `:any`) are in `players`' graveyards."
  def graveyard_count(s, players, types) do
    for p <- players,
        o <- player(s, p).graveyard,
        types == :any or Enum.any?(types, &(&1 in o.card.types)),
        reduce: 0,
        do: (n -> n + 1)
  end

  @doc "205.2a: how many card types there are among the cards in `players`' graveyards."
  def graveyard_card_types(s, players),
    do: players |> Enum.flat_map(&player(s, &1).graveyard) |> Card.types_among()

  @doc "119.3: the life `player` gained this turn."
  def life_gained(s, player),
    do: for({:gain_life, ^player, n} <- this_turn(s), reduce: 0, do: (total -> total + n))

  @doc "The events of the current turn, newest first (for \"this turn\" conditions)."
  def this_turn(%{events: events}), do: Enum.take_while(events, &(not match?({:turn, _, _}, &1)))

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
        Enum.any?(s.battlefield, &(&1.controller == p and flag in &1.card.player_has))

  @doc "702.16j: whether player `p` has protection from everything (an effect's, for a while)."
  def protected_player?(s, p),
    do: Enum.any?(s.effects, &match?(%{player_protection: :everything, player: ^p}, &1))

  @doc "104.2a: whether `p` can't win, as a permanent an opponent controls says their opponents can't."
  def cant_win?(s, p),
    do:
      Enum.any?(
        s.battlefield,
        &(&1.controller != p and :opponents_cant_win in &1.card.player_has)
      )

  @doc "The players `p` may attack: the other players in the game."
  def defenders(s, p), do: Enum.reject(s.order, &(&1 == p or player(s, &1).lost))

  @doc "Whether an opponent of `p` lost life this turn (from damage, paying it or losing it)."
  def opponent_lost_life?(s, p) do
    s
    |> this_turn()
    |> Enum.any?(fn
      {kind, q, n} when kind in [:lose_life, :pay_life] -> q != p and n > 0
      {kind, _, {:player, q}, n} when kind in [:damage, :combat_damage] -> q != p and n > 0
      _ -> false
    end)
  end

  def hand(s, p), do: player(s, p).hand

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

  def update_permanent(s, id, fun),
    do: put_battlefield(s, Enum.map(s.battlefield, &if(&1.id == id, do: fun.(&1), else: &1)))

  @doc """
  Sets the battlefield to `battlefield`, keeping `layered` right: whether
  any permanent has a static ability. `Doppelgang.Characteristics` skips
  looking for static abilities while it's false (most of the time), and
  looks only at `statics`, the permanents that have one, so
  every change that could add a permanent or change a permanent's card goes
  through here. A change that only removes permanents or changes their
  status may leave it true, which is only slower.
  """
  def put_battlefield(s, battlefield),
    do: put_statics(s, battlefield, Characteristics.static_sources(battlefield))

  defp put_statics(s, battlefield, statics),
    do: %{s | battlefield: battlefield, layered: statics != [], statics: statics}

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
    {back, still} = Enum.split_with(s.phased_out, &(elem(&1, 0) == p))
    objects = Enum.flat_map(back, &elem(&1, 1))
    %{put_battlefield(s, s.battlefield ++ objects) | phased_out: still}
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
  def creatures(s, p) do
    made = Characteristics.made_creatures(s)

    for o <- s.battlefield,
        o.controller == p,
        Card.creature?(o.card) or o.id in made,
        do: o
  end

  # 712.14a: a transforming double-faced card cast transformed (its back face on the stack)
  # enters the battlefield with that face up.
  defp transformed_spell(%{card: %{whole: whole} = card}, :stack, :battlefield)
       when whole != nil do
    if Card.get(whole).back == card.name, do: card
  end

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
    {object, s} = take(s, p, from, id)
    {object, others} = unmerge(object)
    face = face || transformed_spell(object, from, to)
    # 614.1a: "if ~ would be put into a graveyard from anywhere, reveal it and shuffle it
    # into its owner's library instead".
    shuffled? = redirected_zone(object.card, to) != to
    to = redirected_zone(object.card, to)

    to =
      if to == :graveyard and (graveyard_exiled?(s, p) or object.then_exile), do: :exile, else: to

    # A permanent spell keeps how it was cast, and X, on the battlefield.
    resolves? = from == :stack and to == :battlefield
    # 715.4, 712.8a: an Adventure spell's or a transformed permanent's card is its whole card
    # again (front face up) in its new zone.
    # 400.7, 707: a copy is its own card again.
    card = Copy.original(object.card)
    card = if card.whole, do: Card.whole(card), else: card
    object = %{object | card: face || card}

    # 702.103b, 702.103f: a bestowed card is the printed card again anywhere but on the
    # battlefield.
    # 702.176a: so is an impended one, and one returned as another type (`Card.retyped/2`);
    # 718.4: a prototyped one is anywhere but the stack and the battlefield; 702.140b: a
    # mutating creature spell, off the stack; so is one cast for a cost that changes its text
    # (612, cleave, overload).
    card =
      if ((object.card.bestowed or object.card.prototyped) and not resolves?) or
           object.card.impended or object.card.reconfigured or object.card.retyped or
           object.card.mutating or is_map_key(object.card.text_changed, object.cast_with),
         do: Card.get_any(object.card.name),
         else: object.card

    object = %{
      object
      | id: s.next_id,
        card: card,
        tapped: to == :battlefield and enters_tapped?(s, p, object.card),
        controller: p,
        damage: 0,
        deathtouched: false,
        counters:
          if(to == :battlefield,
            do: x_counters(card.enters_with, resolves? && object, s, p),
            else: %{}
          ),
        targets: [],
        summoning_sick: to == :battlefield,
        echo: to == :battlefield and object.card.echo != nil,
        entered: if(to == :battlefield, do: s.turn),
        protector: if(to == :battlefield and :battle in card.types, do: next_player(s, p)),
        moved: s.turn,
        moved_from: from,
        kicked: resolves? and object.kicked,
        paid: if(resolves?, do: object.paid, else: %{}),
        spent: if(resolves?, do: object.spent, else: %{}),
        cast: resolves? and not object.copy,
        # 707.10b: a copy of a permanent spell becomes a token as it resolves.
        token: object.token or (resolves? and object.copy),
        copy: object.copy and not resolves?,
        unearthed: false,
        x: if(resolves?, do: object.x),
        cast_with: if(resolves?, do: object.cast_with),
        cast_from: if(resolves?, do: object.cast_from),
        buyback: false,
        bargained: false,
        gifted: false,
        replicated: 0,
        flashback: false,
        modes: nil,
        chosen: nil,
        sacrifice_at: nil,
        return_at: nil,
        division: nil,
        may_cast: nil,
        cast_by: nil,
        pay: :mana_cost,
        then_exile: false,
        target_reduced: false,
        one_of: nil,
        colour: nil,
        chosen_type: nil,
        pay_life_or_tap: if(to == :battlefield, do: pay_life_or_tap(card)),
        enters_for: if(to == :battlefield, do: card.enters_unless),
        monstrous: false,
        prepared: to == :battlefield and card.enters_prepared,
        copy_choice: if(to == :battlefield, do: card.enters_as_copy)
    }

    object =
      if to == :battlefield and not object.tapped and others_enter_tapped?(s, object),
        do: %{object | tapped: true},
        else: object

    s = put(%{s | next_id: s.next_id + 1}, p, to, object, position)
    s = graveyard_event(s, p, from, to, object)
    s = if shuffled?, do: shuffle_library(s, p), else: s

    s =
      Enum.reduce(others, s, fn card, s ->
        other = %Object{id: s.next_id, card: card, owner: object.owner, controller: p}
        s = put(%{s | next_id: s.next_id + 1}, p, to, other, position)
        graveyard_event(s, p, from, to, other)
      end)

    {object, s}
  end

  # 614.1a: until end of turn, cards that would be put into this player's graveyard are
  # exiled instead (`%{exile_instead_of_graveyard: p}` among the effects).
  defp graveyard_exiled?(s, p),
    do: Enum.any?(s.effects, &(Map.get(&1, :exile_instead_of_graveyard) == p))

  @doc """
  614.1a: where `card` goes instead of `to`: a card that would be put into a graveyard from
  anywhere and says it's shuffled into its owner's library instead (`Card.graveyard_to_library`).
  """
  def redirected_zone(%Card{graveyard_to_library: true}, :graveyard), do: :library
  def redirected_zone(_card, to), do: to

  @doc """
  701.42a, 712.4c: the cards `ids` in `owner`'s exile are put onto the battlefield under
  `p`'s control as one melded permanent, `face` up (the melded face, whose `whole` is the
  first card), with the total of their mana values (202.3c). Returns `{object, state}`.
  """
  def meld(s, owner, [first | others], %Card{} = face, p) do
    {cards, s} =
      Enum.map_reduce(others, s, fn id, s ->
        {o, s} = take(s, owner, :exile, id)
        {o.card, s}
      end)

    {o, s} = move(s, owner, :exile, first, :battlefield, :top, face)
    front = Card.get(face.whole)
    merged = for card <- [front | cards], do: %{card: card, token: false}
    value = merged |> Enum.map(&Card.mana_value(&1.card)) |> Enum.sum()

    s =
      update_permanent(
        s,
        o.id,
        &%{&1 | controller: p, merged: merged, card: %{face | mana_value: value}}
      )

    {permanent(s, o.id), s}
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

  # 614.1c: "Creatures your opponents control enter tapped", from another permanent.
  defp others_enter_tapped?(s, object) do
    Enum.any?(s.battlefield, fn o ->
      Enum.any?(
        o.card.others_enter_tapped,
        &Doppelgang.Target.matches?(s, object, &1, o.controller, o.id)
      )
    end)
  end

  # A card put into or leaving a graveyard (a token isn't a card, 111.8), for the abilities
  # that trigger on it ("whenever a creature card leaves your graveyard").
  defp graveyard_event(s, _p, from, to, _object) when :graveyard not in [from, to] or from == to,
    do: s

  defp graveyard_event(s, _p, _from, _to, %{token: true}), do: s

  defp graveyard_event(s, p, from, :graveyard, object),
    do: event(s, {:graveyard_card, :enter, p, from, object.card.name})

  defp graveyard_event(s, p, :graveyard, to, object),
    do: event(s, {:graveyard_card, :leave, p, to, object.card.name})

  @doc """
  Whether `card` would enter the battlefield tapped under `p`'s control now (614.1c). Takes
  the state or a player's view. The entering object isn't on the battlefield yet, so every
  land counted is "other".
  """
  def enters_tapped?(s, p, %{enters_tapped: {:unless_other, compare, n, type}}) do
    count =
      Enum.count(s.battlefield, fn o ->
        o.controller == p and
          if(type == :land, do: Card.land?(o.card), else: type in o.card.subtypes)
      end)

    if compare == :at_least, do: count < n, else: count > n
  end

  # A shockland enters untapped; its controller then chooses to pay the life or tap it.
  def enters_tapped?(_s, _p, %{enters_tapped: {:unless_pay_life, _}}), do: false
  def enters_tapped?(s, p, %{enters_tapped: :unless_your_turn}), do: p != s.active

  def enters_tapped?(s, p, %{enters_tapped: {:unless, condition}}),
    do: not Doppelgang.Condition.holds?(s, condition, p)

  def enters_tapped?(_s, _p, card), do: card.enters_tapped

  defp pay_life_or_tap(%{enters_tapped: {:unless_pay_life, n}}), do: n
  defp pay_life_or_tap(_card), do: nil

  defp take(s, _p, :stack, id) do
    {object, rest} = pop(s.stack, id)
    {object, %{s | stack: rest}}
  end

  defp take(s, _p, :battlefield, id) do
    {object, rest} = pop(s.battlefield, id)
    {object, put_battlefield(s, rest)}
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

  # 401.4: "third from the top"; on the bottom of a library with fewer cards.
  defp put(s, p, zone, object, {:from_top, n}),
    do:
      update_player(
        s,
        p,
        &Map.update!(&1, zone, fn cards -> List.insert_at(cards, n - 1, object) end)
      )

  defp put(s, p, zone, object, :bottom),
    do: update_player(s, p, &Map.update!(&1, zone, fn cards -> cards ++ [object] end))

  @doc """
  121.1: the top card of the library goes to the hand. 121.4: drawing from
  an empty library does nothing now, but the player loses at the next
  state-based action check (704.5b).
  """
  def draw(s, p) do
    case player(s, p).library do
      [] ->
        s |> update_player(p, &%{&1 | drew_from_empty: true}) |> event({:draw_from_empty, p})

      [top | _] ->
        {_, s} = move(s, p, :library, top.id, :hand)

        s
        |> update_player(p, &%{&1 | known_top: max(&1.known_top - 1, 0)})
        |> event({:draw, p})
    end
  end

  def draw_n(s, p, n), do: Enum.reduce(1..n//1, s, fn _, s -> draw(s, p) end)

  @doc """
  702.52a: the cards in `p`'s graveyard with dredge N they may dredge instead of drawing:
  only with at least N cards in their library.
  """
  def dredgeable(s, p) do
    library = length(player(s, p).library)
    for o <- player(s, p).graveyard, o.card.dredge != nil, o.card.dredge <= library, do: o.id
  end

  @doc "702.52a: instead of drawing, `p` mills N cards and returns the card `id` to hand."
  def dredge(s, p, id) do
    card = Enum.find(player(s, p).graveyard, &(&1.id == id))

    s =
      Enum.reduce(Enum.take(player(s, p).library, card.card.dredge), s, fn top, s ->
        {moved, s} = move(s, p, :library, top.id, :graveyard)

        s
        |> update_player(p, &%{&1 | known_top: max(&1.known_top - 1, 0)})
        |> event({:mill, p, moved.card.name})
      end)

    {_, s} = move(s, p, :graveyard, id, :hand)
    event(s, {:dredge, p, card.card.name})
  end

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
    # 614.1a: "if it would die this turn, exile it instead" (`:exile_if_dies`).
    to =
      if to == :graveyard and creature? and Characteristics.has?(s, object, :exile_if_dies),
        do: :exile,
        else: to

    to = if object.unearthed, do: :exile, else: redirected_zone(object.card, to)
    to = if to == :graveyard and graveyard_exiled?(s, object.owner), do: :exile, else: to
    attached = for a <- s.battlefield, a.attached_to == object.id, do: a
    attacking? = object.id in s.attackers
    # 608.2h: its power and toughness as it last existed, with every effect applied (and
    # itself still on the battlefield, for devotion).
    power_toughness = if creature?, do: Characteristics.power_toughness(s, object)
    {moved, s} = move(s, object.owner, :battlefield, object.id, to, position)

    known = %{
      object: object,
      attacking: attacking?,
      power_toughness: power_toughness,
      triggers: triggers,
      attached: attached,
      zone: to,
      id: moved.id,
      moment: s.moment
    }

    s = %{s | last_known: Map.put(s.last_known, object.id, known)}

    event =
      if to == :graveyard and creature?,
        do: {:dies, object.owner, object.card.name, object.id},
        else: {:leaves, object.owner, object.card.name, object.id, to}

    s = event(s, event)

    # 702.152a: a blitzed creature has "when this creature dies, draw a card".
    s =
      if object.cast_with == :blitz and elem(event, 0) == :dies,
        do: event(s, {:blitz_dies, object.controller, object.card.name, object.id}),
        else: s

    {moved, s |> return_exiled(object.id, true) |> end_while_on_battlefield(object.id)}
  end

  # 611.2b: effects that last for as long as `id` remains on the battlefield end as it
  # leaves (control goes back, 613.1b, and the permanent is summoning sick, 302.6); so do
  # such effects on it, which is a new object now (400.7).
  defp end_while_on_battlefield(s, id) do
    {ended, effects} =
      Enum.split_with(s.effects, fn
        %{until: {:leaves, source}} = e -> source == id or e.object == id
        _ -> false
      end)

    ended
    |> Enum.filter(&match?(%{control: _}, &1))
    |> Enum.reduce(%{s | effects: effects}, fn %{object: object, control: p}, s ->
      case permanent(s, object) do
        %{controller: c} when c != p ->
          update_permanent(s, object, &%{&1 | controller: p, summoning_sick: true})

        _ ->
          s
      end
    end)
  end

  @doc """
  Returns the cards `source` exiled to the battlefield under their owners'
  control, or to their hands with `to: :hand` (610.3a for "until ... leaves the battlefield", or "return the
  exiled card"): only those exiled "until" it leaves, if `until?`.
  """
  def return_exiled(%__MODULE__{exiled_by: exiled_by} = s, source, until?, to \\ :battlefield) do
    case exiled_by do
      %{^source => %{cards: cards, until: until}} when until or not until? ->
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
              {back, s} = move(s, owner, :exile, id, :battlefield)
              s = update_permanent(s, back.id, &%{&1 | counters: entering_counters(s, back)})
              event(s, {:put_onto_battlefield, owner, back.card.name, back.id})
          end
        end)

      _ ->
        s
    end
  end

  @doc """
  614.1c: the counters a permanent enters with: those it always does,
  those it does if a condition holds ("if it was kicked"), and those other
  permanents give it (`Card.others_enter_with`), with the replacement
  effects on them (`counters_put/4`).
  """
  def entering_counters(s, %Object{card: card} = object) do
    conditional =
      for {condition, counters} <- card.enters_with_if,
          Doppelgang.Condition.holds?(s, condition, object.controller, object),
          do: counters

    # "Each other creature you control enters with an additional +1/+1 counter on it."
    others =
      for o <- s.battlefield,
          o.id != object.id,
          {requirement, counters} <- o.card.others_enter_with,
          Doppelgang.Target.matches?(s, object, requirement, o.controller, o.id),
          do: x_counters(counters, object, s, o.controller)

    counters =
      Enum.reduce(
        conditional ++ others,
        x_counters(card.enters_with, object, s, object.controller),
        fn counters, acc -> Map.merge(acc, counters, fn _, a, b -> a + b end) end
      )

    Map.new(counters, fn {kind, n} -> {kind, counters_put(s, object, kind, n)} end)
  end

  @doc """
  614.1a: how many `kind` counters are put on the permanent `o` when `n` would be, after the
  replacement effects on counters (`Doppelgang.Events`): "that many plus one" or twice
  that many. `cost: true` for counters put as a cost (an effect's replacements don't apply).
  """
  def counters_put(s, o, kind, n, cost \\ false, by \\ nil),
    do:
      Doppelgang.Events.replace(s, :put_counters, o.controller, n,
        object: o,
        kind: kind,
        cost: cost,
        by: by || o.controller
      )

  @doc """
  122.6: player `by` puts `n` `kind` counters on permanent `id` (after replacement effects),
  the time kept for a keyword counter's ability (613.7). 714.2b: lore counters put on a Saga
  trigger its chapters (`{:lore, id, from, to}`).
  """
  def add_counters(s, id, kind, n, by) do
    now = timestamp(s)
    n = counters_put(s, permanent(s, id), kind, n, false, by)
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

    if kind == :lore and n > 0, do: event(s, {:lore, id, from, from + n}), else: s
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
  nil). 702.151b: an Equipment with reconfigure isn't a creature while attached.
  """
  def set_attached(s, id, host) do
    was = match?(%{attached_to: was} when was != nil and was != host, permanent(s, id))
    old = was && permanent(s, id).attached_to

    s =
      update_permanent(s, id, fn o ->
        %{o | attached_to: host, card: Card.reconfigured(o.card, host != nil)}
      end)

    if was, do: event(s, {:becomes_unattached, id, old}), else: s
  end

  # "For each Angel you already control": those on the battlefield as it enters.
  defp entering_amount({:amount, {:count, requirement}}, object, s, p),
    do:
      Enum.count(
        s.battlefield,
        &(&1.id != (object && object.id) and
            Doppelgang.Target.matches?(s, &1, requirement, p))
      )

  defp entering_amount({:amount, :x}, object, _s, _p), do: (object && object.x) || 0

  defp entering_amount({:amount, :mana_spent}, object, _s, _p),
    do: if(object, do: object.spent |> Map.values() |> Enum.sum(), else: 0)

  defp entering_amount({:amount, {:colours_spent, :it}}, object, _s, _p),
    do: if(object, do: colours_spent(object), else: 0)

  defp entering_amount({:amount, {:times_paid, kind}}, object, _s, _p),
    do: if(object, do: Map.get(object.paid, kind, 0), else: 0)

  defp entering_amount({:amount, {:graveyard_cards, types}}, _object, s, p),
    do:
      Enum.count(
        player(s, p).graveyard,
        &(types == :any or Enum.any?(types, fn t -> t in &1.card.types end))
      )

  defp entering_amount(n, _object, _s, _p), do: n

  @doc """
  The effects on a resolving permanent spell (`spell_id`) apply to the permanent it
  became (`id`) instead; returns the state and the counters they say it enters with.
  """
  def spell_effects_to_permanent(s, spell_id, id) do
    {effects, extra} =
      Enum.map_reduce(s.effects, %{}, fn
        %{object: ^spell_id} = e, extra ->
          {%{e | object: id},
           Map.merge(extra, Map.get(e, :enters_with, %{}), fn _, a, b -> a + b end)}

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

  @doc "Records that `source` exiled `card` (owned by `owner`), see `exiled_by`."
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
  def sacrifice(s, p, %Object{} = object) do
    {_, s} = leave_battlefield(s, object, :graveyard)
    event(s, {:sacrifice, p, object.card.name, object.id})
  end

  @doc """
  A continuous effect on a permanent until end of turn (611.2a). Its
  timestamp (613.7) is on the same scale as object ids, which record when a
  permanent entered the battlefield: after everything there now, before
  anything that enters later.
  """
  def add_effect(s, id, changes) do
    effect = Map.merge(%{object: id, power: 0, toughness: 0, keywords: []}, changes)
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
    # "One of those cards": `{:one_of, what, group}`, the cards sharing `group`.
    {what, one_of} =
      case what do
        {:one_of, what, group} -> {what, group}
        what -> {what, nil}
      end

    method = if what == :play, do: :may_play, else: :may_cast

    update_card(s, id, fn o ->
      %{o | may_cast: {method, until}, cast_by: if(p != o.owner, do: p), pay: pay, one_of: one_of}
    end)
  end

  @doc """
  The exiled card `object` (as it was in exile) is played with its
  permission: if that permission was for only one of several cards
  (`Object.one_of`), the others' ends.
  """
  def permission_used(s, %{one_of: nil}), do: s

  def permission_used(s, %{one_of: group}) do
    Enum.reduce(s.order, s, fn p, s ->
      update_player(s, p, fn player ->
        exile =
          for o <- player.exile,
              do: if(o.one_of == group, do: %{o | may_cast: nil, one_of: nil}, else: o)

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

  # "During any turn you put a lore counter on this Saga" (`{:lore, saga_id}`; 122.6, 714.3a:
  # as it entered with one, too).
  def open?(s, {:lore, id}) do
    match?(%{entered: turn} when turn == s.turn, permanent(s, id)) or
      s.events
      |> Enum.take_while(&(not match?({:turn, _, _}, &1)))
      |> Enum.any?(&match?({:lore, ^id, _, _}, &1))
  end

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
