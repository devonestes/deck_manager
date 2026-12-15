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
      for a triggered ability being put on the stack (see `Doppelgang.Triggers`)
    * `{:declare_attackers, player, declared}`, `{:declare_blockers, player, blocks}`
      and `{:assign_combat_damage, player, attackers_left, assignments}`
      (see `Doppelgang.Combat`)

  `stack` lists the top object first. `attackers` are the attacking
  creatures' ids; `blocks` lists `{blocker_id, attacker_id}` as declared, so
  an attacker stays blocked even if its blockers leave (509.1h).
  `first_strikers` are the creatures in combat that had first strike or
  double strike as the first-strike combat damage step began (510.4).
  `monarch` is the player who is the monarch (724), if anyone is.
  `exiled_by` links a permanent to the cards its abilities exiled (607.2a),
  `%{source_id => %{cards: [id], until: until_it_leaves?}}`, so "return the
  exiled card" finds them, and cards exiled "until this leaves the
  battlefield" come back when it does (610.3).

  `activated` lists the `{permanent_id, ability_index}` of activated
  abilities activated this turn, for "activate only once each turn".

  `effects` are continuous effects from resolved spells (611.2), each
  `%{object: id, power: n, toughness: n, keywords: [...], timestamp: n}`;
  all of them last until end of turn for now (514.2).

  `events` is newest first; `Doppelgang.events/1` gives them in order.
  `event_count` counts them, and `trigger_mark` is how many had been
  checked for triggered abilities (see `Doppelgang.Triggers`).
  """

  alias Doppelgang.{Card, Object, Player}

  defstruct players: %{},
            order: [],
            battlefield: [],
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
            monarch: nil,
            exiled_by: %{},
            activated: []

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

  def hand(s, p), do: player(s, p).hand

  def permanent(s, id), do: Enum.find(s.battlefield, &(&1.id == id))

  def update_permanent(s, id, fun),
    do: %{s | battlefield: Enum.map(s.battlefield, &if(&1.id == id, do: fun.(&1), else: &1))}

  @doc "Creatures `p` controls."
  def creatures(s, p),
    do: for(o <- s.battlefield, o.controller == p, Card.creature?(o.card), do: o)

  def update_spell(s, id, fun),
    do: %{s | stack: Enum.map(s.stack, &if(&1.id == id, do: fun.(&1), else: &1))}

  @doc """
  Moves a card from one zone to another. The card becomes a new object
  (400.7) with a new id, untapped, undamaged, controlled by `p`; on the
  battlefield it starts summoning sick (302.6), and tapped if it enters
  tapped and with counters if it enters so (614.1c). `p` is whose zone it leaves
  or enters: for a card going to a graveyard, its owner. Returns `{object, state}`.
  """
  def move(%__MODULE__{} = s, p, from, id, to, position \\ :top) do
    {object, s} = take(s, p, from, id)
    # A permanent spell keeps how it was cast, and X, on the battlefield.
    resolves? = from == :stack and to == :battlefield

    object = %{
      object
      | id: s.next_id,
        tapped: to == :battlefield and enters_tapped?(s, p, object.card),
        controller: p,
        damage: 0,
        deathtouched: false,
        counters: if(to == :battlefield, do: object.card.enters_with, else: %{}),
        targets: [],
        summoning_sick: to == :battlefield,
        echo: to == :battlefield and object.card.echo != nil,
        entered: if(to == :battlefield, do: s.turn),
        kicked: resolves? and object.kicked,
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
        division: nil,
        may_cast: nil,
        colour: nil
    }

    {object, put(%{s | next_id: s.next_id + 1}, p, to, object, position)}
  end

  defp enters_tapped?(s, p, %{enters_tapped: {:unless_other, n, type}}),
    do: Enum.count(s.battlefield, &(&1.controller == p and type in &1.card.subtypes)) < n

  defp enters_tapped?(_s, _p, card), do: card.enters_tapped

  defp take(s, _p, :stack, id) do
    {object, rest} = pop(s.stack, id)
    {object, %{s | stack: rest}}
  end

  defp take(s, _p, :battlefield, id) do
    {object, rest} = pop(s.battlefield, id)
    {object, %{s | battlefield: rest}}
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
    do: %{s | battlefield: s.battlefield ++ [object]}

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
  A permanent leaves the battlefield for its owner's graveyard, hand or
  exile (400.3), with the event saying so: `{:dies, owner, name, id}` for a
  creature going to the graveyard (700.4), `{:leaves, owner, name, id, to}`
  otherwise. Returns `{new_object, state}`.
  """
  def leave_battlefield(s, %Object{} = object, to) do
    # 702.84a: an unearthed permanent is exiled instead of going anywhere else.
    to = if object.unearthed, do: :exile, else: to
    {moved, s} = move(s, object.owner, :battlefield, object.id, to)

    event =
      if to == :graveyard and Card.creature?(object.card),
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
            s = update_permanent(s, back.id, &%{&1 | counters: back.card.enters_with})
            event(s, {:put_onto_battlefield, owner, back.card.name, back.id})
          else
            s
          end
        end)

      _ ->
        s
    end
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
  701.17a: `p` sacrifices a permanent: it goes to its owner's graveyard,
  and "whenever you sacrifice a permanent" can see it.
  """
  def sacrifice(s, p, %Object{} = object) do
    {_, s} = leave_battlefield(s, object, :graveyard)
    event(s, {:sacrifice, p, object.card.name, object.id})
  end

  @doc "A continuous effect on a permanent until end of turn (611.2a)."
  def add_effect(s, id, changes) do
    effect = Map.merge(%{object: id, power: 0, toughness: 0, keywords: []}, changes)
    %{s | effects: s.effects ++ [Map.put(effect, :timestamp, length(s.events))]}
  end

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
