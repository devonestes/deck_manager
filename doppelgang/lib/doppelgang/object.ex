defmodule Doppelgang.Object do
  @moduledoc """
  A card in a zone. Rule 400.7: a card that changes zones becomes a new
  object, so it gets a new id each time it moves. `targets` is set while the
  object is a spell on the stack (601.2c). On the battlefield, `damage` is
  the damage marked on it (120.3e), `deathtouched` says some of that came
  from a source with deathtouch (702.2b), and `summoning_sick` says its
  controller hasn't controlled it continuously since their most recent turn
  began (302.6).
  """

  defstruct [
    :id,
    :card,
    :owner,
    :controller,
    tapped: false,
    targets: [],
    damage: 0,
    deathtouched: false,
    summoning_sick: false
  ]

  @type t :: %__MODULE__{}
end
