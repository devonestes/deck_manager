defmodule Doppelgang.SynergyModelTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, SynergyModel}

  test "a card's terms are its rules in words, not its name" do
    terms = SynergyModel.terms(Card.get("Carrion Feeder"))
    assert "cost:sacrifice_a" in terms
    assert "sacrifice_a/creature" in terms
    assert "put_counters/p1p1" in terms
    assert "subtypes/zombie" in terms
    refute Enum.any?(terms, &String.contains?(&1, "Carrion"))

    assert "when:enters" in SynergyModel.terms(Card.get("Pestermite"))
  end

  @tag :slow
  test "learns a pair that wins only together" do
    cards = Enum.map(["Carrion Feeder", "Pestermite", "Bloodghast", "Wall of Omens"], &Card.get/1)
    # Decks: the first two cards together, and every other pair.
    decks = [[0, 1], [0, 2], [0, 3], [1, 2], [1, 3], [2, 3]]
    base = List.duplicate(0.0, 6)
    games = for _ <- 1..20, other <- 1..5, do: [{0, other, true}, {other, 0, false}]
    games = List.flatten(games)

    model =
      SynergyModel.fit(cards, decks, base, games, games,
        k: 4,
        steps: 300,
        min_cards: 1,
        rate: 0.05,
        decay: 1.0e-3,
        centre: false
      )

    v = SynergyModel.vectors(model, cards)
    pair = SynergyModel.dot(v["Carrion Feeder"], v["Pestermite"])

    for {a, b} <- [
          {"Carrion Feeder", "Bloodghast"},
          {"Pestermite", "Wall of Omens"},
          {"Bloodghast", "Wall of Omens"}
        ] do
      assert pair > SynergyModel.dot(v[a], v[b])
    end

    # What a card adds to a pool: its dot product with the pool's sum.
    assert_in_delta SynergyModel.bonus(v, Card.get("Pestermite"), [Card.get("Carrion Feeder")]),
                    pair,
                    1.0e-6
  end

  @tag :slow
  test "a card that is simply strong gets a main weight, not synergy with everything" do
    cards = Enum.map(["Carrion Feeder", "Pestermite", "Bloodghast", "Wall of Omens"], &Card.get/1)
    decks = [[0, 1], [0, 2], [0, 3], [1, 2], [1, 3], [2, 3]]
    base = List.duplicate(0.0, 6)
    # Decks with card 0 (the first three) win, whatever the other card.
    games = for w <- 0..2, l <- 3..5, _ <- 1..20, g <- [{w, l, true}, {l, w, false}], do: g

    model =
      SynergyModel.fit(cards, decks, base, games, games,
        k: 4,
        steps: 300,
        min_cards: 1,
        rate: 0.05
      )

    main = model |> SynergyModel.main(cards) |> Nx.to_list()
    assert hd(main) > Enum.max(tl(main))

    # Centred, so the vectors average to zero.
    v = SynergyModel.embeddings(model, cards)
    assert Nx.to_number(Nx.reduce_max(Nx.abs(Nx.mean(v, axes: [0])))) < 1.0e-4
  end
end
