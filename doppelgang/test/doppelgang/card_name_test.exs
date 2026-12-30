defmodule Doppelgang.CardNameTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, CardName, CardSet, Cube, TrophyDecks}

  test "a name a card was printed under is that card, whatever its capitals; any other name stays" do
    assert CardName.resolve("Astral Titan") == "Primeval Titan"
    assert CardName.resolve("Golbez, Clad In Darkness") == "Syr Konrad, the Grim"
    assert CardName.resolve("The Party Tree") == "The Great Henge"
    assert CardName.resolve("Shock") == "Shock"
  end

  test "no other name is the name of a card the engine plays" do
    names = MapSet.new(Card.known(), &String.downcase/1)
    assert for({n, _} <- CardName.others(), n in names, do: n) == []
  end

  test "a line of a list, plain or as exported" do
    assert CardName.line("1 Shock") == {1, "Shock", "Shock"}
    assert CardName.line("4 Life / Death (DMR) 216") == {4, "Life", "Life"}
    assert CardName.line("1 Astral Titan (FCA) 48a *F*") == {1, "Primeval Titan", "Astral Titan"}
    assert CardName.line("1 Summon: Choco/Mog") == {1, "Summon: Choco/Mog", "Summon: Choco/Mog"}
    assert CardName.line("Shock") == :error
  end

  test "sets' and trophy decks' lists too" do
    assert [{"a", ["Primeval Titan", "Primeval Titan"]}] =
             TrophyDecks.parse("deck|a\n2 Astral Titan\n")

    parsed = CardSet.parse("variant|1|x=1\nsheet|x|plain|false\ncard|Astral Titan|1\n")
    assert parsed.sheets["x"] == [{"Primeval Titan", 1}]
  end

  test "a cube says which cards its list has under another name" do
    assert Cube.printed(:vintage_august)["Primeval Titan"] == "Astral Titan"
    assert "Primeval Titan" in Cube.names(:vintage_august)
    refute "Astral Titan" in Cube.names(:vintage_august)
    assert Cube.printed(:pauper) == %{}
    assert Cube.printed(:fdn) == %{}
  end
end
