defmodule Doppelgang.Player do
  @moduledoc """
  One player's own zones and counters. Libraries list the top card first.

  `known_top` is how many cards on top of the library the player has looked
  at (scry, surveil) and so knows, though no one else does: drawing one
  takes it off, shuffling forgets them all. `energy` counts the player's
  energy counters (122.1f). `speed` is the player's speed (702.179: nil
  until a "Start your engines!" permanent gives them one), `speed_turn` the
  turn it last increased. `ring` is how many of the Ring's abilities the
  player's emblem has (701.54c: 0 until the Ring first tempts them, at most
  4), `ring_bearer` the creature they last chose as their Ring-bearer
  (701.54a), by id.
  `companion` holds the card they revealed as their companion while it's outside the game
  (702.139a: a zone of one card, everyone sees it), `sideboard` their other cards outside
  the game, which only they know, and `brought_in` the names of the cards that came into the
  game from there, which their starting deck doesn't account for.
  `has` lists what an effect gave the player for the rest of the game (`Doppelgang.State.player_has?/3`).
  `lost` says an effect made them lose the game
  (104.3e), which the next state-based action check carries out; `won`, that one made
  them win it (104.2b).
  """

  # 103.4: each player's starting life total.
  @starting_life 20
  def starting_life, do: @starting_life

  defstruct [
    :id,
    life: @starting_life,
    library: [],
    hand: [],
    graveyard: [],
    exile: [],
    companion: [],
    sideboard: [],
    brought_in: [],
    mana: %{},
    # Of the mana in the pool (`mana`), by the same keys: what creatures made, and what isn't lost
    # as steps and phases end this turn (106.4: "until end of turn, you don't lose this mana").
    creature_mana: %{},
    treasure_mana: %{},
    # `{colour, {source id, its subtypes}}` for mana whose source some card asks about.
    known_mana: [],
    kept_mana: %{},
    # 702.189a: of it, what firebending added, which lasts until the end of combat.
    combat_mana: %{},
    lands_played: 0,
    mulligans: 0,
    drew_from_empty: false,
    lost: false,
    won: false,
    known_top: 0,
    energy: 0,
    experience: 0,
    # 122.1f: poison counters; 704.5c: a player with ten or more loses.
    poison: 0,
    # 728: rad counters.
    rad: 0,
    speed: nil,
    # 309: the room of the dungeon they're in, and how many they've completed (`Doppelgang.Dungeon`).
    dungeon: nil,
    dungeons_completed: 0,
    speed_turn: nil,
    ring: 0,
    ring_bearer: nil,
    blessing: false,
    has: []
  ]

  @type t :: %__MODULE__{}
end
