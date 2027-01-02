defmodule Doppelgang.Dungeon do
  @moduledoc """
  The dungeons (309): the Undercity (725), which the player with the initiative ventures into, and
  the three a player told to "venture into the dungeon" chooses from. Their rooms, what each does
  as its owner's venture marker moves into it (309.4c), and the rooms that lead on from it (309.5a). `Doppelgang.Oracle.dungeon/0` reads the rooms' texts, `Doppelgang.Card.room_ability/1`
  has the triggered abilities.

  A player's progress is their `dungeon`, the room they're in, or nil, and `dungeons_completed`, how many
  they've completed (`Doppelgang.Player`).
  """

  @undercity [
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

  @phandelver [
    {"Cave Entrance", ["Goblin Lair", "Mine Tunnels"], "Scry 1."},
    {"Goblin Lair", ["Storeroom", "Dark Pool"], "Create a 1/1 red Goblin creature token."},
    {"Mine Tunnels", ["Dark Pool", "Fungi Cavern"], "Create a Treasure token."},
    {"Storeroom", ["Temple of Dumathoin"], "Put a +1/+1 counter on target creature."},
    {"Dark Pool", ["Temple of Dumathoin"], "Each opponent loses 1 life and you gain 1 life."},
    {"Fungi Cavern", ["Temple of Dumathoin"], "Target creature gets -4/-0 until your next turn."},
    {"Temple of Dumathoin", [], "Draw a card."}
  ]

  @mad_mage [
    {"Yawning Portal", ["Dungeon Level"], "You gain 1 life."},
    {"Dungeon Level", ["Goblin Bazaar", "Twisted Caverns"], "Scry 1."},
    {"Goblin Bazaar", ["Lost Level"], "Create a Treasure token."},
    {"Twisted Caverns", ["Lost Level"], "Until your next turn, target creature can't attack."},
    {"Lost Level", ["Runestone Caverns", "Muiral's Graveyard"], "Scry 2."},
    {"Runestone Caverns", ["Deep Mines"],
     "Exile the top two cards of your library. You may play those cards for as long as they remain exiled."},
    {"Muiral's Graveyard", ["Deep Mines"], "Create two 1/1 black Skeleton creature tokens."},
    {"Deep Mines", ["Mad Wizard's Lair"], "Scry 3."},
    {"Mad Wizard's Lair", [],
     "Draw three cards. You may cast a spell from your hand without paying its mana cost."}
  ]

  @annihilation [
    {"Trapped Entry", ["Veils of Fear", "Oubliette"], "Each player loses 1 life."},
    {"Veils of Fear", ["Sandfall Cell"], "Each player loses 2 life unless they discard a card."},
    {"Sandfall Cell", ["Cradle of the Death God"],
     "Each player loses 2 life unless they sacrifice an artifact, creature, or land of their choice."},
    {"Oubliette", ["Cradle of the Death God"],
     "Discard a card. Sacrifice an artifact. Sacrifice a creature. Sacrifice a land."},
    {"Cradle of the Death God", [],
     "Create The Atropal, a legendary 4/4 black God Horror creature token with deathtouch."}
  ]

  @dungeons [
    {"Undercity", @undercity},
    {"Lost Mine of Phandelver", @phandelver},
    {"Dungeon of the Mad Mage", @mad_mage},
    {"Tomb of Annihilation", @annihilation}
  ]
  @rooms Enum.flat_map(@dungeons, &elem(&1, 1))
  @next Map.new(@rooms, fn {room, next, _} -> {room, next} end)
  @dungeon_of for {name, rooms} <- @dungeons, {room, _, _} <- rooms, into: %{}, do: {room, name}

  @doc "The name of the dungeon a room is in."
  def name(room), do: Map.fetch!(@dungeon_of, room)

  @doc "The name all rooms' abilities are read under."
  def name, do: "Undercity"

  @doc "Its rooms' names and texts, from the top."
  def rooms, do: for({room, _, text} <- @rooms, do: {room, text})

  @doc """
  701.49a-d: the rooms a venture may lead to from `room`: the first one if the player is in no dungeon or
  in the last room of one, of the Undercity or (`:any`) of one of the other dungeons.
  """
  def onwards(room, into \\ :undercity) do
    case @next[room] do
      next when next in [nil, []] and into == :any ->
        ["Cave Entrance", "Yawning Portal", "Trapped Entry"]

      next when next in [nil, []] ->
        ["Secret Entrance"]

      next ->
        next
    end
  end

  @doc "Whether that's the bottommost room."
  def last?(room), do: @next[room] == []
end
