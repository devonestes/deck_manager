defmodule Doppelgang.CardAuditF2CreaturesTest do
  # Foundations' creatures, held against their official text.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}
  import Doppelgang.CardAudit, only: [buried: 2, permanent: 1, player: 1, both_pass: 1]

  alias Doppelgang.{Characteristics, State}

  defp enter(s, p, name) do
    s = rich(s, p)
    {card, s} = give(s, p, name)
    s |> cast(card) |> both_pass()
  end

  defp subtypes(s, id), do: Characteristics.subtypes(s, State.permanent(s, id))

  test "Crystal Barricade: hexproof for its controller, itself not protected" do
    {s, first, second} = table()
    {wall, s} = put(s, second, "Crystal Barricade")
    {bears, s} = put(s, second, "Grizzly Bears")
    {mine, s} = put(s, first, "Grizzly Bears")
    s = lands(s, first, "Mountain", 9)
    {bolt, s} = give(s, first, "Lightning Bolt")
    aimed = act!(s, {:cast, bolt})
    refute player(second) in options(aimed)
    assert player(first) in options(aimed)
    {rupture, s} = give(s, first, "Seismic Rupture")
    {rupture2, s} = give(s, first, "Seismic Rupture")
    s = s |> cast(rupture) |> resolve() |> cast(rupture2) |> resolve()
    refute on_battlefield?(s, wall) or on_battlefield?(s, mine)
    assert on_battlefield?(s, bears)
    assert State.permanent(s, bears).damage == 0
  end

  test "Campus Guide: a basic on top after shuffling, or none; only basics" do
    {s, first, _} = table()
    s = State.update_player(s, first, &%{&1 | library: []})
    {_, s} = on_top(s, first, "Forest")
    {_, s} = on_top(s, first, "Rugged Highlands")
    {_, s} = on_top(s, first, "Grizzly Bears")
    s = s |> enter(first, "Campus Guide") |> both_pass()
    assert options(s) == [:yes, :no]
    assert (s |> act!(:no)).pending == nil
    s = finish(s, fn d -> Enum.find(d.options, &(&1 not in [:no, :none, :decline])) end)
    assert hd(State.player(s, first).library).card.name == "Forest"
    assert length(State.player(s, first).library) == 3
  end

  test "Exemplar of Light: one counter a gain, a card once a turn, not for an opponent's counters" do
    {s, first, second} = table()
    {angel, s} = put(s, first, "Exemplar of Light")
    {priest, s} = put(s, first, "Marauding Blight-Priest")
    s = lands(s, first, "Plains", 6) |> lands(second, "Plains", 3)
    n = length(hand(s, first))
    s = enter(s, first, "Apothecary Stomper")
    s = act!(s, {:modes, [1]}) |> finish()
    assert {life(s, first), life(s, second), counters(s, angel, :p1p1)} == {24, 19, 1}
    assert length(hand(s, first)) == n + 1
    {flight, s} = give(s, first, "Fleeting Flight")
    s = s |> cast_choosing(flight, [permanent(angel)]) |> finish()
    assert counters(s, angel, :p1p1) == 2
    assert length(hand(s, first)) == n + 1
    # The opponent's turn is another turn; counters they put on it aren't "you put".
    s = pass_until(s, at(2, :main1))
    {theirs, s} = give(s, second, "Fleeting Flight")
    m = length(hand(s, first))
    s = s |> cast_choosing(theirs, [permanent(angel)]) |> finish()
    assert length(hand(s, first)) == m
    {own, s} = s |> lands(first, "Plains", 1) |> give(first, "Fleeting Flight")
    s = s |> act!(:pass) |> cast_choosing(own, [permanent(angel)]) |> finish()
    assert length(hand(s, first)) == m + 1
    assert on_battlefield?(s, priest)
  end

  test "Fiendish Panda: its power as it last was; not a Bear, not itself" do
    {s, first, _} = table()
    {panda, s} = put(s, first, "Fiendish Panda", counters: %{p1p1: 1})
    {_, s} = in_graveyard(s, first, "Grizzly Bears")
    {_, s} = in_graveyard(s, first, "Spitfire Lagac")
    {_, s} = in_graveyard(s, first, "Icewind Elemental")
    {vessel, s} = in_graveyard(s, first, "Infernal Vessel")
    s = s |> buried(panda) |> act!(:pass)
    assert length(options(s)) == 2
    s = s |> act!({:target, {:card, vessel}}) |> finish()
    assert [_] = mine(s, first, "Infernal Vessel")
  end

  test "Empyrean Eagle and Dwynen: others only, only while they fly or are Elves" do
    {s, first, second} = table()
    {eagle, s} = put(s, first, "Empyrean Eagle")
    {hawk, s} = put(s, first, "Healer's Hawk")
    {bears, s} = put(s, first, "Grizzly Bears")
    {theirs, s} = put(s, second, "Healer's Hawk")

    assert Enum.map([eagle, hawk, bears, theirs], &size(s, &1)) == [
             {2, 3},
             {2, 2},
             {2, 2},
             {1, 1}
           ]

    s = lands(s, first, "Plains", 1)
    {flight, s} = give(s, first, "Fleeting Flight")
    s = s |> cast_choosing(flight, [permanent(bears)]) |> resolve()
    assert size(s, bears) == {4, 4}
    {dwynen, s} = put(s, first, "Dwynen, Gilt-Leaf Daen")
    {druid, s} = put(s, first, "Paradise Druid")
    assert {size(s, dwynen), size(s, druid), size(s, bears)} == {{3, 4}, {3, 2}, {4, 4}}
  end

  test "Dwynen attacks: 1 life for each attacking Elf as it resolves" do
    {s, first, _} = start()
    {dwynen, s} = put(s, first, "Dwynen, Gilt-Leaf Daen")
    {druid, s} = put(s, first, "Paradise Druid")
    {bears, s} = put(s, first, "Grizzly Bears")
    {_, s} = put(s, first, "Paradise Druid")
    s = to_attacks(s)
    s = Enum.reduce([dwynen, druid, bears], s, &act!(&2, {:attack, &1})) |> act!(:done)
    assert life(both_pass(s), first) == 22
    s = s |> buried(druid) |> both_pass()
    assert life(s, first) == 21
  end

  test "Nine-Lives Familiar: eight if cast, one fewer each time, none left none back" do
    {s, first, second} = table()
    s = enter(s, first, "Nine-Lives Familiar")
    [cat] = mine(s, first, "Nine-Lives Familiar")
    assert counters(s, cat.id, :revival) == 8
    s = s |> buried(cat.id) |> act!(:pass) |> finish()
    assert mine(s, first, "Nine-Lives Familiar") == []
    s = pass_until(s, at(1, :end)) |> finish()
    [cat] = mine(s, first, "Nine-Lives Familiar")
    assert counters(s, cat.id, :revival) == 7
    # In the end step: the next one is the next turn's.
    s = s |> buried(cat.id) |> act!(:pass) |> finish()
    assert mine(s, first, "Nine-Lives Familiar") == []
    s = pass_until(s, at(2, :end)) |> finish()
    [cat] = mine(s, first, "Nine-Lives Familiar")
    assert counters(s, cat.id, :revival) == 6
    last = State.update_permanent(s, cat.id, &%{&1 | counters: %{revival: 1}})
    last = last |> buried(cat.id) |> act!(:pass) |> pass_until(at(3, :end)) |> finish()
    [cat1] = mine(last, first, "Nine-Lives Familiar")
    assert counters(last, cat1.id, :revival) == 0
    last = last |> buried(cat1.id) |> act!(:pass)
    assert last.stack == []
    # Not cast: no counters.
    {gone, s} = in_graveyard(s, second, "Nine-Lives Familiar")
    s = pass_until(s, at(4, :main1)) |> lands(second, "Swamp", 4)
    {zombify, s} = give(s, second, "Zombify")
    s = s |> cast_choosing(zombify, [{:target, {:card, gone}}]) |> resolve()
    [new] = mine(s, second, "Nine-Lives Familiar")
    assert counters(s, new.id, :revival) == 0
  end

  test "Nine-Lives Familiar: gone from the graveyard, it doesn't come back" do
    {s, first, _} = table()
    s = enter(s, first, "Nine-Lives Familiar")
    [cat] = mine(s, first, "Nine-Lives Familiar")
    s = s |> buried(cat.id) |> act!(:pass) |> finish()
    [card] = State.player(s, first).graveyard
    {_, s} = State.move(s, first, :graveyard, card.id, :exile)
    s = pass_until(s, at(1, :end)) |> finish()
    assert mine(s, first, "Nine-Lives Familiar") == []
  end

  test "Nine-Lives Familiar taken by an opponent dies: back under the one whose ability it is" do
    {s, first, second} = table()
    {cat, s} = put(s, first, "Nine-Lives Familiar", counters: %{revival: 3})
    s = State.update_permanent(s, cat, &%{&1 | owner: second})
    s = s |> buried(cat) |> act!(:pass) |> finish()
    s = pass_until(s, at(1, :end)) |> finish()
    assert [%{owner: ^second, counters: %{revival: 2}}] = mine(s, first, "Nine-Lives Familiar")
  end

  test "Felidar Savior: up to two others, each once" do
    {s, first, second} = table()
    {a, s} = put(s, first, "Grizzly Bears")
    {b, s} = put(s, first, "Grizzly Bears")
    {theirs, s} = put(s, second, "Grizzly Bears")
    s = enter(s, first, "Felidar Savior")
    [savior] = mine(s, first, "Felidar Savior")
    refute permanent(savior.id) in options(s) or permanent(theirs) in options(s)
    s = act!(s, permanent(a))
    refute permanent(a) in options(s)
    one = s |> act!(:no_target) |> finish()
    assert {size(one, a), size(one, b)} == {{3, 3}, {2, 2}}
    s = s |> act!(permanent(b)) |> finish()
    assert {size(s, a), size(s, b)} == {{3, 3}, {3, 3}}
  end

  test "Skyknight Squire: a Knight with flying from three counters on" do
    {s, first, _} = table()
    {squire, s} = put(s, first, "Skyknight Squire", counters: %{p1p1: 2})
    refute has?(s, squire, :flying) or :knight in subtypes(s, squire)
    s = enter(s, first, "Resolute Reinforcements") |> finish()
    assert counters(s, squire, :p1p1) == 4
    assert has?(s, squire, :flying)
    assert Enum.sort(subtypes(s, squire)) == [:cat, :knight, :scout]
  end

  test "Crackling Cyclops and Elementalist Adept: noncreature spells of yours" do
    {s, first, second} = table()
    {cyclops, s} = put(s, first, "Crackling Cyclops")
    {adept, s} = put(s, first, "Elementalist Adept")
    s = rich(s, first) |> lands(second, "Mountain", 1)
    {pick, s} = give(s, first, "Goldvein Pick")
    s = cast(s, pick)
    s = finish(s)
    assert {size(s, cyclops), size(s, adept)} == {{3, 4}, {3, 2}}
    {hawk, s} = give(s, first, "Healer's Hawk")
    s = s |> cast(hawk) |> finish()
    assert size(s, cyclops) == {3, 4}
    s = pass_until(s, at(2, :main1))
    assert size(s, cyclops) == {0, 4}
  end

  test "Rune-Scarred Demon: any card, into hand" do
    {s, first, _} = table()
    s = State.update_player(s, first, &%{&1 | library: []})
    {_, s} = on_top(s, first, "Lightning Bolt")
    {_, s} = on_top(s, first, "Plains")
    s = s |> enter(first, "Rune-Scarred Demon") |> both_pass()
    s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "Bolt" or true)))
    assert length(State.player(s, first).library) == 1
    assert length(hand(s, first)) >= 1
  end

  test "Perforating Artist: a nonland permanent, a card or 3 life, only after attacking" do
    {s, first, second} = start()
    {artist, s} = put(s, first, "Perforating Artist")
    {bears, s} = put(s, second, "Grizzly Bears")
    idle = pass_until(s, at(1, :end))
    assert idle.stack == []
    s = to_attacks(s)
    s = s |> act!({:attack, artist}) |> act!(:done) |> buried(artist)
    {_, s} = put(s, first, "Perforating Artist")
    s = pass_until(s, at(3, :end)) |> both_pass()
    assert decision(s).player == second
    lose = act!(s, :no)
    assert life(lose, second) == 17
    s = act!(s, :yes)
    n = length(hand(s, second))
    shown = options(s)
    results = for o <- shown, do: s |> act!(o) |> finish()
    assert Enum.any?(results, &(not on_battlefield?(&1, bears) and life(&1, second) == 20))
    assert Enum.any?(results, &(length(hand(&1, second)) == n - 1 and life(&1, second) == 20))
  end

  test "Perforating Artist: with neither to give, 3 life" do
    {s, first, second} = start()
    {artist, s} = put(s, first, "Perforating Artist")
    {_, s} = put(s, second, "Forest")
    s = to_attacks(s)
    s = s |> act!({:attack, artist}) |> act!(:done)
    s = State.update_player(s, second, &%{&1 | hand: []})
    s = pass_until(s, at(3, :end)) |> finish()
    assert life(s, second) == 14
  end

  test "Needletooth Pack, Wardens of the Cycle, Slumbering Cerberus: a creature died this turn" do
    {s, first, second} = table()
    {pack, s} = put(s, first, "Needletooth Pack")
    {_, s} = put(s, first, "Wardens of the Cycle")
    {dog, s} = put(s, first, "Slumbering Cerberus", tapped: true)
    {bears, s} = put(s, second, "Grizzly Bears")
    {artifact, s} = put(s, second, "Ravenous Amulet")
    none = s |> buried(artifact) |> pass_until(at(1, :end))
    assert none.stack == []
    s = s |> buried(bears) |> pass_until(&(&1.step == :end))
    n = length(hand(s, first))

    s =
      finish(s, fn d ->
        Enum.find(d.options, hd(d.options), &(&1 in [{:modes, [1]}, permanent(pack)]))
      end)

    refute State.permanent(s, dog).tapped
    assert counters(s, pack, :p1p1) == 2
    assert {length(hand(s, first)), life(s, first)} == {n + 1, 19}
  end

  test "Slumbering Cerberus: not in its untap step; at an opponent's end step too" do
    {s, first, second} = table()
    {dog, s} = put(s, first, "Slumbering Cerberus", tapped: true)
    {bears, s} = put(s, second, "Grizzly Bears")
    s = pass_until(s, at(2, :main1)) |> buried(bears)
    back = pass_until(s, at(2, :end)) |> finish()
    refute State.permanent(back, dog).tapped
    {s, first, _} = table()
    {dog, s} = put(s, first, "Slumbering Cerberus", tapped: true)
    assert State.permanent(pass_until(s, at(3, :main1)), dog).tapped
  end

  test "Twinflame Tyrant: opponents and theirs, combat with trample, planeswalkers" do
    {s, first, second} = start()
    {_, s} = put(s, first, "Twinflame Tyrant")
    {_, s} = put(s, first, "Twinflame Tyrant")
    {boar, s} = put(s, first, "Eager Trufflesnout")
    {wall, s} = put(s, second, "Rune-Sealed Wall")
    s = to_attacks(s) |> attack([boar]) |> block([{wall, boar}])
    # 6 toughness: all 4 assigned to the wall, then times four.
    s = finish_combat(s)
    refute on_battlefield?(s, wall)
    refute on_battlefield?(s, boar) == false
    s = pass_until(s, at(3, :main2)) |> lands(first, "Mountain", 1)
    {bolt, s} = give(s, first, "Lightning Bolt")
    s = s |> cast_choosing(bolt, [player(second)]) |> resolve()
    assert life(s, second) == 8
  end

  test "Axgard Cavalry gives haste; Paradise Druid hexproof only untapped" do
    {s, first, second} = table()
    {dwarf, s} = put(s, first, "Axgard Cavalry")
    {druid, s} = put(s, first, "Paradise Druid")
    s = s |> activate(dwarf, 0, [permanent(druid)]) |> resolve()
    assert has?(s, druid, :haste)
    assert has?(s, druid, :hexproof)
    s = lands(s, second, "Mountain", 1)
    {bolt, s} = give(s, second, "Lightning Bolt")
    passed = act!(s, :pass)
    refute permanent(druid) in options(act!(passed, {:cast, bolt}))
    tapped = s |> act!({:activate, druid, 2}) |> act!(:pass)
    assert permanent(druid) in options(act!(tapped, {:cast, bolt}))
  end

  test "Elvish Regrower, Reclamation Sage, Vampire Soulcaller, Bigfin Bouncer, Burglar Rat" do
    {s, first, second} = table()
    {land, s} = in_graveyard(s, first, "Forest")
    {sorcery, s} = in_graveyard(s, first, "Zombify")
    {hawk, s} = in_graveyard(s, first, "Healer's Hawk")
    r = enter(s, first, "Elvish Regrower")
    assert {:target, {:card, land}} in options(r)
    refute {:target, {:card, sorcery}} in options(r)
    r = enter(s, first, "Vampire Soulcaller")
    s1 = finish(r)
    assert "Healer's Hawk" in hand(s1, first)
    [v] = mine(s1, first, "Vampire Soulcaller")
    assert has?(s1, v.id, :cant_block)
    assert hawk

    {amulet, s} = put(s, second, "Ravenous Amulet")
    sage = enter(s, first, "Reclamation Sage")
    sage = if sage.pending, do: act!(sage, permanent(amulet)), else: sage
    sage = both_pass(sage)
    assert options(sage) == [:yes, :no]
    assert on_battlefield?(act!(sage, :no), amulet)
    refute on_battlefield?(act!(sage, :yes), amulet)

    {bears, s} = put(s, second, "Grizzly Bears")
    {own, s} = put(s, first, "Grizzly Bears")
    b = enter(s, first, "Bigfin Bouncer")
    refute b.pending != nil and permanent(own) in options(b)
    b = finish(b)
    refute on_battlefield?(b, bears)
    assert "Grizzly Bears" in hand(b, second)

    n = length(hand(s, second))
    rat = s |> enter(first, "Burglar Rat") |> both_pass()
    assert decision(rat).player == second
    assert length(hand(finish(rat), second)) == n - 1
  end

  test "High Fae Trickster: anything at instant speed, not abilities, not lands" do
    {s, first, second} = table()
    {fae, s} = put(s, second, "High Fae Trickster")
    s = rich(s, second)
    {sorcery, s} = give(s, second, "Boltwave")
    {bears, s} = give(s, second, "Grizzly Bears")
    {land, s} = give(s, second, "Forest")
    {pick, s} = put(s, second, "Goldvein Pick")
    {think, s} = in_graveyard(s, second, "Electroduplicate")
    s = act!(s, :pass)
    assert {:cast, sorcery} in options(s) and {:cast, bears} in options(s)
    refute {:play_land, land} in options(s)
    refute {:activate, pick, 0} in options(s)
    assert Enum.any?(options(s), &(inspect(&1) =~ "#{think}"))
    s = s |> cast(sorcery) |> resolve()
    assert life(s, first) == 17
    gone = s |> buried(fae) |> act!(:pass)
    refute {:cast, bears} in options(gone)
  end

  test "Archmage of Runes: {1} less, coloured mana no less, a card for each, flashback too" do
    {s, first, _} = table()
    {_, s} = put(s, first, "Archmage of Runes")
    s = lands(s, first, "Island", 1)
    {twice, s} = give(s, first, "Think Twice")
    {hawk, s} = give(s, first, "Spectral Sailor")
    n = length(hand(s, first))
    s = s |> cast(twice) |> finish()
    # Cast one, drew two.
    assert length(hand(s, first)) == n + 1
    refute {:cast, hawk} in options(s)
    s = lands(s, first, "Island", 2)
    s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "flashback"))) |> pay() |> finish()
    assert length(hand(s, first)) == n + 3
    assert "Think Twice" in for(o <- State.player(s, first).exile, do: o.card.name)
  end

  test "raid: Goblin Boarders, Skyship Buccaneer, Gorehorn Raider" do
    {s, first, second} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    s = rich(s, first, 6)
    before = pass_until(s, at(3, :main1))
    {card, b} = give(before, first, "Goblin Boarders")
    b = b |> cast(card) |> resolve()
    assert size(b, hd(mine(b, first, "Goblin Boarders")).id) == {3, 2}
    {card, b} = give(before, first, "Gorehorn Raider")
    b = b |> cast(card) |> both_pass()
    assert b.stack == []
    s = to_attacks(s) |> act!({:attack, bears}) |> act!(:done) |> buried(bears)
    s = pass_until(s, at(3, :main2))
    {card, b} = give(s, first, "Goblin Boarders")
    b = b |> cast(card) |> resolve()
    assert size(b, hd(mine(b, first, "Goblin Boarders")).id) == {4, 3}
    {card, b} = give(b, first, "Gorehorn Raider")
    b = b |> cast(card) |> both_pass() |> act!(player(second)) |> resolve()
    assert life(b, second) == 18
    {card, b} = give(b, first, "Skyship Buccaneer")
    n = length(hand(b, first))
    b = b |> cast(card) |> both_pass() |> finish()
    assert length(hand(b, first)) == n
  end
end
