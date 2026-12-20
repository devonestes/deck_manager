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

  describe "changing the target of a spell or ability with a single target" do
    test "Untimely Malfunction makes the bolt hit another creature" do
      {s, first, second} = start()
      {mine, s} = put(s, first, "Grizzly Bears")
      {other, s} = put(s, first, "Grizzly Bears")
      {bolt, s} = give(s, first, "Lightning Bolt")
      {card, s} = give(s, second, "Untimely Malfunction")
      s = s |> lands(first, "Mountain", 1) |> lands(second, "Mountain", 2) |> main(first)
      s = s |> act!({:cast, bolt}) |> act!({:target, {:permanent, mine}}) |> pay()
      s = act!(s, :pass)
      s = s |> act!({:cast, card}) |> act!({:modes, [1]})
      s = act!(s, {:target, {:spell, bolt_id(s)}}) |> pay()
      s = s |> act!(:pass) |> act!(:pass)
      refute {:target, {:permanent, mine}} in options(s)
      s = act!(s, {:target, {:permanent, other}})
      s = resolve(s)
      assert on_battlefield?(s, mine)
      refute on_battlefield?(s, other)
    end

    test "Untimely Malfunction can destroy an artifact" do
      {s, first, second} = start()
      {rock, s} = put(s, second, "Mind Stone")
      {card, s} = give(s, first, "Untimely Malfunction")
      s = s |> lands(first, "Mountain", 2) |> main(first)
      s = s |> act!({:cast, card}) |> act!({:modes, [0]}) |> act!({:target, {:permanent, rock}})
      s = s |> pay() |> resolve()
      refute on_battlefield?(s, rock)
    end
  end

  describe "split second and exchanging control of a spell and a creature" do
    test "Sudden Substitution gives the bolt to the other player, who may choose new targets" do
      {s, first, second} = start()
      {theirs, s} = put(s, second, "Grizzly Bears")
      {mine, s} = put(s, first, "Grizzly Bears")
      {bolt, s} = give(s, first, "Lightning Bolt")
      {card, s} = give(s, first, "Sudden Substitution")
      {_counter, s} = give(s, second, "Lightning Bolt")

      s =
        s
        |> lands(first, "Mountain", 1)
        |> lands(first, "Island", 4)
        |> lands(second, "Mountain", 1)
        |> main(first)

      s = s |> act!({:cast, bolt}) |> act!({:target, {:permanent, theirs}}) |> pay()
      s = s |> act!({:cast, card})
      s = act!(s, {:target, {:spell, bolt_id(s)}})
      s = act!(s, {:target, {:permanent, theirs}}) |> pay()
      assert %{kind: :priority} = decision(s)
      s = act!(s, :pass)
      assert decision(s).player == second

      refute Enum.any?(options(s), &match?({:cast, _}, &1))
      s = act!(s, :pass)
      assert Enum.find(s.stack, &(&1.card.name == "Lightning Bolt")).controller == second
      assert State.permanent(s, theirs).controller == first
      assert decision(s).kind == :target
      assert decision(s).player == second
      s = act!(s, {:target, {:permanent, mine}})
      s = resolve(s)
      refute on_battlefield?(s, mine)
      assert on_battlefield?(s, theirs)
    end

    test "nobody can cast a spell while a spell with split second is on the stack" do
      {s, first, second} = start()
      {bolt, s} = give(s, first, "Lightning Bolt")
      {card, s} = give(s, first, "Sudden Substitution")
      {_, s} = give(s, second, "Lightning Bolt")
      {theirs, s} = put(s, second, "Grizzly Bears")

      s =
        s
        |> lands(first, "Mountain", 1)
        |> lands(first, "Island", 4)
        |> lands(second, "Mountain", 1)
        |> main(first)

      s = s |> act!({:cast, bolt}) |> act!({:target, {:permanent, theirs}}) |> pay()
      s = s |> act!({:cast, card}) |> act!({:target, {:spell, bolt_id(s)}})
      s = act!(s, {:target, {:permanent, theirs}}) |> pay()
      refute Enum.any?(options(s), &match?({:cast, _}, &1))
      s = act!(s, :pass)
      refute Enum.any?(options(s), &match?({:cast, _}, &1))
    end
  end

  defp bolt_id(s), do: Enum.find(s.stack, &(&1.card.name == "Lightning Bolt")).id
end
