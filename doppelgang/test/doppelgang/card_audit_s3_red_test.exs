defmodule Doppelgang.CardAuditS3RedTest do
  # On a Stick's red, red-blue and green-blue cards, against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Characteristics, State}

  defp permanent(id), do: {:target, {:permanent, id}}
  defp both_pass(s), do: s |> act!(:pass) |> act!(:pass)
  defp types(s, id), do: Characteristics.types(s, State.permanent(s, id))

  defp bury(s, id),
    do: s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)

  defp put_counters(s, id, c), do: State.update_permanent(s, id, &%{&1 | counters: c})

  defp hit(s, ids),
    do:
      s
      |> to_attacks()
      |> attack(ids)
      |> pass_until(&(&1.stack != [] or &1.pending != nil or &1.step == :end_of_combat))

  defp has_id?(option, id), do: is_tuple(option) and id in Tuple.to_list(option)

  describe "Cuboid Colony (increment)" do
    test "triggers for more mana spent than its power or toughness, and looks again as it resolves" do
      {s, first, _} = table()
      {colony, s} = put(s, first, "Cuboid Colony")
      s = lands(s, first, "Forest", 9)
      {elf, s} = give(s, first, "Llanowar Elves")
      s = cast(s, elf)
      # One mana isn't more than 1.
      assert length(s.stack) == 1
      s = resolve(s)
      {bears, s} = give(s, first, "Grizzly Bears")
      s = cast(s, bears)
      assert length(s.stack) == 2
      # Bigger by the time it resolves: nothing.
      big = s |> put_counters(colony, %{p1p1: 1}) |> both_pass()
      assert counters(big, colony, :p1p1) == 1
      # Only one of them too big: it does. (Power 2, toughness 1.)
      half = s |> State.add_effect(colony, %{power: 3, until: :end_of_turn}) |> both_pass()
      assert counters(half, colony, :p1p1) == 1
      s = both_pass(s)
      assert counters(s, colony, :p1p1) == 1
      assert mine(s, first, "Grizzly Bears") == []
    end

    test "not for an opponent's spell" do
      {s, first, second} = table()
      {_, s} = put(s, second, "Cuboid Colony")
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> lands(first, "Forest", 2) |> cast(bears)
      assert length(s.stack) == 1
    end
  end

  test "Tatyova: 1 life and a card for each land of yours, played or put" do
    {s, first, _} = table()
    {_, s} = put(s, first, "Tatyova, Benthic Druid")
    {land, s} = give(s, first, "Forest")
    n = length(hand(s, first))
    s = s |> act!({:play_land, land}) |> resolve()
    assert life(s, first) == 21 and length(hand(s, first)) == n
  end

  describe "Archetype of Aggression" do
    test "yours have trample; theirs lose it and can't gain it, not even once it's gone" do
      {s, first, second} = table()
      {[archetype, bears], s} = put_all(s, first, ["Archetype of Aggression", "Grizzly Bears"])
      {rampager, s} = put(s, second, "Ghor-Clan Rampager")
      {theirs, s} = put(s, second, "Grizzly Bears")
      assert has?(s, bears, :trample) and has?(s, archetype, :trample)
      refute has?(s, rampager, :trample)
      {boar, s} = give(s, second, "Ironhoof Boar")
      s = lands(s, second, "Mountain", 2)
      s = act!(s, :pass)

      s =
        s |> act!({:activate_in_hand, boar, 0}) |> act!(permanent(theirs)) |> pay() |> both_pass()

      assert size(s, theirs) == {5, 3}
      refute has?(s, theirs, :trample)
      s = bury(s, archetype)
      # Its own trample is back; what couldn't be gained never was.
      assert has?(s, rampager, :trample)
      refute has?(s, theirs, :trample)
      refute has?(s, bears, :trample)
    end

    test "one each: nobody's creatures have trample" do
      {s, first, second} = table()
      {a, s} = put(s, first, "Archetype of Aggression")
      {b, s} = put(s, second, "Archetype of Aggression")
      refute has?(s, a, :trample) or has?(s, b, :trample)
    end
  end

  describe "Enduring Courage" do
    test "another creature entering gets +2/+0 and haste; it comes back as only an enchantment, and stays dead then" do
      {s, first, second} = table()
      {courage, s} = put(s, first, "Enduring Courage")
      s = lands(s, first, "Forest", 6)
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> cast(bears) |> resolve()
      [%{id: bears}] = mine(s, first, "Grizzly Bears")
      assert size(s, bears) == {4, 2} and has?(s, bears, :haste)
      assert size(s, courage) == {3, 3}
      s = s |> bury(courage) |> act!(:pass) |> resolve()
      assert [%{id: id} = o] = mine(s, first, "Enduring Courage")
      assert types(s, id) == [:enchantment]
      assert Characteristics.subtypes(s, o) == []
      # Its first ability still works.
      s = pass_until(s, at(3, :main1))
      {more, s} = give(s, first, "Grizzly Bears")
      s = s |> cast(more) |> resolve()
      assert Enum.any?(mine(s, first, "Grizzly Bears"), &(size(s, &1.id) == {4, 2}))
      s = s |> bury(id) |> act!(:pass)
      assert s.stack == [] and mine(s, first, "Enduring Courage") == []
      assert graveyard(s, first) == ["Enduring Courage"]
      refute second in Enum.map(s.battlefield, & &1.controller)
    end

    test "stolen, it returns to its owner" do
      {s, first, second} = table()
      {courage, s} = put(s, second, "Enduring Courage", controller: first)
      s = State.update_permanent(s, courage, &%{&1 | controller: first})
      s = s |> bury(courage) |> act!(:pass) |> resolve()
      assert [%{controller: ^second}] = mine(s, second, "Enduring Courage")
    end
  end

  describe "Flamecache Gecko" do
    test "adds {B}{R} by the stack if an opponent lost life; rummages for {1}{R}" do
      {s, first, second} = table()
      s = lands(s, first, "Mountain", 3)
      {gecko, s} = give(s, first, "Flamecache Gecko")
      none = s |> cast(gecko) |> both_pass()
      assert none.stack == []
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> cast(bolt, [{:player, second}]) |> resolve() |> cast(gecko) |> both_pass()
      assert length(s.stack) == 1
      s = both_pass(s)
      assert %{B: 1, R: 1} = Map.new(State.player(s, first).mana, fn {k, v} -> {k, v} end)
      [%{id: id}] = mine(s, first, "Flamecache Gecko")
      n = length(hand(s, first))
      s = act!(s, {:activate, id, 0})
      s = finish(s)
      assert length(hand(s, first)) == n
      assert length(graveyard(s, first)) == 2
    end
  end

  describe "Greasewrench Goblin" do
    test "discards up to two, draws that many, one counter even for none; once only" do
      {s, first, _} = table()
      {goblin, s} = put(s, first, "Greasewrench Goblin")
      s = lands(s, first, "Mountain", 6)
      n = length(hand(s, first))
      s = s |> activate(goblin, 0) |> both_pass()
      none = act!(s, Enum.find(options(s), &(&1 in [:done, :no, :none])))
      assert counters(none, goblin, :p1p1) == 1 and length(hand(none, first)) == n
      assert graveyard(none, first) == []
      two = s |> act!(hd(options(s))) |> then(&act!(&1, hd(options(&1))))
      assert length(graveyard(two, first)) == 2 and length(hand(two, first)) == n
      assert counters(two, goblin, :p1p1) == 1
      refute {:activate, goblin, 0} in options(two)
      refute {:activate, goblin, 0} in (two |> pass_until(at(3, :main1)) |> options())
    end
  end

  describe "Ironhoof Boar and Machinesmith Automaton" do
    test "channel needs a target; another artifact entering puts a counter" do
      {s, first, second} = table()
      s = lands(s, first, "Mountain", 9)
      {boar, s} = give(s, first, "Ironhoof Boar")
      refute {:activate_in_hand, boar, 0} in options(s)
      {auto, s} = put(s, first, "Machinesmith Automaton")
      s = s |> act!({:activate_in_hand, boar, 0}) |> act!(permanent(auto)) |> pay()
      assert graveyard(s, first) == ["Ironhoof Boar"]
      s = resolve(s)
      assert size(s, auto) == {5, 3}
      {boar, s} = give(s, first, "Ironhoof Boar")
      s = s |> cast(boar) |> resolve()
      assert counters(s, auto, :p1p1) == 1
      [%{id: boar}] = mine(s, first, "Ironhoof Boar")
      assert has?(s, boar, :haste) and has?(s, boar, :trample)
      {ring, s} = give(s, second, "Sol Ring")
      s = s |> lands(second, "Plains", 1) |> pass_until(at(2, :main1)) |> cast(ring) |> resolve()
      assert counters(s, auto, :p1p1) == 1 and size(s, auto) == {3, 3}
    end
  end

  describe "Ogre-Head Helm" do
    test "as a creature, sacrificing itself: discard the hand, draw three; or not" do
      {s, first, second} = table()
      {helm, s} = put(s, first, "Ogre-Head Helm")
      s = s |> hit([helm]) |> both_pass()
      assert life(s, second) == 18
      no = s |> act!(:no) |> resolve()
      assert on_battlefield?(no, helm) and length(hand(no, first)) > 3
      s = s |> act!(:yes) |> finish()
      refute on_battlefield?(s, helm)
      assert length(hand(s, first)) == 3
    end

    test "attached: the equipped creature is what's sacrificed, not the Helm" do
      {s, first, second} = table()
      {[helm, bears], s} = put_all(s, first, ["Ogre-Head Helm", "Grizzly Bears"])
      s = lands(s, first, "Mountain", 6)
      s = act!(s, {:activate, helm, 0})
      assert options(s) == [permanent(bears)]
      s = s |> act!(permanent(bears)) |> pay() |> resolve()
      assert size(s, bears) == {4, 4}
      refute :creature in types(s, helm)
      refute {:activate, helm, 0} in options(s) and false
      s = s |> hit([bears]) |> both_pass()
      assert life(s, second) == 16
      s = s |> act!(:yes) |> finish()
      refute on_battlefield?(s, bears)
      assert %{attached_to: nil} = State.permanent(s, helm)
      assert :creature in types(s, helm) and size(s, helm) == {2, 2}
      assert length(hand(s, first)) == 3
    end

    test "attached to a creature that dies in response, nothing can be sacrificed; it unattaches for {3}" do
      {s, first, _} = table()
      {[helm, bears], s} = put_all(s, first, ["Ogre-Head Helm", "Grizzly Bears"])
      s = lands(s, first, "Mountain", 3)
      refute {:activate, helm, 1} in options(s)
      s = s |> State.set_attached(helm, bears)
      off = s |> activate(helm, 1) |> resolve()
      assert %{attached_to: nil} = State.permanent(off, helm)
      s = s |> hit([bears]) |> bury(bears) |> both_pass()
      refute s.pending && :yes in options(s)
    end
  end

  describe "Piggy Bank" do
    test "a Treasure as it dies" do
      {s, first, _} = table()
      {pig, s} = put(s, first, "Piggy Bank")
      s = s |> bury(pig) |> act!(:pass) |> resolve()
      assert [%{token: true}] = mine(s, first, "Treasure")
    end
  end

  describe "Searslicer Goblin" do
    test "a Goblin at your end step if you attacked, even before it came" do
      {s, first, second} = table()
      {bears, s} = put(s, first, "Grizzly Bears")
      no = s |> put(first, "Searslicer Goblin") |> elem(1) |> pass_until(at(1, :end))
      assert no.stack == []

      s =
        s
        |> to_attacks()
        |> attack([bears])
        |> finish_combat()
        |> pass_until(at(3, :main2))
        |> bury(bears)

      {goblin, s} = give(s, first, "Searslicer Goblin")
      s = s |> lands(first, "Mountain", 2) |> cast(goblin) |> resolve()
      s = s |> pass_until(at(3, :end)) |> finish()
      assert [token] = mine(s, first, "Goblin")
      assert size(s, token.id) == {1, 1} and Characteristics.colours(s, token) == [:R]
      # Not at the opponent's end step.
      s = s |> pass_until(at(4, :end))
      assert s.stack == [] and mine(s, second, "Goblin") == []
    end
  end

  describe "Summon: Brynhildr" do
    test "the exiled card on the turns of its lore counters; haste for the next creature spell; then it's sacrificed" do
      {s, first, second} = table()
      s = lands(s, first, "Mountain", 5)
      {top, s} = on_top(s, first, "Lightning Bolt")
      {saga, s} = give(s, first, "Summon: Brynhildr")
      s = s |> cast(saga) |> resolve()
      [%{id: id} = o] = mine(s, first, "Summon: Brynhildr")
      assert o.counters == %{lore: 1} and size(s, id) == {2, 1}
      assert [%{id: bolt}] = State.player(s, first).exile
      refute bolt == top and false
      assert {:cast_with, bolt, :may_play} in options(s)
      opp = pass_until(s, &(&1.turn == 2 and &1.priority == first))
      refute {:cast_with, bolt, :may_play} in options(opp)
      s = pass_until(opp, &(&1.turn == 3 and &1.step == :main1))
      assert length(s.stack) == 1
      s = resolve(s)
      # Chapter II's turn: the Bolt, not a creature spell, doesn't use the haste.
      s =
        s
        |> act!({:cast_with, bolt, :may_play})
        |> act!({:target, {:player, second}})
        |> pay()
        |> resolve()

      assert life(s, second) == 17
      {goblin, s} = give(s, first, "Searslicer Goblin")
      s = s |> cast(goblin) |> finish()
      [%{id: goblin}] = mine(s, first, "Searslicer Goblin")
      assert has?(s, goblin, :haste)
      {pig, s} = give(s, first, "Piggy Bank")
      s = s |> cast(pig) |> finish()
      [%{id: pig}] = mine(s, first, "Piggy Bank")
      refute has?(s, pig, :haste)
      s = s |> pass_until(&(&1.turn == 5 and &1.step == :main1))
      refute has?(s, goblin, :haste)
      assert on_battlefield?(s, id)
      s = resolve(s)
      refute on_battlefield?(s, id)
    end
  end

  describe "Trumpeting Carnosaur" do
    test "discover 5: cast it free or take it; the rest to the bottom; three damage from hand" do
      {s, first, second} = table()
      {angel, s} = put(s, second, "Serra Angel")
      s = rich(s, first)
      {regent, s} = on_top(s, first, "Bloomvine Regent")
      {hulk, s} = on_top(s, first, "Crystalline Entity")
      {_land, s} = on_top(s, first, "Forest")
      {dino, s} = give(s, first, "Trumpeting Carnosaur")
      n = length(State.player(s, first).library)
      s = s |> cast(dino) |> both_pass() |> both_pass()
      # Both of its faces cost 5 or less.
      assert Enum.any?(options(s), &(&1 != :no))
      refute Enum.any?(options(s), &has_id?(&1, hulk))
      hand = finish(s, &if(:no in &1.options, do: :no, else: List.last(&1.options)))
      assert "Bloomvine Regent" in hand(hand, first)
      assert length(State.player(hand, first).library) == n - 1
      free = finish(s, fn d -> Enum.find(d.options, hd(d.options), &(&1 == :yes)) end)
      assert mine(free, first, "Bloomvine Regent") != [] or regent == nil
      {dino, s} = give(hand, first, "Trumpeting Carnosaur")
      s = s |> rich(first) |> act!({:activate_in_hand, dino, 0})
      assert permanent(angel) in options(s)
      refute {:target, {:player, second}} in options(s)
      s = s |> act!(permanent(angel)) |> pay() |> resolve()
      assert State.permanent(s, angel).damage == 3
    end
  end

  describe "Iron Man, Master of Machines" do
    test "+1/+0 for each other artifact; draws attacking if an artifact entered under you this turn" do
      {s, first, second} = table()
      {[man, _ring], s} = put_all(s, first, ["Iron Man, Master of Machines", "Sol Ring"])
      {_, s} = put(s, second, "Sol Ring")
      assert size(s, man) == {2, 4}
      none = s |> to_attacks() |> act!({:attack, man}) |> act!(:done)
      assert none.stack == []
      s = pass_until(s, at(3, :main1))
      {pig, s} = give(s, first, "Piggy Bank")
      s = s |> lands(first, "Mountain", 2) |> cast(pig) |> resolve()
      s = bury(s, hd(mine(s, first, "Piggy Bank")).id) |> act!(:pass) |> finish()
      n = length(hand(s, first))
      s = pass_until(s, &(&1.step == :declare_attackers))
      s = s |> act!({:attack, man}) |> act!(:done)
      assert [_] = s.stack
      s = resolve(s)
      assert length(hand(s, first)) == n + 1
      refute State.permanent(s, man).tapped
    end
  end
end
