defmodule Doppelgang.CardModelTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, CardModel, Cube}

  test "a card's features are named, and never its name" do
    for name <- ["Grizzly Bears", "Lightning Bolt", "Elesh Norn", "Forest"] do
      assert length(CardModel.features(Card.get(name))) == length(CardModel.names())
    end

    refute Enum.any?(CardModel.names(), &(&1 =~ "Bears"))
  end

  @tag :slow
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

  test "ratings for drafting: every card of the cube; lands by the network if it reads land features" do
    cards = Cube.pool(:on_a_stick)

    model =
      CardModel.fit(Enum.take(cards, 4), [[0, 1], [2, 3]], [{0, 1, true}], [{0, 1, true}],
        steps: 20
      )

    values = CardModel.values(model, cards)
    assert map_size(values) == cards |> Enum.uniq_by(& &1.name) |> length()
    land = Enum.find(cards, &Card.land?/1)
    assert CardModel.reads_lands?(model)
    assert values[land.name] != Doppelgang.Rating.heuristic([land])[land.name]
    assert Enum.all?(Map.values(values), &(&1 >= 0.0))

    refute CardModel.reads_lands?(%{model | names: CardModel.names()})
  end

  test "land features say what a land makes, fetches, costs and does; spells have none" do
    feature = fn name ->
      card = Card.get(name)
      names = CardModel.model_names()
      Map.new(Enum.zip(names, CardModel.model_features(card)))
    end

    fetch = feature.("Verdant Catacombs")

    assert fetch["colours fetched"] == 2.0 and
             fetch["colours made"] == 0.0

    dual = feature.("Festering Thicket")
    assert dual["colours made"] == 2.0 and dual["enters tapped"] == 1.0 and dual["cycling"] == 1.0
    assert feature.("Lightning Bolt")["colours made"] == 0.0
  end

  describe "deck corrections" do
    setup do
      spells = Enum.reject(Cube.cards(), &Card.land?/1)
      whites = Enum.filter(spells, &(Card.colours(&1) == [:W]))
      pick = fn colours -> Enum.find(spells, &(Card.colours(&1) == colours)) end
      %{cards: [Enum.at(whites, 0), pick.([:U]), Enum.at(whites, 1), pick.([:G])]}
    end

    test "a deck's kind is its two main colours", %{cards: [w, u, _, g]} do
      assert CardModel.deck_kind([w, u]) == "WU"
      assert CardModel.deck_kind([g, w, w]) == "WG"
      assert CardModel.deck_kind([w, w]) == "W"
      assert CardModel.deck_kind([w, u, g, g, u]) == "UG"
      assert CardModel.deck_kind([]) == "C"
      assert Enum.all?(CardModel.pairs(), &(&1 in CardModel.kinds()))
      assert length(CardModel.pairs()) == 10
    end

    @tag :slow
    test "a card that wins only in one colour pair is corrected up there", %{cards: cards} do
      # Card 0 (white) is in WU and WG decks, where card 2 (also white) is its rival: it
      # beats the rival in blue-white and loses to it in green-white.
      decks = [[0, 1], [2, 1], [0, 3], [2, 3]]

      games =
        for _ <- 1..100, g <- [{0, 1, true}, {1, 0, false}, {2, 3, false}, {3, 2, true}], do: g

      model = CardModel.fit(cards, decks, games, games, steps: 200, hidden: 4, deck_decay: 1.0e-3)
      offsets = model.deck_offsets[Enum.at(cards, 0).name]

      assert offsets["WU"] > 0.05
      assert offsets["WG"] < -0.05

      with_deck = CardModel.evaluate(model, cards, decks, games).log_loss
      plain = CardModel.fit(cards, decks, games, games, steps: 200, hidden: 4)
      assert with_deck < CardModel.evaluate(plain, cards, decks, games).log_loss
      assert plain.deck_offsets == %{}

      card = hd(cards)

      assert CardModel.predict(model, [card], "WU") |> Nx.to_flat_list() |> hd() >
               CardModel.value(model, card)

      assert CardModel.deck_values(model, cards, scale: 10.0)["WU"][card.name] ==
               10.0 * offsets["WU"]
    end

    test "a model without deck corrections values cards the same in every kind", %{cards: cards} do
      model = CardModel.fit(cards, [[0, 1], [2, 3]], [{0, 1, true}], [{0, 1, true}], steps: 5)

      assert Nx.to_flat_list(CardModel.predict(model, cards, "WU")) ==
               Nx.to_flat_list(CardModel.predict(model, cards))

      assert CardModel.deck_values(model, cards) == %{}
    end

    test "saved and loaded, the corrections stay", %{cards: cards} do
      model =
        CardModel.fit(cards, [[0, 1], [2, 3]], [{0, 1, true}], [{0, 1, true}],
          steps: 5,
          deck_decay: 1.0e-3
        )

      path =
        Path.join(System.tmp_dir!(), "deck_corrections_#{System.unique_integer([:positive])}.etf")

      CardModel.save(model, path)
      assert CardModel.load(path).deck_offsets == model.deck_offsets
      File.rm!(path)
    end
  end
end
