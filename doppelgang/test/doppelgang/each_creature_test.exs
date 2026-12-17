defmodule Doppelgang.EachCreatureTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp pt(s, id) do
    o = State.permanent(s, id)
    {Characteristics.power(s, o), Characteristics.toughness(s, o)}
  end

  defp counters(s, id), do: State.permanent(s, id).counters

  describe "every creature of a kind, not targeted" do
    test "other creatures get -2/-2 until end of turn: both sides, not the source" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 5)
      {harvester, s} = give(s, first, "Harvester of Misery")
      {mine, s} = put(s, first, "Grizzly Bears")
      {elves, s} = put(s, second, "Llanowar Elves")
      {angel, s} = put(s, second, "Serra Angel")
      s = s |> main(first) |> cast(harvester) |> resolve()
      [source] = for o <- s.battlefield, o.card.name == "Harvester of Misery", do: o.id
      # Bears and Elves die to state-based actions (704.5f).
      refute on_battlefield?(s, mine)
      refute on_battlefield?(s, elves)
      assert pt(s, angel) == {2, 2}
      assert pt(s, source) == {5, 4}
    end

    test "Mikaeus: a +1/+1 counter on each other creature you control" do
      {s, first, second} = start()
      {mikaeus, s} = put(s, first, "Mikaeus, the Lunarch", counters: %{p1p1: 2})
      {bears, s} = put(s, first, "Grizzly Bears")
      {elves, s} = put(s, second, "Llanowar Elves")
      s = main(s, first)
      s = s |> act!({:activate, mikaeus, 1}) |> pay() |> resolve()
      assert counters(s, mikaeus) == %{p1p1: 1}
      assert counters(s, bears) == %{p1p1: 1}
      assert counters(s, elves) == %{}
    end

    test "Massacre Wurm: -2/-2 to the opponent's creatures; their deaths cost them life" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 6)
      {wurm, s} = give(s, first, "Massacre Wurm")
      {mine, s} = put(s, first, "Grizzly Bears")
      {_elves, s} = put(s, second, "Llanowar Elves")
      {_bears, s} = put(s, second, "Grizzly Bears")
      {angel, s} = put(s, second, "Serra Angel")
      s = s |> main(first) |> cast(wurm) |> resolve()
      assert pt(s, mine) == {2, 2}
      assert pt(s, angel) == {2, 2}
      assert for(o <- s.battlefield, o.controller == second, do: o.card.name) == ["Serra Angel"]
      assert life(s, second) == 20 - 2 - 2
      assert life(s, first) == 20
    end
  end

  describe "a delayed trigger whenever a creature dies this turn (603.7)" do
    test "Massacre Girl: each death shrinks the others again, not her" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 5)
      {girl, s} = give(s, first, "Massacre Girl")
      {bears, s} = put(s, first, "Grizzly Bears")
      {elves, s} = put(s, second, "Llanowar Elves")
      {angel, s} = put(s, second, "Serra Angel")
      s = s |> main(first) |> cast(girl) |> resolve()
      [source] = for o <- s.battlefield, o.card.name == "Massacre Girl", do: o.id
      # -1/-1: the Elves die; -1/-1 more: the Bears die; -1/-1 more.
      refute on_battlefield?(s, elves)
      refute on_battlefield?(s, bears)
      assert pt(s, angel) == {1, 1}
      assert pt(s, source) == {4, 4}
      # It lasts this turn only.
      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1))
      assert pt(s, angel) == {4, 4}
    end
  end

  describe "tokens that enter tapped and attacking (506.3)" do
    test "Hero of Bladehold: two attacking Soldiers, kept after combat" do
      {s, first, second} = start()
      {hero, s} = put(s, first, "Hero of Bladehold")
      s = s |> to_attacks() |> act!({:attack, hero}) |> act!(:done)
      # Battle cry on the stack first, so the Soldiers are there when it resolves.
      s = s |> act!({:trigger_first, 0}) |> resolve()
      soldiers = for o <- s.battlefield, o.card.name =~ "Soldier", do: o
      assert length(soldiers) == 2
      assert Enum.all?(soldiers, &(&1.tapped and &1.id in s.attackers))
      s = s |> pass_until(&(&1.step == :combat_damage)) |> finish_combat()
      assert life(s, second) == 20 - 3 - 2 * 2
      s = pass_until(s, &(&1.turn == 4))
      assert length(for o <- s.battlefield, o.card.name =~ "Soldier", do: o) == 2
    end
  end
end
