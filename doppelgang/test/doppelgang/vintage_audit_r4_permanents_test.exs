defmodule Doppelgang.VintageAuditR4PermanentsTest do
  # The Vintage Cube's monarchs, engines, equipment and land creatures, against their rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Characteristics, State}

  defp player(p), do: {:target, {:player, p}}
  defp permanent(id), do: {:target, {:permanent, id}}
  defp types(s, id), do: Characteristics.types(s, State.permanent(s, id))
  defp both_pass(s), do: s |> act!(:pass) |> act!(:pass)

  defp buried(s, id),
    do: s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)

  defp graves(s, p, names), do: Enum.reduce(names, s, &(&2 |> in_graveyard(p, &1) |> elem(1)))
  defp stacked(s, p, names), do: Enum.reduce(names, s, &(&2 |> on_top(p, &1) |> elem(1)))
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp yes(d), do: Enum.find(d.options, hd(d.options), &(&1 == :yes))

  defp plays(s, p, name) do
    s = State.update_player(s, p, &%{&1 | lands_played: 0})
    {land, s} = give(s, p, name)
    act!(s, {:play_land, land})
  end

  describe "The One Ring" do
    test "cast: no damage or targeting until your next turn; you still discard and attack" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {ring, s} = give(s, first, "The One Ring")
      s = s |> cast(ring) |> resolve()
      [%{id: id}] = mine(s, first, "The One Ring")
      # Not even your own spells.
      {anor, mine} = give(s, first, "Flame of Anor")

      refute mine
             |> act!({:cast, anor})
             |> act!({:modes, [0]})
             |> options()
             |> Enum.member?(player(first))

      s = pass_until(s, at(2, :main1))
      {bolt, s} = give(s, second, "Lightning Bolt")
      refute player(first) in options(act!(s, {:cast, bolt}))
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([bears]) |> finish_combat()
      assert life(s, first) == 20
      s = pass_until(s, at(3, :upkeep))
      refute State.protected_player?(s, first)
      assert on_battlefield?(s, id)
    end

    test "not cast, no protection; a card for each counter, life lost for each at your upkeep" do
      {s, first, second} = table()
      {ring, s} = put(s, first, "The One Ring")
      n = length(hand(s, first))
      s = s |> activate(ring, 0) |> resolve()
      assert length(hand(s, first)) == n + 1 and counters(s, ring, :burden) == 1
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.stack != []))
      # Life lost by its last counters if it's gone by then.
      gone = s |> buried(ring) |> resolve()
      assert life(gone, first) == 19
      s = pass_until(s, at(3, :main1))
      assert life(s, first) == 19
      n = length(hand(s, first))
      # Destroyed with its ability on the stack: a card for the one counter it had.
      gone = s |> activate(ring, 0) |> buried(ring) |> resolve()
      assert length(hand(gone, first)) == n + 1
      s = s |> activate(ring, 0) |> resolve()
      assert length(hand(s, first)) == n + 2
      assert second
    end

    test "put onto the battlefield without being cast: nothing" do
      {s, first, _} = table()
      s = rich(s, first)
      {ring, s} = give(s, first, "The One Ring")
      {_, s} = State.put_onto_battlefield(s, first, :hand, ring) |> flip()
      s = s |> act!(:pass) |> finish()
      refute State.protected_player?(s, first)
    end

    defp flip({%{} = o, %State{} = s}), do: {o, s}
    defp flip({%State{} = s, o}), do: {o, s}
  end

  describe "Okoye, Mighty and Adored" do
    test "monarch as she enters; each combat a counter, double strike and trample attacking the monarch" do
      {s, first, second} = table()
      s = rich(s, first)
      {bears, s} = put(s, first, "Grizzly Bears")
      {okoye, s} = give(s, first, "Okoye, Mighty and Adored")
      s = s |> cast(okoye) |> resolve()
      assert s.monarch == first
      s = pass_until(s, &(&1.step == :beginning_of_combat and &1.pending != nil))
      s = s |> act!(permanent(bears)) |> resolve()
      assert size(s, bears) == {3, 3} and not has?(s, bears, :double_strike)
      s = pass_until(s, &(&1.step == :declare_attackers))

      # You are the monarch, not who's attacked.
      own = s |> act!({:attack, bears}) |> act!(:done)
      assert own.stack == []

      s = s |> Map.put(:monarch, second) |> act!({:attack, bears}) |> act!(:done) |> resolve()
      assert has?(s, bears, :double_strike) and has?(s, bears, :trample)
      s = finish_combat(s)
      assert life(s, second) == 14
      assert s.monarch == first
      s = pass_until(s, &(&1.turn == 3 and &1.step == :beginning_of_combat and &1.pending != nil))
      # Not the opponent's combat, and the effect ended with the turn.
      assert size(s, bears) == {3, 3}
      [%{id: okoye}] = mine(s, first, "Okoye, Mighty and Adored")
      s = s |> Map.put(:monarch, second) |> act!(permanent(okoye)) |> resolve()

      s =
        s |> pass_until(&(&1.step == :declare_attackers)) |> act!({:attack, bears}) |> act!(:done)

      assert s.stack == []
    end

    test "attacking a planeswalker isn't attacking the monarch" do
      {s, first, second} = table()
      {[_, bears], s} = put_all(s, first, ["Okoye, Mighty and Adored", "Grizzly Bears"])
      {dack, s} = put(s, second, "Dack Fayden", counters: %{loyalty: 3})
      s = %{s | monarch: second}
      s = pass_until(s, &(&1.step == :beginning_of_combat and &1.pending != nil))
      s = s |> act!(permanent(bears)) |> resolve() |> pass_until(&(&1.step == :declare_attackers))
      s = s |> act!({:attack, bears, dack}) |> act!(:done)
      assert s.stack == []
    end
  end

  describe "Forth Eorlingas!" do
    test "X trampling hasty Knights; the monarch for combat damage of any of yours, this turn" do
      {s, first, second} = table()
      s = rich(s, first)
      {bears, s} = put(s, second, "Grizzly Bears")
      {spell, s} = give(s, first, "Forth Eorlingas!")
      s = s |> cast_choosing(spell, [{:x, 3}]) |> resolve()
      knights = for o <- mine(s, first, "Human Knight"), do: o.id
      assert length(knights) == 3 and s.monarch == nil
      assert Enum.all?(knights, &(has?(s, &1, :trample) and has?(s, &1, :haste)))
      s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack(knights)
      s = s |> block([{bears, hd(knights)}])
      s = pass_until(s, &(&1.stack != []))
      # One trigger for all of them.
      assert length(s.stack) == 1 and life(s, second) == 16
      s = resolve(s)
      assert s.monarch == first
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
      s = %{s | monarch: nil}
      s = s |> attack([List.last(knights)])
      s = if s.pending, do: act!(s, :done), else: s
      s = finish_combat(s)
      assert s.monarch == nil
    end
  end

  describe "Ginger, Queen of Sweets" do
    test "a Gingerbrute at each upkeep while you're the monarch then and as it resolves" do
      {s, first, second} = table()
      s = rich(s, first)
      {card, s} = give(s, first, "Ginger, Queen of Sweets")
      s = s |> cast(card) |> resolve()
      assert s.monarch == first
      s = pass_until(s, &(&1.turn == 2 and &1.step == :upkeep and &1.stack != []))
      taken = s |> Map.put(:monarch, second) |> resolve()
      assert mine(taken, first, "Gingerbrute") == []
      s = resolve(s)
      assert [brute] = mine(s, first, "Gingerbrute")
      assert brute.token and Enum.sort(types(s, brute.id)) == [:artifact, :creature]
      s = pass_until(s, at(3, :main1))
      assert length(mine(s, first, "Gingerbrute")) == 2
      s = s |> activate(brute.id, 0) |> resolve()
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([brute.id])
      if s.pending, do: refute({:block, bears, brute.id} in options(s))
      s = pass_until(s, at(3, :main2))
      s = s |> activate(hd(mine(s, first, "Ginger, Queen of Sweets")).id, 0) |> resolve()
      assert life(s, first) == 26
    end

    test "not the monarch, nothing triggers" do
      {s, first, second} = table()
      {_, s} = put(s, first, "Ginger, Queen of Sweets")
      s = pass_until(%{s | monarch: second}, at(2, :upkeep))
      assert s.stack == []
    end
  end

  describe "Staff of the Storyteller" do
    test "a counter for its own Spirit, one for several tokens at once, none for noncreatures" do
      {s, first, second} = table()
      s = rich(s, first)
      {card, s} = give(s, first, "Staff of the Storyteller")
      s = s |> cast(card) |> resolve()
      [%{id: staff}] = mine(s, first, "Staff of the Storyteller")
      assert [%{id: spirit}] = mine(s, first, "Spirit")
      assert has?(s, spirit, :flying) and counters(s, staff, :story) == 1
      {spell, s} = give(s, first, "Forth Eorlingas!")
      s = s |> cast_choosing(spell, [{:x, 3}]) |> resolve()
      assert counters(s, staff, :story) == 2
      {_, s} = put(s, first, "Tireless Tracker")
      s = s |> plays(first, "Forest") |> resolve()
      assert [_] = mine(s, first, "Clue")
      assert counters(s, staff, :story) == 2
      s = lands(s, first, "Plains", 1)
      n = length(hand(s, first))
      s = s |> activate(staff, 0) |> resolve()
      assert length(hand(s, first)) == n + 1 and counters(s, staff, :story) == 1
      assert second
    end
  end

  describe "Nadu, Winged Wisdom" do
    test "twice a turn for each creature, whoever targets it; a land untapped, anything else to hand" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {[nadu, bears], s} = put_all(s, first, ["Nadu, Winged Wisdom", "Grizzly Bears"])
      {theirs, s} = put(s, second, "Grizzly Bears")
      {copter, s} = put(s, first, "Cori-Steel Cutter")
      s = stacked(s, first, ["Sol Ring", "Forest", "Time Walk", "Lightning Bolt", "Forest"])
      before = length(mine(s, first, "Forest"))
      # The ability that attaches it targets; the trigger resolves first.
      s = s |> activate(copter, 0, [permanent(bears)])
      assert length(s.stack) == 2
      s = resolve(s)
      assert length(mine(s, first, "Forest")) == before + 1
      assert Enum.count(mine(s, first, "Forest"), &(not &1.tapped)) >= 1
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> act!(:pass) |> cast(bolt, [{:permanent, bears}])
      assert length(s.stack) == 2
      n = length(hand(s, first))
      s = resolve(s)
      assert length(hand(s, first)) == n + 1 and "Lightning Bolt" in hand(s, first)

      # A third time this turn, nothing; but Nadu has two of his own.
      {[g1, g2, g3], s} =
        Enum.map_reduce(1..3, s, fn _, s -> give(s, first, "Boomerang Basics") end)

      s2 = cast(s, g1, [{:permanent, nadu}])
      assert length(s2.stack) == 2
      s3 = cast(s, g1, [{:permanent, theirs}])
      assert length(s3.stack) == 1
      assert g2 && g3
    end

    test "a third time for one creature no more; again next turn; Nadu gone, what triggered resolves" do
      {s, first, second} = table()

      {[nadu, bears, speaker, cutter], s} =
        put_all(s, first, ["Nadu, Winged Wisdom", "Grizzly Bears", "Sylvan Safekeeper", "Forest"])

      s = lands(s, first, "Plains", 6)
      s = stacked(s, first, List.duplicate("Sol Ring", 8))

      target = fn s ->
        s = act!(s, {:activate, speaker, 0}) |> act!(permanent(bears))
        s |> act!({:sacrifice, hd(mine(s, first, "Plains")).id})
      end

      one = target.(s)
      assert length(one.stack) == 2
      gone = one |> buried(nadu)
      gone = gone |> resolve()
      assert Enum.count(hand(gone, first), &(&1 == "Sol Ring")) == 1

      # Responding each time, before shroud.
      three = one |> target.() |> target.()
      assert length(three.stack) == 5
      s = finish(three)
      assert Enum.count(hand(s, first), &(&1 == "Sol Ring")) == 2
      s = pass_until(s, at(3, :main1))
      assert length(target.(s).stack) == 2
      assert cutter && second
    end
  end

  describe "Stormchaser's Talent" do
    test "levels in order, as a sorcery; a card back at 2, Otters for spells at 3" do
      {s, first, second} = table()
      s = rich(s, first, 5)
      s = graves(s, first, ["Lightning Bolt", "Sol Ring"])
      {card, s} = give(s, first, "Stormchaser's Talent")
      s = s |> cast(card) |> resolve()
      [%{id: id}] = mine(s, first, "Stormchaser's Talent")
      assert [%{id: otter}] = mine(s, first, "Otter")
      assert has?(s, otter, :prowess)
      assert {:activate, id, 0} in options(s)
      refute {:activate, id, 1} in options(s)
      s = s |> activate(id, 0) |> both_pass()
      assert length(options(s)) == 1
      s = s |> act!(hd(options(s))) |> resolve()
      assert "Lightning Bolt" in hand(s, first)
      refute {:activate, id, 0} in options(s)
      [bolt] = for o <- State.hand(s, first), o.card.name == "Lightning Bolt", do: o.id
      two = s |> cast(bolt, [{:player, second}]) |> resolve()
      assert length(mine(two, first, "Otter")) == 1 and size(two, otter) == {2, 2}
      s = s |> activate(id, 1) |> resolve()
      s = cast(s, bolt, [{:player, second}])
      # Prowess and the third ability: the new Otter is there before the spell resolves.
      s = finish(s)
      assert length(mine(s, first, "Otter")) == 2
    end
  end

  describe "Baloth Prime" do
    test "enters tapped with six; each land sacrificed, however, a tapped Beast and an untap" do
      {s, first, _} = table()
      s = rich(s, first)
      {card, s} = give(s, first, "Baloth Prime")
      s = s |> cast(card) |> resolve()
      [%{id: id, tapped: true}] = mine(s, first, "Baloth Prime")
      assert counters(s, id, :stun) == 6
      {rotation, s} = give(s, first, "Crop Rotation")
      forest = hd(mine(s, first, "Forest")).id
      s = act!(s, {:cast, rotation})
      s = finish_costs(s, forest)
      s = both_pass(s)
      assert [%{tapped: true}] = mine(s, first, "Beast 4/4")
      assert counters(s, id, :stun) == 5 and State.permanent(s, id).tapped
      s = State.update_permanent(s, id, &%{&1 | counters: %{}})
      s = finish(s)
      s = pass_until(s, at(3, :main1))
      s = State.tap(s, id)
      s = act!(s, {:activate, id, 0})
      s = s |> finish_costs(hd(mine(s, first, "Plains")).id) |> resolve()
      refute State.permanent(s, id).tapped
      assert life(s, first) == 22
    end
  end

  defp finish_costs(s, land) do
    case s.pending && decision(s) do
      nil -> s
      %{kind: :sacrifice} -> s |> act!({:sacrifice, land}) |> finish_costs(land)
      %{kind: :pay} -> s |> pay() |> finish_costs(land)
      _ -> s
    end
  end

  describe "Cori-Steel Cutter" do
    test "the second spell of a turn, the Cutter counted itself; attach by choice; the third no" do
      {s, first, second} = table()
      s = rich(s, first)
      {cutter, s} = give(s, first, "Cori-Steel Cutter")
      s = s |> cast(cutter) |> resolve()
      [%{id: cutter}] = mine(s, first, "Cori-Steel Cutter")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> cast(bolt, [{:player, second}])
      assert length(s.stack) == 2
      s = both_pass(s)
      no = s |> act!(:no) |> resolve()
      assert [%{id: monk}] = mine(no, first, "Monk")
      assert size(no, monk) == {1, 1} and State.permanent(no, cutter).attached_to == nil
      s = s |> act!(:yes) |> resolve()
      [%{id: monk}] = mine(s, first, "Monk")
      assert size(s, monk) == {2, 2} and has?(s, monk, :haste) and has?(s, monk, :trample)
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = cast(s, bolt, [{:player, second}])
      # Prowess only.
      s = resolve(s)
      assert length(mine(s, first, "Monk")) == 1 and size(s, monk) == {3, 3}
    end
  end

  describe "Glimmer Lens" do
    test "the Rebel wears it; a card when it attacks with another, not alone" do
      {s, first, second} = table()
      s = rich(s, first)
      {bears, s} = put(s, first, "Grizzly Bears")
      {card, s} = give(s, first, "Glimmer Lens")
      s = s |> cast(card) |> resolve()
      [%{id: rebel}] = mine(s, first, "Rebel")
      [%{id: lens}] = mine(s, first, "Glimmer Lens")
      assert State.permanent(s, lens).attached_to == rebel and size(s, rebel) == {2, 2}
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
      alone = s |> act!({:attack, rebel}) |> act!(:done)
      assert alone.stack == []
      other = s |> act!({:attack, bears}) |> act!(:done)
      assert other.stack == []
      both = s |> act!({:attack, rebel}) |> act!({:attack, bears}) |> act!(:done)
      assert length(both.stack) == 1
      n = length(hand(both, first))
      assert both |> resolve() |> hand(first) |> length() == n + 1
      assert on_battlefield?(buried(s, rebel), lens) and second
    end
  end

  describe "Shorikai, Genesis Engine" do
    test "draw two, discard one, a Pilot; crewed by 8 with Pilots counting 3, an 8/8 until end of turn" do
      {s, first, second} = table()
      s = rich(s, first)
      {id, s} = put(s, first, "Shorikai, Genesis Engine")
      assert types(s, id) == [:artifact]
      n = length(hand(s, first))
      s = s |> activate(id, 0) |> both_pass()
      assert decision(s).kind == :discard
      s = finish(s)
      assert length(hand(s, first)) == n + 1
      assert [%{id: pilot}] = mine(s, first, "Pilot")

      assert size(s, pilot) == {1, 1} and
               Characteristics.colours(s, State.permanent(s, pilot)) == []

      {beast, s} = put(s, first, "Questing Beast")
      refute {:activate, id, 1} in options(s)
      {bears, s} = put(s, first, "Savannah Lions")
      # 3 and 4 and 2.
      assert {:activate, id, 1} in options(s)
      s = act!(s, {:activate, id, 1})
      s = finish(s)
      assert Enum.all?([pilot, beast, bears], &State.permanent(s, &1).tapped)
      assert Enum.sort(types(s, id)) == [:artifact, :creature] and size(s, id) == {8, 8}
      s = pass_until(s, at(2, :upkeep))
      assert types(s, id) == [:artifact] and second
    end
  end

  test "The Echoverse Fulcrum: loots, then exiles itself to destroy all creatures, as a sorcery" do
    {s, first, second} = table()
    s = rich(s, first)
    {card, s} = give(s, first, "The Echoverse Fulcrum")
    n = length(hand(s, first))
    s = s |> cast(card) |> finish()
    assert length(hand(s, first)) == n - 1 and length(graveyard(s, first)) == 1
    [%{id: id}] = mine(s, first, "The Echoverse Fulcrum")
    {bears, s} = put(s, second, "Grizzly Bears")
    upkeep = pass_until(s, at(3, :upkeep))
    refute {:activate, id, 0} in options(upkeep)
    s = activate(s, id, 0)
    assert exiled(s, first) == ["The Echoverse Fulcrum"] and on_battlefield?(s, bears)
    refute s |> resolve() |> on_battlefield?(bears)
  end

  test "Legion Extruder: 2 damage to any target; another artifact, tokens too, for a Golem" do
    {s, first, second} = table()
    s = rich(s, first)
    {card, s} = give(s, first, "Legion Extruder")
    s = s |> cast(card) |> both_pass() |> act!(player(second)) |> resolve()
    assert life(s, second) == 18
    [%{id: id}] = mine(s, first, "Legion Extruder")
    refute {:activate, id, 0} in options(s)
    {ring, s} = put(s, first, "Sol Ring")
    s = act!(s, {:activate, id, 0})
    s = if s.pending && decision(s).kind == :sacrifice, do: act!(s, {:sacrifice, ring}), else: s
    s = s |> pay() |> finish()
    refute on_battlefield?(s, ring)
    assert [%{id: golem}] = mine(s, first, "Golem")
    assert size(s, golem) == {3, 3} and Enum.sort(types(s, golem)) == [:artifact, :creature]
  end

  describe "Fable of the Mirror-Breaker" do
    test "the three chapters, then Kiki-Jiki's copy with haste, sacrificed at the end step" do
      {s, first, second} = table()
      s = rich(s, first)
      {card, s} = give(s, first, "Fable of the Mirror-Breaker")
      s = s |> cast(card) |> resolve()
      assert [%{id: shaman}] = mine(s, first, "Goblin Shaman")
      s = pass_until(s, &(&1.turn == 3 and &1.step == :main1 and &1.stack != []))
      s = both_pass(s)
      n = length(hand(s, first))
      no = s |> act!(:no) |> resolve()
      assert length(hand(no, first)) == n
      s = act!(s, :yes)
      # Up to two: none is a choice too.
      s = finish(s, fn d -> Enum.find(d.options, hd(d.options), &match?({:discard, _}, &1)) end)
      assert length(hand(s, first)) == n

      s =
        s
        |> pass_until(&(&1.step == :declare_attackers))
        |> act!({:attack, shaman})
        |> act!(:done)

      s = resolve(s)
      assert [_] = mine(s, first, "Treasure")
      s = pass_until(s, &(&1.turn == 5 and &1.step == :main1 and &1.stack != []))
      s = resolve(s)
      assert mine(s, first, "Fable of the Mirror-Breaker") == []
      assert [%{id: kiki}] = mine(s, first, "Reflection of Kiki-Jiki")
      assert Enum.sort(types(s, kiki)) == [:creature, :enchantment]
      # It came under your control this turn.
      refute {:activate, kiki, 0} in options(s)
      s = pass_until(s, at(7, :main1))
      {legend, s} = put(s, first, "Questing Beast")
      {tracker, s} = put(s, first, "Alpha Deathclaw", counters: %{p1p1: 2})
      s = act!(s, {:activate, kiki, 0})
      refute permanent(legend) in options(s) or permanent(kiki) in options(s)
      s = s |> act!(permanent(tracker)) |> pay() |> both_pass()
      # The copy's own ability as it enters.
      assert decision(s).kind == :target
      s = s |> act!(permanent(legend)) |> resolve()
      [copy] = for o <- mine(s, first, "Alpha Deathclaw"), o.token, do: o
      assert size(s, copy.id) == {6, 6} and has?(s, copy.id, :haste)
      s = pass_until(s, at(8, :upkeep))
      refute on_battlefield?(s, copy.id)
      assert on_battlefield?(s, tracker) and second
    end
  end

  describe "Elvish Reclaimer" do
    test "+2/+2 with three land cards in your graveyard; a land sacrificed for any land, tapped" do
      {s, first, second} = table()
      s = lands(s, first, "Forest", 3)
      {id, s} = put(s, first, "Elvish Reclaimer")
      s = graves(s, first, ["Forest", "Forest"])
      s = graves(s, second, ["Forest", "Forest"])
      assert size(s, id) == {1, 2}
      {_, s} = on_top(s, first, "Tolarian Academy")
      s = act!(s, {:activate, id, 0})
      s = s |> finish_costs(hd(mine(s, first, "Forest")).id) |> both_pass()
      assert size(s, id) == {3, 4}
      pick = Enum.find(decision(s).context.found, &(&1.card.name == "Tolarian Academy"))
      s = s |> act!({:search, pick.id}) |> finish()
      assert [%{tapped: true}] = mine(s, first, "Tolarian Academy")
    end
  end

  test "Haywire Mite: noncreature artifact or enchantment exiled, and 2 life, sacrificed or killed" do
    {s, first, second} = table()
    s = lands(s, first, "Forest", 1)
    {mite, s} = put(s, first, "Haywire Mite")

    {[ring, myr, talent, bears], s} =
      put_all(s, second, ["Sol Ring", "Darksteel Myr", "Stormchaser's Talent", "Grizzly Bears"])

    {kiki, s} = Doppelgang.MadeUp.into(s, second, :battlefield, "Reflection of Kiki-Jiki")
    s = act!(s, {:activate, mite, 0})
    assert permanent(ring) in options(s) and permanent(talent) in options(s)
    refute Enum.any?([myr, bears, kiki, mite], &(permanent(&1) in options(s)))
    s = s |> act!(permanent(talent)) |> pay() |> resolve()
    assert exiled(s, second) == ["Stormchaser's Talent"] and life(s, first) == 22
  end

  test "Quirion Ranger: any Forest back, once a turn, each creature untapped by it" do
    {s, first, second} = table()
    s = lands(s, first, "Plains", 1)
    {ranger, s} = put(s, first, "Quirion Ranger")
    refute {:activate, ranger, 0} in options(s)
    {bayou, s} = put(s, first, "Bayou", tapped: true)
    {elves, s} = put(s, first, "Llanowar Elves", tapped: true)
    {_, s} = put(s, second, "Forest")
    s = act!(s, {:activate, ranger, 0}) |> act!(permanent(elves))
    assert options(s) == [{:return, bayou}] or s.pending == nil
    s = if s.pending, do: act!(s, {:return, bayou}), else: s
    assert "Bayou" in hand(s, first) and State.permanent(s, elves).tapped
    s = resolve(s)
    refute State.permanent(s, elves).tapped
    s = lands(s, first, "Forest", 1)
    refute {:activate, ranger, 0} in options(s)
    s = pass_until(s, &(&1.turn == 2 and &1.priority == first))
    assert {:activate, ranger, 0} in options(s)
  end

  test "Sylvan Safekeeper: shroud, from its controller too, in response to a spell" do
    {s, first, second} = table()
    s = s |> lands(first, "Forest", 2) |> rich(second)
    {[keeper, bears], s} = put_all(s, first, ["Sylvan Safekeeper", "Grizzly Bears"])
    {bolt, s} = give(s, second, "Lightning Bolt")
    s = s |> act!(:pass) |> cast(bolt, [{:permanent, bears}]) |> act!(:pass)
    s = act!(s, {:activate, keeper, 0})
    assert Enum.sort(options(s)) == Enum.sort([permanent(keeper), permanent(bears)])
    s = s |> act!(permanent(bears))
    s = if s.pending, do: act!(s, hd(options(s))), else: s
    s = resolve(s)
    assert on_battlefield?(s, bears) and has?(s, bears, :shroud)
    assert "Lightning Bolt" in graveyard(s, second)
    s = pass_until(s, &(&1.priority == first))
    refute permanent(bears) in options(act!(s, {:activate, keeper, 0}))
  end

  test "Bristly Bill: a counter for each land, played or not; doubled on yours only" do
    {s, first, second} = table()
    s = rich(s, first)
    {bill, s} = put(s, first, "Bristly Bill, Spine Sower")
    {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 3})
    {theirs, s} = put(s, second, "Grizzly Bears", counters: %{p1p1: 1})
    s = s |> plays(first, "Forest") |> act!(permanent(theirs)) |> resolve()
    assert size(s, theirs) == {4, 4}
    s = s |> activate(bill, 0) |> resolve()
    assert size(s, bears) == {8, 8} and size(s, theirs) == {4, 4} and size(s, bill) == {2, 2}
  end

  test "Carnivorous Cultivator: enters prepared, casts Enroot once; a land card back for its damage" do
    {s, first, second} = table()
    s = rich(s, first)
    {card, s} = give(s, first, "Carnivorous Cultivator")
    s = s |> cast(card) |> resolve()
    [%{id: id}] = mine(s, first, "Carnivorous Cultivator")
    {_, s} = on_top(s, first, "Tolarian Academy")
    [option] = for {:cast_with, _, _} = o <- options(s), do: o
    s = s |> act!(option) |> pay() |> both_pass()
    pick = Enum.find(decision(s).context.found, &(&1.card.name == "Tolarian Academy"))
    s = s |> act!({:search, pick.id}) |> finish()
    assert "Tolarian Academy" in graveyard(s, first)
    refute "Enroot" in graveyard(s, first)
    refute Enum.any?(options(s), &match?({:cast_with, _, _}, &1))
    s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
    s = s |> attack([id])
    s = pass_until(s, &(&1.stack != [] or &1.pending != nil))
    s = finish(s)
    assert "Tolarian Academy" in hand(s, first) and life(s, second) == 18
  end

  test "Marwyn: your lands have hexproof; a land card back for {2}, as often as you can" do
    {s, first, second} = table()
    s = s |> lands(first, "Forest", 4) |> rich(second)
    {marwyn, s} = put(s, first, "Marwyn, the Preserver")
    s = graves(s, first, ["Forest", "Bayou", "Grizzly Bears"])
    s = act!(s, {:activate, marwyn, 0})
    assert length(options(s)) == 2
    s = s |> act!(hd(options(s))) |> pay() |> resolve()
    s = s |> activate(marwyn, 0, options(act!(s, {:activate, marwyn, 0}))) |> resolve()
    assert graveyard(s, first) == ["Grizzly Bears"]
    s = pass_until(s, at(2, :main1))
    {claw, s} = give(s, second, "Alpha Deathclaw")
    s = s |> cast(claw) |> both_pass()
    refute permanent(hd(mine(s, first, "Forest")).id) in options(s)
    assert permanent(marwyn) in options(s)
  end

  describe "Formidable Speaker" do
    test "a card discarded for a creature card; nothing to discard, no search; untaps another" do
      {s, first, second} = table()
      s = rich(s, first)
      {card, s} = give(s, first, "Formidable Speaker")
      {_, s} = on_top(s, first, "Serra Angel")
      s = s |> cast(card) |> both_pass() |> both_pass()
      empty = State.update_player(s, first, &%{&1 | hand: []})
      assert decision(s).kind == :may
      no = s |> act!(:no) |> resolve()
      assert no.pending == nil
      done = s |> act!(:yes) |> finish()
      assert "Serra Angel" in hand(done, first) and length(graveyard(done, first)) == 1
      assert empty

      {s, first, _} = table()
      s = rich(s, first)
      s = State.update_player(s, first, &%{&1 | hand: []})
      {card, s} = give(s, first, "Formidable Speaker")
      s = s |> cast(card) |> resolve()
      assert s.pending == nil and hand(s, first) == []
      [%{id: id}] = mine(s, first, "Formidable Speaker")
      s = pass_until(s, at(3, :main1))
      s = lands(s, first, "Island", 1)
      s = act!(s, {:activate, id, 0})
      refute permanent(id) in options(s)
      [%{id: theirs} | _] = Enum.filter(s.battlefield, &(&1.id != id))
      s = s |> act!(permanent(theirs)) |> pay() |> resolve()
      assert State.permanent(s, id).tapped and second
    end
  end

  test "Mole Man: one land a turn from the graveyard, a Moloid for each land, which may mill" do
    {s, first, second} = table()
    {_, s} = put(s, first, "Mole Man, Moloid Master")
    {land, s} = in_graveyard(s, first, "Bayou")
    {other, s} = in_graveyard(s, first, "Forest")
    {_, s} = in_graveyard(s, second, "Forest")
    assert length(for {:play_graveyard_land, _} = o <- options(s), do: o) == 2
    s = s |> act!({:play_graveyard_land, land}) |> resolve()
    assert [_] = mine(s, first, "Bayou")
    refute {:play_graveyard_land, other} in options(s)
    assert [%{id: moloid}] = mine(s, first, "Moloid")
    s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
    n = length(graveyard(s, first))
    s = s |> act!({:attack, moloid}) |> act!(:done) |> both_pass()
    assert decision(s).kind == :may
    assert s |> act!(:no) |> resolve() |> graveyard(first) |> length() == n
    assert s |> act!(:yes) |> resolve() |> graveyard(first) |> length() == n + 1
  end

  test "Tireless Tracker: a Clue a land; bigger however a Clue is sacrificed" do
    {s, first, _} = table()
    s = rich(s, first)
    {[tracker, _], s} = put_all(s, first, ["Tireless Tracker", "Legion Extruder"])
    s = s |> plays(first, "Forest") |> resolve()
    s = s |> plays(first, "Forest") |> resolve()
    [a, b] = for o <- mine(s, first, "Clue"), do: o.id
    n = length(hand(s, first))
    s = activate(s, a, 0)
    s = resolve(s)
    assert length(hand(s, first)) == n + 1 and size(s, tracker) == {4, 3}
    [%{id: extruder}] = mine(s, first, "Legion Extruder")
    s = act!(s, {:activate, extruder, 0})
    s = if s.pending && decision(s).kind == :sacrifice, do: act!(s, {:sacrifice, b}), else: s
    s = s |> pay() |> finish()
    assert size(s, tracker) == {5, 4} and mine(s, first, "Clue") == []
  end

  describe "Sowing Mycospawn" do
    test "a land untapped as it's cast; kicked, a land exiled too; countered, both still" do
      {s, first, second} = table()
      s = s |> lands(first, "Forest", 5) |> rich(second)
      {_, s} = put(s, first, "Ancient Tomb")
      {theirs, s} = put(s, second, "Ancient Tomb")
      {_, s} = on_top(s, first, "Bayou")
      {card, s} = give(s, first, "Sowing Mycospawn")
      assert Characteristics.colours(s, Enum.find(State.hand(s, first), &(&1.id == card))) == []
      s = act!(s, {:cast, card})
      plain = s |> act!(:no_kick) |> pay()
      assert length(plain.stack) == 2
      s = s |> act!(:kick) |> pay()
      s = finish_ordering(s)
      assert permanent(theirs) in options(s)
      s = act!(s, permanent(theirs))
      s = finish_ordering(s)
      assert length(s.stack) == 3
      {counterspell, s} = give(s, second, "Counterspell")
      s = s |> act!(:pass) |> cast(counterspell, [{:spell, List.last(s.stack).id}])

      s =
        finish(s, fn d ->
          case d do
            %{kind: :search} ->
              {:search, Enum.find(d.context.found, &(&1.card.name == "Bayou")).id}

            _ ->
              yes(d)
          end
        end)

      refute on_battlefield?(s, theirs)
      assert [%{tapped: false}] = mine(s, first, "Bayou")
      assert "Sowing Mycospawn" in graveyard(s, first)
    end

    defp finish_ordering(s) do
      if s.pending && decision(s).kind == :order_triggers,
        do: s |> act!(hd(options(s))) |> finish_ordering(),
        else: s
    end
  end

  test "Titania: a land card back; an Elemental for each land dying, not one milled or bounced" do
    {s, first, second} = table()
    s = rich(s, first)
    s = graves(s, first, ["Bayou"])
    {card, s} = give(s, first, "Titania, Protector of Argoth")
    s = s |> cast(card) |> both_pass()
    s = s |> act!(hd(options(s))) |> resolve()
    assert [%{id: bayou}] = mine(s, first, "Bayou")
    {_, s} = put(s, first, "Mole Man, Moloid Master")
    s = stacked(s, first, ["Forest", "Forest"])
    {freeze, s} = give(s, first, "Brain Freeze")
    s = s |> cast(freeze, [{:player, first}]) |> finish()
    assert "Forest" in graveyard(s, first) and mine(s, first, "Elemental 5/3") == []
    {[ranger, keeper], s} = put_all(s, first, ["Quirion Ranger", "Sylvan Safekeeper"])
    s = act!(s, {:activate, ranger, 0}) |> act!(permanent(ranger))
    s = if s.pending, do: act!(s, hd(options(s))), else: s
    s = resolve(s)
    assert mine(s, first, "Elemental 5/3") == []
    s = act!(s, {:activate, keeper, 0}) |> act!(permanent(keeper))
    land = Enum.find(s.battlefield, &(&1.controller == first and &1.card.name == "Plains")).id
    s = s |> act!({:sacrifice, land}) |> resolve()
    assert [%{id: e}] = mine(s, first, "Elemental 5/3")
    assert size(s, e) == {5, 3}
    assert bayou && second
  end
end
