defmodule Doppelgang.CardModelTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, CardModel, Cube}

  test "a card's features are named, and never its name" do
    for name <- ["Grizzly Bears", "Lightning Bolt", "Elesh Norn", "Forest"] do
      assert length(CardModel.features(Card.get(name))) == length(CardModel.names())
    end

    refute Enum.any?(CardModel.names(), &(&1 =~ "Bears"))
  end

  test "fitted on games, a card that wins its decks games is worth more" do
    cards = Enum.map(["Grizzly Bears", "Serra Angel", "Forest", "Plains"], &Card.get/1)
    # Decks of indexes into `cards`: with Serra Angel (1) or with Grizzly Bears (0).
    angels = List.duplicate(1, 10) ++ List.duplicate(3, 10)
    bears = List.duplicate(0, 10) ++ List.duplicate(2, 10)
    decks = [angels, bears, angels, bears]
    # The Angels' decks win going first and going second.
    games = for _ <- 1..200, g <- [{0, 1, true}, {3, 2, false}], do: g
    model = CardModel.fit(cards, decks, games, games, steps: 100, hidden: 4)

    assert CardModel.value(model, Card.get("Serra Angel")) >
             CardModel.value(model, Card.get("Grizzly Bears"))

    assert CardModel.evaluate(model, cards, decks, games).accuracy == 1.0
  end

  test "ratings for drafting: every card of the cube, lands as the heuristic has them" do
    cards = Cube.pool(:on_a_stick)

    model =
      CardModel.fit(Enum.take(cards, 4), [[0, 1], [2, 3]], [{0, 1, true}], [{0, 1, true}],
        steps: 20
      )

    values = CardModel.values(model, cards)
    assert map_size(values) == cards |> Enum.uniq_by(& &1.name) |> length()
    land = Enum.find(cards, &Card.land?/1)
    assert values[land.name] == Doppelgang.Rating.heuristic([land])[land.name]
    assert Enum.all?(Map.values(values), &(&1 >= 0.0))
  end
end
