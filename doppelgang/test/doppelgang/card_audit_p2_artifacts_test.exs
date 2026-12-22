defmodule Doppelgang.CardAuditP2ArtifactsTest do
  # Cards of the Pauper Cube held against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.CardAudit
  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp activations(s, id), do: for({:activate, ^id, i} <- options(s), do: i)
  defp no_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp combat(s, attackers), do: s |> to_attacks() |> attack(attackers)
  defp grown(s, id, kind, n), do: State.update_permanent(s, id, &%{&1 | counters: %{kind => n}})

  describe "Bonder's Ornament" do
    test "each player with one draws one card, whoever's ability it is" do
      {s, a, b} = table()
      {[mine, _], s} = put_all(s, a, List.duplicate("Bonder's Ornament", 2))
      s = s |> lands(a, "Plains", 4) |> no_hand(a) |> no_hand(b)
      alone = s |> activate(mine, 5) |> finish()
      assert {length(hand(alone, a)), length(hand(alone, b))} == {1, 0}
      {_, s} = put(s, b, "Bonder's Ornament")
      s = s |> activate(mine, 5) |> buried(mine) |> finish()
      assert {length(hand(s, a)), length(hand(s, b))} == {1, 1}
    end

    test "mana of any colour casts a spell" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Bonder's Ornament")
      {elves, s} = give(s, a, "Experiment One")
      s = s |> cast(elves) |> finish()
      assert [_] = mine(s, a, "Experiment One")
    end
  end

  describe "Serrated Arrows" do
    test "three counters, one for each shot, sacrificed at its controller's next upkeep" do
      {s, a, b} = table()
      {arrows, s} = give(s, a, "Serrated Arrows")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Plains", 4) |> cast(arrows) |> finish()
      [%{id: id}] = mine(s, a, "Serrated Arrows")
      assert counters(s, id, :arrowhead) == 3
      s = s |> activate(id, 0, [permanent(bears)]) |> finish()
      assert {counters(s, id, :arrowhead), size(s, bears)} == {2, {1, 1}}
      assert activations(s, id) == []

      s = State.update_permanent(s, id, &%{&1 | counters: %{}})
      s = play_until(s, at(2, :main1))
      assert on_battlefield?(s, id)
      s = play_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.stack != []))
      # A counter put on it in response keeps it.
      kept = s |> grown(id, :arrowhead, 1) |> play_until(at(3, :main1))
      assert on_battlefield?(kept, id)
      refute s |> play_until(at(3, :main1)) |> on_battlefield?(id)
    end

    test "with counters its upkeep trigger doesn't trigger, and without them it can't shoot" do
      {s, a, b} = table()
      {arrows, s} = put(s, a, "Serrated Arrows", counters: %{arrowhead: 1})
      {_, s} = put(s, b, "Grizzly Bears")
      s = play_until(s, at(3, :upkeep))
      assert s.stack == []
      s = grown(s, arrows, :arrowhead, 0)
      assert activations(s, arrows) == []
    end
  end

  describe "Gingerbrute" do
    test "haste; blocked only by creatures with haste; eaten for 3" do
      {s, a, b} = table()
      {brute, s} = put(s, a, "Gingerbrute", summoning_sick: true)
      {bears, s} = put(s, b, "Grizzly Bears")
      {legionnaire, s} = put(s, b, "Tenth District Legionnaire")
      s = lands(s, a, "Plains", 3)
      eaten = s |> activate(brute, 1) |> finish()
      assert life(eaten, a) == 23 and not on_battlefield?(eaten, brute)

      s = s |> to_attacks() |> act!({:attack, brute}) |> act!(:done)
      s = s |> activate(brute, 0) |> settle() |> pass_until(&(&1.pending != nil))
      assert {:block, legionnaire, brute} in options(s)
      refute {:block, bears, brute} in options(s)
    end

    test "once blocked it stays blocked" do
      {s, a, b} = table()
      {brute, s} = put(s, a, "Gingerbrute")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Plains", 3) |> combat([brute]) |> block([{bears, brute}])
      s = s |> activate(brute, 0) |> finish_combat()
      assert life(s, b) == 20 and not on_battlefield?(s, brute)
    end
  end

  test "Vault Skirge: black, mana value 2, 2 life for {B/P}, lifelink in the air" do
    {s, a, b} = table()
    {id, s} = give(s, a, "Vault Skirge")
    s = lands(s, a, "Plains", 2)
    poor = State.update_player(s, a, &%{&1 | life: 1})
    refute {:cast, id} in options(poor)
    s = s |> cast(id) |> finish()
    [skirge] = mine(s, a, "Vault Skirge")
    assert life(s, a) == 18
    assert Characteristics.colours(s, skirge) == [:B]
    {_, s} = put(s, b, "Grizzly Bears")
    s = s |> combat([skirge.id]) |> finish_combat()
    assert {life(s, a), life(s, b)} == {19, 19}
  end

  test "Bonesplitter: +2/+0, equip only as a sorcery and to your own" do
    {s, a, b} = table()
    {split, s} = put(s, a, "Bonesplitter")
    {[x, y], s} = put_all(s, a, ["Grizzly Bears", "Mother Bear"])
    {theirs, s} = put(s, b, "Grizzly Bears")
    s = lands(s, a, "Plains", 2)
    s = act!(s, {:activate, split, 0})
    refute permanent(theirs) in options(s)
    s = s |> act!(permanent(x)) |> pay() |> finish()
    assert size(s, x) == {4, 2}
    s = s |> activate(split, 0, [permanent(y)]) |> finish()
    assert {size(s, x), size(s, y)} == {{2, 2}, {4, 2}}

    assert s
           |> pass_until(at(1, :upkeep) |> then(fn _ -> at(2, :main1) end))
           |> activations(split) == []
  end

  describe "Greatsword of Tyr" do
    setup do
      {s, a, b} = table()
      {sword, s} = put(s, a, "Greatsword of Tyr")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = State.set_attached(s, sword, bears)
      %{s: s, a: a, b: b, sword: sword, bears: bears}
    end

    test "a counter on the equipped creature and one of theirs tapped", c do
      {x, s} = put(c.s, c.b, "Grizzly Bears")
      s = s |> to_attacks() |> act!({:attack, c.bears}) |> act!(:done)
      refute permanent(c.bears) in options(s)
      s = s |> act!(permanent(x)) |> finish()
      assert counters(s, c.bears, :p1p1) == 1 and State.permanent(s, x).tapped
    end

    test "with no target, or none chosen, the counter still comes", c do
      s = c.s |> to_attacks() |> act!({:attack, c.bears}) |> act!(:done)
      s = finish(s)
      assert counters(s, c.bears, :p1p1) == 1
    end

    test "its one target gone, nothing happens; the Sword moved, the attacker gets it", c do
      {x, s} = put(c.s, c.b, "Grizzly Bears")
      s = s |> to_attacks() |> act!({:attack, c.bears}) |> act!(:done) |> act!(permanent(x))
      gone = s |> buried(x) |> finish()
      assert counters(gone, c.bears, :p1p1) == 0
      s = s |> State.leave_battlefield(State.permanent(s, c.sword), :graveyard) |> elem(1)
      s = finish(s)
      assert counters(s, c.bears, :p1p1) == 1
    end
  end

  describe "Pinnacle Kill-Ship" do
    test "10 damage to up to one creature; stationed by others, a 7/7 flier at 7" do
      {s, a, b} = table()
      {wurm, s} = put(s, b, "Bramble Wurm")
      {ship, s} = give(s, a, "Pinnacle Kill-Ship")
      s = s |> lands(a, "Plains", 7) |> cast(ship)

      s =
        s
        |> play_until(&(&1.stack != [] and hd(&1.stack).ability != nil), fn _ ->
          permanent(wurm)
        end)

      s = finish(s)
      refute on_battlefield?(s, wurm)
      [%{id: ship} = o] = mine(s, a, "Pinnacle Kill-Ship")
      refute Characteristics.creature?(s, o)
      assert activations(s, ship) == []

      # A creature summoned this turn may station it: no {T} cost.
      {w1, s} = put(s, a, "Bramble Wurm", summoning_sick: true)
      {theirs, s} = put(s, b, "Grizzly Bears")
      s = act!(s, {:activate, ship, 0})
      refute {:tap, theirs} in options(s)
      s = finish(s, fn d -> Enum.find(d.options, hd(d.options), &(&1 == {:tap, w1})) end)
      assert counters(s, ship, :charge) == 7 and State.permanent(s, w1).tapped
      assert Characteristics.creature?(s, State.permanent(s, ship))
      assert size(s, ship) == {7, 7} and has?(s, ship, :flying)
      # Its last counters gone, an artifact again.
      s = grown(s, ship, :charge, 6)
      refute Characteristics.creature?(s, State.permanent(s, ship))
      refute has?(s, ship, :flying)
    end

    test "the power counted is that as it was tapped" do
      {s, a, _} = table()
      {ship, s} = put(s, a, "Pinnacle Kill-Ship")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = act!(s, {:activate, ship, 0})
      s = if s.pending, do: act!(s, {:tap, bears}), else: s
      s = s |> buried(bears) |> finish()
      assert counters(s, ship, :charge) == 2
    end

    test "only at sorcery speed" do
      {s, a, _} = table()
      {ship, s} = put(s, a, "Pinnacle Kill-Ship")
      {_, s} = put(s, a, "Grizzly Bears")
      assert activations(s, ship) == [0]
      assert s |> pass_until(at(2, :main1)) |> activations(ship) == []
    end
  end
end
