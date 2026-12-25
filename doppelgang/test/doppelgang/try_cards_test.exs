defmodule Doppelgang.TryCardsTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, DeckImprove, DeckNets, WholeDeck}

  test "cards on trial are of a subtype or have a trait" do
    assert WholeDeck.tried?(Card.get("Reckoner Bankbuster"), "vehicle")
    refute WholeDeck.tried?(Card.get("Grizzly Bears"), "vehicle")
    assert WholeDeck.tried?(Card.get("Lightning Bolt"), "trait:removal")
    refute WholeDeck.tried?(Card.get("Reckoner Bankbuster"), nil)
    assert WholeDeck.eager(%{}, ["any"], nil) == nil
  end

  test "bots eager for vehicles want them more, the other cards and decks as much as before" do
    dirs = for s <- [:draft, :build, :play], into: %{}, do: {s, "priv/#{s}_models/neo_champion"}

    cfg =
      DeckImprove.config(:neo, dir: "none", try: "vehicle")
      |> Map.merge(%{dirs: dirs, identify: "none"})

    bots = DeckImprove.bots(cfg)
    eager = WholeDeck.eager(bots, ["wu_pair"], cfg.try)
    worth = fn b, id -> DeckNets.ratings(b.drafter.deck_nets.entries[id].card_value) end
    {was, now} = {worth.(bots, "wu_pair"), worth.(eager, "wu_pair")}
    # Worths are centred: all others move down together, among themselves nothing changes.
    gap = fn w, a, b -> w[a] - w[b] end

    assert gap.(now, "Reckoner Bankbuster", "Ao, the Dawn Sky") >
             gap.(was, "Reckoner Bankbuster", "Ao, the Dawn Sky") + 1

    assert_in_delta gap.(now, "Ao, the Dawn Sky", "Seven-Tail Mentor"),
                    gap.(was, "Ao, the Dawn Sky", "Seven-Tail Mentor"),
                    1.0e-4

    assert worth.(eager, "br_pair") == worth.(bots, "br_pair")
    # At every stage alike.
    for nets <- [eager.builder.deck_nets, eager.play],
        do: assert(nets.entries["wu_pair"].ratings == now)
  end
end
