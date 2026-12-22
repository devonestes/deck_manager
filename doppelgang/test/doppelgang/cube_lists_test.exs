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

  test "a table's draft of a cube has as many copies of a card as its list" do
    for cube <- Cube.cubes() do
      listed = Enum.frequencies(Cube.names(cube))
      pool = cube |> Environment.source() |> Environment.cards()
      assert length(pool) >= 360
      for {name, n} <- Enum.frequencies_by(pool, & &1.name), do: assert(n <= listed[name])
    end
  end
end
