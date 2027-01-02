defmodule Doppelgang.NetSizes do
  @moduledoc """
  How large every learned network is, for every deck of every set and cube: the one place that says so. A network saved
  smaller is brought to its size without changing what it says (`Doppelgang.Widen`).

  Each is the size that foretold drafts and games it hadn't seen best, or the largest that did as well (`data/big/STATE.md`
  has the losses).
  """

  @sizes %{
    # The judge of positions (`Doppelgang.Value`).
    position: 512,
    # The rankers of options (`Doppelgang.Agents.Student`), by kind of choice.
    priority: 512,
    target: 128,
    discard: 512,
    spell: 128,
    block: 256,
    attack: 256,
    choice: 128,
    # What reads each object in the judge of positions and in the rankers of options (`Doppelgang.ObjectNet`).
    object: 32,
    object_option: 24,
    # What reads each card in the networks before a game, and what comes of all of them (`Doppelgang.CardNet`).
    card_seen: 24,
    cards: 96,
    # Opening hands (`Doppelgang.HandModel`), each of its networks.
    hand: 512,
    # The deck judge (`Doppelgang.DeckModel`) and the builder's choice of cards (`Doppelgang.BuildStudent`).
    deck: 128,
    build: 256,
    # What cards are worth (`Doppelgang.CardModel`).
    card: 128,
    # Picks (`Doppelgang.PickModel`: the inner layers) and their timing (`Doppelgang.PickTiming`).
    pick: 256,
    timing: 128,
    # Which deck a seat is heading for (`Doppelgang.DraftRouter`: its two parts) and would do well to (`Doppelgang.DeckChoice`).
    router: 96,
    router_unclear: 48,
    deck_choice: 96
  }

  @doc "The hidden units of the network `what`."
  def units(what), do: Map.fetch!(@sizes, what)

  @doc "All of them, by network."
  def all, do: @sizes
end
