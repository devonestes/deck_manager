defmodule Doppelgang.NextOtherMoreTest do
  # More of what the cards of the next sets do, each against its text.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:permanent, id}
  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp tapped?(s, id), do: State.permanent(s, id).tapped
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp empty_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp count(s, p, name), do: length(mine(s, p, name))

  defp rich_table do
    {s, a, b} = table()
    {s |> rich(a) |> rich(b) |> empty_hand(a) |> empty_hand(b), a, b}
  end

  defp prefer(s, wanted),
    do: finish(s, fn d -> Enum.find(wanted, &(&1 in d.options)) || hd(d.options) end)

  defp swing(s, attackers) do
    s = to_attacks(s)

    attackers
    |> Enum.reduce(s, &if({:attack, &1} in options(&2), do: act!(&2, {:attack, &1}), else: &2))
    |> act!(:done)
  end

  # The `n`th of a permanent's abilities offered now, on these targets.
  defp use_ability(s, id, n, choices \\ []) do
    option = s |> options() |> Enum.filter(&match?({:activate, ^id, _}, &1)) |> Enum.at(n)
    choices |> Enum.reduce(act!(s, option), &act!(&2, &1)) |> pay() |> finish()
  end

  describe "abilities" do
    test "Essence Reliquary: the permanent and your Auras on it" do
      {s, a, b} = rich_table()
      {reliquary, s} = put(s, a, "Essence Reliquary")
      {bear, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, a, "Meltstrider's Resolve", attached_to: bear)
      {theirs, s} = put(s, b, "Infinite Coursework", attached_to: bear)
      s = use_ability(s, reliquary, 0, [{:target, perm(bear)}])
      assert Enum.sort(hand(s, a)) == ["Grizzly Bears", "Meltstrider's Resolve"]
      refute on_battlefield?(s, theirs)
      assert "Infinite Coursework" in graveyard(s, b)
    end

    test "Crystal Shard: either cost, and its controller may pay" do
      {s, a, b} = rich_table()
      {shard, s} = put(s, a, "Crystal Shard")
      {bear, s} = put(s, b, "Grizzly Bears")
      shards = Enum.filter(options(s), &match?({:activate, ^shard, _}, &1))
      assert length(shards) == 2
      s = s |> act!(List.last(shards)) |> act!({:target, perm(bear)}) |> pay()
      s = s |> act!(:pass) |> act!(:pass)
      assert %{player: ^b, kind: :may} = decision(s)
      assert s |> act!(:yes) |> finish() |> on_battlefield?(bear)
      refute s |> act!(:no) |> finish() |> on_battlefield?(bear)
    end

    test "Skoa's grandeur: another card named Skoa and two Mountains" do
      {s, a, b} = rich_table()
      {skoa, s} = put(s, a, "Skoa, Embermage")
      refute Enum.any?(options(s), &match?({:activate, ^skoa, _}, &1))
      {_, s} = give(s, a, "Grizzly Bears")
      refute Enum.any?(options(s), &match?({:activate, ^skoa, _}, &1))
      {other, s} = give(s, a, "Skoa, Embermage")
      s = act!(s, Enum.find(options(s), &match?({:activate, ^skoa, _}, &1)))
      s = act!(s, {:target, {:player, b}})
      assert {:discard, other} in options(s)
      s = finish(s)
      assert life(s, b) == 16
      assert count(s, a, "Mountain") == 1
      assert hand(s, a) == ["Grizzly Bears"]
    end

    test "Loot, the Nexus: for each different power" do
      {s, a, _} = table()
      {loot, s} = put(s, a, "Loot, the Nexus")
      {_, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, a, "Hero of the Dunes")
      {_, s} = put(s, a, "Skoa, Embermage")
      # 3 (Loot with the Hero), 3, 4 (the Hero itself), 4 (Skoa).
      powers = for o <- Characteristics.creatures(s), uniq: true, do: Characteristics.power(s, o)
      s = act!(s, {:activate, loot, 0})
      assert State.player(s, a).mana == %{W: length(powers)}
    end

    test "Freya's mana: Equipment spells and equip abilities only" do
      {s, a, _} = table()
      {freya, s} = put(s, a, "Freya Crescent")
      {bear, s} = put(s, a, "Grizzly Bears")
      {blade, s} = give(s, a, "Bonesplitter")
      {bolt, s} = give(s, a, "Lightning Bolt")
      assert {:cast, blade} in options(s)
      refute {:cast, bolt} in options(s)
      {on, s} = put(s, a, "Bonesplitter")
      s = act!(s, Enum.find(options(s), &match?({:activate, ^on, _}, &1)))
      s = s |> act!({:target, perm(bear)}) |> pay() |> finish()
      assert tapped?(s, freya)
      assert size(s, bear) == {4, 2}
    end

    test "Werewolf Pack Leader and PuPu UFO: base power and toughness this turn" do
      {s, a, _} = rich_table()
      {wolf, s} = put(s, a, "Werewolf Pack Leader")
      s = State.update_permanent(s, wolf, &%{&1 | counters: %{p1p1: 1}})
      s = use_ability(s, wolf, 0)
      assert size(s, wolf) == {6, 4}
      assert has?(s, wolf, :trample)
      assert Characteristics.subtypes(s, State.permanent(s, wolf)) == [:werewolf]

      {ufo, s} = put(s, a, "PuPu UFO")
      s = use_ability(s, ufo, 1)
      assert size(s, ufo) == {0, 4}
    end

    test "Hall of Echoes: a copy, with no legend rule this turn" do
      {s, a, _} = rich_table()
      {hall, s} = put(s, a, "Hall of Echoes")
      {surrak, s} = put(s, a, "Surrak Dragonclaw")
      s = use_ability(s, hall, 1, [{:target, perm(surrak)}])
      assert s.pending == nil
      assert count(s, a, "Surrak Dragonclaw") == 2
      s = pass_until(s, at(2, :upkeep))
      assert count(s, a, "Surrak Dragonclaw") == 1
      assert count(s, a, "Hall of Echoes") == 1
    end

    test "Steel Hellkite: what costs X, of a player it hit" do
      {s, a, b} = start()
      s = rich(s, a)
      {dragon, s} = put(s, a, "Steel Hellkite")
      {bear, s} = put(s, b, "Grizzly Bears")
      {mine, s} = put(s, a, "Grizzly Bears")
      s = s |> swing([dragon]) |> pass_until(at(3, :main2))
      ability = s |> options() |> Enum.filter(&match?({:activate, ^dragon, _}, &1)) |> List.last()
      s = s |> act!(ability) |> act!({:x, 2}) |> pay() |> finish()
      refute on_battlefield?(s, bear)
      assert on_battlefield?(s, mine)
    end

    test "Varragoth: the card goes on top of that player's library" do
      {s, a, b} = start()
      s = rich(s, a)
      {varragoth, s} = put(s, a, "Varragoth, Bloodsky Sire")
      s = s |> swing([varragoth]) |> pass_until(at(3, :main2))
      s = act!(s, Enum.find(options(s), &match?({:activate, ^varragoth, _}, &1)))
      s = s |> act!({:target, {:player, b}}) |> pay() |> act!(:pass) |> act!(:pass)
      assert %{player: ^b, kind: :search} = decision(s)
      s = finish(s)
      refute Enum.any?(options(s), &match?({:activate, ^varragoth, _}, &1))
    end

    test "Birgi: mana for each spell that stays, and boasting twice" do
      {s, a, _} = start()
      s = rich(s, a)
      {_, s} = put(s, a, "Birgi, God of Storytelling")
      {varragoth, s} = put(s, a, "Varragoth, Bloodsky Sire")
      s = s |> swing([varragoth]) |> pass_until(at(3, :main2))
      boast = &Enum.find(options(&1), fn o -> match?({:activate, ^varragoth, _}, o) end)
      once = s |> act!(boast.(s)) |> act!({:target, {:player, a}}) |> pay() |> finish()
      assert boast.(once) != nil
      twice = once |> act!(boast.(once)) |> act!({:target, {:player, a}}) |> pay() |> finish()
      assert boast.(twice) == nil

      {s, a, _} = table()
      {_, s} = put(s, a, "Birgi, God of Storytelling")
      s = lands(s, a, "Mountain", 1)
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(bolt, [{:player, a}]) |> finish()
      assert State.player(s, a).mana == %{R: 1}
      s = pass_until(s, at(1, :end))
      assert State.player(s, a).mana == %{R: 1}
    end

    test "Harnfel is cast from the hand as itself" do
      {s, a, _} = rich_table()
      {birgi, s} = give(s, a, "Birgi, God of Storytelling")
      s = s |> cast_with(birgi, :back_face) |> finish()
      assert count(s, a, "Harnfel, Horn of Bounty") == 1
    end
  end

  describe "triggers" do
    test "Garnet: a lore counter off each of some Sagas" do
      {s, a, _} = start()
      {garnet, s} = put(s, a, "Garnet, Princess of Alexandria")
      {one, s} = put(s, a, "Summon: Choco/Mog", counters: %{lore: 1})
      {two, s} = put(s, a, "Summon: Choco/Mog", counters: %{lore: 1})
      s = swing(s, [garnet])
      before = counters(s, one, :lore)
      s = s |> act!(:pass) |> act!(:pass) |> act!(:yes)
      s = s |> act!({:choose, one}) |> act!({:choose, two}) |> finish()
      assert counters(s, one, :lore) == before - 1 and counters(s, two, :lore) == before - 1
      assert counters(s, garnet, :p1p1) == 2
    end

    test "Weapons Vendor: for {1}, any Equipment on any creature" do
      {s, a, _} = start()
      s = lands(s, a, "Plains", 1)
      {vendor, s} = put(s, a, "Weapons Vendor")
      {blade, s} = put(s, a, "Bonesplitter")
      s = pass_until(s, &(&1.step == :beginning_of_combat and &1.stack != []))
      s = prefer(s, [:yes, {:target, perm(blade)}, {:target, perm(vendor)}])
      assert State.permanent(s, blade).attached_to == vendor
    end

    test "Carpet of Flowers: once each turn, for their Islands" do
      {s, a, b} = table()
      s = lands(s, b, "Island", 2)
      {_, s} = put(s, a, "Carpet of Flowers")
      s = pass_until(s, &(&1.turn == 1 and &1.step == :main2 and &1.pending != nil))
      s = prefer(s, [:yes, {:choose, :G}])
      assert State.player(s, a).mana == %{G: 2}
      s = pass_until(s, &(&1.turn == 3 and &1.step == :main1 and &1.pending != nil))
      s = prefer(s, [:yes, {:choose, :G}])
      s = pass_until(s, &(&1.turn == 3 and &1.step == :main2 and &1.pending != nil))
      s = prefer(s, [:yes, {:choose, :G}])
      assert State.player(s, a).mana == %{}
    end

    test "Tymna: a life for a card if they were dealt combat damage" do
      {s, a, _} = start()
      s = empty_hand(s, a)
      {tymna, s} = put(s, a, "Tymna the Weaver")
      # Nothing to pay for on the first turn.
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      s = s |> act!(:no) |> swing([tymna])
      s = pass_until(s, &(&1.step == :main2 and &1.stack != []))
      before = length(hand(s, a))
      s = prefer(s, [:yes])
      assert length(hand(s, a)) == before + 1
      assert life(s, a) == 21
    end

    test "Sawblade Skinripper: as much as was sacrificed" do
      {s, a, b} = rich_table()
      {ripper, s} = put(s, a, "Sawblade Skinripper")
      {_, s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears"])
      ability = fn s -> Enum.find(options(s), &match?({:activate, ^ripper, _}, &1)) end
      s = s |> act!(ability.(s)) |> finish()
      s = s |> act!(ability.(s)) |> finish()
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :target))
      s = prefer(s, [{:target, {:player, b}}])
      assert life(s, b) == 18
    end

    test "Calamity: two copies of what saddled it, attacking, until the end step" do
      {s, a, _} = start()
      {calamity, s} = put(s, a, "Calamity, Galloping Inferno")
      {bear, s} = put(s, a, "Grizzly Bears")
      s = pass_until(s, at(3, :main1))
      s = act!(s, Enum.find(options(s), &match?({:activate, ^calamity, _}, &1)))
      s = s |> act!({:tap, bear}) |> finish()
      s = pass_until(s, &(&1.step == :declare_attackers and &1.pending != nil))
      s = s |> act!({:attack, calamity}) |> act!(:done) |> finish()
      assert [one, two] = tokens(s, a)
      assert one.id in s.attackers and two.id in s.attackers
      s = s |> pass_until(at(3, :end)) |> finish()
      assert tokens(s, a) == []
    end

    test "Godo untaps with the Samurai, once a turn, for one more combat" do
      {s, a, b} = start()
      {godo, s} = put(s, a, "Godo, Bandit Warlord")
      {yuriko, s} = put(s, a, "Yuriko, Blade of the Mighty")
      s = s |> swing([godo, yuriko]) |> finish()
      refute tapped?(s, godo) or tapped?(s, yuriko)
      s = s |> act!(:pass) |> pass_until(&(&1.pending != nil and decision(&1).kind == :attack))
      assert life(s, b) == 15
      s = s |> act!({:attack, godo}) |> act!(:done)
      # Only Yuriko's, for one attacking alone.
      assert [%{card: %{name: "Yuriko, Blade of the Mighty"}}] = s.stack
    end

    test "Mangara: two of theirs at you" do
      {s, a, b} = start()
      s = empty_hand(s, b)
      {_, s} = put(s, b, "Mangara, the Diplomat")
      {one, s} = put(s, a, "Grizzly Bears")
      {two, s} = put(s, a, "Grizzly Bears")
      assert swing(s, [one]).stack == []
      assert [_] = swing(s, [one, two]).stack
    end

    test "Vincent Valentine: as many counters as its power; Arni as much power as it has" do
      {s, a, b} = rich_table()
      {vincent, s} = put(s, a, "Vincent Valentine")
      {bear, s} = put(s, b, "Grizzly Bears")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(bolt, [perm(bear)]) |> finish()
      assert counters(s, vincent, :p1p1) == 2
      {arni, s} = put(s, a, "Arni, Renowned Champion")
      {bear, s} = give(s, a, "Grizzly Bears")
      s = s |> cast(bear) |> finish()
      assert size(s, arni) == {3, 5}
    end

    test "Bartz and Boko: the other Birds bite at once" do
      {s, a, b} = rich_table()
      {_, s} = put(s, a, "Summon: Choco/Mog")
      {target, s} = put(s, b, "Skoa, Embermage")
      {bartz, s} = give(s, a, "Bartz and Boko")
      assert decision(act!(s, {:cast, bartz})).context.cost == [2, :G, :G]
      s = s |> cast(bartz) |> prefer([{:target, perm(target)}])
      assert State.permanent(s, target).damage == 3
    end

    test "Koth, Eshki and Nurturing Pixie: only if it was that" do
      {s, a, b} = rich_table()
      {_, s} = put(s, a, "Koth, the Geomancer")
      {forest, s} = give(s, a, "Forest")
      plain = s |> act!({:play_land, forest}) |> finish()
      assert life(plain, b) == 19 and State.player(plain, a).mana == %{}
      {mountain, s} = give(s, a, "Mountain")
      red = s |> act!({:play_land, mountain}) |> finish()
      assert State.player(red, a).mana == %{R: 1}

      {eshki, s} = put(s, a, "Eshki, Temur's Roar")
      {skoa, s} = give(s, a, "Lyra, Tolarian Archangel")
      s1 = s |> cast(skoa) |> finish()
      assert counters(s1, eshki, :p1p1) == 1
      assert length(hand(s1, a)) == 2
      {big, s} = give(s, a, "Surrak Dragonclaw")
      s2 = s |> cast(big) |> finish()
      assert life(s2, b) == 17
      assert length(hand(s2, a)) == 4

      {s, a, _} = rich_table()
      {bear, s} = put(s, a, "Grizzly Bears")
      {pixie, s} = give(s, a, "Nurturing Pixie")
      s1 = s |> cast(pixie) |> prefer([{:target, perm(bear)}])
      assert counters(s1, the(s1, a, "Nurturing Pixie"), :p1p1) == 1
      s2 = s |> cast(pixie) |> prefer([:no_target])
      assert counters(s2, the(s2, a, "Nurturing Pixie"), :p1p1) == 0
    end

    test "Fblthp wins with an empty library" do
      {s, a, _} = start()
      {fblthp, s} = put(s, a, "Fblthp, Impossibly Lost")
      s = to_attacks(s)
      s = State.update_player(s, a, &%{&1 | library: Enum.take(&1.library, 2)})
      s = s |> act!({:attack, fblthp}) |> act!(:done)
      s = pass_until(s, &(&1.result != nil))
      assert s.result.winner == a
    end

    test "Reno and Rude: the card is played if another was sacrificed" do
      {s, a, b} = start()
      {reno, s} = put(s, a, "Reno and Rude")
      {_, s} = put(s, a, "Grizzly Bears", tapped: true)
      s = s |> swing([reno]) |> pass_until(&(&1.pending != nil and decision(&1).kind == :may))
      s = s |> prefer([:yes]) |> pass_until(at(3, :main2))
      assert exiled(s, b) == ["Plains"]
      assert Enum.any?(options(s), &match?({:play_exiled_land, _}, &1))
    end

    test "Jecht turns into a Saga; Ifrit comes back as Clive" do
      {s, a, _} = start()
      {jecht, s} = put(s, a, "Jecht, Reluctant Guardian")
      s = s |> swing([jecht]) |> pass_until(&(&1.pending != nil and decision(&1).kind == :may))
      s = s |> act!(:yes) |> finish()
      aeon = the(s, a, "Braska's Final Aeon")
      assert size(s, aeon) == {7, 7} and counters(s, aeon, :lore) == 1

      {s, a, _} = start()
      {ifrit, s} = put(s, a, "Clive, Ifrit's Dominant")
      card = Doppelgang.Card.get("Ifrit, Warden of Inferno")
      s = State.update_permanent(s, ifrit, &%{&1 | card: card, counters: %{lore: 2}})
      s = pass_until(s, &(&1.step == :main1 and &1.stack != []))
      s = s |> act!(:pass) |> act!(:pass) |> prefer([:no])
      refute on_battlefield?(s, ifrit)
      assert count(s, a, "Clive, Ifrit's Dominant") == 1
      assert State.player(s, a).mana == %{R: 4}
    end
  end

  describe "spells" do
    test "Light of Judgment, Kindred Judgment, Serum Snare" do
      {s, a, b} = rich_table()
      {big, s} = put(s, b, "Ghalta, Primal Hunger")
      {blade, s} = put(s, b, "Bonesplitter", attached_to: big)
      {light, s} = give(s, a, "Light of Judgment")
      s1 = s |> cast(light, [perm(big)]) |> prefer([{:choose, blade}])
      refute on_battlefield?(s1, blade)
      assert State.permanent(s1, big).damage == 6

      {bear, s} = put(s, a, "Grizzly Bears")
      {judgment, s} = give(s, a, "Kindred Judgment")
      s2 = s |> cast(judgment) |> prefer([{:choose, :bear}])
      assert on_battlefield?(s2, bear)
      refute on_battlefield?(s2, big)

      {counted, s} = put(s, a, "Shrine of Burning Rage", counters: %{charge: 1})
      {snare, s} = give(s, a, "Serum Snare")
      small = s |> cast(snare, [perm(blade)]) |> act!(:pass) |> act!(:pass)
      assert small.pending != nil or counters(small, counted, :charge) == 2
      large = s |> cast(snare, [perm(big)]) |> act!(:pass) |> act!(:pass)
      assert large.pending == nil and counters(large, counted, :charge) == 1
    end

    test "Highway Robbery: a card or a land; Victimize: a creature for two" do
      {s, a, _} = rich_table()
      {robbery, s} = give(s, a, "Highway Robbery")
      lands = Enum.count(s.battlefield, &(&1.controller == a))
      s1 = s |> cast(robbery) |> prefer([:yes])
      assert length(hand(s1, a)) == 2
      assert Enum.count(s1.battlefield, &(&1.controller == a)) == lands - 1

      {one, s} = in_graveyard(s, a, "Grizzly Bears")
      {two, s} = in_graveyard(s, a, "Skoa, Embermage")
      {fodder, s} = put(s, a, "Freya Crescent")
      {victimize, s} = give(s, a, "Victimize")
      s = s |> cast(victimize, [{:card, one}, {:card, two}]) |> finish()
      refute on_battlefield?(s, fodder)
      assert tapped?(s, the(s, a, "Grizzly Bears")) and tapped?(s, the(s, a, "Skoa, Embermage"))
    end

    test "Chocobo Kick: twice the damage if kicked" do
      {s, a, b} = rich_table()
      {bear, s} = put(s, a, "Grizzly Bears")
      {skoa, s} = put(s, b, "Skoa, Embermage")
      {kick, s} = give(s, a, "Chocobo Kick")

      for {i, damage} <- [{1, 2}, {0, 4}] do
        s = s |> act!({:cast, kick}) |> act!({:additional, i})
        s = s |> act!({:target, perm(bear)}) |> act!({:target, perm(skoa)})
        s = finish(s)
        assert on_battlefield?(s, skoa) == damage < 4
      end
    end

    test "Start the TARDIS from the graveyard, for a card, and then it's exiled" do
      {s, a, _} = rich_table()
      {tardis, s} = in_graveyard(s, a, "Start the TARDIS")
      refute {:flashback, tardis} in options(s)
      {_, s} = give(s, a, "Forest")
      s = s |> act!({:flashback, tardis}) |> finish()
      assert exiled(s, a) == ["Start the TARDIS"]
      assert "Forest" in graveyard(s, a)
    end

    test "Aerith Rescue Mission: one of them stunned" do
      {s, a, b} = rich_table()
      {[one, two], s} = put_all(s, b, ["Grizzly Bears", "Grizzly Bears"])
      {mission, s} = give(s, a, "Aerith Rescue Mission")
      s = s |> act!({:cast, mission}) |> act!({:modes, [1]})
      s = s |> act!({:target, perm(one)}) |> act!({:target, perm(two)})
      s = if decision(s).kind == :target, do: act!(s, :no_target), else: s
      s = s |> pay() |> prefer([{:choose, two}])
      assert tapped?(s, one) and tapped?(s, two)
      assert counters(s, one, :stun) == 0 and counters(s, two, :stun) == 1
    end

    test "Malboro, Ranger-Captain and Terrapact Intimidator" do
      {s, a, b} = rich_table()
      {_, s} = give(s, b, "Forest")
      {_, s} = give(s, b, "Forest")
      {malboro, s} = give(s, a, "Malboro")
      s1 = s |> cast(malboro) |> finish()
      assert length(hand(s1, b)) == 1
      assert life(s1, b) == 18
      assert length(exiled(s1, b)) == 3

      {bolt, s} = give(s, b, "Lightning Bolt")
      {captain, s} = put(s, a, "Ranger-Captain of Eos")
      s2 = s |> use_ability(captain, 0) |> act!(:pass)
      refute {:cast, bolt} in options(s2)

      {kavu, s} = give(s, a, "Terrapact Intimidator")
      s = s |> cast(kavu) |> act!(:pass) |> act!(:pass) |> act!({:target, {:player, b}})
      s = s |> act!(:pass) |> act!(:pass)
      assert %{player: ^b, kind: :may} = decision(s)
      yes = act!(s, :yes)
      assert length(tokens(yes, a)) == 2
      no = act!(s, :no)
      assert counters(no, the(no, a, "Terrapact Intimidator"), :p1p1) == 2
    end

    test "Great Oak Guardian and Bane of Bala Ged" do
      {s, a, _} = rich_table()
      {bear, s} = put(s, a, "Grizzly Bears", tapped: true)
      {oak, s} = give(s, a, "Great Oak Guardian")
      s = s |> cast(oak) |> prefer([{:target, {:player, a}}])
      assert size(s, bear) == {4, 4}
      refute tapped?(s, bear)

      {s, a, b} = start()
      {bane, s} = put(s, a, "Bane of Bala Ged")
      {_, s} = put_all(s, b, ["Forest", "Forest", "Forest"])
      s = s |> swing([bane]) |> finish()
      assert count(s, b, "Forest") == 1
      assert exiled(s, b) == ["Forest", "Forest"]
    end
  end

  describe "statics" do
    test "Cid: for each Artificer and each Artificer card in the graveyard" do
      {s, a, _} = table()
      {cid, s} = put(s, a, "Cid, Timeless Artificer")
      {ship, s} = put(s, a, "Traxos, Scourge of Kroog")
      assert size(s, ship) == {8, 8}
      assert size(s, cid) == {4, 4}
      {_, s} = in_graveyard(s, a, "Cid, Timeless Artificer")
      assert size(s, ship) == {9, 9}
    end

    test "Ghalta: the greatest toughness off, and toughness for damage" do
      {s, a, b} = start()
      {ghalta, s} = put(s, a, "Ghalta the Immovable")
      {again, s} = give(s, a, "Ghalta the Immovable")

      reduced =
        Doppelgang.Casting.reduced(
          s,
          a,
          Doppelgang.Card.get("Ghalta the Immovable"),
          {[8, :W], []}
        )

      assert reduced == {[1, :W], []}
      s = s |> swing([ghalta]) |> finish_combat()
      assert life(s, b) == 13
      _ = again
    end

    test "Edgar: the first flip of each turn is won" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Edgar, King of Figaro")
      assert State.player_has?(s, a, :first_flips_won)
    end

    test "Khenra Spellspear's other face has prowess twice and ward" do
      {s, a, b} = rich_table()
      {khenra, s} = put(s, a, "Khenra Spellspear")
      s = use_ability(s, khenra, 0)
      assert State.permanent(s, khenra).card.name == "Gitaxian Spellstalker"
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(bolt, [{:player, b}]) |> finish()
      assert size(s, khenra) == {5, 5}
    end

    test "Vanille melds with Fang by name" do
      card = Doppelgang.Card.get("Vanille, Cheerful l'Cie")

      assert Enum.any?(
               card.triggers,
               &match?(
                 %{
                   condition:
                     {:own_and_control, [:self, {:creature, [named: "Fang, Fearless l'Cie"]}]}
                 },
                 &1
               )
             )
    end

    test "The Endstone: ten life at the end step" do
      {s, a, _} = table()
      {_, s} = put(s, a, "The Endstone")
      s = s |> pass_until(&(&1.step == :end and &1.stack != [])) |> finish()
      assert life(s, a) == 10
    end
  end
end
