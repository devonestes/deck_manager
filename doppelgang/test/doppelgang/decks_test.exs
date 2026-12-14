defmodule Doppelgang.DecksTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, Decks}

  test "ten two-colour decks of 60: 11 of each basic land, 19 of each colour's card" do
    assert Decks.names() == ~w(WU WB WR WG UB UR UG BR BG RG)

    for name <- Decks.names() do
      counts = name |> Decks.get() |> Enum.frequencies()
      assert Enum.sum(Map.values(counts)) == 60
      assert map_size(counts) == 4
      {lands, spells} = Enum.split_with(counts, fn {card, _} -> Card.land?(Card.get(card)) end)
      assert Enum.all?(lands, &(elem(&1, 1) == 11)) and length(lands) == 2
      assert Enum.all?(spells, &(elem(&1, 1) == 19)) and length(spells) == 2
    end

    assert Enum.sort(Enum.uniq(Decks.get("UR"))) ==
             ["Counterspell", "Island", "Lightning Bolt", "Mountain"]
  end

  test "an unknown deck name is refused" do
    assert_raise ArgumentError, fn -> Decks.get("UU") end
  end
end
