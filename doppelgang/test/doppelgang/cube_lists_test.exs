defmodule Doppelgang.CubeListsTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Cube, Environment}

  # The list once had Ornithopter on one line, and drafts were filled up with second copies of
  # the other cards.
  test "100 Ornithopters has 100 Ornithopters and one each of 260 other cards" do
    copies = Enum.frequencies(Cube.names(:ornithopters))
    assert copies["Ornithopter"] == 100
    others = Map.delete(copies, "Ornithopter")
    assert map_size(others) == 260
    assert Enum.all?(others, fn {_, n} -> n == 1 end)
  end

  # The cubes whose every card is in the engine.
  @finished [:pauper, :on_a_stick, :ornithopters, :vintage, :peasant, :temur] ++
              [
                :vintage_august,
                :peasant_december,
                :final_fantasy_remastered,
                :duskmourn_remastered
              ]

  test "every card of a finished cube is playable" do
    for cube <- @finished, do: assert(Enum.map(Cube.cards(cube), & &1.name) == Cube.names(cube))
  end

  test "the Vintage Cube has 540 cards, one copy of each" do
    assert length(Cube.names(:vintage)) == 540
    assert Enum.uniq(Cube.names(:vintage)) == Cube.names(:vintage)
  end

  test "the Peasant Cube has 540 cards and the Temur Cube 450, one copy of each" do
    assert length(Cube.names(:peasant)) == 540
    assert Enum.uniq(Cube.names(:peasant)) == Cube.names(:peasant)
    assert length(Cube.names(:temur)) == 450
    assert Enum.uniq(Cube.names(:temur)) == Cube.names(:temur)
    assert Cube.title(:peasant) == "Peasant Cube"
    assert Cube.title(:temur) == "The Temur Cube"
    assert {:ok, :temur} = Cube.parse("temur")
  end

  test "two versions of a cube are environments of their own, side by side" do
    for {a, b, different} <- [
          {:vintage, :vintage_august, 136},
          {:peasant, :peasant_december, 242}
        ] do
      assert Environment.other_versions(a) == [b]
      assert Environment.other_versions(b) == [a]
      assert length(Cube.names(b)) == 540
      assert length(Cube.names(b) -- Cube.names(a)) == different
      assert Environment.title(a) != Environment.title(b)
    end

    assert Environment.other_versions(:temur) == []
    assert Environment.other_versions(:fdn) == []
  end

  test "the remastered sets are cubes with as many copies of a card as their lists" do
    assert length(Cube.names(:final_fantasy_remastered)) == 802
    assert length(Cube.names(:duskmourn_remastered)) == 756
    # On two lines of the list, one of each printing.
    assert Enum.count(Cube.names(:duskmourn_remastered), &(&1 == "Withering Torment")) == 3
  end

  test "a table's draft of a cube has as many copies of a card as its list" do
    for cube <- @finished do
      listed = Enum.frequencies(Cube.names(cube))
      pool = cube |> Environment.source() |> Environment.cards()
      assert length(pool) >= 360
      for {name, n} <- Enum.frequencies_by(pool, & &1.name), do: assert(n <= listed[name])
    end
  end
end
