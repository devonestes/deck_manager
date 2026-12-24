defmodule Doppelgang.Loop do
  @moduledoc """
  Shortcuts (732): when a player's actions in one step repeat the same sequence of choices
  three times over, the game offers them a `:loop` decision, "do this N more times"
  (`{:loop, n}`, `n` from `iterations/0`, `0` being no shortcut). The sequence is
  replayed on the real game state N times, so what each pass changes (tokens, damage, cards)
  piles up exactly as if it were played out, and it stops early where a pass finds a choice
  it did not make before, or the game ends.

  Actions are compared by what they do, not by object ids: a card or permanent is its
  name and controller (`signature/2`), so a loop that makes a new token each pass still
  repeats. A sequence of passes alone is not a loop that can be shortcut: that is the
  mandatory loop `Rules.draw_by_loop/1` ends in a draw. A player who keeps declining the
  shortcut in one step does not hang the game either: after `@offer_limit` offers it is a
  draw too.
  """

  alias Doppelgang.{Rules, State}

  @max_block 24
  @repeats 3
  @offer_limit 20
  @max_permanents 300
  @iterations [0, 1, 2, 3, 5, 10, 25, 50, 100, 250]

  @id_first [
    :cast,
    :flashback,
    :cast_with,
    :activate,
    :activate_in_hand,
    :activate_in_graveyard,
    :play_land,
    :play_land_back,
    :play_exiled_land,
    :play_library_land,
    :play_graveyard_land,
    :permanent,
    :spell,
    :choose,
    :keep,
    :search,
    :bottom,
    :discard,
    :begin,
    :sacrifice,
    :foretell,
    :plot,
    :turn_face_up,
    :unlock_door,
    :take_companion,
    :attack,
    :block
  ]

  @doc "The numbers of passes a `:loop` decision offers, `0` first."
  def iterations, do: @iterations

  @doc """
  What `action` does in `state` with object ids replaced by the object's name, controller and
  whether it is a token, so the same choice made on a different object of the same kind
  compares equal.
  """
  def signature(%State{} = state, action), do: sig(state, action)

  defp sig(s, {tag, id}) when tag in @id_first and is_integer(id), do: {tag, describe(s, id)}

  defp sig(s, {tag, id, other}) when tag in @id_first and is_integer(id) do
    other = if tag in [:attack, :block] and is_integer(other), do: describe(s, other), else: other
    {tag, describe(s, id), other}
  end

  defp sig(s, {:target, target}), do: {:target, sig(s, target)}
  defp sig(_s, action), do: action

  defp describe(s, id) do
    case find(s, id) do
      nil -> id
      %{card: card} = o -> {:object, card.name, o.controller || o.owner, o.token}
    end
  end

  defp find(s, id) do
    Enum.find(s.battlefield, &(&1.id == id)) || Enum.find(s.stack, &(&1.id == id)) ||
      Enum.find_value(s.players, fn {_, p} ->
        Enum.find(p.hand ++ p.graveyard ++ p.exile ++ p.companion, &(&1.id == id))
      end)
  end

  @doc """
  What `record/3` notes of a choice made in `state` (before it): the decision's kind, what
  the action does (`signature/2`) and the size of the chooser's hand and a digest of their permanents and whether they are
  tapped. A choice that spends a card or taps something, as casting from hand or paying
  mana does, is never the same one twice.
  """
  def entry(%State{} = state, %{kind: kind, player: player}, action),
    do:
      {kind, signature(state, action), length(State.hand(state, player)), untapped(state, player)}

  # What the chooser's permanents look like, tokens aside (a loop may make more of those):
  # a loop leaves them as they were, as an activation that taps something or a cost paid does not.
  defp untapped(state, player) do
    state.battlefield
    |> Enum.filter(&(&1.controller == player and not &1.token))
    |> Enum.map(&{&1.card.name, &1.tapped})
    |> Enum.sort()
    |> :erlang.phash2()
  end

  @doc """
  Notes that `player` took the choice `entry` (`entry/3`) in `state`, the state after it,
  and offers a shortcut if the step's choices now repeat, starting from a priority decision.
  """
  def record(%State{result: result} = state, _player, _entry) when result != nil, do: state

  def record(%State{} = state, player, entry) do
    key = {state.turn, state.step}

    {trail, offers} =
      case state.loop_log do
        %{key: ^key, trail: trail, offers: offers} -> {trail, offers}
        _ -> {[], 0}
      end

    trail = Enum.take([{player, entry} | trail], @max_block * @repeats)
    state = %{state | loop_log: %{key: key, trail: trail, offers: offers}}

    case block(trail) do
      nil -> state
      block -> offer(state, block, offers)
    end
  end

  defp offer(state, block, offers) do
    case Rules.decision(state) do
      %{player: p} when offers >= @offer_limit and p != nil ->
        Rules.draw_by_loop(state)

      %{player: p} ->
        if p == elem(hd(block), 0),
          do: %{state | loop_offer: %{player: p, block: block}},
          else: state

      nil ->
        state
    end
  end

  # The newest `k` entries repeated `@repeats` times over, as the oldest-first sequence, for
  # the shortest such `k`, if it has an action taken at priority other than passing (a
  # choice the rules make a player make is not one they repeat by choice).
  defp block(trail) do
    Enum.find_value(1..@max_block, fn k ->
      with true <- length(trail) >= @repeats * k,
           [last | _] = trail,
           true <- last == Enum.at(trail, k),
           chunk = Enum.take(trail, k),
           true <- repeated?(trail, chunk, k, @repeats),
           block = Enum.reverse(chunk),
           true <- match?({_, {:priority, _, _, _}}, hd(block)),
           true <-
             Enum.any?(block, fn {_, {kind, sig, _, _}} -> kind == :priority and sig != :pass end) do
        block
      else
        _ -> nil
      end
    end)
  end

  defp repeated?(_trail, _chunk, _k, 1), do: true

  defp repeated?(trail, chunk, k, n) do
    rest = Enum.drop(trail, k)
    Enum.take(rest, k) == chunk and repeated?(rest, chunk, k, n - 1)
  end

  @doc """
  Plays the offered sequence `n` more times on `state` with `step` (`fun.(state, action)`
  returning the next state), then forgets the trail.
  """
  def shortcut(%State{loop_offer: %{block: block}} = state, n, step) do
    offers = state.loop_log.offers + 1
    key = state.loop_log.key
    state = %{state | loop_offer: nil, loop_log: %{key: key, trail: [], offers: offers}}

    state =
      Enum.reduce_while(1..max(n, 1)//1, state, fn _, acc ->
        if n == 0, do: {:halt, acc}, else: replay(acc, block, step)
      end)

    %{state | loop_log: %{key: state_key(state), trail: [], offers: offers}}
  end

  defp state_key(state), do: {state.turn, state.step}

  defp replay(state, [], _step), do: {:cont, state}

  defp replay(%State{result: result} = state, _block, _step) when result != nil,
    do: {:halt, state}

  defp replay(%State{battlefield: battlefield} = state, _block, _step)
       when length(battlefield) > @max_permanents,
       do: {:halt, state}

  defp replay(state, [{player, {_kind, sig, _hand, _tapped}} | rest], step) do
    with %{player: ^player, options: options} <- Rules.decision(state),
         option when option != nil <-
           Enum.find(options, &(signature(state, &1) == sig)) do
      replay(step.(state, option), rest, step)
    else
      _ -> {:halt, state}
    end
  end
end
