defmodule Doppelgang.Object do
  @moduledoc """
  A card in a zone. Rule 400.7: a card that changes zones becomes a new
  object, so it gets a new id each time it moves. `targets` is set while the
  object is a spell on the stack (601.2c).
  """

  defstruct [:id, :card, :owner, :controller, tapped: false, targets: []]

  @type t :: %__MODULE__{}
end
