defmodule Doppelgang.ConditionalTriggersTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp o(s, id), do: State.permanent(s, id)
  defp pt(s, id), do: Characteristics.power_toughness(s, o(s, id))
  defp hand_size(s, p), do: length(State.hand(s, p))
  defp until_kind(s, kind), do: pass_until(s, &(decision(&1).kind == kind))

  describe "\"unless you pay\" (119.4)" do
    test "Carnophage: pay 1 life, or it's tapped" do
      {s, first, _} = start()
      {phage, s} = put(s, first, "Carnophage")
      s = until_kind(s, :may)
      paid = s |> act!(:yes) |> resolve()
      assert life(paid, first) == 19 and not o(paid, phage).tapped
      declined = s |> act!(:no) |> resolve()
      assert life(declined, first) == 20 and o(declined, phage).tapped
    end
  end

  describe "intervening \"if\" clauses (603.4)" do
    test "Pestilence: damage to each creature and player; sacrificed at an end step with no creatures" do
      {s, first, second} = start()
      {pestilence, s} = put(s, first, "Pestilence")
      {lions, s} = put(s, second, "Savannah Lions")
      s = s |> lands(first, "Swamp", 1) |> main(first)
      s = s |> act!({:activate, pestilence, 0}) |> pay() |> resolve()
      refute on_battlefield?(s, lions)
      assert life(s, first) == 19 and life(s, second) == 19
      assert on_battlefield?(s, pestilence)
      s = pass_until(s, at(2, :upkeep))
      refute on_battlefield?(s, pestilence)
    end

    test "Pestilence triggers at every end step, not just its controller's (513.1)" do
      {s, first, second} = start()
      {pestilence, s} = put(s, second, "Pestilence")
      s = pass_until(s, at(1, :end))
      assert s.active == first
      s = pass_until(s, at(2, :upkeep))
      refute on_battlefield?(s, pestilence)
    end

    test "Pestilence stays while there's a creature" do
      {s, first, second} = start()
      {pestilence, s} = put(s, first, "Pestilence")
      {_bears, s} = put(s, second, "Grizzly Bears")
      s = pass_until(s, at(2, :upkeep))
      assert on_battlefield?(s, pestilence)
    end

    test "Serrated Arrows: a -1/-1 counter per arrowhead; sacrificed once they're gone" do
      {s, first, second} = start()
      {arrows, s} = put(s, first, "Serrated Arrows", counters: %{arrowhead: 1})
      {bears, s} = put(s, second, "Grizzly Bears")
      s = main(s, first)
      s = s |> act!({:activate, arrows, 0}) |> act!({:target, {:permanent, bears}}) |> resolve()
      assert pt(s, bears) == {1, 1}
      assert o(s, arrows).counters[:arrowhead] in [nil, 0]
      s = pass_until(s, at(3, :draw))
      refute on_battlefield?(s, arrows)
    end

    test "Iron Apprentice moves the counters it had onto a creature you control" do
      {s, first, _} = start()
      {apprentice, s} = put(s, first, "Iron Apprentice", counters: %{p1p1: 2})
      {bears, s} = put(s, first, "Grizzly Bears")
      {shock, s} = give(s, first, "Shock")
      s = s |> lands(first, "Mountain", 1) |> main(first)
      s = s |> cast(shock, [{:permanent, apprentice}]) |> resolve()
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      assert pt(s, bears) == {4, 4}
    end

    test "Guildsworn Prowler draws a card when it dies, unless it was blocking" do
      {s, first, second} = start()
      {prowler, s} = put(s, second, "Guildsworn Prowler")
      {shock, s} = give(s, first, "Shock")
      s = s |> lands(first, "Mountain", 1) |> main(first)
      before = hand_size(s, second)
      s = s |> cast(shock, [{:permanent, prowler}]) |> resolve() |> resolve()
      assert hand_size(s, second) == before + 1
    end

    test "Guildsworn Prowler dying as it blocks draws nothing" do
      {s, first, second} = start()
      {prowler, s} = put(s, second, "Guildsworn Prowler")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> to_attacks() |> attack([bears]) |> block([{prowler, bears}])
      before = hand_size(s, second)
      s = s |> finish_combat() |> resolve()
      refute on_battlefield?(s, prowler)
      assert hand_size(s, second) == before
    end

    test "evolve: Experiment One grows when a bigger creature enters, not a smaller one" do
      {s, first, _} = start()
      {one, s} = put(s, first, "Experiment One")
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> lands(first, "Forest", 4) |> main(first)
      s = s |> cast(bears) |> resolve() |> resolve()
      assert pt(s, one) == {2, 2}
      {more, s} = give(s, first, "Grizzly Bears")
      s = s |> cast(more) |> resolve() |> resolve()
      assert pt(s, one) == {2, 2}
    end

    test "Experiment One regenerates by removing two +1/+1 counters" do
      {s, first, second} = start()
      {one, s} = put(s, second, "Experiment One", counters: %{p1p1: 2})
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> lands(first, "Mountain", 1) |> main(first)
      s = s |> act!({:cast, bolt}) |> act!({:target, {:permanent, one}}) |> pay()
      s = pass_until(s, &(&1.priority == second))
      s = s |> act!({:activate, one, 0}) |> resolve()
      assert on_battlefield?(s, one)
      assert o(s, one).tapped
    end
  end

  describe "other triggers" do
    test "Conduit Goblin: pay {E} at the beginning of combat for +1/+0 and haste" do
      {s, first, _} = start()
      {goblin, s} = give(s, first, "Conduit Goblin")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> lands(first, "Mountain", 1) |> lands(first, "Plains", 1) |> main(first)
      s = s |> cast(goblin) |> resolve()
      assert State.player(s, first).energy == 2
      s = pass_until(s, &(decision(&1).kind == :target))

      s =
        s |> act!({:target, {:permanent, bears}}) |> until_kind(:may) |> act!(:yes)

      assert pt(s, bears) == {3, 2}
      assert Characteristics.has?(s, o(s, bears), :haste)
      assert State.player(s, first).energy == 1
    end

    test "Fireblade Artist: when you sacrifice a creature, 2 damage to target opponent" do
      {s, first, second} = start()
      {_artist, s} = put(s, first, "Fireblade Artist")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> pass_until(at(2, :draw)) |> until_kind(:may)
      assert %{context: %{action: [{:sacrifice_one, :creature}]}} = decision(s)
      s = s |> act!(:yes) |> act!({:sacrifice, bears}) |> resolve()
      s = s |> act!({:target, {:player, second}}) |> resolve()
      refute on_battlefield?(s, bears)
      assert life(s, second) == 18
    end

    test "Fireblade Artist: declining does nothing" do
      {s, first, second} = start()
      {_artist, s} = put(s, first, "Fireblade Artist")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> pass_until(at(2, :draw)) |> until_kind(:may)
      s = s |> act!(:no) |> resolve()
      assert on_battlefield?(s, bears)
      assert life(s, second) == 20
    end

    test "Deluge Virtuoso: taps and stuns; opus is +2/+2 instead with five mana spent" do
      {s, first, second} = start()
      {virtuoso, s} = give(s, first, "Deluge Virtuoso")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> lands(first, "Island", 3) |> lands(first, "Mountain", 6) |> main(first)
      s = s |> cast(virtuoso) |> resolve() |> act!({:target, {:permanent, bears}}) |> resolve()
      assert o(s, bears).tapped and o(s, bears).counters[:stun] == 1
      virtuoso = Enum.find(s.battlefield, &(&1.card.name == "Deluge Virtuoso")).id
      {shock, s} = give(s, first, "Shock")
      s = s |> cast(shock, [{:player, second}]) |> resolve()
      assert pt(s, virtuoso) == {3, 3}
      {axe, s} = give(s, first, "Lava Axe")
      s = s |> cast(axe, [{:player, second}]) |> resolve()
      assert pt(s, virtuoso) == {5, 5}
    end
  end
end
