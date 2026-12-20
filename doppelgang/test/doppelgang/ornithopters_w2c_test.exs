defmodule Doppelgang.OrnithoptersW2cTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  describe "cleave (702.148)" do
    test "cast for its mana cost it counts only creatures with flying" do
      {s, first, _} = start()
      {_, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Faerie Seer")
      {card, s} = give(s, first, "Winged Portent")
      s = s |> lands(first, "Island", 3) |> main(first)
      hand = length(State.hand(s, first))
      s = s |> act!({:cast, card}) |> pay() |> resolve()
      assert length(State.hand(s, first)) == hand - 1 + 1
    end

    test "cast for its cleave cost it counts every creature" do
      {s, first, _} = start()
      {_, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Faerie Seer")
      {card, s} = give(s, first, "Winged Portent")
      s = s |> lands(first, "Island", 2) |> lands(first, "Forest", 4) |> main(first)
      hand = length(State.hand(s, first))
      s = s |> act!({:cast_with, card, :cleave}) |> pay() |> resolve()
      assert length(State.hand(s, first)) == hand - 1 + 3
    end
  end

  describe "sacrificing any number of creatures for a copy each" do
    test "Plumb the Forbidden is copied for each creature sacrificed" do
      {s, first, _} = start()
      {a, s} = put(s, first, "Grizzly Bears")
      {b, s} = put(s, first, "Grizzly Bears")
      {card, s} = give(s, first, "Plumb the Forbidden")
      s = s |> lands(first, "Swamp", 2) |> main(first)
      hand = length(State.hand(s, first))
      life = State.player(s, first).life
      s = act!(s, {:cast, card})
      assert {:sacrifice_copies, 2} in options(s)
      assert {:sacrifice_copies, 0} in options(s)
      s = act!(s, {:sacrifice_copies, 2})
      s = s |> act!({:sacrifice, a}) |> act!({:sacrifice, b}) |> pay() |> resolve()
      s = resolve(s)
      s = resolve(s)
      assert length(State.hand(s, first)) == hand - 1 + 3
      assert State.player(s, first).life == life - 3
    end

    test "it can be cast without sacrificing" do
      {s, first, _} = start()
      {_, s} = put(s, first, "Grizzly Bears")
      {card, s} = give(s, first, "Plumb the Forbidden")
      s = s |> lands(first, "Swamp", 2) |> main(first)
      hand = length(State.hand(s, first))
      s = s |> act!({:cast, card}) |> act!({:sacrifice_copies, 0}) |> pay() |> resolve()
      assert length(State.hand(s, first)) == hand
    end
  end

  describe "sacrificing any number of creatures for mana" do
    test "Organ Harvest adds {B}{B} for each creature sacrificed" do
      {s, first, _} = start()
      {a, s} = put(s, first, "Grizzly Bears")
      {b, s} = put(s, first, "Grizzly Bears")
      {card, s} = give(s, first, "Organ Harvest")
      s = s |> lands(first, "Swamp", 1) |> main(first)
      s = s |> act!({:cast, card}) |> pay() |> resolve()
      s = act!(s, :yes)
      s = s |> act!({:choose, a}) |> act!({:choose, b})
      s = if s.pending, do: act!(s, :done), else: s
      refute on_battlefield?(s, a)
      refute on_battlefield?(s, b)
      assert State.player(s, first).mana |> Map.get(:B, 0) == 4
    end

    test "it adds nothing if none are sacrificed" do
      {s, first, _} = start()
      {a, s} = put(s, first, "Grizzly Bears")
      {card, s} = give(s, first, "Organ Harvest")
      s = s |> lands(first, "Swamp", 1) |> main(first)
      s = s |> act!({:cast, card}) |> pay() |> resolve()
      s = act!(s, :yes)
      s = act!(s, :done)
      assert on_battlefield?(s, a)
      assert State.player(s, first).mana |> Map.get(:B, 0) == 0
    end
  end
end
