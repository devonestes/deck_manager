defmodule Doppelgang.CardAuditF2Creatures2Test do
  # More of Foundations' creatures, held against their official text.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  import Doppelgang.CardAudit,
    only: [buried: 2, permanent: 1, player: 1, both_pass: 1, play_until: 2]

  alias Doppelgang.{Characteristics, State}

  defp enter(s, p, name) do
    s = rich(s, p)
    {card, s} = give(s, p, name)
    s |> cast(card) |> both_pass()
  end

  # Cast it to see what it may target.
  defp hd_target(s, scatter, card) do
    s |> cast(card) |> act!(:pass) |> act!({:cast, scatter}) |> options() |> hd()
  end

  defp subtypes(s, id), do: Characteristics.subtypes(s, State.permanent(s, id))

  test "Homunculus Horde: the second card of each turn, a copy; gone in response, still a copy" do
    {s, first, second} = table()
    {_, s} = put(s, first, "Homunculus Horde", counters: %{p1p1: 1}, tapped: true)
    s = rich(s, first)

    draw = fn s ->
      {c, s} = give(s, first, "Think Twice")
      s |> cast(c) |> both_pass()
    end

    # Turn 1's draw step is skipped: this is the first card.
    s = draw.(s)
    assert s.stack == []
    s = draw.(s)
    assert length(s.stack) == 1
    [h] = mine(s, first, "Homunculus Horde")
    gone = s |> buried(h.id) |> both_pass()
    assert [%{token: true, tapped: false}] = mine(gone, first, "Homunculus Horde")
    s = both_pass(s)
    [_, t] = mine(s, first, "Homunculus Horde")
    assert size(s, t.id) == {2, 2}
    s = draw.(s)
    assert s.stack == []
    # Each turn, the opponent's too, and now both trigger.
    s = pass_until(s, at(2, :main1)) |> rich(first) |> act!(:pass) |> draw.()
    s = s |> pass_until(&(&1.turn > 2 or &1.priority == first))
    assert s.turn == 2
    s = s |> draw.() |> finish()
    assert length(mine(s, first, "Homunculus Horde")) == 4
    assert second
  end

  test "Erudite Wizard: the second card of the turn, also if it came after the first" do
    {s, first, _} = table()
    s = lands(s, first, "Island", 3)
    {sailor, s} = put(s, first, "Spectral Sailor")
    s = pass_until(s, at(3, :main1)) |> lands(first, "Island", 3)
    {wizard, s} = put(s, first, "Erudite Wizard")
    s = s |> activate(sailor, 0) |> finish()
    assert counters(s, wizard, :p1p1) == 1
  end

  test "Mild-Mannered Librarian: a Werewolf and nothing else, once" do
    {s, first, _} = table()
    {lib, s} = put(s, first, "Mild-Mannered Librarian")
    s = lands(s, first, "Forest", 8)
    n = length(hand(s, first))
    s = s |> activate(lib, 0) |> resolve()
    assert subtypes(s, lib) == [:werewolf]
    assert size(s, lib) == {3, 3}
    assert length(hand(s, first)) == n + 1
    refute {:activate, lib, 0} in options(s)
    s = pass_until(s, at(3, :main1))
    assert subtypes(s, lib) == [:werewolf]
    refute {:activate, lib, 0} in options(s)
  end

  test "Battlesong Berserker and Dauntless Veteran" do
    {s, first, second} = start()
    {bers, s} = put(s, first, "Battlesong Berserker")
    {vet, s} = put(s, first, "Dauntless Veteran")
    {bears, s} = put(s, first, "Grizzly Bears")
    {wall, s} = put(s, second, "Rune-Sealed Wall")
    s = to_attacks(s)
    s = s |> act!({:attack, vet}) |> act!({:attack, bears}) |> act!(:done)
    s = finish(s, fn d -> Enum.find(d.options, hd(d.options), &(&1 == permanent(bears))) end)
    assert has?(s, bears, :menace)
    assert Enum.map([bers, vet, bears], &size(s, &1)) == [{4, 5}, {3, 3}, {4, 3}]
    s = pass_until(s, &(&1.step == :declare_blockers))

    refute {:block, wall, bears} in options(s) and
             :done in options(act!(s, {:block, wall, bears}))

    s = pass_until(s, at(4, :main1))
    assert size(s, bears) == {2, 2}
  end

  test "Infernal Vessel: a Demon with two counters under its owner's control, once" do
    {s, first, second} = table()
    {v, s} = put(s, first, "Infernal Vessel")
    s = State.update_permanent(s, v, &%{&1 | owner: second})
    s = s |> buried(v) |> act!(:pass) |> finish()
    [v] = mine(s, second, "Infernal Vessel")
    assert size(s, v.id) == {4, 3}
    assert Enum.sort(subtypes(s, v.id)) == [:cleric, :demon, :human]
    s = pass_until(s, at(2, :main1))
    assert :demon in subtypes(s, v.id)
    s = s |> buried(v.id) |> act!(:pass)
    assert s.stack == []
    assert "Infernal Vessel" in graveyard(s, second)
  end

  test "Valkyrie's Call: nontoken non-Angels of yours, back to their owner, once each" do
    {s, first, second} = table()
    {_, s} = put(s, first, "Valkyrie's Call")
    {bears, s} = put(s, first, "Grizzly Bears")
    {theirs, s} = put(s, first, "Healer's Hawk")
    s = State.update_permanent(s, theirs, &%{&1 | owner: second})
    {opp, s} = put(s, second, "Grizzly Bears")
    s = s |> buried(bears) |> buried(theirs) |> buried(opp) |> act!(:pass) |> finish()
    [b] = mine(s, first, "Grizzly Bears")
    assert size(s, b.id) == {3, 3}
    assert has?(s, b.id, :flying)
    assert Enum.sort(subtypes(s, b.id)) == [:angel, :bear]
    assert [_] = mine(s, second, "Healer's Hawk")
    assert mine(s, second, "Grizzly Bears") == []
    {valk, s} = put(s, first, "Youthful Valkyrie")
    s = s |> buried(b.id) |> act!(:pass) |> finish()
    assert mine(s, first, "Grizzly Bears") == []
    # 611.2e: "It is an Angel" as it enters, so another Angel has entered.
    {hawk, s} = put(s, first, "Healer's Hawk")
    s = s |> buried(hawk) |> act!(:pass) |> finish()
    assert [_] = mine(s, first, "Healer's Hawk")
    assert counters(s, valk, :p1p1) == 1
  end

  test "Day of Judgment with Valkyrie's Call out: each comes back" do
    {s, first, second} = table()
    {_, s} = put(s, first, "Valkyrie's Call")
    {_, s} = put(s, first, "Grizzly Bears")
    {_, s} = put(s, first, "Healer's Hawk")
    {_, s} = put(s, second, "Grizzly Bears")
    s = s |> enter(first, "Day of Judgment") |> finish()
    assert length(mine(s, first, "Grizzly Bears") ++ mine(s, first, "Healer's Hawk")) == 2
    assert mine(s, second, "Grizzly Bears") == []
  end

  test "Wildwood Scourge: X counters; one for others' counters, as they enter too; not Hydras" do
    {s, first, _} = start()
    s = pass_until(s, at(3, :main1)) |> lands(first, "Forest", 3)
    {card, s} = give(s, first, "Wildwood Scourge")
    s = s |> act!({:cast, card})
    s = if {:x, 2} in options(s), do: act!(s, {:x, 2}), else: act!(s, Enum.at(options(s), 2))
    s = s |> pay() |> resolve()
    [h] = mine(s, first, "Wildwood Scourge")
    assert size(s, h.id) == {2, 2}
    s = enter(s, first, "Felidar Savior")
    s = act!(s, permanent(h.id)) |> finish()
    assert size(s, h.id) == {3, 3}
    {bears, s} = put(s, first, "Grizzly Bears")
    s = lands(s, first, "Plains", 1)
    {flight, s} = give(s, first, "Fleeting Flight")
    s = s |> cast_choosing(flight, [permanent(bears)]) |> finish()
    assert size(s, h.id) == {4, 4}
  end

  test "Wildwood Scourge sees Goblin Boarders enter with a counter" do
    {s, first, _} = start()
    {h, s} = put(s, first, "Wildwood Scourge", counters: %{p1p1: 1})
    {bears, s} = put(s, first, "Grizzly Bears")
    s = to_attacks(s) |> act!({:attack, bears}) |> act!(:done) |> pass_until(at(3, :main2))
    s = s |> enter(first, "Goblin Boarders") |> finish()
    assert counters(s, h, :p1p1) == 2
  end

  test "Nessian Hornbeetle: another with power 4, at combat and as it resolves" do
    {s, first, _} = table()
    {beetle, s} = put(s, first, "Nessian Hornbeetle", counters: %{p1p1: 3})
    none = pass_until(s, &(&1.step not in [:main1]))
    assert none.stack == []
    {dog, s} = put(s, first, "Slumbering Cerberus")
    s = pass_until(s, at(1, :beginning_of_combat))
    assert length(s.stack) == 1
    assert s |> buried(dog) |> both_pass() |> counters(beetle, :p1p1) == 3
    assert s |> both_pass() |> counters(beetle, :p1p1) == 4
  end

  test "Spitfire Lagac: any land of yours entering" do
    {s, first, second} = table()
    {_, s} = put(s, first, "Spitfire Lagac")
    s = lands(s, first, "Forest", 5)
    {card, s} = give(s, first, "Grow from the Ashes")
    s = State.update_player(s, first, &%{&1 | library: []})
    {_, s} = on_top(s, first, "Forest")
    {_, s} = on_top(s, first, "Island")
    {_, s} = on_top(s, first, "Dismal Backwater")
    kick = s |> act!({:cast, card})
    assert kick.pending != nil
    s = act!(kick, Enum.find(options(kick), &(inspect(&1) =~ "kick"))) |> pay()

    s =
      finish(s, fn d ->
        List.last(Enum.reject(d.options, &(&1 in [:fail_to_find, :done, :no])))
      end)

    assert life(s, second) == 18
    assert length(State.player(s, first).library) == 1
    assert Enum.count(s.battlefield, & &1.tapped) == 5
  end

  test "Grow from the Ashes unkicked: one basic" do
    {s, first, _} = table()
    s = lands(s, first, "Forest", 5)
    {card, s} = give(s, first, "Grow from the Ashes")
    s = act!(s, {:cast, card})
    other = Enum.find(options(s), &(not (inspect(&1) =~ "kick" and not (inspect(&1) =~ "no"))))
    s = s |> act!(other) |> pay()
    n = length(s.battlefield)

    s =
      finish(s, fn d ->
        List.last(Enum.reject(d.options, &(&1 in [:fail_to_find, :done, :no])))
      end)

    assert length(s.battlefield) == n + 1
  end

  test "Dreadwing Scavenger and Billowing Shriekmass: seven cards" do
    {s, first, _} = table()
    s = Enum.reduce(1..3, s, fn _, s -> s |> in_graveyard(first, "Plains") |> elem(1) end)
    s = s |> enter(first, "Billowing Shriekmass")
    [b] = mine(s, first, "Billowing Shriekmass")
    s = both_pass(s)
    assert length(graveyard(s, first)) == 6
    assert size(s, b.id) == {2, 3}
    s = enter(s, first, "Dreadwing Scavenger") |> both_pass()
    [d] = mine(s, first, "Dreadwing Scavenger")
    refute has?(s, d.id, :deathtouch)
    n = length(hand(s, first))
    s = finish(s)
    assert length(hand(s, first)) == n - 1
    assert {size(s, b.id), size(s, d.id)} == {{4, 4}, {3, 3}}
    assert has?(s, d.id, :deathtouch)
  end

  test "Scavenging Ooze: any graveyard; a creature card grows it; the second has no target" do
    {s, first, second} = table()
    {ooze, s} = put(s, first, "Scavenging Ooze")
    s = lands(s, first, "Forest", 3)
    {bears, s} = in_graveyard(s, second, "Grizzly Bears")
    {land, s} = in_graveyard(s, first, "Plains")
    s = activate(s, ooze, 0, [{:target, {:card, bears}}])
    s = activate(s, ooze, 0, [{:target, {:card, bears}}])
    s = resolve(s)
    assert {counters(s, ooze, :p1p1), life(s, first)} == {1, 21}
    s = s |> activate(ooze, 0, [{:target, {:card, land}}]) |> resolve()
    assert {counters(s, ooze, :p1p1), life(s, first)} == {1, 21}
    assert graveyard(s, first) == [] and graveyard(s, second) == []
  end

  test "Flamewake Phoenix: with a 4-power creature, {R}; checked again; attacks if able" do
    {s, first, _} = start()
    s = pass_until(s, at(3, :main1))
    {_, s} = in_graveyard(s, first, "Flamewake Phoenix")
    s = lands(s, first, "Mountain", 1)
    assert pass_until(s, &(&1.step != :main1)).stack == []
    {dog, s} = put(s, first, "Slumbering Cerberus")
    s = pass_until(s, at(3, :beginning_of_combat))
    assert length(s.stack) == 1
    fizzled = s |> buried(dog) |> both_pass()
    assert fizzled.pending == nil
    s = both_pass(s)
    assert mine(act!(s, :no), first, "Flamewake Phoenix") == []
    s = s |> act!(:yes) |> pay()
    assert [p] = mine(s, first, "Flamewake Phoenix")
    s = pass_until(s, &(&1.step == :declare_attackers))
    # Declared already, as it must be.
    assert p.id in decision(s).context.declared
    refute {:attack, p.id} in options(s)
  end

  test "Reassembling Skeleton, tapped; Hungry Ghoul another only" do
    {s, first, _} = table()
    {sk, s} = in_graveyard(s, first, "Reassembling Skeleton")
    {ghoul, s} = put(s, first, "Hungry Ghoul")
    s = lands(s, first, "Swamp", 5)
    refute {:activate, ghoul, 0} in options(s)
    s = s |> act!({:activate_in_graveyard, sk, 0}) |> pay() |> resolve()
    [%{tapped: true} = o] = mine(s, first, "Reassembling Skeleton")
    s = s |> act!({:activate, ghoul, 0})
    s = if s.pending && {:sacrifice, o.id} in options(s), do: act!(s, {:sacrifice, o.id}), else: s
    s = s |> pay() |> resolve()
    assert size(s, ghoul) == {3, 3}
    assert "Reassembling Skeleton" in graveyard(s, first)
  end

  test "Curator of Destinies: two piles, the opponent chooses, the face-down one unseen" do
    {s, first, second} = table()
    names = ["Lightning Bolt", "Grizzly Bears", "Forest", "Healer's Hawk", "Boltwave"]
    s = Enum.reduce(Enum.reverse(names), s, fn n, s -> s |> on_top(first, n) |> elem(1) end)
    s = s |> enter(first, "Curator of Destinies") |> both_pass()
    assert decision(s).player == first
    up = for {:pile, ids} <- options(s), length(ids) == 2, do: ids
    [ids | _] = up
    s = act!(s, {:pile, ids})
    assert decision(s).player == second
    assert %{face_up: [_, _], face_down_count: 3} = decision(s).context
    shown = for o <- decision(s).context.face_up, do: o.card.name
    known = &Doppelgang.Knowledge.known_in_hand(&1, first)
    n = length(hand(s, first))
    face_up = act!(s, :face_up)
    assert length(hand(face_up, first)) == n + 2
    assert Enum.sort(known.(face_up)) == Enum.sort(shown)
    assert length(graveyard(face_up, first)) == 3
    face_down = act!(s, :face_down)
    assert length(hand(face_down, first)) == n + 3
    assert known.(face_down) == []
    assert Enum.sort(graveyard(face_down, first)) == Enum.sort(shown)
  end

  test "Curator of Destinies can't be countered; one empty pile" do
    {s, first, second} = table()
    s = s |> rich(first) |> lands(second, "Island", 2)
    {card, s} = give(s, first, "Curator of Destinies")
    {scatter, s} = give(s, second, "Essence Scatter")
    s = s |> cast(card) |> act!(:pass) |> cast_choosing(scatter, [hd_target(s, scatter, card)])
    s = both_pass(s)
    assert "Essence Scatter" in graveyard(s, second)
    s = both_pass(s)
    assert [_] = mine(s, first, "Curator of Destinies")
    s = s |> both_pass() |> act!({:pile, []})
    n = length(hand(s, first))
    s = act!(s, :face_up)
    assert {length(hand(s, first)), length(graveyard(s, first))} == {n, 5}
  end

  test "Good-Fortune Unicorn, Youthful Valkyrie: another of yours" do
    {s, first, second} = table()
    {uni, s} = put(s, first, "Good-Fortune Unicorn")
    {valk, s} = put(s, first, "Youthful Valkyrie")
    s = s |> enter(first, "Resolute Reinforcements") |> finish()
    [r] = mine(s, first, "Resolute Reinforcements")
    [t] = mine(s, first, "Soldier")
    assert {size(s, r.id), size(s, t.id), size(s, uni)} == {{2, 2}, {2, 2}, {2, 2}}
    s = s |> enter(first, "Exemplar of Light") |> finish()
    [e] = mine(s, first, "Exemplar of Light")
    assert {counters(s, valk, :p1p1), counters(s, e.id, :p1p1)} == {1, 1}
    assert second
  end

  test "Marauding Blight-Priest: two lifelinkers' damage, twice; one gain of 4, once" do
    {s, first, second} = start()
    {_, s} = put(s, first, "Marauding Blight-Priest")
    {a, s} = put(s, first, "Healer's Hawk")
    {b, s} = put(s, first, "Healer's Hawk")
    s = to_attacks(s) |> attack([a, b]) |> play_until(at(3, :main2))
    assert {life(s, first), life(s, second)} == {22, 16}
  end

  test "High-Society Hunter: may sacrifice another; nontoken creatures of anyone's" do
    {s, first, second} = start()
    {hunter, s} = put(s, first, "High-Society Hunter")
    {bears, s} = put(s, first, "Grizzly Bears")
    {theirs, s} = put(s, second, "Grizzly Bears")
    s = to_attacks(s) |> act!({:attack, hunter}) |> act!(:done) |> both_pass()
    assert options(s) == [:yes, :no]
    n = length(hand(s, first))
    s = act!(s, :yes)
    s = if s.pending, do: act!(s, hd(options(s))), else: s
    refute on_battlefield?(s, bears)
    s = both_pass(s)
    assert size(s, hunter) == {6, 4}
    assert length(hand(s, first)) == n + 1
    s = s |> buried(theirs) |> act!(:pass) |> finish()
    assert length(hand(s, first)) == n + 2
  end

  test "High-Society Hunter and Vengeful Bloodwitch dying with others see them" do
    {s, first, second} = table()
    {_, s} = put(s, first, "High-Society Hunter")
    {_, s} = put(s, first, "Vengeful Bloodwitch")
    {_, s} = put(s, first, "Grizzly Bears")
    {_, s} = put(s, second, "Grizzly Bears")
    s = rich(s, first)
    {card, s} = give(s, first, "Day of Judgment")
    n = length(hand(s, first))
    s = s |> cast(card) |> finish()
    assert length(hand(s, first)) == n - 1 + 3
    assert {life(s, first), life(s, second)} == {23, 17}
  end

  test "Quilled Greatwurm: that many counters, each creature its own, only on your turn" do
    {s, first, second} = start()
    {wurm, s} = put(s, first, "Quilled Greatwurm")
    {hawk, s} = put(s, first, "Healer's Hawk")
    {bears, s} = put(s, second, "Grizzly Bears")
    s = to_attacks(s) |> attack([wurm, hawk]) |> block([{bears, wurm}])
    s = play_until(s, at(3, :main2))
    # 2 to the blocker and 5 through: one event of 7.
    assert counters(s, wurm, :p1p1) == 7
    assert counters(s, hawk, :p1p1) == 1
    {dog, s} = s |> pass_until(at(4, :main1)) |> put(second, "Slumbering Cerberus")
    s = State.update_permanent(s, wurm, &%{&1 | tapped: false})
    s = pass_until(s, &(&1.step == :declare_attackers))
    s = s |> attack([dog]) |> block([{wurm, dog}]) |> play_until(at(4, :main2))
    assert counters(s, wurm, :p1p1) == 7
    # Dead, it comes back for six counters of any kind from among them.
    s = pass_until(s, at(5, :main1)) |> buried(wurm) |> lands(first, "Forest", 6)
    refute Enum.any?(options(s), &(inspect(&1) =~ "graveyard"))
    s = State.update_permanent(s, hawk, &%{&1 | counters: %{p1p1: 4, soul: 3}})
    casting = Enum.find(options(s), &(inspect(&1) =~ "graveyard"))
    assert casting
    s = act!(s, casting)

    s =
      Enum.reduce_while(1..30, s, fn _, s ->
        if decision(s).kind == :priority, do: {:halt, s}, else: {:cont, act!(s, hd(options(s)))}
      end)

    assert State.permanent(s, hawk).counters |> Map.values() |> Enum.sum() == 1
    s = resolve(s)
    assert [_] = mine(s, first, "Quilled Greatwurm")
  end

  test "Soul-Shackled Zombie: one graveyard, up to two, a creature card for the drain" do
    {s, first, second} = table()
    {a, s} = in_graveyard(s, second, "Grizzly Bears")
    {b, s} = in_graveyard(s, second, "Plains")
    {c, s} = in_graveyard(s, first, "Plains")
    s = enter(s, first, "Soul-Shackled Zombie")
    t = &{:target, {:card, &1}}
    s1 = act!(s, t.(b))
    assert t.(a) in options(s1)
    refute t.(c) in options(s1)
    both = s1 |> act!(t.(a)) |> finish()
    assert {life(both, first), life(both, second)} == {22, 18}
    assert graveyard(both, second) == []
    land = s1 |> act!(:no_target) |> finish()
    assert {life(land, first), life(land, second)} == {20, 20}
    none = s |> act!(:no_target) |> finish()
    assert life(none, second) == 20
    # The creature card gone in response: a land exiled isn't one.
    s2 = act!(s1, t.(a))
    {_, s2} = State.move(s2, second, :graveyard, a, :hand)
    s2 = finish(s2)
    assert {life(s2, second), graveyard(s2, second)} == {20, []}
    assert player(second)
  end

  test "Authority of the Consuls: opponents' creatures, tokens too, enter tapped" do
    {s, first, second} = table()
    {_, s} = put(s, second, "Authority of the Consuls")
    s = s |> enter(first, "Resolute Reinforcements") |> finish()
    [r] = mine(s, first, "Resolute Reinforcements")
    [t] = mine(s, first, "Soldier")
    assert r.tapped and t.tapped
    assert life(s, second) == 22
  end

  test "Icewind Elemental, Apothecary Stomper's counters, flash creatures, Sailor's card" do
    {s, first, second} = table()
    n = length(hand(s, first))
    i = s |> enter(first, "Icewind Elemental") |> both_pass()
    assert length(options(i)) == n + 1
    i = finish(i)
    assert {length(hand(i, first)), length(graveyard(i, first))} == {n, 1}
    {bears, a} = put(s, first, "Grizzly Bears")
    a = a |> enter(first, "Apothecary Stomper") |> act!({:modes, [0]})
    a = a |> act!(permanent(bears)) |> resolve()
    assert size(a, bears) == {4, 4}
    assert life(a, first) == 20
    s = s |> rich(second) |> act!(:pass)

    s =
      for name <- ["Spectral Sailor", "Elementalist Adept", "Resolute Reinforcements"],
          reduce: s do
        s ->
          {card, s} = give(s, second, name)
          s = if decision(s).player == first, do: act!(s, :pass), else: s
          s = s |> cast(card) |> resolve()
          assert [_] = mine(s, second, name)
          s
      end

    s = if decision(s).player == first, do: act!(s, :pass), else: s
    [sailor] = mine(s, second, "Spectral Sailor")
    m = length(hand(s, second))
    assert length(s |> activate(sailor.id, 0) |> resolve() |> hand(second)) == m + 1
  end

  test "Dreadwing Scavenger attacking: a card, then one discarded" do
    {s, first, _} = start()
    {bird, s} = put(s, first, "Dreadwing Scavenger")
    s = to_attacks(s)
    n = length(hand(s, first))
    s = s |> act!({:attack, bird}) |> act!(:done) |> finish()
    assert {length(hand(s, first)), length(graveyard(s, first))} == {n, 1}
  end
end
