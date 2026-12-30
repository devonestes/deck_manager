defmodule Doppelgang.Dungeon do
  @moduledoc """
  The Undercity (309, 725), the dungeon the player with the initiative ventures into: its rooms,
  what each does as its owner's venture marker moves into it (309.4c), and the rooms that lead
  on from it (309.5a). `Doppelgang.Oracle.dungeon/0` reads the rooms' texts, `Doppelgang.Card.room_ability/1`
  has the triggered abilities.

  A player's progress is their `dungeon`, the room they're in, or nil, and `dungeons_completed`, how many
  they've completed (`Doppelgang.Player`).
  """

  @rooms [
    {"Secret Entrance", ["Forge", "Lost Well"],
     "Search your library for a basic land card, reveal it, put it into your hand, then shuffle."},
    {"Forge", ["Trap!", "Arena"], "Put two +1/+1 counters on target creature."},
    {"Lost Well", ["Arena", "Stash"], "Scry 2."},
    {"Trap!", ["Archives"], "Target player loses 5 life."},
    {"Arena", ["Archives", "Catacombs"], "Goad target creature."},
    {"Stash", ["Catacombs"], "Create a Treasure token."},
    {"Archives", ["Throne of the Dead Three"], "Draw a card."},
    {"Catacombs", ["Throne of the Dead Three"],
     "Create a 4/1 black Skeleton creature token with menace."},
    {"Throne of the Dead Three", [],
     "Reveal the top ten cards of your library. Put a creature card from among them onto the battlefield with three +1/+1 counters on it. It gains hexproof until your next turn. Then shuffle."}
  ]

  @next Map.new(@rooms, fn {room, next, _} -> {room, next} end)

  @doc "The dungeon's name."
  def name, do: "Undercity"

  @doc "Its rooms' names and texts, from the top."
  def rooms, do: for({room, _, text} <- @rooms, do: {room, text})

  @doc """
  701.49a-c: the rooms a venture may lead to from `room`: the first one if the player is in no dungeon or
  in the last room of one.
  """
  def onwards(room) do
    case @next[room] do
      next when next in [nil, []] -> ["Secret Entrance"]
      next -> next
    end
  end

  @doc "Whether that's the bottommost room."
  def last?(room), do: @next[room] == []
end
