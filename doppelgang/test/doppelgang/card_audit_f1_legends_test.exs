defmodule Doppelgang.CardAuditF1LegendsTest do
  # Foundations' legends and planeswalkers (first half of the set) against their official text
  # and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{CardsInZones, State}

  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp targets(s), do: for({:target, {:permanent, i}} <- options(s), do: i)

  defp about(s, id), do: for(o <- options(s), is_tuple(o), elem(o, 1) == id, do: o)
  defp in_exile(s, p, name), do: Enum.find(State.player(s, p).exile, &(&1.card.name == name)).id

  defp enter(s, p, name, choose \\ &hd(&1.options)) do
    {id, s} = give(s, p, name)
    s |> cast(id) |> finish(choose)
  end

  defp fill(s, p, n),
    do: Enum.reduce(1..n//1, s, fn _, s -> s |> in_graveyard(p, "Shock") |> elem(1) end)

  defp walker(s, p, name, loyalty), do: put(s, p, name, counters: %{loyalty: loyalty})

  test "Giada: a counter for each Angel already there, herself too; none for others or herself" do
    {s, a, b} = table()
    s = s |> rich(a, 3) |> lands(a, "Plains", 6)
    s = enter(s, a, "Giada, Font of Hope")
    [g] = mine(s, a, "Giada, Font of Hope")
    assert size(s, g.id) == {2, 2}
    s = enter(s, a, "Dazzling Angel")
    [d] = mine(s, a, "Dazzling Angel")
    assert counters(s, d.id, :p1p1) == 1
    s = enter(s, a, "Vanguard Seraph")
    [v] = mine(s, a, "Vanguard Seraph")
    assert counters(s, v.id, :p1p1) == 2
    s = enter(s, a, "Grizzly Bears")
    [x] = mine(s, a, "Grizzly Bears")
    assert counters(s, x.id, :p1p1) == 0
    _ = b
  end

  test "Giada: two Angels entering together don't count each other" do
    {s, a, _} = table()
    s = lands(s, a, "Forest", 7)
    {_, s} = put(s, a, "Giada, Font of Hope", tapped: true)
    names = ["Dazzling Angel", "Vanguard Seraph", "Plains", "Plains", "Plains"]
    {_, s} = CardsInZones.library(s, a, names)
    {gw, s} = give(s, a, "Genesis Wave")
    s = s |> act!({:cast, gw}) |> act!({:x, 4}) |> pay() |> both_pass()
    s = act!(s, Enum.max_by(options(s), fn {:take, ids} -> length(ids) end)) |> finish()
    [d] = mine(s, a, "Dazzling Angel")
    [v] = mine(s, a, "Vanguard Seraph")
    assert {counters(s, d.id, :p1p1), counters(s, v.id, :p1p1)} == {1, 1}
  end

  test "Giada: two Angels back from the graveyard together; a token beside them" do
    {s, a, _} = table()
    s = lands(s, a, "Swamp", 9)
    {_, s} = put(s, a, "Giada, Font of Hope")
    {_, s} = in_graveyard(s, a, "Dazzling Angel")
    {_, s} = in_graveyard(s, a, "Serra Angel")
    {rise, s} = give(s, a, "Rise of the Dark Realms")
    s = s |> cast(rise) |> resolve()

    for name <- ["Dazzling Angel", "Serra Angel"] do
      [o] = mine(s, a, name)
      assert counters(s, o.id, :p1p1) == 1
    end
  end

  test "Giada's mana is for Angel spells alone" do
    {s, a, _} = table()
    s = lands(s, a, "Plains", 2)
    {_, s} = put(s, a, "Giada, Font of Hope")
    {angel, s} = give(s, a, "Dazzling Angel")
    {cat, s} = give(s, a, "Prideful Parent")
    assert {:cast, angel} in options(s)
    refute {:cast, cat} in options(s)
  end

  test "Balmor: +1/+0 and trample for yours at resolution, before the spell, though countered" do
    {s, a, b} = table()
    s = lands(s, a, "Mountain", 1)
    {bal, s} = put(s, a, "Balmor, Battlemage Captain")
    {x, s} = put(s, a, "Grizzly Bears")
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(bolt, [{:player, b}]) |> both_pass()
    assert life(s, b) == 20 and size(s, x) == {3, 2} and size(s, bal) == {2, 3}
    assert has?(s, x, :trample)
    {late, s} = put(s, a, "Grizzly Bears")
    assert size(s, late) == {2, 2}
  end

  test "Arahbo: himself and each other nontoken Cat; +1/+1 for the others" do
    {s, a, b} = table()
    s = s |> rich(a, 3) |> lands(a, "Plains", 5)
    s = enter(s, a, "Arahbo, the First Fang")
    [ar] = mine(s, a, "Arahbo, the First Fang")
    [t] = mine(s, a, "Cat")
    assert size(s, ar.id) == {2, 2} and size(s, t.id) == {2, 2}
    s = enter(s, a, "Prideful Parent")
    # One for the Parent, one of the Parent's own; the tokens make no more.
    assert length(mine(s, a, "Cat")) == 3
    s = enter(s, a, "Grizzly Bears")
    assert length(mine(s, a, "Cat")) == 3
    _ = b
  end

  test "Niv-Mizzet: cards for noncombat damage to the opponent, from any source of yours" do
    {s, a, b} = table()
    s = lands(s, a, "Mountain", 3) |> lands(b, "Mountain", 1)
    {niv, s} = put(s, a, "Niv-Mizzet, Visionary")
    {bolt, s} = give(s, a, "Lightning Bolt")
    {shock, s} = give(s, a, "Shock")
    n = length(hand(s, a))
    s = s |> cast(bolt, [{:player, b}]) |> finish()
    assert length(hand(s, a)) == n - 1 + 3
    s = s |> cast(shock, [{:player, a}]) |> finish()
    assert length(hand(s, a)) == n - 2 + 3
    {arch, s} = put(s, a, "Firebrand Archer")
    {x, s} = give(s, a, "Shock")
    s = s |> cast(x, [{:permanent, arch}]) |> finish()
    # The Archer's damage: one card more.
    assert length(hand(s, a)) == n - 2 + 3 + 1
    k = length(hand(s, a))
    # No discarding down to seven, and combat damage draws nothing.
    s = pass_until(s, at(3, :main1))
    assert length(hand(s, a)) == k + 1
    s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([niv]) |> finish_combat()
    assert length(hand(s, a)) == k + 1 and life(s, b) == 16 - 5
  end

  test "Etali: spells among the cards on top of both libraries, free, X 0; the rest stays exiled" do
    {s, a, b} = table()
    {e, s} = put(s, a, "Etali, Primal Storm")
    s = to_attacks(s)
    {_, s} = on_top(s, a, "Shivan Dragon")
    {_, s} = on_top(s, b, "Lightning Bolt")
    s = s |> act!({:attack, e}) |> act!(:done) |> both_pass()
    assert "Shivan Dragon" in exiled(s, a) and "Lightning Bolt" in exiled(s, b)
    offered = offered(s)
    assert "Shivan Dragon" in offered and "Lightning Bolt" in offered
    assert asked?(s, :cast_among)
    s1 = s |> pick("Shivan Dragon")
    s1 = pick(s1, "Lightning Bolt")
    s1 = finish(s1, &Enum.find(&1.options, hd(&1.options), fn o -> o == player(b) end))
    # Both cast at once, before blockers, and the Dragon can't have attacked.
    assert s1.step == :declare_attackers and life(s1, b) == 17
    [d] = mine(s1, a, "Shivan Dragon")
    assert d.id not in s1.attackers and "Lightning Bolt" in graveyard(s1, b)
    assert life(finish_combat(s1), b) == 11

    # None cast: they stay in exile, not to be cast later.
    s2 = s |> act!(:done) |> finish()
    assert "Shivan Dragon" in exiled(s2, a) and "Lightning Bolt" in exiled(s2, b)
    dragon = in_exile(s2, a, "Shivan Dragon")
    bolt = in_exile(s2, b, "Lightning Bolt")
    assert about(s2, bolt) == []
    s2 = pass_until(s2, at(3, :main2))
    assert about(s2, dragon) == [] and about(s2, bolt) == []
  end

  test "Etali: a library that's empty, and a land" do
    {s, a, b} = table()
    {e, s} = put(s, a, "Etali, Primal Storm")
    s = to_attacks(s)
    s = State.update_player(s, a, &%{&1 | library: [], exile: []})
    {old, s} = give(s, a, "Lightning Bolt")
    s = s |> State.move(a, :hand, old, :exile) |> elem(1)
    s = s |> act!({:attack, e}) |> act!(:done) |> both_pass()
    # The opponent's Plains can't be cast, and the Bolt wasn't exiled with it.
    refute asked?(s, :cast_among)
    s = finish(s)
    assert "Plains" in exiled(s, b) and mine(s, a, "Plains") == []
    assert exiled(s, a) == ["Lightning Bolt"] and life(s, b) == 20
  end

  test "Lathril: Elves for combat damage; ten others tapped, even new ones, for 10 life each" do
    {s, a, b} = table()
    {l, s} = put(s, a, "Lathril, Blade of the Elves", counters: %{p1p1: 1})
    s1 = s |> to_attacks() |> attack([l]) |> finish_combat() |> finish()
    assert [t, _, _] = mine(s1, a, "Elf Warrior")
    assert size(s1, t.id) == {1, 1}
    {_, s9} = put_all(s, a, List.duplicate("Llanowar Elves", 9))
    refute {:activate, l, 0} in options(s9)
    {_, s10} = put(s9, a, "Llanowar Elves", summoning_sick: true)
    s10 = act!(s10, {:activate, l, 0})
    s10 = finish(s10)
    assert {life(s10, a), life(s10, b)} == {30, 10}
    assert Enum.all?(mine(s10, a, "Llanowar Elves"), & &1.tapped)
    sick = State.update_permanent(s10, l, &%{&1 | tapped: false, summoning_sick: true})
    refute {:activate, l, 0} in options(sick)
  end

  test "Krenko: a Goblin for each Goblin, himself too, as it resolves" do
    {s, a, _} = table()
    {k, s} = put(s, a, "Krenko, Mob Boss")
    {x, s} = put(s, a, "Courageous Goblin")
    s = act!(s, {:activate, k, 0})
    assert length(mine(resolve(s), a, "Goblin")) == 2
    s = s |> buried(x) |> resolve()
    [g] = mine(s, a, "Goblin")
    assert size(s, g.id) == {1, 1}
  end

  test "Zimone: up to two creatures each combat; every kind of counter doubled" do
    {s, a, b} = table()
    s = lands(s, a, "Forest", 1) |> lands(a, "Island", 1)
    {z, s} = put(s, a, "Zimone, Paradox Sculptor")
    {x, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 2, stun: 1})
    {ring, s} = put(s, a, "Sol Ring", counters: %{charge: 3})
    {y, s} = put(s, b, "Grizzly Bears")
    s = play_until(s, &(&1.step == :beginning_of_combat and &1.pending != nil))
    assert x in targets(s) and z in targets(s) and y not in targets(s) and ring not in targets(s)
    s = act!(s, permanent(x))
    # Not the same one twice.
    refute x in targets(s)
    s = s |> act!(permanent(z)) |> finish()
    assert counters(s, x, :p1p1) == 3 and counters(s, z, :p1p1) == 1
    s = act!(s, {:activate, z, 0})
    assert ring in targets(s) and y not in targets(s)
    s = s |> act!(permanent(ring)) |> act!(permanent(x)) |> pay() |> resolve()
    assert State.permanent(s, ring).counters == %{charge: 6}
    assert State.permanent(s, x).counters == %{p1p1: 6, stun: 2}
  end

  test "Kiora: two cards for two; the Scion, 8/8 and legendary, with seven in the graveyard" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 3)
    n = length(hand(s, a))
    s = enter(s, a, "Kiora, the Rising Tide")
    assert length(hand(s, a)) == n and length(graveyard(s, a)) == 2
    [k] = mine(s, a, "Kiora, the Rising Tide")
    s = s |> to_attacks() |> fill(a, 5)
    s = s |> act!({:attack, k.id}) |> act!(:done)
    no = finish(s, &no/1)
    assert mine(no, a, "Scion of the Deep") == []
    s = finish(s, &yes/1)
    [t] = mine(s, a, "Scion of the Deep")
    assert size(s, t.id) == {8, 8} and t.card.subtypes == [:octopus]
    assert t.card.supertypes == [:legendary]
  end

  test "Tinybones: the discarded card is yours to play on your turns, with any mana" do
    {s, a, b} = table()
    s = lands(s, a, "Swamp", 6)
    {tb, s} = put(s, a, "Tinybones, Bauble Burglar")
    {_, s} = CardsInZones.hand(s, b, ["Lightning Bolt"])
    s = s |> activate(tb, 0) |> finish()
    assert exiled(s, b) == ["Lightning Bolt"] and graveyard(s, b) == []
    bolt = in_exile(s, b, "Lightning Bolt")
    [way | _] = about(s, bolt)
    done = s |> act!(way) |> act!(player(b)) |> pay() |> finish()
    assert life(done, b) == 17 and graveyard(done, b) == ["Lightning Bolt"]
    # Not on the opponent's turn, nor for its owner, nor without a Tinybones.
    s2 = pass_until(s, at(2, :main1))
    assert about(s2, bolt) == []
    s2 = act!(s2, :pass)
    assert decision(s2).player == a and about(s2, bolt) == []
    gone = buried(s, tb)
    assert about(gone, bolt) == []
    # Another one later: any card with a stash counter.
    {_, again} = put(gone, a, "Tinybones, Bauble Burglar")
    assert about(again, bolt) != []
  end

  test "Tinybones: a land as the turn's land; its ability only as a sorcery" do
    {s, a, b} = table()
    s = lands(s, a, "Swamp", 4)
    {tb, s} = put(s, a, "Tinybones, Bauble Burglar")
    {_, s} = CardsInZones.hand(s, b, ["Forest"])
    s1 = s |> activate(tb, 0) |> finish()
    forest = in_exile(s1, b, "Forest")
    [way] = about(s1, forest)
    s1 = act!(s1, way)
    assert [%{owner: ^b}] = mine(s1, a, "Forest")
    refute Enum.any?(options(s1), &match?({:play_land, _}, &1))
    refute {:activate, tb, 0} in options(pass_until(s, at(1, :end)))
  end

  test "Zul Ashur: a Zombie creature card from your graveyard, this turn, at its cost; ward 2 life" do
    {s, a, b} = table()
    s = lands(s, a, "Swamp", 2) |> lands(b, "Swamp", 2)
    {z, s} = put(s, a, "Zul Ashur, Lich Lord")
    {_, s} = in_graveyard(s, a, "Grizzly Bears")
    refute {:activate, z, 0} in options(s)
    {gh, s} = in_graveyard(s, a, "Diregraf Ghoul")
    s = act!(s, {:activate, z, 0})
    s = if asked?(s, :target), do: act!(s, {:target, {:card, gh}}), else: s
    s = finish(s)
    [way] = about(s, gh)
    s1 = s |> act!(way) |> pay() |> finish()
    assert [%{tapped: true}] = mine(s1, a, "Diregraf Ghoul")
    assert Enum.count(mine(s1, a, "Swamp"), & &1.tapped) == 1
    assert s |> pass_until(at(3, :main1)) |> about(gh) == []
    {stab, s} = give(s, b, "Stab")
    s = s |> act!(:pass) |> cast(stab, [{:permanent, z}])
    assert s |> finish(&no/1) |> on_battlefield?(z)
    paid = finish(s, &yes/1)
    assert life(paid, b) == 18 and not on_battlefield?(paid, z)
  end

  test "Chandra +2: RRR, and one of three cards to play this turn" do
    {s, a, b} = table()
    {c, s} = walker(s, a, "Chandra, Flameshaper", 6)
    {_, s} = CardsInZones.library(s, a, ["Lightning Bolt", "Forest", "Shivan Dragon", "Plains"])
    s = act!(s, {:activate, c, 0})
    # It uses the stack.
    assert State.player(s, a).mana == %{} and length(s.stack) == 1
    s = both_pass(s)
    assert counters(s, c, :loyalty) == 8 and State.player(s, a).mana == %{R: 3}
    assert offered(s) == ["Forest", "Lightning Bolt", "Shivan Dragon"]
    s = s |> pick("Lightning Bolt") |> finish()
    bolt = in_exile(s, a, "Lightning Bolt")
    assert about(s, in_exile(s, a, "Forest")) == []
    s1 = s |> act!(hd(about(s, bolt))) |> act!(player(b)) |> pay() |> finish()
    assert life(s1, b) == 17 and State.player(s1, a).mana == %{R: 2}
    assert s |> pass_until(at(3, :main1)) |> about(bolt) == []
    refute {:activate, c, 1} in options(s1)
  end

  test "Chandra +1: a hasty copy, sacrificed at the next end step though Chandra's gone" do
    {s, a, _} = table()
    {c, s} = walker(s, a, "Chandra, Flameshaper", 6)
    {h, s} = put(s, a, "Helpful Hunter", counters: %{p1p1: 3})
    n = length(hand(s, a))
    s = s |> activate(c, 1, [permanent(h)]) |> finish()
    [t] = for o <- mine(s, a, "Helpful Hunter"), o.id != h, do: o
    assert size(s, t.id) == {1, 1} and has?(s, t.id, :haste) and not has?(s, h, :haste)
    assert length(hand(s, a)) == n + 1
    s = s |> buried(c) |> pass_until(at(1, :end)) |> finish()
    refute on_battlefield?(s, t.id)
    assert on_battlefield?(s, h)
  end

  test "Chandra -4: 8 damage divided, at least 1 each; an illegal target's part is lost" do
    {s, a, b} = table()
    {c, s} = walker(s, a, "Chandra, Flameshaper", 6)
    {lili, s} = walker(s, b, "Liliana, Dreadhorde General", 6)
    {x, s} = put(s, b, "Serra Angel")
    s = s |> act!({:activate, c, 2})
    refute player(b) in options(s)
    s = s |> act!(permanent(x)) |> act!(permanent(lili)) |> act!(:done)
    # One target of the two must be left with at least 1.
    assert {:divide, 7} in options(s) and {:divide, 8} not in options(s)
    s = s |> act!({:divide, 4}) |> pay()
    assert counters(s, c, :loyalty) == 2
    s1 = resolve(s)
    refute on_battlefield?(s1, x)
    assert counters(s1, lili, :loyalty) == 2
    s2 = s |> buried(x) |> resolve()
    assert counters(s2, lili, :loyalty) == 2
  end

  test "Liliana: a Zombie; a card for each creature of yours that dies, with her too" do
    {s, a, b} = table()
    s = lands(s, a, "Swamp", 5)
    {l, s} = walker(s, a, "Liliana, Dreadhorde General", 6)
    s1 = s |> activate(l, 0) |> finish()
    [z] = mine(s1, a, "Zombie")
    assert size(s1, z.id) == {2, 2} and counters(s1, l, :loyalty) == 7
    n = length(hand(s, a))
    {_, s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears", "Ornithopter"])
    {_, s} = put_all(s, b, ["Grizzly Bears"])
    s = s |> activate(l, 1) |> both_pass()
    s = finish(s)
    assert counters(s, l, :loyalty) == 2 and length(hand(s, a)) == n + 2
    assert length(for(o <- s.battlefield, :creature in o.card.types, do: o)) == 1
  end

  test "Liliana -9: one of each type kept, one permanent for several; you lose nothing" do
    {s, a, b} = table()
    {l, s} = walker(s, a, "Liliana, Dreadhorde General", 9)
    {own, s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears"])
    {[orni, _, _], s} = put_all(s, b, ["Ornithopter", "Grizzly Bears", "Sol Ring"])
    s = lands(s, b, "Forest", 3)
    {_, s} = put(s, b, "Anthem of Champions")
    s = s |> activate(l, 2) |> both_pass()
    assert decision(s).player == b
    choose = &(Enum.find(&1.options, fn o -> inspect(o) =~ "#{orni}" end) || hd(&1.options))
    s = finish(s, choose)
    refute on_battlefield?(s, l)
    left = for o <- s.battlefield, o.controller == b, do: o.card.name
    assert "Ornithopter" in left and "Anthem of Champions" in left
    assert Enum.count(left, &(&1 == "Forest")) == 1
    # The Ornithopter can be both the artifact and the creature.
    assert length(left) == 3
    assert Enum.all?(own, &on_battlefield?(s, &1))
  end
end
