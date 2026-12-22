defmodule Doppelgang.CardAuditF1CreaturesTest do
  # Foundations' creatures (first half of the set) against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{CardsInZones, State}

  defp tapped?(s, id), do: State.permanent(s, id).tapped
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp targets(s), do: for({:target, {:permanent, i}} <- options(s), do: i)
  defp sub(s, p, t), do: for(o <- s.battlefield, o.controller == p, t in o.card.subtypes, do: o)

  # Cast with plenty of land, up to the first thing asked (or done).
  defp enter(s, p, name, choose \\ &hd(&1.options)) do
    {id, s} = give(s, p, name)
    s |> cast(id) |> finish(choose)
  end

  defp to_graveyard(s),
    do: act!(s, Enum.find(options(s), &match?({:surveil, [], [_ | _]}, &1)))

  defp fill(s, p, n),
    do: Enum.reduce(1..n//1, s, fn _, s -> s |> in_graveyard(p, "Shock") |> elem(1) end)

  test "Dazzling Angel and Ajani's Pridemate: each other creature, each gain" do
    {s, a, b} = table()
    s = rich(s, a, 4)
    s = enter(s, a, "Dazzling Angel")
    assert life(s, a) == 20
    {[pride, _], s} = put_all(s, a, ["Ajani's Pridemate", "Vanguard Seraph"])
    s = enter(s, a, "Prideful Parent")
    # The Parent and its token: two gains, one surveil.
    assert life(s, a) == 22 and counters(s, pride, :p1p1) == 2
    {[x, y], s} = put_all(s, a, ["Guarded Heir", "Guarded Heir"])
    s = to_attacks(s)
    s = s |> attack([x, y]) |> play_until(&(&1.step == :end_of_combat))
    assert counters(s, pride, :p1p1) == 4
    assert life(s, b) == 18
  end

  test "Vanguard Seraph: the first gain of a turn alone, not one before it came" do
    {s, a, _} = table()
    s = s |> rich(a, 4) |> lands(a, "Plains", 6)
    s = enter(s, a, "Dazzling Angel")
    s = enter(s, a, "Helpful Hunter")
    s = s |> enter(a, "Vanguard Seraph")
    assert life(s, a) == 22
    s = enter(s, a, "Helpful Hunter")
    assert graveyard(s, a) == []
    s = pass_until(s, at(3, :main1))
    {h, s} = give(s, a, "Helpful Hunter")
    s = s |> cast(h) |> play_until(&asked?(&1, :surveil))
    s = s |> to_graveyard() |> finish()
    n = length(graveyard(s, a))
    s = enter(s, a, "Helpful Hunter", &List.last(&1.options))
    assert length(graveyard(s, a)) == n
  end

  test "Angel of Finality; Ambush Wolf: one card of any graveyard, or none" do
    {s, a, b} = table()
    s = rich(s, a, 3)
    {_, s} = in_graveyard(s, a, "Shock")
    s = fill(s, b, 3)
    {id, s1} = give(s, a, "Angel of Finality")
    s1 = s1 |> cast(id) |> both_pass() |> act!(player(b)) |> finish()
    assert graveyard(s1, b) == [] and graveyard(s1, a) == ["Shock"]
    {w, s2} = give(s, a, "Ambush Wolf")
    s2 = s2 |> cast(w) |> both_pass()
    assert length(for {:target, {:card, _}} <- options(s2), do: 1) == 4
    none = finish(s2, &no/1)
    assert length(graveyard(none, b)) == 3
    one = finish(s2, fn d -> Enum.find(d.options, &match?({:target, {:card, _}}, &1)) end)
    assert length(graveyard(one, b) ++ graveyard(one, a)) == 3
  end

  test "Affectionate Indrik: may fight as it resolves; gone, no fight" do
    {s, a, b} = table()
    s = rich(s, a, 2)
    {big, s} = put(s, b, "Serra Angel")
    {own, s} = put(s, a, "Grizzly Bears")
    {id, s} = give(s, a, "Affectionate Indrik")
    s = s |> cast(id) |> both_pass()
    refute own in targets(s)
    s = act!(s, permanent(big))
    [ind] = mine(s, a, "Affectionate Indrik")
    gone = s |> buried(ind.id) |> finish(&yes/1)
    assert damage(gone, big) == 0
    no = finish(s, &no/1)
    assert damage(no, big) == 0
    yes = finish(s, &yes/1)
    refute on_battlefield?(yes, big)
    refute on_battlefield?(yes, ind.id)
  end

  test "Strix Lookout loots; Clinquant Skymage grows with each card; Mischievous Mystic the second" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 2)

    {[strix, sky, _], s} =
      put_all(s, a, ["Strix Lookout", "Clinquant Skymage", "Mischievous Mystic"])

    n = length(hand(s, a))
    s = s |> activate(strix, 0) |> finish()
    assert length(hand(s, a)) == n and length(graveyard(s, a)) == 1 and tapped?(s, strix)
    assert counters(s, sky, :p1p1) == 1
    assert sub(s, a, :faerie) |> Enum.count(& &1.token) == 0
    s = Doppelgang.State.draw_n(s, a, 2)
    s = s |> act!(:pass) |> finish()
    assert counters(s, sky, :p1p1) == 3
    assert [f] = sub(s, a, :faerie) |> Enum.filter(& &1.token)
    assert has?(s, f.id, :flying) and size(s, f.id) == {1, 1}
  end

  test "Helpful Hunter, Prideful Parent, Wary Thespian, Infestation Sage, Dragon Trainer, Guarded Heir" do
    {s, a, _} = table()
    s = rich(s, a, 4)
    n = length(hand(s, a))
    s = enter(s, a, "Helpful Hunter")
    assert length(hand(s, a)) == n + 1
    s = enter(s, a, "Prideful Parent")
    assert [%{card: %{colours: cs}} = cat] = mine(s, a, "Cat")
    assert cs in [[:W], nil] and size(s, cat.id) == {1, 1}
    s = enter(s, a, "Dragon Trainer")
    [d] = mine(s, a, "Dragon")
    assert size(s, d.id) == {4, 4} and has?(s, d.id, :flying)
    {t, s1} = put(s, a, "Wary Thespian")
    s1 = s1 |> buried(t) |> act!(:pass) |> settle() |> to_graveyard()
    assert length(graveyard(s1, a)) == 2
    {sage, s2} = put(s, a, "Infestation Sage")
    s2 = s2 |> buried(sage) |> act!(:pass) |> finish()
    [i] = sub(s2, a, :insect)
    assert size(s2, i.id) == {1, 1} and has?(s2, i.id, :flying)
    assert Enum.sort(Doppelgang.Characteristics.colours(s2, i)) == [:B, :G]
  end

  test "Guarded Heir: two 3/3 Knights" do
    {s, a, _} = table()
    s = s |> rich(a, 2) |> enter(a, "Guarded Heir")
    assert [k, _] = for(o <- sub(s, a, :knight), do: size(s, o.id))
    assert k == {3, 3}
  end

  test "Arbiter of Woe: a creature sacrificed to cast it; everybody's part" do
    {s, a, b} = table()
    s = rich(s, a, 2)
    {id, s} = give(s, a, "Arbiter of Woe")
    refute {:cast, id} in options(s)
    {bears, s} = put(s, a, "Grizzly Bears")
    {n, m} = {length(hand(s, a)), length(hand(s, b))}
    s = act!(s, {:cast, id})
    s = if asked?(s, :pay), do: pay(s), else: finish_cast(s)
    refute on_battlefield?(s, bears)
    s = finish(s)
    assert {length(hand(s, a)), length(hand(s, b))} == {n, m - 1}
    assert {life(s, a), life(s, b)} == {22, 18}
  end

  defp finish_cast(s) do
    if s.pending != nil, do: s |> act!(hd(options(s))) |> finish_cast(), else: s
  end

  test "Abyssal Harvester: a card put there this turn; the copy a Nightmare, the only token of them" do
    {s, a, b} = table()
    {harv, s} = put(s, a, "Abyssal Harvester")
    {_, s} = in_graveyard(s, b, "Serra Angel")
    refute {:activate, harv, 0} in options(s)
    {hydra, s} = put(s, b, "Mossborn Hydra", counters: %{p1p1: 5})
    s = s |> buried(hydra) |> act!({:activate, harv, 0})
    # The one that was there before isn't offered.
    s = if asked?(s, :target), do: act!(s, hd(options(s))), else: s
    s = finish(s)
    assert "Mossborn Hydra" in exiled(s, b) and graveyard(s, b) == ["Serra Angel"]
    [t] = mine(s, a, "Mossborn Hydra")
    assert t.token and Enum.sort(t.card.subtypes) == [:elemental, :hydra, :nightmare]
    assert size(s, t.id) == {1, 1}
    # Another turn, another: the first is exiled; a nontoken Nightmare stays.
    {fiend, s} = put(s, a, "Fiend Artisan")
    {t2, s} = put(s, b, "Dazzling Angel")
    s = play_until(s, at(3, :main1))
    s = s |> buried(t2) |> act!({:activate, harv, 0})
    s = if asked?(s, :target), do: act!(s, hd(options(s))), else: s
    s = finish(s)
    refute on_battlefield?(s, t.id)
    assert on_battlefield?(s, fiend)
    assert [%{token: true}] = mine(s, a, "Dazzling Angel")
  end

  test "Sower of Chaos: can't block this turn, a block already made stays" do
    {s, a, b} = table()
    s = lands(s, a, "Mountain", 3)
    {[sow, x], s} = put_all(s, a, ["Sower of Chaos", "Grizzly Bears"])
    {y, s} = put(s, b, "Grizzly Bears")
    s = to_attacks(s)
    s = s |> act!({:attack, x}) |> act!(:done)
    s1 = s |> activate(sow, 0, [permanent(y)]) |> finish()
    s1 = pass_until(s1, &(&1.pending != nil or &1.step != :declare_attackers))
    assert s1.pending == nil or {:block, y, x} not in options(s1)
    s2 = s |> pass_until(&(&1.pending != nil)) |> block([{y, x}])
    s2 = s2 |> activate(sow, 0, [permanent(y)]) |> resolve() |> finish_combat()
    assert life(s2, b) == 20
    refute on_battlefield?(s2, y)
  end

  test "Armasaur Guide: three or more attackers, whoever they are" do
    {s, a, _} = table()

    {[g, x, y, z], s} =
      put_all(s, a, ["Armasaur Guide", "Grizzly Bears", "Grizzly Bears", "Grizzly Bears"])

    s = to_attacks(s)
    two = Enum.reduce([x, y], s, &act!(&2, {:attack, &1})) |> act!(:done)
    assert two.stack == [] and not asked?(two, :target)
    three = Enum.reduce([x, y, z], s, &act!(&2, {:attack, &1})) |> act!(:done)
    assert Enum.sort(targets(three)) == Enum.sort([g, x, y, z])
    three = three |> act!(permanent(g)) |> buried(x) |> resolve()
    assert counters(three, g, :p1p1) == 1
  end

  test "Mischievous Pup: up to one other permanent of yours, to its owner's hand" do
    {s, a, b} = table()
    s = lands(s, a, "Plains", 3)
    {x, s} = put(s, a, "Grizzly Bears", owner: b)
    {y, s} = put(s, b, "Grizzly Bears")
    {id, s} = give(s, a, "Mischievous Pup")
    s = s |> cast(id) |> both_pass()
    [pup] = mine(s, a, "Mischievous Pup")
    assert x in targets(s) and y not in targets(s) and pup.id not in targets(s)
    s1 = s |> act!(permanent(x)) |> finish()
    assert "Grizzly Bears" in hand(s1, b)
    assert s |> finish(&no/1) |> on_battlefield?(x)
  end

  test "Firespitter Whelp and Firebrand Archer: before the spell, countered or not" do
    {s, a, b} = table()
    s = rich(s, a, 5)
    {_, s} = put(s, a, "Firespitter Whelp")
    # A Dragon spell counts, another creature spell doesn't.
    s = enter(s, a, "Shivan Dragon")
    assert life(s, b) == 19
    s = enter(s, a, "Grizzly Bears")
    assert life(s, b) == 19
    {_, s} = put(s, a, "Firebrand Archer")
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(bolt, [{:player, b}]) |> act!({:trigger_first, 1})
    s = s |> both_pass() |> both_pass()
    assert life(s, b) == 17
    assert life(finish(s), b) == 14
    s = s |> finish() |> enter(a, "Sol Ring")
    assert life(s, b) == 12
    s = enter(s, a, "Firespitter Whelp")
    assert life(s, b) == 11
  end

  test "Shivan Dragon, Sire of Seven Deaths: firebreathing; ward of 7 life" do
    {s, a, b} = table()
    s = lands(s, a, "Mountain", 3) |> lands(b, "Swamp", 3)
    {drag, s} = put(s, a, "Shivan Dragon")
    s = s |> activate(drag, 0) |> activate(drag, 0) |> resolve()
    assert size(s, drag) == {7, 5}
    {sire, s} = put(s, a, "Sire of Seven Deaths")

    for k <- [:reach, :first_strike, :vigilance, :menace, :trample, :lifelink],
        do: assert(has?(s, sire, k))

    {hd_, s} = give(s, b, "Hero's Downfall")
    s = s |> act!(:pass) |> cast(hd_, [{:permanent, sire}])
    paid = finish(s, &yes/1)
    assert life(paid, b) == 13
    refute on_battlefield?(paid, sire)
    not_paid = finish(s, &no/1)
    assert life(not_paid, b) == 20 and on_battlefield?(not_paid, sire)
    poor = State.update_player(s, b, &%{&1 | life: 6}) |> finish(&yes/1)
    assert life(poor, b) == 6 and on_battlefield?(poor, sire)
    exact = State.update_player(s, b, &%{&1 | life: 7}) |> act!(:pass) |> act!(:pass)
    exact = act!(exact, yes(decision(exact)))
    assert life(exact, b) == 0 and exact.result != nil
  end

  test "Mossborn Hydra: enters 1/1 and doubles for each land, however it comes" do
    {s, a, _} = table()
    s = rich(s, a, 2)
    s = enter(s, a, "Mossborn Hydra")
    [h] = mine(s, a, "Mossborn Hydra")
    assert size(s, h.id) == {1, 1}
    {f, s} = give(s, a, "Forest")
    s = s |> act!({:play_land, f}) |> finish()
    assert size(s, h.id) == {2, 2}
    {hart, s} = put(s, a, "Burnished Hart")
    s = s |> activate(hart, 0) |> finish()
    assert size(s, h.id) in [{4, 4}, {8, 8}]
  end

  test "Bloom Tender: a mana of each colour among your permanents, once each; none of colourless" do
    {s, a, b} = table()
    {t, s} = put(s, a, "Bloom Tender")
    {_, s} = put_all(s, a, ["Llanowar Elves", "Sol Ring", "Plains", "Anthem of Champions"])
    {_, s} = put(s, b, "Shivan Dragon")
    s = act!(s, {:activate, t, 0})
    assert State.player(s, a).mana == %{G: 1, W: 1}
    assert s.stack == []
  end

  test "Elvish Archdruid: other Elves; {G} for each, itself too" do
    {s, a, b} = table()
    {[d, e, x], s} = put_all(s, a, ["Elvish Archdruid", "Llanowar Elves", "Grizzly Bears"])
    {f, s} = put(s, b, "Llanowar Elves")
    assert for(i <- [d, e, x, f], do: size(s, i)) == [{2, 2}, {2, 2}, {2, 2}, {1, 1}]
    s = act!(s, {:activate, d, 0})
    assert State.player(s, a).mana == %{G: 2} and s.stack == []
  end

  test "Beast-Kin Ranger, Elfsworn Giant and Dwynen's Elite" do
    {s, a, b} = table()
    s = rich(s, a, 4)
    # No other Elf: nothing even triggers.
    alone = enter(s, a, "Dwynen's Elite")
    assert mine(alone, a, "Elf Warrior") == []
    {[r, _], s} = put_all(s, a, ["Beast-Kin Ranger", "Elfsworn Giant"])
    {f, s1} = give(s, a, "Forest")
    s1 = s1 |> act!({:play_land, f}) |> finish()
    assert [_] = mine(s1, a, "Elf Warrior")
    assert size(s1, r) == {4, 3}
    {id, s} = give(s, a, "Dwynen's Elite")
    s = s |> cast(id) |> both_pass()
    # The Ranger, the other Elf, gone before it resolves.
    assert s |> buried(r) |> finish() |> mine(a, "Elf Warrior") == []
    s = finish(s)
    assert [_] = mine(s, a, "Elf Warrior")
    assert size(s, r) == {5, 3}
    _ = b
  end

  test "Courageous Goblin and Ruby: a creature with power 4 as they attack, not later" do
    for {name, up} <- [{"Courageous Goblin", {3, 2}}, {"Ruby, Daring Tracker", {3, 4}}] do
      {s, a, _} = table()
      {x, s} = put(s, a, name)
      base = size(s, x)
      weak = s |> to_attacks() |> attack([x])
      assert size(weak, x) == base
      {big, s} = put(s, a, "Shivan Dragon")
      s = s |> to_attacks() |> act!({:attack, x}) |> act!(:done)
      s = s |> buried(big) |> finish()
      assert size(s, x) == up
      if name == "Courageous Goblin", do: assert(has?(s, x, :menace))
    end
  end

  test "Cat Collector: a Food; a Cat for the first gain in each of your turns only" do
    {s, a, b} = table()
    s = rich(s, a, 4) |> lands(b, "Swamp", 1)
    s = enter(s, a, "Cat Collector")
    [food] = mine(s, a, "Food")
    {_, s} = put(s, a, "Dazzling Angel")
    s = s |> activate(food.id, 0) |> finish()
    # The Cat makes the Angel gain, the second gain of the turn.
    assert life(s, a) == 24 and length(mine(s, a, "Cat")) == 1
    s = play_until(s, at(2, :main1))
    s = act!(s, :pass)
    {pup, s} = give(s, a, "Mischievous Pup")
    s = s |> lands(a, "Plains", 3) |> cast(pup) |> finish(&no/1)
    assert life(s, a) == 25 and length(mine(s, a, "Cat")) == 1
  end

  test "Squad Rallier: a creature of power 2 or less among four, or none; the rest at the bottom" do
    {s, a, _} = table()
    s = lands(s, a, "Plains", 3)
    {x, s} = put(s, a, "Squad Rallier")
    names = ["Shock", "Serra Angel", "Grizzly Bears", "Mossborn Hydra", "Plains", "Plains"]
    {_, s} = CardsInZones.library(s, a, names)
    s = s |> activate(x, 0) |> both_pass()
    assert Enum.count(options(s), &(&1 not in [:none, :decline, {:take, []}])) == 2
    n = length(hand(s, a))
    s1 = act!(s, Enum.find(options(s), &match?({:take, [_]}, &1)))
    assert length(hand(s1, a)) == n + 1
    lib = for o <- State.player(s1, a).library, do: o.card.name
    assert length(lib) == 5 and Enum.take(lib, 2) == ["Plains", "Plains"]
  end

  test "Swiftblade Vindicator: tramples over what its first strike killed" do
    {s, a, b} = table()
    {v, s} = put(s, a, "Swiftblade Vindicator", counters: %{p1p1: 1})
    {y, s} = put(s, b, "Grizzly Bears")
    s = s |> to_attacks() |> attack([v]) |> block([{y, v}]) |> finish_combat()
    refute on_battlefield?(s, y)
    assert life(s, b) == 18 and on_battlefield?(s, v) and not tapped?(s, v)
  end

  test "Drake Hatcher: as many incubation counters as damage; three for a Drake" do
    {s, a, b} = table()
    s = lands(s, a, "Mountain", 3)
    {h, s} = put(s, a, "Drake Hatcher", counters: %{incubation: 2})
    refute {:activate, h, 0} in options(s)
    s = to_attacks(s)
    {bolt, s} = give(s, a, "Lightning Bolt")
    {bolt2, s} = give(s, a, "Lightning Bolt")
    s = s |> act!({:attack, h}) |> act!(:done)
    s = s |> cast(bolt, [{:player, b}]) |> finish()
    s = s |> cast(bolt2, [{:player, b}]) |> finish()
    s = s |> finish_combat() |> finish()
    assert life(s, b) == 20 - 6 - 3 and counters(s, h, :incubation) == 5
    s = s |> act!({:activate, h, 0}) |> finish()
    [d] = mine(s, a, "Drake")
    assert size(s, d.id) == {2, 2} and has?(s, d.id, :flying)
    refute {:activate, h, 0} in options(s)
  end

  test "Micromancer: an instant or sorcery with mana value 1, X as 0; or not" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 4)
    names = ["Shock", "Fireball", "Llanowar Elves", "Counterspell", "Stab", "Plains"]
    names = Enum.filter(names, &(&1 in Doppelgang.Card.known()))
    {_, s} = CardsInZones.library(s, a, names)
    {id, s} = give(s, a, "Micromancer")
    s = s |> cast(id) |> both_pass() |> both_pass()
    s = act!(s, yes(decision(s)))
    assert Enum.sort(offered(s)) == Enum.filter(["Fireball", "Shock", "Stab"], &(&1 in names))
    assert "Stab" in (s |> pick("Stab") |> hand(a))
  end

  test "Cackling Prowler: only if a creature died, before the end step; ward {2}" do
    {s, a, b} = table()
    s = lands(s, b, "Mountain", 1)
    {p, s} = put(s, a, "Cackling Prowler")
    {x, s} = put(s, b, "Grizzly Bears")
    late = s |> pass_until(at(1, :end)) |> buried(x) |> pass_until(at(2, :upkeep))
    assert counters(late, p, :p1p1) == 0
    s = s |> buried(x) |> pass_until(at(1, :end)) |> finish()
    assert counters(s, p, :p1p1) == 1
    {bolt, s} = give(s, b, "Lightning Bolt")
    s = s |> act!(:pass) |> cast(bolt, [{:permanent, p}]) |> finish(&yes/1)
    assert damage(s, p) == 0 and graveyard(s, b) |> Enum.member?("Lightning Bolt")
  end

  test "Grappling Kraken: taps and stuns, tapped ones too; it stays down a turn" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Grappling Kraken")
    {x, s} = put(s, b, "Grizzly Bears", tapped: true)
    {f, s} = give(s, a, "Forest")
    s = s |> act!({:play_land, f}) |> finish()
    assert counters(s, x, :stun) == 1
    s = pass_until(s, at(2, :main1))
    assert tapped?(s, x) and counters(s, x, :stun) == 0
    refute s |> pass_until(at(4, :main1)) |> tapped?(x)
  end

  test "Ashroot Animist: X its power as it resolves, or as it last was" do
    {s, a, _} = table()
    s = lands(s, a, "Forest", 1)
    {ash, s} = put(s, a, "Ashroot Animist")
    {x, s} = put(s, a, "Grizzly Bears")
    s = to_attacks(s)
    {gg, s} = give(s, a, "Giant Growth")
    s = s |> act!({:attack, ash}) |> act!(:done)
    s = if asked?(s, :target), do: act!(s, permanent(x)), else: s
    s = s |> cast(gg, [{:permanent, ash}]) |> both_pass()
    grown = finish(s)
    assert size(grown, x) == {9, 9} and has?(grown, x, :trample)
    dead = s |> buried(ash) |> finish()
    assert size(dead, x) == {9, 9}
  end

  test "Fiend Artisan: your graveyard's creature cards; X or less, onto the battlefield" do
    {s, a, _} = table()
    s = lands(s, a, "Forest", 3)
    {[art, x], s} = put_all(s, a, ["Fiend Artisan", "Grizzly Bears"])
    {_, s} = in_graveyard(s, a, "Shock")
    assert size(s, art) == {1, 1}
    names = ["Llanowar Elves", "Dazzling Angel", "Bloom Tender", "Shock"]
    {_, s} = CardsInZones.library(s, a, names)
    s = s |> act!({:activate, art, 0}) |> act!({:x, 2})
    s = finish_cast(s)
    refute on_battlefield?(s, x)
    assert size(s, art) == {2, 2} and tapped?(s, art)
    s = both_pass(s)
    assert offered(s) == ["Bloom Tender", "Llanowar Elves"]
    s = pick(s, "Bloom Tender")
    assert [_] = mine(s, a, "Bloom Tender")
    # Not without another creature, nor at instant speed.
    {s, a, _} = table()
    s = lands(s, a, "Forest", 3)
    {art, s} = put(s, a, "Fiend Artisan")
    refute {:activate, art, 0} in options(s)
    {_, s} = put(s, a, "Grizzly Bears")
    assert {:activate, art, 0} in options(s)
    s = pass_until(s, at(1, :end))
    refute {:activate, art, 0} in options(s)
  end

  test "Cephalid Inkmage: surveil 3; unblockable with seven cards" do
    {s, a, b} = table()
    s = lands(s, a, "Island", 3)
    {id, s} = give(s, a, "Cephalid Inkmage")
    s1 = s |> cast(id) |> both_pass() |> both_pass()
    assert Enum.any?(options(s1), &match?({:surveil, [], [_, _, _]}, &1))
    {x, s} = put(s, a, "Cephalid Inkmage")
    {y, s} = put(s, b, "Grizzly Bears")
    six = s |> to_attacks() |> fill(a, 6 - discarded(s, a)) |> attack([x])
    assert {:block, y, x} in options(six)
    seven = s |> to_attacks() |> fill(a, 7 - discarded(s, a)) |> attack([x])
    assert seven.pending == nil or {:block, y, x} not in options(seven)
    later = six |> block([{y, x}]) |> fill(a, 3) |> finish_combat()
    assert life(later, b) == 20
  end

  defp discarded(s, p), do: s |> to_attacks() |> graveyard(p) |> length()

  test "Strongbox Raider: only having attacked; one of the two, through your next turn" do
    {s, a, _} = table()
    s = lands(s, a, "Mountain", 5)
    {x, s} = put(s, a, "Grizzly Bears")
    assert s |> enter(a, "Strongbox Raider") |> exiled(a) == []
    s = s |> to_attacks() |> attack([x]) |> pass_until(at(3, :main2))
    {_, s} = on_top(s, a, "Shock")
    {_, s} = on_top(s, a, "Forest")
    {id, s} = give(s, a, "Strongbox Raider")
    s = s |> cast(id) |> both_pass() |> both_pass()
    assert exiled(s, a) |> Enum.sort() == ["Forest", "Shock"]
    s = s |> pick("Shock") |> finish()
    shock = Enum.find(State.player(s, a).exile, &(&1.card.name == "Shock")).id
    forest = Enum.find(State.player(s, a).exile, &(&1.card.name == "Forest")).id
    assert Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == shock))
    refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == forest))
    s5 = play_until(s, at(5, :main1))
    assert Enum.any?(options(s5), &(is_tuple(&1) and elem(&1, 1) == shock))
    s7 = play_until(s5, at(7, :main1))
    refute Enum.any?(options(s7), &(is_tuple(&1) and elem(&1, 1) == shock))
  end

  test "Hare Apparent: a Rabbit for each other one of yours, counted as it resolves" do
    {s, a, b} = table()
    s = rich(s, a, 2)
    {[x, _], s} = put_all(s, a, ["Hare Apparent", "Hare Apparent"])
    {_, s} = put(s, b, "Hare Apparent")
    {id, s} = give(s, a, "Hare Apparent")
    s = s |> cast(id) |> both_pass()
    [_, _, new] = mine(s, a, "Hare Apparent")
    assert length(mine(finish(s), a, "Rabbit")) == 2
    assert s |> buried(x) |> finish() |> mine(a, "Rabbit") |> length() == 1
    assert s |> buried(new.id) |> finish() |> mine(a, "Rabbit") |> length() == 2
  end

  test "Lightshell Duo and Gutless Plunderer: surveil 2; one of three kept on top" do
    {s, a, b} = table()
    s = rich(s, a, 3)
    {d, s1} = give(s, a, "Lightshell Duo")
    s1 = s1 |> cast(d) |> both_pass() |> both_pass()
    s1 = act!(s1, Enum.find(options(s1), &match?({:surveil, [], [_, _]}, &1)))
    assert length(graveyard(s1, a)) == 2
    {shock, s1} = give(s1, a, "Shock")
    s1 = s1 |> cast(shock, [{:player, b}]) |> both_pass()
    [duo] = mine(s1, a, "Lightshell Duo")
    assert size(s1, duo.id) == {4, 5}

    {x, s} = put(s, a, "Grizzly Bears")
    s = s |> to_attacks() |> attack([x]) |> pass_until(at(3, :main2))
    {_, s} = CardsInZones.library(s, a, ["Forest", "Shock"])
    {g, s} = give(s, a, "Gutless Plunderer")
    s = s |> cast(g) |> both_pass() |> both_pass()
    s = act!(s, Enum.find(options(s), &match?({:take, [_]}, &1)))
    assert length(State.player(s, a).library) == 1 and length(graveyard(s, a)) == 1
  end

  test "Sphinx of Forgotten Lore: flashback at the card's cost until end of turn, then exiled" do
    {s, a, b} = table()
    s = lands(s, a, "Mountain", 1)
    {x, s} = put(s, a, "Sphinx of Forgotten Lore")
    {_, s} = in_graveyard(s, a, "Grizzly Bears")
    {_, s} = in_graveyard(s, b, "Shock")
    {bolt, s} = in_graveyard(s, a, "Lightning Bolt")
    s = s |> to_attacks() |> act!({:attack, x}) |> act!(:done)
    if asked?(s, :target), do: assert(options(s) == [{:target, {:card, bolt}}])
    s = finish(s)
    way = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == bolt))
    done = s |> act!(way) |> act!(player(b)) |> pay() |> resolve()
    assert life(done, b) == 17 and exiled(done, a) == ["Lightning Bolt"]
    s = pass_until(s, at(4, :main1))
    s = act!(s, :pass)
    refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == bolt))
  end

  test "Spinner of Souls: another nontoken creature; the first creature card to hand" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Spinner of Souls")
    {x, s} = put(s, a, "Grizzly Bears")
    {theirs, s} = put(s, b, "Grizzly Bears")
    {tok, s} = put(s, a, "Grizzly Bears", token: true)
    names = ["Shock", "Plains", "Serra Angel", "Ornithopter"]
    {_, s} = CardsInZones.library(s, a, names)
    assert (s |> buried(theirs) |> act!(:pass)).stack == []
    assert (s |> buried(tok) |> act!(:pass)).stack == []
    s = s |> buried(x) |> act!(:pass)
    yes = finish(s, &yes/1)
    assert "Serra Angel" in hand(yes, a)
    assert [%{card: %{name: "Ornithopter"}}, _, _] = State.player(yes, a).library
    no = finish(s, &no/1)
    assert length(State.player(no, a).library) == 4
  end

  test "Tragic Banshee: -1/-1, or -13/-13 if a creature died, counted as it resolves" do
    {s, a, b} = table()
    s = lands(s, a, "Swamp", 5)
    {big, s} = put(s, b, "Shivan Dragon")
    {own, s} = put(s, a, "Grizzly Bears")
    {id, s} = give(s, a, "Tragic Banshee")
    s = s |> cast(id) |> both_pass()
    s = if asked?(s, :target), do: act!(s, permanent(big)), else: s
    assert s |> finish() |> size(big) == {4, 4}
    refute s |> buried(own) |> finish() |> on_battlefield?(big)
  end

  test "Vampire Gourmand: may sacrifice another creature: a card, and it can't be blocked" do
    {s, a, b} = table()
    {[g, x], s} = put_all(s, a, ["Vampire Gourmand", "Grizzly Bears"])
    {y, s} = put(s, b, "Grizzly Bears")
    s = s |> to_attacks() |> act!({:attack, g}) |> act!(:done)
    n = length(hand(s, a))
    no = finish(s, &no/1)
    assert on_battlefield?(no, x) and length(hand(no, a)) == n
    s = finish(s, &yes/1)
    refute on_battlefield?(s, x)
    assert length(hand(s, a)) == n + 1
    s = pass_until(s, &(&1.pending != nil or &1.step != :declare_attackers))
    assert s.pending == nil or {:block, y, g} not in options(s)
  end

  test "Bloodthirsty Conqueror: as much as the opponent loses, by damage or by paying" do
    {s, a, b} = table()
    s = lands(s, a, "Mountain", 1) |> lands(b, "Swamp", 1)
    {_, s} = put_all(s, a, ["Bloodthirsty Conqueror", "Sire of Seven Deaths"])
    {bolt, s} = give(s, a, "Lightning Bolt")
    s1 = s |> cast(bolt, [{:player, b}]) |> finish()
    assert {life(s1, a), life(s1, b)} == {23, 17}
    s2 = s |> cast(bolt, [{:player, a}]) |> finish()
    assert {life(s2, a), life(s2, b)} == {17, 20}
    [sire] = mine(s, a, "Sire of Seven Deaths")
    {stab, s} = give(s, b, "Stab")
    s3 = s |> act!(:pass) |> cast(stab, [{:permanent, sire.id}]) |> finish(&yes/1)
    assert {life(s3, a), life(s3, b)} == {27, 13}
  end

  test "Stromkirk Bloodthief: an opponent lost life this turn, though they gained more" do
    {s, a, b} = table()
    s = lands(s, a, "Mountain", 1)
    {[v, w, x], s} = put_all(s, a, ["Stromkirk Bloodthief", "Vampire Gourmand", "Grizzly Bears"])
    idle = pass_until(s, at(2, :upkeep))
    assert counters(idle, v, :p1p1) == 0
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(bolt, [{:player, b}]) |> finish()
    s = play_until(s, &(&1.step == :end and &1.pending != nil))
    assert Enum.sort(targets(s)) == Enum.sort([v, w]) and x not in targets(s)
    s = s |> act!(permanent(w)) |> finish()
    assert counters(s, w, :p1p1) == 1
  end

  test "Sanguine Syphoner, Crypt Feaster, Diregraf Ghoul, Brazen Scourge, Aegis Turtle" do
    {s, a, b} = table()
    s = lands(s, a, "Swamp", 1)
    s = enter(s, a, "Diregraf Ghoul")
    [g] = mine(s, a, "Diregraf Ghoul")
    assert g.tapped
    {[sy, cf], s} = put_all(s, a, ["Sanguine Syphoner", "Crypt Feaster"])
    s = to_attacks(s)
    go = fn s -> [sy, cf] |> Enum.reduce(s, &act!(&2, {:attack, &1})) |> act!(:done) end
    s1 = s |> fill(a, 6) |> go.() |> finish()
    assert {life(s1, a), life(s1, b)} == {21, 19} and size(s1, cf) == {3, 4}
    s2 = s |> fill(a, 7) |> go.()
    assert s2 |> finish() |> size(cf) == {5, 4}
    # Fewer than seven as it resolves: nothing.
    s3 = State.update_player(s2, a, &%{&1 | graveyard: tl(&1.graveyard)})
    assert s3 |> finish() |> size(cf) == {3, 4}
    {s, a, _} = table()
    {br, s} = put(s, a, "Brazen Scourge", summoning_sick: true)
    {tu, s} = put(s, a, "Aegis Turtle", summoning_sick: true)
    s = pass_until(s, &(&1.step == :declare_attackers))
    assert {:attack, br} in options(s) and {:attack, tu} not in options(s)
    assert size(s, tu) == {0, 5}
  end
end
