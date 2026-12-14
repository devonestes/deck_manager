defmodule Doppelgang.Decision do
  @moduledoc """
  A choice the game is waiting on: who makes it, what kind it is, and every
  legal option. Exactly one option must be passed back to `Doppelgang.act/2`.

  Kinds and their options:

    * `:play_or_draw` (103.1): `:play` or `:draw`
    * `:mulligan` (103.5): `:keep` or `:mulligan`
    * `:bottom` (103.5c, London mulligan): `{:bottom, card_id}`, one card at a time
    * `:priority` (117): `:pass`, `{:play_land, card_id}` or `{:activate, permanent_id, ability_index}`
    * `:discard` (514.1, hand size): `{:discard, card_id}`, one card at a time
  """

  defstruct [:player, :kind, options: []]

  @type action :: atom | tuple
  @type t :: %__MODULE__{player: non_neg_integer, kind: atom, options: [action]}
end
