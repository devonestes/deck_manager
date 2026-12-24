defmodule Doppelgang.NextSharedCostsTest do
  # Costs of the cards of the shared list: life for a target, costs by what's targeted.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  describe "Terror of the Peaks: life to target it (601.2f, 119.4)" do
    test "an opponent's spell that targets it costs 3 life more, its controller's doesn't" do
      {s, a, b} = table()
      s = s |> lands(a, "Mountain", 1) |> lands(b, "Mountain", 1)
      {terror, s} = put(s, b, "Terror of the Peaks")
      {shock, s} = give(s, a, "Shock")
      {theirs, s} = give(s, b, "Shock")
      t = s |> cast(shock, [{:permanent, terror}])
      assert life(t, a) == 17
      # Another target costs no life.
      assert s |> cast(shock, [{:player, b}]) |> life(a) == 20
      t = t |> act!(:pass) |> cast(theirs, [{:permanent, terror}])
      assert life(t, b) == 20
    end

    test "a player without the life can't choose it, nor cast a spell that could only target it" do
      {s, a, b} = table()
      s = s |> lands(a, "Mountain", 1) |> lands(a, "Swamp", 2)
      {terror, s} = put(s, b, "Terror of the Peaks")
      {shock, s} = give(s, a, "Shock")
      {murder, s} = give(s, a, "Murder")
      s = State.update_player(s, a, &%{&1 | life: 2})
      assert {:cast, murder} not in options(s)
      t = act!(s, {:cast, shock})
      assert {:target, {:permanent, terror}} not in options(t)
      assert {:target, {:player, b}} in options(t)
      {_, s} = put(s, b, "Grizzly Bears")
      assert {:cast, murder} in options(s)
      s = State.update_player(s, a, &%{&1 | life: 3})
      assert s |> cast(murder, [{:permanent, terror}]) |> life(a) == 0
    end
  end

  describe "Warrior's Blades: equip for less by the counters on its target (601.2f)" do
    test "costs {1} less for each +1/+1 counter on the creature chosen" do
      {s, a, _} = table()
      s = lands(s, a, "Mountain", 1)
      {blades, s} = put(s, a, "Warrior's Blades")
      {plain, s} = put(s, a, "Grizzly Bears")
      # With no creature that makes it cheap enough, it can't be activated.
      assert {:activate, blades, 0} not in options(s)
      {big, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 2})
      t = act!(s, {:activate, blades, 0})
      assert {:target, {:permanent, big}} in options(t)
      assert {:target, {:permanent, plain}} not in options(t)
      t = t |> act!({:target, {:permanent, big}}) |> pay() |> finish()
      assert size(t, big) == {6, 5}
      assert Enum.count(t.battlefield, & &1.tapped) == 1

      s = lands(s, a, "Mountain", 2)
      t = s |> activate(blades, 0, [{:target, {:permanent, plain}}]) |> finish()
      assert size(t, plain) == {4, 3}
      assert Enum.count(t.battlefield, & &1.tapped) == 3
    end

    test "entering, it deals 3 damage and its controller gains 3 life" do
      {s, a, b} = table()
      s = rich(s, a)
      {blades, s} = give(s, a, "Warrior's Blades")

      to_player = fn d ->
        Enum.find(d.options, &(&1 == {:target, {:player, b}})) || hd(d.options)
      end

      s = s |> cast(blades) |> finish(to_player)
      assert life(s, b) == 17 and life(s, a) == 23
    end
  end

  describe "Defiler of Vigor: 2 life for one {G} of a green permanent spell (601.2b, 601.2f)" do
    test "once for each spell, and a counter on each creature as it's cast" do
      {s, a, _} = table()
      s = lands(s, a, "Mountain", 3)
      {defiler, s} = put(s, a, "Defiler of Vigor")
      {champion, s} = give(s, a, "Steel Leaf Champion")
      {growth, s} = give(s, a, "Giant Growth")
      # Not for a green spell that's no permanent spell.
      assert {:cast, growth} not in options(s)
      # {G}{G}{G} with no green mana: only one {G} is paid with life.
      assert {:cast, champion} not in options(s)
      s = lands(s, a, "Forest", 2)
      t = act!(s, {:cast, champion})
      assert {:phyrexian, :G} in options(t)
      t = act!(t, {:phyrexian, :G})
      assert life(t, a) == 18
      assert {:phyrexian, :G} not in options(t)
      t = t |> pay() |> finish()
      assert size(t, defiler) == {7, 7}
      assert [_] = mine(t, a, "Steel Leaf Champion")
    end

    test "an opponent's green permanent spells aren't paid for so" do
      {s, a, b} = table()
      {_, s} = put(s, b, "Defiler of Vigor")
      s = lands(s, a, "Forest", 3)
      {champion, s} = give(s, a, "Steel Leaf Champion")
      t = act!(s, {:cast, champion})
      assert {:phyrexian, :G} not in options(t)
    end
  end
end
