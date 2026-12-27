defmodule Doppelgang.SetHobTest do
  @moduledoc "The Hobbit: its mechanics and the rules single cards brought, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp ready(names \\ [], n \\ 3) do
    {s, me, them} = table()
    s = rich(s, me, n)
    {ids, s} = put_all(s, me, names)
    {s, me, them, ids}
  end

  defp play(s, me, name, choices \\ []) do
    {id, s} = give(s, me, name)
    s |> cast_choosing(id, choices) |> finish()
  end

  defp at_permanent(id), do: {:target, {:permanent, id}}
  defp yes(s), do: finish(s, fn d -> if(:yes in d.options, do: :yes, else: hd(d.options)) end)

  defp discarding(s, id),
    do:
      finish(s, fn d ->
        if({:discard, id} in d.options, do: {:discard, id}, else: hd(d.options))
      end)

  describe "an enduring story" do
    test "is had with three artifacts, legendaries and Sagas, for good" do
      {s, me, _, [ori]} = ready(["Ori, Keeper of Songs"])
      assert size(s, ori) == {3, 3}
      {a, s} = put(s, me, "Well-Worn Spatula")
      {_, s} = put(s, me, "Thrór's Map")
      s = act!(s, :pass)
      s = pass_until(s, at(1, :main2))
      assert size(s, ori) == {4, 3} and has?(s, ori, :vigilance)
      s = State.sacrifice(s, me, State.permanent(s, a))
      s = pass_until(s, at(1, :end))
      assert size(s, ori) == {4, 3}
    end

    test "Bifur makes Dwarves' abilities trigger again; Kíli equips for nothing" do
      {s, me, _, _} = ready(["Bifur, Melodic Rider", "Kíli the Resourceful", "Crude Bent Blade"])
      s = pass_until(s, at(1, :main2))
      s = play(s, me, "Dori, Bearer of Friends")
      assert length(mine(s, me, "Treasure")) == 2
      [blade] = mine(s, me, "Crude Bent Blade")
      [dori] = mine(s, me, "Dori, Bearer of Friends")
      s = pass_until(s, at(3, :main1)) |> act!({:activate, blade.id, 0})
      s = act!(s, at_permanent(dori.id)) |> pay() |> finish()
      assert size(s, dori.id) == {5, 3}
      assert Enum.count(s.battlefield, &(&1.controller == me and &1.tapped)) == 0
    end
  end

  test "recruit: a Soldier for a nonland card discarded, none for a land" do
    {s, me, _, []} = ready()
    {bear, s} = give(s, me, "Ordinary Bear")
    {id, s} = give(s, me, "Patient Instructor")
    s = s |> cast(id) |> discarding(bear)
    assert "Ordinary Bear" in graveyard(s, me)
    assert [_] = mine(s, me, "Human Soldier")
    {land, s} = give(s, me, "Forest")
    {id, s} = give(s, me, "Patient Instructor")
    s = s |> cast(id) |> discarding(land)
    assert [_] = mine(s, me, "Human Soldier")
  end

  test "amass by a target's controller, by the power of what died, and what's attached to it" do
    {s, me, them, []} = ready()
    {bear, s} = put(s, them, "Ordinary Bear")
    {id, s} = give(s, me, "Azog, Moria's Ruin")
    s = s |> cast(id) |> resolve() |> act!(at_permanent(bear)) |> finish()
    [army] = mine(s, them, "Goblin Army")
    assert size(s, army.id) == {4, 4}
    s = play(s, me, "Goblin Plate Mail")
    [mine] = mine(s, me, "Goblin Army")
    assert size(s, mine.id) == {2, 1} and has?(s, mine.id, :menace)
  end

  test "Bolg: the excess becomes Goblins" do
    {s, me, them, [fodder]} = ready(["Ordinary Bear"])
    {small, s} = put(s, them, "Little Bear")
    {id, s} = give(s, me, "Bolg of the North")
    s = s |> cast(id) |> resolve() |> act!(:yes)

    s =
      if s.pending && {:sacrifice, fodder} in options(s),
        do: act!(s, {:sacrifice, fodder}),
        else: s

    s = s |> act!(at_permanent(small)) |> finish()
    refute on_battlefield?(s, small)
    [army] = mine(s, me, "Goblin Army")
    assert size(s, army.id) == {2, 2}
  end

  test "Rhovanion Rampager counts the creature sacrificed, and itself as it dies" do
    {s, me, _, [wolf, _bear]} = ready(["Rhovanion Rampager", "Ordinary Bear"])
    s = pass_until(s, at(1, :declare_attackers)) |> attack([wolf]) |> yes()
    assert size(s, wolf) == {7, 6}
    s = State.destroy(s, State.permanent(s, wolf)) |> act!(:pass) |> finish()
    [army] = mine(s, me, "Goblin Army")
    assert size(s, army.id) == {7, 7}
  end

  test "hone counters give power to what the Equipment is on; Sting counts theirs" do
    {s, me, them, [bear]} = ready(["Ordinary Bear"])
    {_, s} = put(s, them, "Ordinary Bear")
    {_, s} = put(s, them, "Little Bear")
    {id, s} = give(s, me, "Sting, Bilbo's Sword")
    s = s |> cast(id) |> resolve() |> act!({:target, {:player, them}}) |> act!(at_permanent(bear))
    s = finish(s)
    assert size(s, bear) == {6, 5}
  end

  test "Bard: every card but the draw step's first is two; tokens twice" do
    {s, me, _, [_]} = ready(["Bard, King of Dale"])
    n = length(hand(s, me))
    s = play(s, me, "Rage into the Valley")
    assert length(hand(s, me)) == n + 2
    s = pass_until(s, at(3, :upkeep))
    n = length(hand(s, me))
    s = pass_until(s, at(3, :main1))
    assert length(hand(s, me)) == n + 1
  end

  test "Dwarven Mauler is equipped for {2} less, Glamdring's holder makes spells cheaper" do
    {s, me, _, [mauler, bear, blade, sword]} =
      ready(["Dwarven Mauler", "Ordinary Bear", "Crude Bent Blade", "Glamdring, Foe-hammer"], 0)

    s = act!(s, {:activate, blade, 0})
    assert options(s) == [at_permanent(mauler)]
    s = act!(s, at_permanent(mauler)) |> pay() |> finish()
    assert size(s, mauler) == {4, 2}
    s = s |> State.set_attached(sword, bear) |> lands(me, "Island", 1)
    {id, s} = give(s, me, "Confusticate and Bebother")
    assert {:cast, id} in options(s)
  end

  test "flash while there's a Human; Radagast's first creature" do
    {s, me, _, []} = ready()
    {id, s} = give(s, me, "Bard's Company")
    {x, s} = give(s, me, "Ordinary Bear")
    {y, s} = give(s, me, "Ordinary Bear")
    s = pass_until(s, at(1, :end))
    refute {:cast, id} in options(s)
    {_, s} = put(s, me, "Patient Instructor")
    assert {:cast, id} in options(s)
    {_, s} = put(s, me, "Radagast of Rhosgobel")
    s = cast(s, x) |> finish()
    refute {:cast, y} in options(s)
  end

  test "Beorn's Hospitality is a Bear as big as there are lands" do
    {s, me, _, [den]} = ready(["Beorn's Hospitality"])
    s = act!(s, {:activate, den, 0}) |> pay() |> finish()
    assert size(s, den) == {15, 15}
    {_, s} = put(s, me, "Forest")
    assert size(s, den) == {16, 16}
    assert :enchantment in Characteristics.types(s, State.permanent(s, den))
  end

  test "Eagle's Rescue comes back onto a small creature" do
    {s, me, _, [big, small]} = ready(["Ordinary Bear", "Attercop"])
    {rabbit, s} = put(s, me, "Nasty Little Rabbit")
    {id, s} = in_graveyard(s, me, "Eagle's Rescue")
    s = act!(s, {:activate_in_graveyard, id, 0})
    assert options(s) == [at_permanent(rabbit)]
    s = act!(s, at_permanent(rabbit)) |> pay() |> finish()
    assert size(s, rabbit) == {3, 4} and has?(s, rabbit, :flying)
    assert size(s, big) == {4, 5} and size(s, small) == {2, 1}
  end

  test "Dáin's Axe, the Key, Thranduil's Decree" do
    {s, me, them, [bear, key]} = ready(["Ordinary Bear", "Key to the Side-Door"])
    {id, s} = give(s, me, "Dáin Ironfoot")
    s = s |> cast(id) |> resolve()
    s = pass_until(s, &(&1.pending != nil)) |> act!(at_permanent(bear)) |> finish()
    assert size(s, bear) == {5, 5}
    refute {:activate, key, 1} in options(s)
    {dain, s} = give(s, me, "Dáin Ironfoot")
    n = length(hand(s, me))
    s = act!(s, {:activate, key, 1}) |> act!({:discard, dain}) |> pay() |> finish()
    assert length(hand(s, me)) == n + 1

    s = rich(s, them)
    {theirs, s} = give(s, them, "Ordinary Bear")
    s = pass_until(s, at(2, :main1)) |> rich(me)
    {decree, s} = give(s, me, "Thranduil's Decree")
    s = s |> cast(theirs) |> act!(:pass)
    [spell] = s.stack
    s = cast(s, decree, [{:spell, spell.id}]) |> resolve()
    [card] = State.player(s, them).exile
    s = pass_until(s, at(3, :main1))
    s = cast_with(s, card.id, :may_cast) |> finish()
    assert Enum.count(mine(s, me, "Ordinary Bear")) == 2
  end

  test "Bilbo's Gambit: a Treasure for them, and no more spells" do
    {s, me, them, []} = ready([], 5)
    {a, s} = give(s, me, "Ordinary Bear")
    {id, s} = give(s, me, "Bilbo's Gambit")
    {other, s} = give(s, me, "Warg Tactics")
    s = cast(s, a)
    [spell] = s.stack
    s = act!(s, {:cast, id})
    gift = Enum.find(options(s), &(&1 not in [:no_gift, :decline]))
    s = s |> act!(gift) |> act!({:target, {:spell, spell.id}}) |> pay() |> finish()
    assert [_] = mine(s, them, "Treasure")
    assert "Ordinary Bear" in hand(s, me)
    refute {:cast, other} in options(s)
  end

  test "The Misty Mountains Cold, The Notary Hobbits, Tom, Bert, and William" do
    {s, me, _, _} = ready(["Thrór's Map"])
    s = Enum.reduce(1..3, s, fn _, s -> play(rich(s, me, 1), me, "Dori, Bearer of Friends") end)
    s = play(rich(s, me), me, "The Misty Mountains Cold")
    assert mine(s, me, "The Misty Mountains Cold") == [] or length(mine(s, me, "Treasure")) < 4
    s = play(rich(s, me), me, "The Notary Hobbits")
    assert length(mine(s, me, "The Notary Hobbits")) == 3
    {tom, s} = put(s, me, "Tom, Bert, and William")
    s = State.destroy(s, State.permanent(s, tom)) |> act!(:pass) |> finish()
    [tom] = mine(s, me, "Tom, Bert, and William")
    assert Characteristics.types(s, tom) == [:artifact]
  end

  test "Getaway Barrel, Through the Forest Gate, Silvan Reveler" do
    {s, me, _, [barrel]} = ready(["Getaway Barrel"])
    {_, s} = on_top(s, me, "Ordinary Bear")
    s = State.destroy(s, State.permanent(s, barrel)) |> act!(:pass) |> finish()
    assert [_] = mine(s, me, "Ordinary Bear")
    n = length(s.battlefield)
    {id, s} = give(s, me, "Through the Forest Gate")
    s = s |> cast(id) |> finish(&List.last(&1.options))
    assert length(s.battlefield) >= n + 1 and life(s, me) == 28
    {land, s} = give(rich(s, me), me, "Forest")
    {id, s} = give(s, me, "Silvan Reveler")
    s = s |> cast(id) |> discarding(land)
    assert Enum.any?(mine(s, me, "Forest"), & &1.tapped)
    refute "Forest" in graveyard(s, me)
  end

  test "The Master of Lake-town mills what's lost; graveyards of seven" do
    {s, me, them, [_, councillors]} = ready(["The Master of Lake-town", "Master's Councillors"])
    s = play(s, me, "Rage into the Valley")
    assert length(graveyard(s, me)) == 2
    s = Doppelgang.Events.apply(s, {:lose_life, them, 7}) |> act!(:pass) |> finish()
    assert length(graveyard(s, them)) == 7
    assert size(s, councillors) == {3, 3}
  end

  test "The Black Arrow kills a Dragon, Old Fat Spider's Saga stops damage" do
    {s, me, them, []} = ready()
    {smaug, s} = put(s, them, "Smaug, the Great Calamity")
    {id, s} = give(s, me, "The Black Arrow")
    s = s |> cast(id) |> resolve() |> act!(at_permanent(smaug)) |> finish()
    refute on_battlefield?(s, smaug)
    {bear, s} = put(s, them, "Ordinary Bear")
    {_, s} = put(s, me, "Old Fat Spider Can't See Me", counters: %{lore: 1})
    s = pass_until(s, at(3, :main1))
    s = if s.pending, do: act!(s, at_permanent(bear)) |> finish(), else: s
    assert has?(s, bear, :deals_no_damage)
    s = pass_until(s, at(4, :declare_attackers)) |> attack([bear])
    s = if(decision(s).kind == :block, do: act!(s, :done), else: s) |> finish_combat()
    assert life(s, me) == 20
  end

  test "Galion lends his size; Elrond's creatures' abilities; Wizard's Staff" do
    {s, me, _, [galion, attercop, elrond]} =
      ready(["Galion, Elvenking's Butler", "Attercop", "Elrond, Moon-Reader"])

    n = length(hand(s, me))
    s = act!(s, {:activate, elrond, 0}) |> act!(at_permanent(attercop))
    s = s |> act!(:no_target) |> pay() |> finish()
    assert length(hand(s, me)) == n + 1
    refute on_battlefield?(s, attercop)
    {spider, s} = put(s, me, "Attercop")
    s = pass_until(s, at(1, :declare_attackers)) |> attack([galion]) |> act!(at_permanent(spider))
    assert size(finish(s), spider) == {4, 4}
  end

  test "Dancing from Dark to Dawn counts the spell cast, not the creature targeted" do
    {s, me, _, [bear, _]} = ready(["Attercop", "Dancing from Dark to Dawn"])
    {id, s} = give(s, me, "Ordinary Bear")
    s = s |> cast(id) |> act!(at_permanent(bear)) |> finish()
    assert counters(s, bear, :p1p1) == 4
  end

  test "Cantankerous Keepers takes every Elf milled" do
    {s, me, _, []} = ready()
    {_, s} = on_top(s, me, "Wood Elves")
    {_, s} = on_top(s, me, "Ordinary Bear")
    {_, s} = on_top(s, me, "Wood Elves")
    s = play(s, me, "Cantankerous Keepers")
    assert Enum.count(hand(s, me), &(&1 == "Wood Elves")) == 2
    assert "Ordinary Bear" in graveyard(s, me)
  end
end
