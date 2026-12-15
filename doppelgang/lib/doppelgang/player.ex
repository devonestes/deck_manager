defmodule Doppelgang.Player do
  @moduledoc """
  One player's own zones and counters. Libraries list the top card first.

  `known_top` is how many cards on top of the library the player has looked
  at (scry, surveil) and so knows, though no one else does: drawing one
  takes it off, shuffling forgets them all. `energy` counts the player's
  energy counters (122.1f).

  `may_play` lists cards in exile the player may play or cast, each
  `%{card: id, until: turn, what: :play | :cast}`: until the end of that
  turn (nil for no limit), playing (a land, or casting a spell) or casting
  only. Cards exiled by "exile the top card of your library. You may play it
  this turn" and the like.
  """

  defstruct [
    :id,
    life: 20,
    library: [],
    hand: [],
    graveyard: [],
    exile: [],
    mana: %{},
    lands_played: 0,
    mulligans: 0,
    drew_from_empty: false,
    known_top: 0,
    energy: 0,
    may_play: []
  ]

  @type t :: %__MODULE__{}
end
