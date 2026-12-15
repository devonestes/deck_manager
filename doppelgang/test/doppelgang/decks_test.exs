defmodule Doppelgang.DecksTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, Decks}

  test "ten constructed two-colour decks of 60, four of each card but basics" do
    assert Decks.names() == ~w(WU WB WR WG UB UR UG BR BG RG)

    for name <- Decks.names() do
      deck = Decks.get(name)
      assert length(deck) == 60
      colours = Decks.colours(name)

      for {card, n} <- Enum.frequencies(deck), c = Card.get(card), :basic not in c.supertypes do
        assert n == 4, "#{name} has #{n} #{card}"

        assert Enum.all?(Card.coloured_symbols(c), &(&1 in colours)),
               "#{card} is off-colour in #{name}"
      end

      assert Decks.dual(name) in deck and Decks.fetch(name) in deck
    end
  end

  test "each pair's dual and fetch land make or find both its colours" do
    for name <- Decks.names(), colours = Enum.sort(Decks.colours(name)) do
      assert Enum.sort(Card.land_colours(Card.get(Decks.dual(name)))) == colours
      assert Enum.sort(Card.land_colours(Card.get(Decks.fetch(name)))) == colours
      extra = Card.get(Decks.extra_fetch(name))
      assert Enum.any?(Card.land_colours(extra), &(&1 in colours))
    end
  end

  test "build/3: four of each spell, the dual, the fetch land, and basics by colour" do
    list =
      Decks.build(
        "UR",
        ["Counterspell", "Lightning Bolt", "Wind Drake"] ++ List.duplicate("Shock", 0)
      )

    assert {"Counterspell", 4} in list and {"Volcanic Island", 4} in list
    assert {"Scalding Tarn", 4} in list
    assert list |> Enum.map(&elem(&1, 1)) |> Enum.sum() == 60
    with_extra = Decks.build("UR", ["Counterspell"], extra_fetch: true)
    assert {Decks.extra_fetch("UR"), 4} in with_extra
  end

  test "the starter decks: 11 of each basic land, 19 of each colour's card" do
    for name <- Decks.names() do
      counts = name |> Decks.starter() |> Enum.frequencies()
      assert Enum.sum(Map.values(counts)) == 60
      {lands, spells} = Enum.split_with(counts, fn {card, _} -> Card.land?(Card.get(card)) end)
      assert Enum.all?(lands, &(elem(&1, 1) == 11)) and length(lands) == 2
      assert Enum.all?(spells, &(elem(&1, 1) == 19)) and length(spells) == 2
    end

    assert Enum.sort(Enum.uniq(Decks.starter("UR"))) ==
             ["Counterspell", "Island", "Lightning Bolt", "Mountain"]
  end

  test "random decks: 60 cards, 24 lands, some with duals and fetch lands" do
    decks = for seed <- 1..40, do: Decks.random(seed)

    for {name, deck} <- decks do
      assert length(deck) == 60
      assert Enum.count(deck, &Card.land?(Card.get(&1))) == 24
      assert name in Decks.names()
    end

    assert Enum.any?(decks, fn {name, deck} -> Decks.dual(name) in deck end)
    assert Enum.any?(decks, fn {name, deck} -> Decks.dual(name) not in deck end)
  end

  test "the cube decks: 40 cards, 23 different spells of the pair's colours and 17 basics" do
    for name <- Decks.names() do
      deck = Decks.cube(name)
      {lands, spells} = Enum.split_with(deck, &Card.land?(Card.get(&1)))
      assert length(deck) == 40 and length(lands) == 17
      assert length(Enum.uniq(spells)) == 23
      assert Enum.count(spells, &Card.creature?(Card.get(&1))) >= 13

      for spell <- spells,
          do: assert(Card.colours(Card.get(spell)) -- Decks.colours(name) == [], spell)
    end
  end

  test "an unknown deck name is refused" do
    assert_raise ArgumentError, fn -> Decks.get("UU") end
  end
end
