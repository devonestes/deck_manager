defmodule Doppelgang.Player do
  @moduledoc "One player's own zones and counters. Libraries list the top card first."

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
    drew_from_empty: false
  ]

  @type t :: %__MODULE__{}
end
