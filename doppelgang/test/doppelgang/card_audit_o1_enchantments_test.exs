defmodule Doppelgang.CardAuditO1EnchantmentsTest do
  # The 100 Ornithopters cube's enchantments, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.State

  defp activations(s, id),
    do: for({:activate, ^id, i} <- options(s), do: i)

  defp exile(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp declared(s, ids), do: ids |> Enum.reduce(s, &act!(&2, {:attack, &1})) |> act!(:done)
  defp tapped?(s, id), do: State.permanent(s, id).tapped

  test "Assault Formation: damage by toughness, defenders attack, +0/+1; power stays power" do
    {s, a, b} = start()
    {_, s} = put(s, a, "Assault Formation")
    {[wall, thopter], s} = put_all(s, a, ["Wall of Omens", "Ornithopter"])
    {theirs, s} = put(s, b, "Wall of Omens")
    s = s |> lands(a, "Forest", 5) |> pass_until(at(3, :main1))
    [%{id: form}] = mine(s, a, "Assault Formation")
    s = act!(s, {:activate, form, 0})
    # Any creature with defender, not one without.
    assert permanent(theirs) in options(s) and permanent(wall) in options(s)
    refute permanent(thopter) in options(s)
    s = s |> act!(permanent(wall)) |> pay() |> both_pass()
    s = s |> activate(form, 1) |> both_pass()
    assert size(s, wall) == {0, 5} and size(s, theirs) == {0, 4}
    s = s |> to_attacks() |> attack([wall, thopter]) |> block([]) |> finish_combat()
    assert life(s, b) == 20 - 5 - 3
  end

  test "Bitter Reunion: discard to draw two, not with no hand; haste for {1} and itself" do
    {s, a, _} = table()
    {card, s} = give(s, a, "Bitter Reunion")
    hand = length(hand(s, a))
    s = s |> lands(a, "Mountain", 3) |> cast(card) |> both_pass() |> both_pass()
    assert asked?(s, :may)
    s = act!(s, :yes)
    s = finish(s)
    assert length(hand(s, a)) == hand - 1 - 1 + 2
    {bears, s} = put(s, a, "Grizzly Bears")
    [%{id: id}] = mine(s, a, "Bitter Reunion")
    s = s |> activate(id, 0) |> both_pass()
    assert has?(s, bears, :haste)
    {_, s} = give(s, a, "Bitter Reunion")
    s = State.update_player(s, a, &%{&1 | hand: Enum.take(&1.hand, 1)})
    s = lands(s, a, "Mountain", 2)
    [%{id: again}] = State.hand(s, a)
    s = s |> cast(again) |> finish()
    assert hand(s, a) == []
  end

  describe "Connecting the Dots" do
    test "a card for each attacker, face down; only this one's cards come back, with an empty hand too" do
      {s, a, _} = start()
      {[bears, other], s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears"])
      {dots, s} = put(s, a, "Connecting the Dots")
      {second, s} = put(s, a, "Connecting the Dots")
      s = s |> lands(a, "Mountain", 2) |> to_attacks() |> declared([bears, other])
      s = play_until(s, &(&1.stack == [] and &1.step != :declare_attackers))
      assert length(exile(s, a)) == 4
      assert Enum.all?(State.player(s, a).exile, &(&1.seers == []))
      s = pass_until(s, at(3, :main2))
      s = State.update_player(s, a, &%{&1 | hand: []})
      s = activate(s, dots, 0)
      assert mine(s, a, "Connecting the Dots") |> Enum.map(& &1.id) == [second]
      s = both_pass(s)
      assert length(hand(s, a)) == 2 and length(exile(s, a)) == 2
    end
  end

  describe "Dawn of a New Age" do
    test "a counter for each creature, a card each of your end steps, then 4 life" do
      {s, a, b} = table()
      {_, s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears"])
      {_, s} = put(s, b, "Grizzly Bears")
      {card, s} = give(s, a, "Dawn of a New Age")
      s = s |> lands(a, "Plains", 2) |> cast(card) |> both_pass()
      [%{id: dawn}] = mine(s, a, "Dawn of a New Age")
      assert counters(s, dawn, :hope) == 2
      library = length(State.player(s, a).library)
      s = pass_until(s, at(2, :upkeep))
      assert counters(s, dawn, :hope) == 1
      assert length(State.player(s, a).library) == library - 1
      s = pass_until(s, at(3, :main1))
      assert counters(s, dawn, :hope) == 1
      s = pass_until(s, at(4, :upkeep))
      refute on_battlefield?(s, dawn)
      assert life(s, a) == 24
    end

    test "without creatures: no card, and 4 life at once" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Dawn of a New Age")
      s = s |> lands(a, "Plains", 2) |> cast(card) |> both_pass()
      library = length(State.player(s, a).library)
      s = pass_until(s, at(2, :upkeep))
      assert mine(s, a, "Dawn of a New Age") == [] and life(s, a) == 24
      assert length(State.player(s, a).library) == library
    end

    test "gone in response with counters on it: nothing" do
      {s, a, _} = table()
      {dawn, s} = put(s, a, "Dawn of a New Age", counters: %{hope: 1})
      s = pass_until(s, &(&1.step == :end and &1.stack != []))
      library = length(State.player(s, a).library)
      s = s |> buried(dawn) |> both_pass()
      assert life(s, a) == 20
      assert length(State.player(s, a).library) == library
    end
  end

  test "Earthcraft: an untapped creature, summoning sick too, untaps any basic land only" do
    {s, a, b} = table()
    {craft, s} = put(s, a, "Earthcraft")
    {_, s} = put(s, a, "Grizzly Bears", tapped: true)
    {forest, s} = put(s, a, "Forest", tapped: true)
    {theirs, s} = put(s, b, "Island", tapped: true)
    {dual, s} = put(s, a, "Tundra", tapped: true)
    assert Enum.filter(options(s), &match?({:activate, ^craft, _}, &1)) == []
    {raise, s} = give(s, a, "Raise the Alarm")
    s = s |> lands(a, "Plains", 2) |> cast(raise) |> both_pass()
    s = act!(s, {:activate, craft, 0})
    assert permanent(theirs) in options(s)
    refute permanent(dual) in options(s)
    s = act!(s, permanent(forest))
    s = if asked?(s, :tap_cost), do: act!(s, hd(options(s))), else: s
    assert Enum.count(mine(s, a, "Soldier"), & &1.tapped) == 1
    s = both_pass(s)
    refute tapped?(s, forest)
  end

  describe "Forge Anew" do
    test "returns an Equipment card from your graveyard, and only one" do
      {s, a, b} = table()
      {_, s} = in_graveyard(s, a, "Grizzly Bears")
      {_, s} = in_graveyard(s, b, "Embercleave")
      {_, s} = in_graveyard(s, a, "Embercleave")
      {bears, s} = put(s, a, "Grizzly Bears")
      {card, s} = give(s, a, "Forge Anew")
      s = s |> lands(a, "Plains", 3) |> cast(card) |> both_pass()
      assert length(options(s)) == 1
      s = s |> act!(hd(options(s))) |> both_pass()
      [%{id: cleave}] = mine(s, a, "Embercleave")
      # Its own trigger attaches it; then the first equip is free, the second not.
      s = finish(s)
      assert State.permanent(s, cleave).attached_to == bears
      assert activations(s, cleave) == [0]
      s = s |> act!({:activate, cleave, 0}) |> act!(permanent(bears)) |> pay()
      assert activations(s, cleave) == []
    end

    test "not at instant speed on the opponent's turn, and no free equip then" do
      {s, a, _} = start()
      {_, s} = put_all(s, a, ["Forge Anew", "Grizzly Bears"])
      {axe, s} = put(s, a, "Bloodforged Battle-Axe")
      s = lands(s, a, "Plains", 2)
      assert activations(s, axe) == [0]
      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.priority == a))
      assert activations(s, axe) == []
      s = pass_until(s, &(&1.turn == 3 and &1.step == :end and &1.priority == a))
      assert activations(s, axe) == [0]
    end

    test "an equip activated before Forge Anew came was the turn's first" do
      {s, a, _} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {axe, s} = put(s, a, "Bloodforged Battle-Axe")
      s = s |> lands(a, "Plains", 2) |> activate(axe, 0, [permanent(bears)]) |> both_pass()
      {_, s} = put(s, a, "Forge Anew")
      assert activations(s, axe) == []
      s = lands(s, a, "Plains", 2)
      assert activations(s, axe) == [0]
    end
  end

  test "Grave Pact: one of theirs, their choice, for each of yours; theirs dying does nothing" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Grave Pact")
    {ids, s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears"])
    {_, s} = put_all(s, b, ["Grizzly Bears", "Serra Angel", "Ornithopter"])
    {altar, s} = put(s, a, "Ashnod's Altar")
    s = Enum.reduce(ids, s, &act!(&2, {:activate, altar, 0, [&1]}))
    assert length(s.stack) == 2
    s = both_pass(s)
    assert decision(s).player == b
    assert offered(s) == ["Grizzly Bears", "Ornithopter", "Serra Angel"]
    s = s |> pick("Ornithopter") |> both_pass() |> pick("Grizzly Bears")
    assert s.stack == []
    assert length(mine(s, b, "Serra Angel")) == 1
  end

  test "Impact Tremors: a damage for each of your creatures, not theirs" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Impact Tremors")
    {raise, s} = give(s, a, "Raise the Alarm")
    s = s |> lands(a, "Plains", 2) |> cast(raise) |> both_pass()
    assert length(s.stack) == 2
    s = finish(s)
    assert life(s, b) == 18
    {raise, s} = give(s, b, "Raise the Alarm")
    s = s |> lands(b, "Plains", 2) |> act!(:pass) |> cast(raise) |> finish()
    assert life(s, b) == 18 and life(s, a) == 20
  end

  test "Intruder Alarm: creatures stay tapped, until any creature enters" do
    {s, a, b} = start()
    {_, s} = put(s, a, "Intruder Alarm")
    {bears, s} = put(s, a, "Grizzly Bears", tapped: true)
    {theirs, s} = put(s, b, "Grizzly Bears", tapped: true)
    {stone, s} = put(s, a, "Mind Stone", tapped: true)
    s = pass_until(s, at(3, :main1))
    assert tapped?(s, bears) and tapped?(s, theirs)
    refute tapped?(s, stone)
    {thopter, s} = give(s, a, "Ornithopter")
    s = s |> cast(thopter) |> finish()
    refute tapped?(s, bears) or tapped?(s, theirs)
  end

  describe "Jaws of Defeat" do
    test "the difference either way, as it resolves or as the creature last was" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Jaws of Defeat")
      {thopter, s} = give(s, a, "Ornithopter")
      s = s |> cast(thopter) |> both_pass() |> finish()
      assert life(s, b) == 18
      # Bigger power than toughness: 4/2.
      {_, s} = put(s, a, "Shared Animosity")
      {kid, s} = give(s, a, "Goldhound")
      s = s |> lands(a, "Mountain", 2) |> cast(kid) |> both_pass() |> act!(player(b))
      [%{id: kid}] = mine(s, a, "Goldhound")
      {shock, s} = give(s, a, "Berserk")
      s = s |> lands(a, "Forest", 1) |> cast(shock, [{:permanent, kid}]) |> finish()
      assert life(s, b) == 17
    end

    test "a creature that died in response still counts" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Jaws of Defeat")
      {thopter, s} = give(s, a, "Ornithopter")
      s = s |> cast(thopter) |> both_pass()
      s = if asked?(s, :target), do: act!(s, hd(options(s))), else: s
      [%{id: id}] = mine(s, a, "Ornithopter")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> lands(a, "Mountain", 1) |> cast(bolt, [{:permanent, id}]) |> both_pass()
      refute on_battlefield?(s, id)
      s = finish(s)
      assert life(s, b) == 18
    end
  end

  test "Kyren Negotiations and Weaponize the Monsters: their damage" do
    {s, a, b} = table()
    {kyren, s} = put(s, a, "Kyren Negotiations")
    {weapon, s} = put(s, a, "Weaponize the Monsters")
    {bears, s} = put(s, a, "Grizzly Bears", entered: s.next_id)
    {vraska, s} = put(s, b, "Vraska, Golgari Queen", counters: %{loyalty: 4})
    {theirs, s} = put(s, b, "Grizzly Bears")
    s = act!(s, {:activate, kyren, 0})
    assert permanent(vraska) in options(s) and player(b) in options(s)
    refute permanent(theirs) in options(s)
    s = act!(s, permanent(vraska))
    s = if asked?(s, :tap_cost), do: act!(s, hd(options(s))), else: s
    s = both_pass(s)
    assert counters(s, vraska, :loyalty) == 3 and tapped?(s, bears)
    assert activations(s, kyren) == [] and activations(s, weapon) == []
    s = lands(s, a, "Mountain", 2)
    s = s |> act!({:activate, weapon, 0}) |> act!(permanent(theirs))
    s = if asked?(s, :sacrifice), do: act!(s, hd(options(s))), else: s
    s = s |> pay() |> both_pass()
    refute on_battlefield?(s, theirs) or on_battlefield?(s, bears)
  end

  test "No Rest for the Wicked: your creature cards that died this turn, not those discarded, nor tokens" do
    {s, a, b} = table()
    {_, s} = in_graveyard(s, a, "Serra Angel")
    {bears, s} = put(s, a, "Grizzly Bears")
    # Yours, though the opponent controlled it.
    {stolen, s} = put(s, a, "Ornithopter")
    s = State.update_permanent(s, stolen, &%{&1 | controller: b})
    {_, s} = put(s, a, "Mind Stone")
    {theirs, s} = put(s, b, "Wall of Omens")
    [%{id: stone}] = mine(s, a, "Mind Stone")
    s = Enum.reduce([bears, stolen, theirs, stone], s, &buried(&2, &1))
    {rest, s} = put(s, a, "No Rest for the Wicked")
    hand = Enum.sort(hand(s, a))
    s = s |> activate(rest, 0) |> both_pass()
    assert Enum.sort(hand(s, a)) == Enum.sort(["Grizzly Bears", "Ornithopter" | hand])

    assert Enum.sort(graveyard(s, a)) == ["Mind Stone", "No Rest for the Wicked", "Serra Angel"]
  end

  test "Shared Animosity: +1/+0 for each other attacker sharing a type" do
    {s, a, _} = start()
    {_, s} = put(s, a, "Shared Animosity")

    {[one, two, angel, home], s} =
      put_all(s, a, ["Grizzly Bears", "Grizzly Bears", "Serra Angel", "Grizzly Bears"])

    s = s |> to_attacks() |> declared([one, two, angel])
    s = finish(s)
    assert Enum.map([one, two, angel, home], &elem(size(s, &1), 0)) == [3, 3, 4, 2]
  end

  test "Tempered Steel: your artifact creatures only; damage stays when it goes" do
    {s, a, b} = table()
    {steel, s} = put(s, a, "Tempered Steel")
    {[thopter, bears], s} = put_all(s, a, ["Ornithopter", "Grizzly Bears"])
    {theirs, s} = put(s, b, "Ornithopter")
    assert size(s, thopter) == {2, 4} and size(s, bears) == {2, 2} and size(s, theirs) == {0, 2}
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> lands(a, "Mountain", 1) |> cast(bolt, [{:permanent, thopter}]) |> both_pass()
    assert on_battlefield?(s, thopter)
    {disenchant, s} = give(s, a, "Disenchant")
    s = s |> lands(a, "Plains", 2) |> cast(disenchant, [{:permanent, steel}]) |> both_pass()
    refute on_battlefield?(s, thopter)
  end

  describe "Auras" do
    test "Footfall Crater: any land, trample and haste for any creature; cycles for {1}" do
      {s, a, b} = table()
      {theirs, s} = put(s, b, "Grizzly Bears")
      s = lands(s, a, "Mountain", 3)
      [%{id: land} | _] = mine(s, a, "Mountain")
      {crater, s} = give(s, a, "Footfall Crater")
      {cycle, s} = give(s, a, "Footfall Crater")
      s = act!(s, {:cast, crater})
      refute permanent(theirs) in options(s)
      s = s |> act!(permanent(land)) |> pay() |> both_pass()
      s = State.update_permanent(s, land, &%{&1 | tapped: false})
      s = s |> activate(land, 1, [permanent(theirs)]) |> both_pass()
      assert has?(s, theirs, :trample) and has?(s, theirs, :haste)
      hand = length(hand(s, a))
      s = s |> act!({:activate_in_hand, cycle, 0}) |> pay() |> both_pass()
      assert length(hand(s, a)) == hand
      assert "Footfall Crater" in graveyard(s, a)
    end

    test "Quicksilver Dagger: the creature deals it, its controller draws" do
      {s, a, b} = table()
      # Lifelink shows whose damage it is.
      {bears, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, a, "Loxodon Warhammer", attached_to: bears)
      {_, s} = put(s, a, "Quicksilver Dagger", attached_to: bears)
      hand = length(hand(s, a))
      s = act!(s, {:activate, bears, 0})
      refute permanent(bears) in options(s)
      s = s |> act!(player(b)) |> both_pass()
      assert life(s, b) == 19 and life(s, a) == 21
      assert length(hand(s, a)) == hand + 1
      assert activations(s, bears) == []
    end

    test "Strength of the Harvest: an enchantment creature once, by the Aura's controller; or a land" do
      {s, a, b} = table()
      {_, s} = put_all(s, a, ["Courser of Kruphix", "Tempered Steel", "Mind Stone"])
      {_, s} = put_all(s, a, ["Grizzly Bears"])
      {theirs, s} = put(s, b, "Grizzly Bears")
      {card, s} = give(s, a, "Strength of the Harvest")
      {land, s} = give(s, a, "Strength of the Harvest")
      s = s |> lands(a, "Plains", 3) |> cast(card, [{:permanent, theirs}]) |> both_pass()
      # Courser, Steel, Bears and the Aura itself.
      assert size(s, theirs) == {6, 6}
      s = act!(s, {:play_land_back, land})
      [haven] = mine(s, a, "Haven of the Harvest")
      assert haven.tapped
      assert size(s, theirs) == {6, 6}
    end
  end

  describe "Curse of Opulence" do
    test "on the opponent: one Gold for you however many attack, and the Gold makes mana" do
      {s, a, b} = start()
      {ids, s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears"])
      {_, s} = put(s, a, "Curse of Opulence", attached_to: {:player, b})
      s = s |> to_attacks() |> declared(ids)
      assert length(s.stack) == 1
      s = finish(s)
      assert [%{id: gold} = token] = mine(s, a, "Gold")
      assert mine(s, b, "Gold") == [] and token.token
      s = act!(s, {:activate, gold, 1})
      assert State.player(s, a).mana == %{U: 1}
      assert mine(s, a, "Gold") == []
    end

    test "on yourself: the attacking opponent gets one too, unless none attacks any more" do
      for gone? <- [false, true] do
        {s, a, b} = start()
        {_, s} = put(s, a, "Curse of Opulence", attached_to: {:player, a})
        {[one, two], s} = put_all(s, b, ["Grizzly Bears", "Grizzly Bears"])
        {jace, s} = put(s, a, "Vraska, Golgari Queen", counters: %{loyalty: 4})
        s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
        # The other attacks a planeswalker: it isn't attacking the player.
        s = s |> act!({:attack, one}) |> act!({:attack, two, jace}) |> act!(:done)
        s = if gone?, do: buried(s, one, :hand), else: s
        s = finish(s)
        assert length(mine(s, a, "Gold")) == 1
        assert length(mine(s, b, "Gold")) == if(gone?, do: 0, else: 1)
      end
    end

    test "on yourself, the Curse gone in response: the attacker still gets one" do
      {s, a, b} = start()
      {curse, s} = put(s, a, "Curse of Opulence", attached_to: {:player, a})
      {bears, s} = put(s, b, "Grizzly Bears")
      s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
      s = s |> declared([bears]) |> buried(curse) |> finish()
      assert length(mine(s, a, "Gold")) == 1 and length(mine(s, b, "Gold")) == 1
    end

    test "attacking only the planeswalker doesn't trigger it" do
      {s, a, b} = start()
      {bears, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, a, "Curse of Opulence", attached_to: {:player, b})
      {walker, s} = put(s, b, "Vraska, Golgari Queen", counters: %{loyalty: 4})
      s = s |> to_attacks() |> act!({:attack, bears, walker}) |> act!(:done)
      assert s.stack == []
    end
  end

  describe "Innkeeper's Talent" do
    setup do
      {s, a, b} = start()
      {bears, s} = put(s, a, "Grizzly Bears")
      {:ok, s: s, a: a, b: b, bears: bears}
    end

    test "level 1: a counter at your combat; a new Class starts at level 1", c do
      {_, s} = put(c.s, c.a, "Innkeeper's Talent")
      s = pass_until(s, &(&1.stack != [] or &1.pending != nil))
      assert s.step == :beginning_of_combat
      s = finish(s)
      assert counters(s, c.bears, :p1p1) == 1
      refute Enum.any?(options(s), &match?({:activate, _, 1}, &1))
    end

    test "level 2: ward {1} on permanents with counters", c do
      {_, s} = put(c.s, c.a, "Innkeeper's Talent", class_level: 2)
      s = State.update_permanent(s, c.bears, &%{&1 | counters: %{p1p1: 1}})
      {bolt, s} = give(s, c.b, "Lightning Bolt")
      s = lands(s, c.b, "Mountain", 1)
      s = s |> act!(:pass) |> cast(bolt, [{:permanent, c.bears}])
      s = both_pass(s)
      s = finish(s, &no/1)
      assert on_battlefield?(s, c.bears) and "Lightning Bolt" in graveyard(s, c.b)
    end

    test "level 3: your counters are doubled on any permanent; the opponent's aren't", c do
      {_, s} = put(c.s, c.a, "Innkeeper's Talent", class_level: 3)
      {vraska, s} = put(s, c.a, "Vraska, Golgari Queen", counters: %{loyalty: 4})
      {theirs, s} = put(s, c.b, "Grizzly Bears")
      s = pass_until(s, at(1, :main1))
      {repast, s} = give(s, c.a, "Revitalizing Repast")
      {other, s} = give(s, c.b, "Revitalizing Repast")
      s = s |> lands(c.a, "Forest", 3) |> lands(c.b, "Forest", 1)
      s = s |> cast(repast, [{:permanent, theirs}]) |> both_pass()
      assert counters(s, theirs, :p1p1) == 2
      s = s |> act!(:pass) |> cast(other, [{:permanent, c.bears}]) |> both_pass()
      assert counters(s, c.bears, :p1p1) == 1
      # A planeswalker's cost too, a Saga's lore counter, and what a permanent enters with.
      s = s |> act!({:activate, vraska, 0}) |> finish(&no/1)
      assert counters(s, vraska, :loyalty) == 8
      {song, s} = give(s, c.a, "Song of Freyalise")
      s = s |> cast(song) |> both_pass()
      assert length(s.stack) == 2
      [%{id: song}] = mine(s, c.a, "Song of Freyalise")
      assert counters(s, song, :lore) == 2
      {dawn, s} = give(finish(s), c.a, "Dawn of a New Age")
      s = s |> lands(c.a, "Plains", 2) |> cast(dawn) |> finish()
      [%{id: dawn}] = mine(s, c.a, "Dawn of a New Age")
      assert counters(s, dawn, :hope) == 2
    end
  end

  describe "Sagas" do
    test "Song of Freyalise: mana until your next turn, for the creatures there then" do
      {s, a, _} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {song, s} = give(s, a, "Song of Freyalise")
      s = s |> lands(a, "Forest", 2) |> cast(song) |> both_pass() |> both_pass()
      {later, s} = put(s, a, "Grizzly Bears")
      assert length(activations(s, bears)) == 5
      assert activations(s, later) == []
      s = pass_until(s, &(&1.turn == 2 and &1.priority == a))
      assert length(activations(s, bears)) == 5
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.priority == a))
      assert activations(s, bears) == []
      s = s |> pass_until(&(&1.turn == 5 and &1.step == :main1 and &1.stack != []))
      s = both_pass(s)
      assert mine(s, a, "Song of Freyalise") == []

      for id <- [bears, later] do
        assert size(s, id) == {3, 3}
        assert Enum.all?([:vigilance, :trample, :indestructible], &has?(s, id, &1))
      end

      {new, s} = put(s, a, "Grizzly Bears")
      refute has?(s, new, :trample)
      s = pass_until(s, &(&1.turn == 6))
      refute has?(s, bears, :indestructible)
      assert size(s, bears) == {3, 3}
    end

    test "Thunder of Unity: two cards and 2 life; then a drain for each creature that turn only" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Thunder of Unity")
      hand = length(hand(s, a))
      s = s |> rich(a) |> cast(card) |> both_pass() |> both_pass()
      assert length(hand(s, a)) == hand + 1 and life(s, a) == 18
      s = pass_until(s, &(&1.turn == 3 and &1.step == :main1))
      s = finish(s)
      {raise, s} = give(s, a, "Raise the Alarm")
      s = s |> cast(raise) |> finish()
      assert {life(s, a), life(s, b)} == {20, 18}
      s = pass_until(s, at(4, :main1))
      {thopter, s} = give(s, b, "Ornithopter")
      s = s |> cast(thopter) |> finish()
      {raise, s} = give(s, a, "Raise the Alarm")
      s = s |> act!(:pass) |> cast(raise) |> finish()
      assert {life(s, a), life(s, b)} == {20, 18}
      s = pass_until(s, &(&1.turn == 5 and &1.step == :main1))
      s = finish(s)
      assert mine(s, a, "Thunder of Unity") == []
      {thopter, s} = give(s, a, "Ornithopter")
      s = s |> cast(thopter) |> finish()
      assert {life(s, a), life(s, b)} == {21, 17}
    end
  end
end
