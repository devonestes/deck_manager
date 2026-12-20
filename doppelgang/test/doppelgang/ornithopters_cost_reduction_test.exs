defmodule Doppelgang.OrnithoptersCostReductionTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  test "Bontu's Monument makes black creature spells cost {1} less, and drains on a creature spell" do
    {s, first, second} = start()
    s = s |> pass_until(at(1, :main1)) |> State.update_player(first, &%{&1 | lands_played: 1})
    {_monument, s} = put(s, first, "Bontu's Monument")
    s = lands(s, first, "Swamp", 1)
    s = lands(s, first, "Plains", 1)
    {black, s} = give(s, first, "Gravedigger")
    refute {:cast, black} in options(s)
    s = lands(s, first, "Plains", 1)
    {green, s} = give(s, first, "Grizzly Bears")
    assert {:cast, black} in options(s)
    before = {life(s, first), life(s, second)}
    s = s |> cast(black) |> resolve()
    assert Enum.any?(s.battlefield, &(&1.card.name == "Gravedigger"))
    assert {life(s, first), life(s, second)} == {elem(before, 0) + 1, elem(before, 1) - 1}
    _ = green
  end
end
