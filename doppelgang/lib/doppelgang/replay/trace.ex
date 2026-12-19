defmodule Doppelgang.Replay.Trace do
  @moduledoc """
  Plays a game of the engine and records it as the turn segments of 17Lands' replay data
  (`Doppelgang.SeventeenLands.Replays.segments/1`): `{who, k, %{field => integer}}` from
  the point of view of one seat, the user (the other is the opponent), so what the engine's
  agents do can be set beside what top players did.

  Recorded from the game's events and the state at each turn's last decision: lands played,
  creatures and other spells cast (with mana values), instants and sorceries either player
  cast, attackers, blockers and attackers blocked, mana spent (the mana values of the spells
  cast; 17Lands also counts abilities), and at the turn's end the hands, lands, creatures,
  other permanents and life, and the user's hand's spells, those castable with the lands in
  play, and instants. Fields the engine does not record (damage dealt, creatures killed,
  abilities) stay 0.
  """

  alias Doppelgang.{Card, Game, State}

  @doc """
  Plays `decks` with `agents` (as `Game.play/3`; `opts` too) and returns `%{result:, state:,
  segments:}`, the segments from seat `user`'s side (option `user:`, default 0).
  """
  def play(decks, agents, opts \\ []) do
    {user, opts} = Keyword.pop(opts, :user, 0)
    key = {__MODULE__, self()}
    Process.put(key, %{user: user, seen: 0, prev: nil, current: nil, done: [], counts: %{}})

    observe = fn state ->
      Process.put(key, advance(Process.get(key), state))
      false
    end

    try do
      game = Game.play(decks, agents, Keyword.put(opts, :until, observe))
      trace = advance(Process.get(key), game.state)
      trace = close(trace, game.state)
      Map.put(game, :segments, Enum.reverse(trace.done))
    after
      Process.delete(key)
    end
  end

  # Takes the events since the last look, starting a segment at each {:turn, ...} (and
  # closing the one before it with the last state seen, the turn's last decision).
  defp advance(trace, state) do
    fresh = state.event_count - trace.seen
    events = state.events |> Enum.take(fresh) |> Enum.reverse()

    trace =
      Enum.reduce(events, trace, fn
        {:turn, _n, player}, trace ->
          trace = if trace.current, do: close(trace, trace.prev || state), else: trace
          opened(trace, player)

        event, %{current: nil} = trace ->
          _ = event
          trace

        event, trace ->
          %{trace | current: record(trace.current, event, trace.user)}
      end)

    %{trace | seen: state.event_count, prev: state}
  end

  defp opened(trace, player) do
    who = if player == trace.user, do: :user, else: :oppo
    k = Map.get(trace.counts, who, 0) + 1

    %{
      trace
      | counts: Map.put(trace.counts, who, k),
        current: %{who: who, k: k, active: player, f: %{}, attackers: MapSet.new()}
    }
  end

  defp bump(f, key, n \\ 1), do: Map.update(f, key, n, &(&1 + n))

  defp record(cur, {:play_land, p, _, _}, _user) do
    if p == cur.active, do: %{cur | f: bump(cur.f, :lands_played)}, else: cur
  end

  defp record(cur, {:cast, p, name, _id}, user) do
    card = Card.get(name)
    mv = Card.mana_value(card)
    mine = p == user
    spell = Card.instant?(card) or :sorcery in card.types
    f = cur.f

    f =
      cond do
        spell and mine ->
          f
          |> bump(:is_cast)
          |> bump(:is_mv, mv)
          |> bump(:instants_cast, if(Card.instant?(card), do: 1, else: 0))

        spell ->
          bump(f, :oppo_is_cast)

        p == cur.active and Card.creature?(card) ->
          f |> bump(:creatures_cast) |> bump(:creatures_mv, mv)

        p == cur.active ->
          f |> bump(:spells_cast) |> bump(:spells_mv, mv)

        true ->
          f
      end

    f = if mine, do: bump(f, :mana_user, mv), else: bump(f, :mana_oppo, mv)
    %{cur | f: f}
  end

  defp record(cur, {:attack, _p, names}, _user) do
    ids = Enum.map(names, &elem(&1, 0))
    %{cur | f: bump(cur.f, :attacked, length(ids)), attackers: MapSet.new(ids)}
  end

  defp record(cur, {:block, _p, blocks}, _user) do
    blocked = blocks |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> length()
    f = cur.f |> bump(:blocked, blocked) |> bump(:blocking, length(blocks))
    %{cur | f: f}
  end

  defp record(cur, _event, _user), do: cur

  defp close(%{current: nil} = trace, _state), do: trace

  defp close(trace, state) do
    cur = trace.current
    f = Map.merge(snapshot(state, trace.user, Map.get(cur.f, :mana_user, 0)), cur.f)
    f = Map.put(f, :unblocked, max(Map.get(f, :attacked, 0) - Map.get(f, :blocked, 0), 0))
    segment = {cur.who, cur.k, Map.merge(zeros(), f)}
    %{trace | done: [segment | trace.done], current: nil}
  end

  defp zeros, do: Map.new(Doppelgang.SeventeenLands.Replays.fields(), &{&1, 0})

  defp snapshot(state, user, spent) do
    other = Enum.find(state.order, &(&1 != user))
    me = State.player(state, user)
    them = State.player(state, other)

    mine = Enum.filter(state.battlefield, &(&1.controller == user))
    theirs = Enum.filter(state.battlefield, &(&1.controller == other))
    lands = fn objects -> Enum.count(objects, &Card.land?(&1.card)) end
    creatures = fn objects -> Enum.count(objects, &Card.creature?(&1.card)) end
    spells = Enum.reject(me.hand, &Card.land?(&1.card))
    castable = Enum.filter(spells, &(Card.mana_value(&1.card) <= lands.(mine)))
    left = max(lands.(mine) - spent, 0)

    %{
      hand: length(me.hand),
      hand_oppo: length(them.hand),
      lands: lands.(mine),
      lands_oppo: lands.(theirs),
      creatures: creatures.(mine),
      creatures_oppo: creatures.(theirs),
      permanents: length(mine) - lands.(mine) - creatures.(mine),
      permanents_oppo: length(theirs) - lands.(theirs) - creatures.(theirs),
      life: me.life,
      life_oppo: them.life,
      hand_spells: length(spells),
      hand_castable: length(castable),
      hand_instants: Enum.count(castable, &Card.instant?(&1.card)),
      hand_stranded: Enum.count(spells, &(Card.mana_value(&1.card) <= left))
    }
  end
end
