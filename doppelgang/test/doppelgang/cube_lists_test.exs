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
  @finished [:pauper, :on_a_stick, :ornithopters, :vintage, :peasant]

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

  # Left out of its drafts until the engine plays them: a battle, a companion that makes mana
  # for costs only, a planeswalker that restarts the game.
  test "the Temur Cube is drafted without the three cards the engine can't play yet" do
    playable = MapSet.new(Cube.cards(:temur), & &1.name)

    assert Enum.reject(Cube.names(:temur), &(&1 in playable)) ==
             ["Invasion of Tarkir", "Jegantha, the Wellspring", "Karn Liberated"]

    assert Environment.ready(:temur) == {447, 450}
    assert Environment.kind(:temur) == :cube
    assert length(Environment.source(:temur)) == 447
  end

  test "a cube still being added has its playable cards, as many as listed, before any repeat" do
    for cube <- Cube.cubes() -- @finished do
      cards = Cube.cards(cube)
      listed = Enum.frequencies(Cube.names(cube))
      for {name, n} <- Enum.frequencies_by(cards, & &1.name), do: assert(n == listed[name])
      assert Enum.take(Cube.pool(cube), length(cards)) == cards
      assert length(Cube.pool(cube)) >= 360
    end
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
