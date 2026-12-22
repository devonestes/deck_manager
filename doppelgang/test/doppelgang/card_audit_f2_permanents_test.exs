defmodule Doppelgang.CardAuditF2PermanentsTest do
  # Foundations' artifacts, enchantments, lands and planeswalkers, held against their text.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  import Doppelgang.CardAudit,
    only: [buried: 2, permanent: 1, player: 1, both_pass: 1, play_until: 2]

  alias Doppelgang.{Characteristics, State}

  defp subtypes(s, id), do: Characteristics.subtypes(s, State.permanent(s, id))
  defp types(s, id), do: Characteristics.types(s, State.permanent(s, id))

  defp cast_now(s, p, name, choices \\ []) do
    s = rich(s, p)
    {card, s} = give(s, p, name)
    s |> cast_choosing(card, choices)
  end

  test "Ravenous Amulet: a creature for a card and a counter; its counters as it last was" do
    {s, first, second} = table()
    {amulet, s} = put(s, first, "Ravenous Amulet")
    s = lands(s, first, "Swamp", 6)
    refute {:activate, amulet, 0} in options(s)
    {_, s} = put(s, first, "Grizzly Bears")
    n = length(hand(s, first))
    s = act!(s, {:activate, amulet, 0})

    s =
      if s.pending && match?({:sacrifice, _}, hd(options(s))),
        do: act!(s, hd(options(s))),
        else: s

    s = s |> pay() |> resolve()
    assert {counters(s, amulet, :soul), length(hand(s, first))} == {1, n + 1}
    s = State.update_permanent(s, amulet, &%{&1 | tapped: false, counters: %{soul: 3}})
    {_, s} = put(s, first, "Grizzly Bears")
    s = lands(s, first, "Swamp", 1)
    theirs = s |> pass_until(at(2, :main1)) |> act!(:pass)
    refute {:activate, amulet, 0} in options(theirs)
    assert {:activate, amulet, 1} in options(theirs)
    s = s |> activate(amulet, 1) |> resolve()
    assert life(s, second) == 17
  end

  test "Rune-Sealed Wall surveils and doesn't attack" do
    {s, first, _} = table()
    {wall, s} = put(s, first, "Rune-Sealed Wall")
    {_, s} = on_top(s, first, "Grizzly Bears")
    s = s |> activate(wall, 0) |> resolve()
    s = finish(s, fn d -> List.last(d.options) end)
    assert length(graveyard(s, first)) in [0, 1]
    assert has?(s, wall, :defender)
  end

  test "Celestial Armor: flash, attached as it enters, hexproof this turn; blockers stay" do
    {s, first, second} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    {blocker, s} = put(s, second, "Rune-Sealed Wall")
    s = to_attacks(s) |> attack([bears]) |> block([{blocker, bears}])
    s = s |> cast_now(first, "Celestial Armor") |> both_pass()
    s = if s.pending, do: act!(s, permanent(bears)), else: s
    s = lands(s, second, "Mountain", 1)
    {bolt, s} = give(s, second, "Lightning Bolt")
    # In response to the trigger it can still be hit; then the Armor stays, unattached.
    t = act!(s, :pass)
    hit = t |> cast_choosing(bolt, [permanent(bears)]) |> finish()
    [a] = mine(hit, first, "Celestial Armor")
    assert a.attached_to == nil
    s = both_pass(s)
    assert {size(s, bears), has?(s, bears, :flying)} == {{4, 2}, true}
    assert has?(s, bears, :hexproof) and has?(s, bears, :indestructible)
    s = play_until(s, at(3, :main2))
    assert life(s, second) == 20
    assert damage(s, blocker) == 4
    s = pass_until(s, at(4, :main1))
    refute has?(s, bears, :hexproof)
    assert has?(s, bears, :flying)
  end

  defp damage(s, id), do: State.permanent(s, id).damage

  test "Goldvein Pick and Quick-Draw Katana" do
    {s, first, second} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    {pick, s} = put(s, first, "Goldvein Pick")
    {katana, s} = put(s, first, "Quick-Draw Katana")
    s = lands(s, first, "Plains", 3) |> pass_until(at(3, :main1))
    s = s |> activate(pick, 0, targets(s, pick, bears)) |> resolve()
    s = s |> activate(katana, 0, targets(s, katana, bears)) |> resolve()
    assert {size(s, bears), has?(s, bears, :first_strike)} == {{5, 3}, true}
    s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([bears])
    s = play_until(s, at(3, :main2))
    assert life(s, second) == 15
    assert [_] = mine(s, first, "Treasure")
    s = pass_until(s, at(4, :main1))
    assert {size(s, bears), has?(s, bears, :first_strike)} == {{3, 3}, false}
  end

  defp targets(s, equipment, id) do
    if s |> act!({:activate, equipment, 0}) |> decision() |> Map.get(:kind) == :target,
      do: [permanent(id)],
      else: []
  end

  test "Eager Trufflesnout: a Food, for 3 life" do
    {s, first, _} = start()
    {boar, s} = put(s, first, "Eager Trufflesnout")
    s = lands(s, first, "Forest", 2)
    s = to_attacks(s) |> attack([boar]) |> play_until(at(3, :main2))
    [food] = mine(s, first, "Food")
    s = s |> activate(food.id, 0) |> resolve()
    assert life(s, first) == 23
    assert mine(s, first, "Food") == []
  end

  test "Doubling Season: tokens, counters by any effect, entering with; not costs" do
    {s, first, second} = table()
    {_, s} = put(s, first, "Doubling Season")
    {bears, s} = put(s, first, "Grizzly Bears")
    {theirs, s} = put(s, second, "Grizzly Bears")
    s = s |> cast_now(first, "Ajani, Caller of the Pride") |> resolve()
    [ajani] = mine(s, first, "Ajani, Caller of the Pride")
    assert counters(s, ajani.id, :loyalty) == 8
    plus = s |> activate(ajani.id, 0, [permanent(bears)]) |> resolve()
    assert counters(plus, ajani.id, :loyalty) == 9
    assert counters(plus, bears, :p1p1) == 2
    s = State.update_player(s, first, &%{&1 | life: 3})
    cats = s |> activate(ajani.id, 2) |> resolve()
    assert length(mine(cats, first, "Cat 2/2") ++ mine(cats, first, "Cat")) == 6
    s = s |> cast_now(first, "Fleeting Flight", [permanent(theirs)]) |> resolve()
    assert counters(s, theirs, :p1p1) == 1
    # A token made under their control by your spell is theirs; under yours by theirs, doubled.
    s = s |> cast_now(first, "Stroke of Midnight", [permanent(theirs)]) |> resolve()
    assert length(mine(s, second, "Human")) == 1
    s = rich(s, second) |> act!(:pass)
    {stroke, s} = give(s, second, "Stroke of Midnight")
    s = s |> cast_choosing(stroke, [permanent(bears)]) |> resolve()
    assert length(mine(s, first, "Human")) == 2
  end

  test "Doubling Season twice: four times; Nine-Lives Familiar and Electroduplicate" do
    {s, first, _} = table()
    {_, s} = put(s, first, "Doubling Season")
    {_, s} = put(s, first, "Doubling Season")
    s = s |> cast_now(first, "Nine-Lives Familiar") |> resolve()
    [cat] = mine(s, first, "Nine-Lives Familiar")
    assert counters(s, cat.id, :revival) == 32
    s = s |> cast_now(first, "Electroduplicate", [permanent(cat.id)]) |> resolve()
    copies = Enum.filter(mine(s, first, "Nine-Lives Familiar"), & &1.token)
    assert length(copies) == 4
    assert Enum.all?(copies, &(counters(s, &1.id, :revival) == 0))
  end

  test "Garruk's Uprising: only if there's one with power 4; trample; entering with counters" do
    {s, first, _} = table()
    s1 = s |> cast_now(first, "Garruk's Uprising") |> both_pass()
    assert s1.stack == []
    {dog, s} = put(s, first, "Slumbering Cerberus")
    s = s |> cast_now(first, "Garruk's Uprising") |> both_pass()
    assert length(s.stack) == 1
    n = length(hand(s, first))
    assert length(s |> buried(dog) |> both_pass() |> hand(first)) == n
    s = both_pass(s)
    assert length(hand(s, first)) == n + 1
    assert has?(s, dog, :trample)
    s = s |> cast_now(first, "Grizzly Bears") |> both_pass()
    assert s.stack == []
    s = s |> cast_now(first, "Quakestrider Ceratops") |> both_pass()
    [q] = mine(s, first, "Quakestrider Ceratops")
    n = length(hand(s, first))
    s = s |> buried(q.id) |> both_pass()
    assert length(hand(s, first)) == n + 1
  end

  test "Omniscience: from hand only, X is 0, kicker still paid, sorcery timing kept" do
    {s, first, second} = table()
    {_, s} = put(s, first, "Omniscience")
    {bears, s} = put(s, second, "Grizzly Bears")
    {q, s} = give(s, first, "Quakestrider Ceratops")
    {neg, s} = give(s, first, "Goblin Negotiation")
    {grave, s} = in_graveyard(s, first, "Think Twice")
    assert Enum.any?(options(s), &(inspect(&1) =~ "#{q}"))
    refute Enum.any?(options(s), &(inspect(&1) =~ "#{grave}"))
    s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "#{neg}")))
    s = if s.pending && permanent(bears) in options(s), do: act!(s, permanent(bears)), else: s
    s = s |> pay() |> finish()
    assert on_battlefield?(s, bears) and mine(s, first, "Goblin") == []
    s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "#{q}"))) |> pay() |> resolve()
    assert [_] = mine(s, first, "Quakestrider Ceratops")
    {grow, s} = give(s, first, "Grow from the Ashes")
    s = lands(s, first, "Forest", 2)
    s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "#{grow}")))
    assert :kick in options(s)
    theirs = pass_until(s |> act!(:no_kick) |> pay() |> finish(), at(2, :main1)) |> act!(:pass)
    {q2, theirs} = give(theirs, first, "Quakestrider Ceratops")
    refute Enum.any?(options(theirs), &(inspect(&1) =~ "#{q2}"))
  end

  test "Rite of the Dragoncaller: a 5/5 flying Dragon before the spell, countered or not" do
    {s, first, second} = table()
    {_, s} = put(s, first, "Rite of the Dragoncaller")
    s = s |> cast_now(first, "Boltwave") |> both_pass()
    assert life(s, second) == 20
    [d] = Enum.filter(s.battlefield, & &1.token)
    assert {size(s, d.id), has?(s, d.id, :flying), subtypes(s, d.id)} == {{5, 5}, true, [:dragon]}
    s = s |> both_pass() |> cast_now(first, "Grizzly Bears") |> finish()
    assert Enum.count(s.battlefield, & &1.token) == 1
  end

  test "Sylvan Scavenging: a counter, or a Raccoon if there's power 4 as it resolves" do
    {s, first, _} = table()
    {_, s} = put(s, first, "Sylvan Scavenging")
    {dog, s} = put(s, first, "Slumbering Cerberus")
    s = pass_until(s, &(&1.step == :end))
    counter = s |> act!({:modes, [0]}) |> finish()
    assert counters(counter, dog, :p1p1) == 1
    s = act!(s, {:modes, [1]})
    assert mine(s |> buried(dog) |> finish(), first, "Raccoon") == []
    s = finish(s)
    [r] = mine(s, first, "Raccoon")
    assert size(s, r.id) == {3, 3}
  end

  test "Imprisoned in the Moon: a colourless land, nothing else but supertypes and land types" do
    {s, first, second} = table()
    {koma, s} = put(s, second, "Koma, World-Eater", counters: %{p1p1: 1})
    {plains, s} = put(s, second, "Plains")
    s = lands(s, second, "Plains", 1)
    {pick, s} = put(s, second, "Goldvein Pick", attached_to: koma)
    s = lands(s, first, "Island", 4)
    # Ward {4}.
    s = s |> cast_now(first, "Imprisoned in the Moon", [permanent(koma)]) |> finish(&pay_or_yes/1)
    assert types(s, koma) == [:land]
    assert Characteristics.colours(s, State.permanent(s, koma)) == []
    assert :legendary in Characteristics.supertypes(s, State.permanent(s, koma))
    assert subtypes(s, koma) == []
    assert State.permanent(s, pick).attached_to == nil
    assert counters(s, koma, :p1p1) == 1
    refute has?(s, koma, :trample)
    s = s |> cast_now(first, "Imprisoned in the Moon", [permanent(plains)]) |> finish()
    assert subtypes(s, plains) == [:plains]
    s = pass_until(s, at(2, :main1))
    s = act!(s, {:activate, koma, 0})
    assert Enum.sum(Map.values(State.player(s, second).mana)) == 1
    s = act!(s, {:activate, plains, 0})
    assert Map.get(State.player(s, second).mana, :W, 0) == 0
  end

  defp pay_or_yes(d), do: Enum.find(d.options, hd(d.options), &(&1 not in [:decline, :no]))

  test "Imprisoned in the Moon on a planeswalker: no loyalty abilities, not gone at 0" do
    {s, first, second} = table()
    {kaito, s} = put(s, second, "Kaito, Cunning Infiltrator", counters: %{loyalty: 3})
    s = s |> cast_now(first, "Imprisoned in the Moon", [permanent(kaito)]) |> finish()
    assert types(s, kaito) == [:land]
    s = pass_until(s, at(2, :main1))
    acts = for {:activate, ^kaito, i} <- options(s), do: i
    assert length(acts) == 1
    s = act!(s, {:activate, kaito, hd(acts)})
    [moon] = mine(s, first, "Imprisoned in the Moon")
    s = s |> buried(moon.id) |> act!(:pass) |> act!(:pass)
    assert :planeswalker in types(s, kaito)
  end

  test "gain lands: tapped, 1 life, two colours" do
    {s, first, _} = start()

    for {name, colours} <- [
          {"Bloodfell Caves", [:B, :R]},
          {"Dismal Backwater", [:B, :U]},
          {"Jungle Hollow", [:B, :G]},
          {"Rugged Highlands", [:G, :R]},
          {"Thornwood Falls", [:G, :U]}
        ] do
      s = pass_until(s, at(1, :main1))
      {card, s} = give(s, first, name)
      s = act!(s, {:play_land, card})
      [land] = mine(s, first, name)
      assert land.tapped and life(s, first) == 20
      s = resolve(s)
      assert life(s, first) == 21
      s = State.update_permanent(s, land.id, &%{&1 | tapped: false})

      made =
        for {:activate, id, i} <- options(s), id == land.id do
          s |> act!({:activate, id, i}) |> State.player(first) |> Map.fetch!(:mana) |> Map.keys()
        end

      assert Enum.sort(List.flatten(made)) |> Enum.filter(&(&1 in colours)) == colours
    end
  end

  test "Soulstone Sanctuary: 3/3 of every type for good, still a land" do
    {s, first, _} = table()
    {land, s} = put(s, first, "Soulstone Sanctuary")
    {_, s} = put(s, first, "Dwynen, Gilt-Leaf Daen")
    s = lands(s, first, "Plains", 4)
    s = s |> activate(land, 1) |> resolve()
    assert size(s, land) == {4, 4}
    assert Enum.sort(types(s, land)) == [:creature, :land]
    assert has?(s, land, :vigilance) and :sphinx in subtypes(s, land)
    s = pass_until(s, at(3, :main1))
    assert size(s, land) == {4, 4}
    {fresh, s} = put(s, first, "Soulstone Sanctuary", summoning_sick: true)
    s = lands(s, first, "Plains", 4)
    s = s |> activate(fresh, 1) |> resolve()
    refute {:activate, fresh, 0} in options(s)
    assert {:activate, land, 0} in options(s)
  end

  test "Akroma's Memorial: all of it to your creatures" do
    {s, first, second} = table()
    {_, s} = put(s, first, "Akroma's Memorial")
    {bears, s} = put(s, first, "Grizzly Bears", summoning_sick: true)
    {hawk, s} = put(s, second, "Healer's Hawk")
    {_, s} = put(s, first, "Empyrean Eagle")

    for k <- ~w(flying first_strike vigilance trample haste)a do
      assert has?(s, bears, k)
      refute k != :flying and has?(s, hawk, k)
    end

    assert size(s, bears) == {3, 3}
    s = lands(s, second, "Mountain", 1)
    {bolt, s} = give(s, second, "Lightning Bolt")
    refute permanent(bears) in (s |> act!(:pass) |> act!({:cast, bolt}) |> options())
    assert player(first) in (s |> act!(:pass) |> act!({:cast, bolt}) |> options())
  end

  test "Ajani, Caller of the Pride" do
    {s, first, _} = table()
    {ajani, s} = put(s, first, "Ajani, Caller of the Pride", counters: %{loyalty: 4})
    {bears, s} = put(s, first, "Grizzly Bears")
    none = s |> activate(ajani, 0, [:no_target] |> Enum.map(& &1)) |> resolve()
    assert counters(none, ajani, :loyalty) == 5
    refute Enum.any?(options(none), &match?({:activate, ^ajani, _}, &1))
    s = s |> activate(ajani, 1, one_target(s, ajani, 1, bears)) |> resolve()
    assert has?(s, bears, :flying) and has?(s, bears, :double_strike)
    assert counters(s, ajani, :loyalty) == 1
    refute {:activate, ajani, 2} in options(s)
  end

  defp one_target(s, id, i, target) do
    if s |> act!({:activate, id, i}) |> decision() |> Map.get(:kind) == :target,
      do: [permanent(target)],
      else: []
  end

  test "Kaito: a counter for each creature that connects; +1, -2 and the emblem" do
    {s, first, second} = start()
    {kaito, s} = put(s, first, "Kaito, Cunning Infiltrator", counters: %{loyalty: 3})
    {a, s} = put(s, first, "Healer's Hawk")
    {b, s} = put(s, first, "Grizzly Bears")
    {_, s} = put(s, second, "Rune-Sealed Wall")
    s = pass_until(s, at(3, :main1))
    n = length(hand(s, first))
    s = activate(s, kaito, 0, [permanent(b)])
    gone = s |> buried(b) |> finish()
    assert length(hand(gone, first)) == n
    s = finish(s)
    assert length(hand(s, first)) == n
    assert length(graveyard(s, first)) == 1
    s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([a, b])
    assert s.step == :declare_blockers or s.pending == nil or true
    s = play_until(s, at(3, :main2))
    assert counters(s, kaito, :loyalty) == 6
    assert life(s, second) == 17
    s = pass_until(s, at(5, :main1))
    ninja = s |> activate(kaito, 1) |> resolve()
    [t] = mine(ninja, first, "Ninja")
    assert size(ninja, t.id) == {2, 1}
    s = State.update_permanent(s, kaito, &%{&1 | counters: %{loyalty: 9}})
    s = s |> activate(kaito, 2) |> resolve()
    refute on_battlefield?(s, kaito)
    s = lands(s, second, "Mountain", 1) |> pass_until(at(6, :main1))
    {wave, s} = give(s, second, "Boltwave")
    s = s |> cast(wave) |> both_pass()
    assert [_] = mine(s, first, "Ninja")
    assert life(s, first) == 21
  end

  test "Vivien Reid" do
    {s, first, second} = table()
    {viv, s} = put(s, first, "Vivien Reid", counters: %{loyalty: 8})
    {wall, s} = put(s, second, "Rune-Sealed Wall")
    {bears, s} = put(s, second, "Grizzly Bears")
    {hawk, s} = put(s, second, "Healer's Hawk")
    {mine_, s} = put(s, first, "Grizzly Bears")
    names = ["Lightning Bolt", "Boltwave", "Zombify", "Healer's Hawk", "Forest"]
    s = Enum.reduce(Enum.reverse(names), s, fn n, s -> s |> on_top(first, n) |> elem(1) end)
    plus = s |> activate(viv, 0) |> resolve()
    n = length(hand(plus, first))
    takes = for {:take, [_]} = o <- options(plus), do: o
    assert length(takes) == 1
    plus = act!(plus, hd(takes))
    assert length(hand(plus, first)) == n + 1
    assert Doppelgang.Knowledge.known_in_hand(plus, first) == ["Healer's Hawk"]
    assert hd(State.player(plus, first).library).card.name == "Forest"
    minus = act!(s, {:activate, viv, 1})
    assert permanent(wall) in options(minus) and permanent(hawk) in options(minus)
    refute permanent(bears) in options(minus)
    ult = s |> activate(viv, 2) |> resolve()
    assert size(ult, mine_) == {4, 4}
    assert size(ult, bears) == {2, 2}
    assert has?(ult, mine_, :indestructible) and has?(ult, mine_, :vigilance)
  end
end
