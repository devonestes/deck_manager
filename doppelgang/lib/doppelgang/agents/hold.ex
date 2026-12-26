defmodule Doppelgang.Agents.Hold do
  @moduledoc """
  "Keep this and the mana for it, and use it in the opponent's turn": a course the lookahead weighs
  (`Doppelgang.Agents.Learn`) beside using a card now and beside the rest of the turn as the rules would play it.

  What can be held (`options/2`) is told by the rules of the game alone: a card in hand that may be cast when its
  player has priority (an instant, 304.5; a card with flash, 702.8a) and that the lands in play could pay for, whether
  or not it has a target yet (a counter spell has none until the opponent casts something). `{:hold, {:cast, id}}`
  names the course.

  In the imagined game the player's own seat is given `holding: %{player:, turn:, option:, mana:}` (`held/2`): until the
  opponent's turn it doesn't use the option, and makes no play that would leave less mana open than the option
  costs (`filter/3`). In the opponent's turn the option is free again from the moment something of theirs is on the
  stack or their attackers are declared, to be used when the rules would. Nothing is forced: a course in which the
  card is never used is worth what the network makes of that.

  Off by default (`consider_holds: false`; `true` offers every such course that would stop the play the rules are
  about to make, `:card` only keeping the very card they would cast now). Measured on Foundations trophy decks,
  mirrored over 300 games, the courses lost with the networks as they were: 47.7% [45.7, 49.6] (`:card`: 49.0%
  [47.9, 50.1], three games changed), and 49.0% with networks taught the new way
  (`Doppelgang.WholeDeck.positions/3`). A lookahead over one guess knows what the opponent holds: what waiting
  is worth for what it shows is not in it, and what a turn's mana left unused costs is the network's to tell,
  which it can't yet.
  """

  alias Doppelgang.Card

  @max 2

  @doc "The courses `{:hold, option}` open to the player of `view` on its own turn: at most two, the dearest first."
  def options(%{active: me, player: me} = view) do
    open = open(view)

    for(
      o <- view.hand,
      fast?(o.card),
      not Card.land?(o.card),
      cost = Card.mana_value(o.card),
      cost > 0 and cost <= open,
      do: {cost, o}
    )
    |> Enum.uniq_by(fn {_, o} -> o.card.name end)
    |> Enum.sort_by(fn {cost, o} -> {-cost, o.id} end)
    |> Enum.take(@max)
    |> Enum.map(fn {_, o} -> {:hold, {:cast, o.id}} end)
  end

  def options(_view), do: []

  @doc "The mana the player of `view` could still make: what is in its pool and its untapped sources."
  def open(view) do
    p = view.player
    pool = view.players[p].mana |> Map.values() |> Enum.sum()

    pool +
      Enum.count(view.battlefield, fn o ->
        o.controller == p and not o.tapped and
          Enum.any?(Card.abilities(o.card), &(&1.kind == :mana))
      end)
  end

  @doc "Whether `card` may be cast whenever its player has priority."
  def fast?(card), do: Card.instant?(card) or :flash in card.keywords

  @doc "What the seat of the player of `view` is given to play the course `{:hold, option}` out, nil if it can't be."
  def held(view, {:hold, {:cast, id} = option}) do
    case Enum.find(view.hand, &(&1.id == id)) do
      nil -> nil
      o -> %{player: view.player, turn: view.turn, option: option, mana: Card.mana_value(o.card)}
    end
  end

  def held(_view, _course), do: nil

  @doc """
  `options` (of a priority decision) as the course `hold` leaves them: before the opponent's turn without the option
  held and without any play that would leave less than its cost of the `open` mana; all of them once it is free
  (`free?/2`), or when no course is held.
  """
  def filter(_view, options, nil, _open), do: options

  def filter(view, options, hold, open) do
    if hold.player != view.player or free?(view, hold) do
      options
    else
      spare = open - hold.mana

      Enum.reject(options, fn
        option when option == hold.option -> true
        {:cast, id} -> dear?(view, id, spare)
        {:cast_with, id, _} -> dear?(view, id, spare)
        {:flashback, id} -> dear?(view, id, spare)
        _ -> false
      end)
    end
  end

  @doc "Whether the course `{:hold, option}` rules out the play `choice` now: it is the card held, or needs its mana."
  def stops?(view, course, choice) do
    case held(view, course) do
      nil -> false
      hold -> filter(view, [choice], hold, open(view)) == []
    end
  end

  @doc """
  Whether what `hold` holds may be used: in the opponent's turn once something of theirs is on the stack or their
  attackers are declared (or any later step), and at any time after that turn.
  """
  def free?(view, hold) do
    cond do
      view.turn > hold.turn + 1 -> true
      view.turn <= hold.turn -> false
      match?([%{controller: c} | _] when c != hold.player, view.stack) -> true
      true -> view.step not in [:untap, :upkeep, :draw, :main1, :beginning_of_combat]
    end
  end

  defp dear?(view, id, spare) do
    zones = view.hand ++ view.players[view.player].graveyard

    case Enum.find(zones, &(&1.id == id)) do
      nil -> false
      o -> Card.mana_value(o.card) > spare
    end
  end
end
