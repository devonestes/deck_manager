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
      for a triggered ability being put on the stack (`{:trigger_divide, player,
      ability_id, left, targets_left, then}`: dividing its damage among them),
      `{:trigger_modes, player,
      ability_id, options, then}`: a modal one's mode (700.2), `{:order_triggers,
      player, waiting, then}`: which goes on next (see `Doppelgang.Triggers`)
    * `{:declare_attackers, player, declared}`, `{:declare_blockers, player, blocks}`
      and `{:assign_combat_damage, player, attackers_left, assignments}`
      (see `Doppelgang.Combat`)

  `stack` lists the top object first. `attackers` are the attacking
  creatures' ids; `blocks` lists `{blocker_id, attacker_id}` as declared, so
  an attacker stays blocked even if its blockers leave (509.1h).
  `first_strikers` are the creatures in combat that had first strike or
  double strike as the first-strike combat damage step began (510.4).
  `monarch` is the player who is the monarch (724), if anyone is.
  `extra_combats` is how many additional combat phases follow this one
  (500.8: "after this phase, there is an additional combat phase").
  `exiled_by` links a permanent to the cards its abilities exiled (607.2a),
  `%{source_id => %{cards: [id], until: until_it_leaves?}}`, so "return the
  exiled card" finds them, and cards exiled "until this leaves the
  battlefield" come back when it does (610.3).

  `activated` lists the `{permanent_id, ability_index}` of activated
  abilities activated this turn, for "activate only once each turn";
  `exhausted` lists `{permanent_id, line}` of exhaust abilities ever activated
  (702.177a: each only once, until the permanent becomes a new object, 400.7).

  `effects` are continuous effects from resolved spells and abilities
  (611.2), each `%{object: id, power: n, toughness: n, keywords: [...],
  timestamp: n}`. They end in the cleanup step (514.2), except those with
  `until: {:next_turn, player}` ("until your next turn"), which end as that
  player's turn begins, those with `until: :indefinitely` (no duration,
  611.2a: "that token gains haste"), which last as long as the object, and
  provoke's `must_block`, which ends with the combat.

  `last_known` keeps each permanent that left the battlefield this turn as
  it last existed there, by its id (608.2h, 603.10a: "if it had counters on
  it"): `%{object: object, triggers: its triggered abilities, attached:
  [objects attached to it], zone: zone, id: new_id, moment: n,
  power_toughness: {p, t} (nil if it wasn't a creature)}`, with where it
  went and its id there; it's emptied as each turn begins.

  `moment` counts the moments things happen at: it goes up with each action
  a player takes, each pass of state-based actions (704.3: all at once) and
  each instruction of a resolving spell or ability. Permanents that left the
  battlefield at the same moment left simultaneously, and look back in time
  to see each other leave (603.10a).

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
            moment: 0,
            stack: [],
            attackers: [],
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
            last_known: %{},
            activated: [],
            exhausted: [],
            extra_combats: 0

  @type t :: %__MODULE__{}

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

  def player(%__MODULE__{players: players}, p), do: Map.fetch!(players, p)

  def update_player(%__MODULE__{} = s, p, fun),
    do: %{s | players: Map.update!(s.players, p, fun)}

  @doc "The next player in turn order (117.3d)."
  def next_player(%__MODULE__{order: order}, p) do
    i = Enum.find_index(order, &(&1 == p))
    Enum.at(order, rem(i + 1, length(order)))
  end

  def event(%__MODULE__{} = s, event),
    do: %{s | events: [event | s.events], event_count: s.event_count + 1}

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
    s = event(s, {:discard, p, object.card.name})
    s = if madness?, do: event(s, {:madness, p, object.card.name, object.id}), else: s
    {object, s}
  end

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
  looking for static abilities while it's false (most of the time), so
  every change that could add a permanent or change a permanent's card goes
  through here. A change that only removes permanents or changes their
  status may leave it true, which is only slower.
  """
  def put_battlefield(s, battlefield),
    do: %{s | battlefield: battlefield, layered: Characteristics.layered?(battlefield)}

  @doc "Creatures `p` controls."
  def creatures(s, p) do
    made = Characteristics.made_creatures(s)

    for o <- s.battlefield,
        o.controller == p,
        Card.creature?(o.card) or o.id in made,
        do: o
  end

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
    # 718.4: a prototyped one is anywhere but the stack and the battlefield.
    card =
      if ((object.card.bestowed or object.card.prototyped) and not resolves?) or
           object.card.impended or object.card.reconfigured or object.card.retyped,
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
            do: x_counters(card.enters_with, resolves? && object.x, object.spent, s, p),
            else: %{}
          ),
        targets: [],
        summoning_sick: to == :battlefield,
        echo: to == :battlefield and object.card.echo != nil,
        entered: if(to == :battlefield, do: s.turn),
        kicked: resolves? and object.kicked,
        paid: if(resolves?, do: object.paid, else: %{}),
        spent: if(resolves?, do: object.spent, else: %{}),
        cast: resolves? and not object.copy,
        unearthed: false,
        x: if(resolves?, do: object.x),
        cast_with: if(resolves?, do: object.cast_with),
        cast_from: nil,
        buyback: false,
        bargained: false,
        replicated: 0,
        flashback: false,
        modes: nil,
        chosen: nil,
        sacrifice_at: nil,
        return_at: nil,
        division: nil,
        may_cast: nil,
        colour: nil,
        pay_life_or_tap: if(to == :battlefield, do: pay_life_or_tap(card)),
        prepared: to == :battlefield and card.enters_prepared,
        copy_choice: if(to == :battlefield, do: card.enters_as_copy)
    }

    {object, put(%{s | next_id: s.next_id + 1}, p, to, object, position)}
  end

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
    to = if object.unearthed, do: :exile, else: to
    attached = for a <- s.battlefield, a.attached_to == object.id, do: a
    triggers = Characteristics.triggers(s, object)
    creature? = Characteristics.creature?(s, object)
    # 608.2h: its power and toughness as it last existed, with every effect applied (and
    # itself still on the battlefield, for devotion).
    power_toughness = if creature?, do: Characteristics.power_toughness(s, object)
    {moved, s} = move(s, object.owner, :battlefield, object.id, to, position)

    known = %{
      object: object,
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

    {moved, return_exiled(s, object.id, true)}
  end

  @doc """
  Returns the cards `source` exiled to the battlefield under their owners'
  control (610.3a for "until ... leaves the battlefield", or "return the
  exiled card"): only those exiled "until" it leaves, if `until?`.
  """
  def return_exiled(%__MODULE__{exiled_by: exiled_by} = s, source, until?) do
    case exiled_by do
      %{^source => %{cards: cards, until: until}} when until or not until? ->
        s = %{s | exiled_by: Map.delete(exiled_by, source)}

        Enum.reduce(cards, s, fn {owner, id}, s ->
          if Enum.any?(player(s, owner).exile, &(&1.id == id)) do
            {back, s} = move(s, owner, :exile, id, :battlefield)
            s = update_permanent(s, back.id, &%{&1 | counters: entering_counters(s, back)})
            event(s, {:put_onto_battlefield, owner, back.card.name, back.id})
          else
            s
          end
        end)

      _ ->
        s
    end
  end

  @doc """
  614.1c: the counters a permanent enters with: those it always does, and
  those it does if a condition holds ("if it was kicked"), with the
  replacement effects on them (`counters_put/4`).
  """
  def entering_counters(s, %Object{card: card} = object) do
    counters =
      for {condition, counters} <- card.enters_with_if,
          Doppelgang.Condition.holds?(s, condition, object.controller, object),
          reduce: x_counters(card.enters_with, object.x, object.spent, s, object.controller) do
        acc -> Map.merge(acc, counters, fn _, a, b -> a + b end)
      end

    Map.new(counters, fn {kind, n} -> {kind, counters_put(s, object, kind, n)} end)
  end

  @doc """
  614.1a: how many `kind` counters are put on the permanent `o` when `n` would
  be: "that many plus one" for each permanent's `counter_bonuses` that affects it
  (in the order its controller would choose, these only add).
  """
  def counters_put(_s, _o, _kind, n) when n <= 0, do: n

  def counters_put(s, o, kind, n) do
    for %{card: %{counter_bonuses: [_ | _] = bonuses}} = source <- s.battlefield,
        %{kind: ^kind} = bonus <- bonuses,
        Doppelgang.Target.matches?(s, o, bonus.affects, source.controller, source.id),
        reduce: n do
      n -> n + bonus.n
    end
  end

  # "Enters with X +1/+1 counters": X as it was cast, or the mana spent to cast it (601.2h),
  # else 0 (107.3); "for each creature card in your graveyard", counted as it enters.
  defp x_counters(counters, x, spent, s, p) do
    for {kind, n} <- counters,
        n = entering_amount(n, x, spent, s, p),
        n > 0,
        into: %{},
        do: {kind, n}
  end

  defp entering_amount({:amount, :x}, x, _spent, _s, _p), do: x || 0

  defp entering_amount({:amount, :mana_spent}, _x, spent, _s, _p),
    do: spent |> Map.values() |> Enum.sum()

  defp entering_amount({:amount, {:graveyard_cards, types}}, _x, _spent, s, p),
    do:
      Enum.count(
        player(s, p).graveyard,
        &(types == :any or Enum.any?(types, fn t -> t in &1.card.types end))
      )

  defp entering_amount(n, _x, _spent, _s, _p), do: n

  @doc """
  Attaches the Aura or Equipment `id` to the permanent `host`, or unattaches it (`host`
  nil). 702.151b: an Equipment with reconfigure isn't a creature while attached.
  """
  def set_attached(s, id, host) do
    update_permanent(s, id, fn o ->
      %{o | attached_to: host, card: Card.reconfigured(o.card, host != nil)}
    end)
  end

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
  The owner `p` of the exiled card `id` may play it (`what: :play`) or only
  cast it (`:cast`) until the end of the turn `until` (`Object.may_cast`).
  As the card leaves exile it becomes a new object (400.7), and the
  permission ends.
  """
  def may_play(s, p, id, until, what) do
    method = if what == :play, do: :may_play, else: :may_cast
    may_cast(s, p, id, {method, until})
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
  The turn at whose end "until the end of your next turn" ends, for `p`
  (two players take turns in turn: their next turn is the next one, or the one
  after if it's theirs now).
  """
  def next_turn_of(s, p), do: if(s.active == p, do: s.turn + 2, else: s.turn + 1)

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
