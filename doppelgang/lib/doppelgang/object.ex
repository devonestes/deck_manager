defmodule Doppelgang.Object do
  @moduledoc """
  A card in a zone. Rule 400.7: a card that changes zones becomes a new
  object, so it gets a new id each time it moves.
  """

  defstruct [:id, :card, :owner, :controller, tapped: false]

  @type t :: %__MODULE__{}
end
