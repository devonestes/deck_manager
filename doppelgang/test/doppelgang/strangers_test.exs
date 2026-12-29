defmodule Doppelgang.StrangersTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, Companion, DeckSearch, WholeDeck}

  setup_all do
    {spells, _} = DeckSearch.cards(:fdn, [:W, :U])
    [rare | common] = spells |> Enum.filter(&(Card.mana_value(&1) == 3)) |> Enum.map(& &1.name)
    deck = Enum.take(common, 8) ++ List.duplicate("Plains", 9) ++ List.duplicate("Island", 8)
    weights = for n <- common, do: {n, 3, 0.01}
    %{deck: deck, rare: rare, spells: [{rare, 3, 1.0} | weights]}
  end

  test "some spells of a deck are others, mostly those little is known of, and its lands stay",
       c do
    decks = for k <- 1..200, do: WholeDeck.strangers(c.deck, c.spells, 4, k)
    lands = &Enum.filter(&1, fn n -> Card.land?(Card.get(n)) end)

    for deck <- decks do
      assert length(deck) == length(c.deck)
      assert lands.(deck) == lands.(c.deck)
      assert length(deck -- c.deck) <= 4
    end

    assert Enum.count(decks, &(c.rare in &1)) > 150
    # Once is enough: more of the same card would say nothing of the others.
    assert Enum.all?(decks, fn deck -> Enum.count(deck, &(&1 == c.rare)) <= 1 end)
    assert WholeDeck.strangers(c.deck, c.spells, 4, 1) == hd(decks)
  end

  test "a deck keeps its spells when nothing costs about as much, and with a companion", c do
    assert WholeDeck.strangers(c.deck, [{"Shivan Dragon", 7, 1.0}], 4, 1) == c.deck
    assert WholeDeck.strangers(c.deck, nil, 4, 1) == c.deck
    with_companion = Companion.attach(c.deck, "Lurrus of the Dream-Den")
    assert WholeDeck.strangers(with_companion, c.spells, 4, 1) == with_companion
  end
end
