defmodule Doppelgang.NextSharedCombatTest do
  # Combat rules of the cards of the shared list.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  describe "Craig Boone: damage its target's controller may take instead" do
    setup do
      {s, a, b} = table()
      {boone, s} = put(s, a, "Craig Boone, Novac Guard")
      {bears, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Steel Leaf Champion")
      s = s |> to_attacks() |> act!({:attack, boone}) |> act!({:attack, bears}) |> act!(:done)
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :target))
      %{s: s, a: a, b: b, boone: boone, theirs: theirs}
    end

    test "two quest counters, then that much damage to the creature if its controller declines",
         c do
      assert counters(c.s, c.boone, :quest) == 2
      s = act!(c.s, {:target, {:permanent, c.theirs}})
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      assert decision(s).player == c.b
      s = act!(s, :no)
      assert Doppelgang.State.permanent(s, c.theirs).damage == 2
      assert life(s, c.b) == 20 and life(s, c.a) == 22
    end

    test "to the controller if they choose so", c do
      s = act!(c.s, {:target, {:permanent, c.theirs}})
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      s = act!(s, :yes)
      assert Doppelgang.State.permanent(s, c.theirs).damage == 0
      assert life(s, c.b) == 18 and life(s, c.a) == 22
    end

    test "with no target nobody is dealt damage", c do
      s = c.s |> act!(:no_target)
      s = pass_until(s, &(&1.step == :declare_blockers or &1.pending != nil))
      assert decision(s).kind != :may
      assert life(s, c.b) == 20 and life(s, c.a) == 20
    end
  end

  describe "Lightning: damage to the player it hit and to their permanents doubled (614.1a)" do
    test "until its controller's next turn, from any source, and not to the other player" do
      {s, a, b} = table()
      s = s |> lands(a, "Mountain", 3) |> lands(b, "Mountain", 1)
      {lightning, s} = put(s, a, "Lightning, Army of One")
      {theirs, s} = put(s, b, "Steel Leaf Champion")
      s = to_attacks(s)
      {shock, s} = give(s, a, "Shock")
      {bolt, s} = give(s, a, "Shock")
      {mine, s} = give(s, a, "Shock")
      s = attack(s, [lightning])
      s = if s.pending != nil and decision(s).kind == :block, do: act!(s, :done), else: s
      s = s |> finish_combat() |> finish()
      # Its own combat damage wasn't doubled: the effect starts after it.
      assert life(s, b) == 17 and life(s, a) == 23
      s = pass_until(s, &(&1.step == :main2 and &1.priority == a))
      s = s |> cast(shock, [{:player, b}]) |> finish()
      assert life(s, b) == 13
      s = s |> cast(bolt, [{:permanent, theirs}]) |> finish()
      assert not on_battlefield?(s, theirs)
      s = s |> cast(mine, [{:player, a}]) |> finish()
      assert life(s, a) == 21
      # Their own source too, on their turn; over with its controller's next turn.
      s = pass_until(s, &(&1.active == b and &1.step == :main1 and &1.priority == b))
      {back, s} = give(s, b, "Shock")
      s = s |> cast(back, [{:player, b}]) |> finish()
      assert life(s, b) == 9
      s = pass_until(s, &(&1.active == a and &1.step == :main1 and &1.priority == a))
      {late, s} = give(s, a, "Shock")
      s = s |> cast(late, [{:player, b}]) |> finish()
      assert life(s, b) == 7
    end
  end

  describe "Choco: as many cards looked at as Birds attacked" do
    setup do
      {s, a, _} = table()
      {choco, s} = put(s, a, "Choco, Seeker of Paradise")
      {bird, s} = put(s, a, "Strix Lookout")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = to_attacks(s)
      {spell, s} = on_top(s, a, "Shock")
      {forest, s} = on_top(s, a, "Forest")
      {island, s} = on_top(s, a, "Island")
      %{s: s, a: a, choco: choco, bird: bird, bears: bears, cards: {island, forest, spell}}
    end

    test "two Birds: one card to hand, lands onto the battlefield tapped, the rest milled", c do
      {island, forest, spell} = c.cards
      s = attack(c.s, [c.choco, c.bird, c.bears])
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :graveyard_take))
      # Two cards, not three: the Bears is no Bird.
      assert {:take, [forest]} in options(s) and {:take, [island]} in options(s)
      assert {:take, [spell]} not in options(s) and {:take, []} in options(s)
      s = act!(s, {:take, [island]})
      assert options(s) == [{:take, []}, {:take, [forest]}]
      s = act!(s, {:take, [forest]})
      assert "Island" in hand(s, c.a)
      assert [land] = mine(s, c.a, "Forest")
      assert land.tapped
      # Landfall: +1/+0 until end of turn.
      s = pass_until(s, &(&1.stack == [] or &1.pending != nil))
      assert size(s, c.choco) == {4, 5}
      assert graveyard(s, c.a) == []
    end

    test "one Bird: one card, into the graveyard if it's left", c do
      s = attack(c.s, [c.choco])
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :graveyard_take))
      s = s |> act!({:take, []}) |> act!({:take, []})
      assert graveyard(s, c.a) == ["Island"]
      assert mine(s, c.a, "Forest") == [] and "Island" not in hand(s, c.a)
    end
  end
end
