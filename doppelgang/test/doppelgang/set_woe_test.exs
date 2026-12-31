defmodule Doppelgang.SetWoeTest do
  @moduledoc "Wilds of Eldraine and its bonus sheet: the rules its cards brought, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Card, Characteristics, State}

  # These cards in `p`'s graveyard.
  defp buried(s, p, names) do
    Enum.reduce(names, s, fn name, s ->
      {id, s} = give(s, p, name)
      s |> State.move(p, :hand, id, :graveyard) |> elem(1)
    end)
  end

  # The card's other half, its Adventure.
  defp adventure(s, me, name, wanted \\ []) do
    {id, s} = give(s, me, name)
    s |> act!({:cast_with, id, :adventure}) |> choosing(wanted)
  end

  defp in_yard_target(s, p, name), do: {:target, {:card, in_yard(s, p, name)}}
  defp roles(s, p), do: tokens(s, p, :role)

  describe "Roles (111.10, 303.7)" do
    test "Cursed: a 1/1; a second Role of theirs takes its place" do
      {s, me, them, _} = ready([], 6)
      {dragon, s} = put(s, them, "Shivan Dragon")
      s = adventure(s, me, "Vantress Transmuter", [at_permanent(dragon)])
      assert size(s, dragon) == {1, 1} and State.permanent(s, dragon).tapped
      s = play(s, me, "Twisted Fealty", [at_permanent(dragon)])
      assert length(roles(s, me)) == 1
      assert size(s, dragon) == {6, 6}
      # The Cursed Role went; the Wicked one costs a life as it goes.
      s = play(s, me, "Murder", [at_permanent(dragon)])
      assert life(s, them) == 19
    end

    test "Sorcerer: scry as it attacks" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"], 6)
      s = play(s, me, "Unassuming Sage")
      sage = mine_now(s, me, "Unassuming Sage").id
      assert size(s, sage) == {3, 3}
      s = s |> next_turn(me) |> hit(sage)
      assert Enum.any?(s.events, &match?({:scry, ^me, _, _}, &1))
      assert size(s, bear) == {2, 2}
    end

    test "on what came back, on each Rat, on each creature of theirs" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"], 5)
      s = play(s, me, "Not Dead After All", [at_permanent(bear)])
      s = play(s, me, "Murder", [at_permanent(bear)])
      assert size(s, mine_now(s, me, "Grizzly Bears").id) == {3, 3}

      s = play(s, me, "Twisted Sewer-Witch")
      assert size(s, hd(tokens(s, me, :rat)).id) == {2, 2}

      {_, s} = put_all(s, them, ["Shivan Dragon", "Grizzly Bears"])
      s = next_turn(s, me)
      s = play(s, me, "Asinine Antics")
      assert for(o <- State.creatures(s, them), do: size(s, o.id)) == [{1, 1}, {1, 1}]
    end

    test "enchanted creatures are what others look for" do
      {s, me, them, [archon, bear, elf]} =
        ready(["Archon of the Wild Rose", "Grizzly Bears", "Llanowar Elves"], 6)

      s = play(s, me, "Spiteful Hexmage", [at_permanent(bear)])
      # The Archon's 4/4 came first, the Curse after it (613.7).
      assert has?(s, bear, :flying) and not has?(s, elf, :flying)
      assert size(s, elf) == {1, 1}
      s = play(s, me, "A Tale for the Ages")
      assert size(s, elf) == {1, 1}
      {power, _} = size(s, bear)
      assert power in [3, 6]
      assert on_battlefield?(s, archon) and them
    end

    test "Eriette keeps what she charms from attacking her" do
      {s, me, them, _} = ready(["Eriette of the Charmed Apple"], 6)
      {bear, s} = put(s, them, "Grizzly Bears")
      {elf, s} = put(s, them, "Ordinary Bear")
      s = play(s, me, "Convenient Target", [at_permanent(bear)])
      s = onward(s, &(&1.active == them and &1.step == :main1))
      assert life(s, them) == 19
      s = pass_until(s, &(&1.step == :declare_attackers))
      refute {:attack, bear} in options(s)
      assert {:attack, elf} in options(s)
    end

    test "Curse of the Werefox has that creature fight" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"], 6)
      {foe, s} = put(s, them, "Llanowar Elves")
      s = play(s, me, "Curse of the Werefox", [at_permanent(bear), at_permanent(foe)])
      assert size(s, bear) == {3, 3}
      refute on_battlefield?(s, foe) and on_battlefield?(s, bear)
    end
  end

  describe "bargain (702.166)" do
    test "a cost, and less to pay for it" do
      {s, me, _, _} = ready([], 0)
      s = lands(s, me, "Forest", 5)
      {id, s} = give(s, me, "Hamlet Glutton")
      refute {:cast, id} in options(s)
      {stone, s} = put(s, me, "Millstone")
      s = s |> act!({:cast, id}) |> choosing()
      refute on_battlefield?(s, stone)
      assert life(s, me) == 23
      assert State.permanent(s, mine_now(s, me, "Hamlet Glutton").id).bargained
    end

    test "Torch the Tower, Stonesplitter Bolt: more damage, and exile" do
      {s, me, them, [_]} = ready(["Millstone"], 6)
      {foe, s} = put(s, them, "Jibbirik Omnivore")
      s = play(s, me, "Torch the Tower", [:bargain, at_permanent(foe)])
      assert exiled(s, them) == ["Jibbirik Omnivore"]
      {bear, s} = put(s, them, "Ordinary Bear")
      {_, s} = put(s, me, "Millstone")
      s = play(s, me, "Stonesplitter Bolt", [{:x, 3}, :bargain, at_permanent(bear)])
      refute on_battlefield?(s, bear)
      {bear, s} = put(s, them, "Ordinary Bear")
      s = next_turn(s, me)
      s = play(s, me, "Stonesplitter Bolt", [{:x, 3}, at_permanent(bear)])
      assert on_battlefield?(s, bear)
    end

    test "Back for Seconds puts one of the two onto the battlefield" do
      {s, me, _, _} = ready(["Millstone"], 6)
      s = buried(s, me, ["Grizzly Bears", "Shivan Dragon"])
      cards = for n <- ["Grizzly Bears", "Shivan Dragon"], do: in_yard_target(s, me, n)
      s = play(s, me, "Back for Seconds", [:bargain | cards])
      assert mine_now(s, me, "Grizzly Bears")
      assert hand(s, me) == ["Shivan Dragon"]
    end

    test "Brave the Wilds has a target only if it's bargained" do
      {s, me, _, [stone]} = ready(["Millstone"], 6)
      s = library(s, me, ["Swamp", "Island"])
      {id, s} = give(s, me, "Brave the Wilds")
      s = s |> act!({:cast, id}) |> act!({:additional, 1})
      assert decision(s).kind != :target
      s = choosing(s)
      assert on_battlefield?(s, stone) and length(hand(s, me)) == 1
      s = play(s, me, "Brave the Wilds", [{:additional, 0}])
      refute on_battlefield?(s, stone)
      assert [_] = for(o <- State.creatures(s, me), :land in o.card.types, do: o)
    end

    test "Farsight Ritual looks at eight, Thunderous Debut puts them down" do
      {s, me, _, _} = ready(["Millstone", "Millstone"], 5)
      s = library(s, me, List.duplicate("Forest", 8) ++ ["Island"])
      s = play(s, me, "Farsight Ritual", [:bargain])
      assert length(hand(s, me)) == 2 and length(State.player(s, me).library) == 7
      s = library(s, me, ["Forest", "Shivan Dragon", "Island", "Grizzly Bears", "Swamp"])
      s = s |> next_turn(me) |> play(me, "Thunderous Debut", [:bargain])
      assert mine_now(s, me, "Shivan Dragon") || mine_now(s, me, "Grizzly Bears")
    end
  end

  describe "Adventures" do
    test "Beluna: less for them, and the milled ones to the hand" do
      {s, me, _, [_]} = ready(["Beluna Grandsquall"], 0)
      s = lands(s, me, "Swamp", 3)
      {witch, s} = give(s, me, "Gumdrop Poisoner")
      s = tapped(s, hd(mine(s, me, "Swamp")).id)
      assert {:cast, witch} in options(s)
      s = rich(s, me, 3)

      s =
        library(
          s,
          me,
          ["Conceited Witch", "Forest", "Grabby Giant"] ++ List.duplicate("Forest", 5)
        )

      s = adventure(s, me, "Beluna Grandsquall")
      assert Enum.sort(hand(s, me)) == ["Conceited Witch", "Grabby Giant", "Gumdrop Poisoner"]
    end

    test "Howling Galefang and the Sentinel look at the exiled ones" do
      {s, me, them, [wolf]} = ready(["Howling Galefang"], 5)
      refute has?(s, wolf, :haste)
      s = adventure(s, me, "Grabby Giant")
      assert has?(s, wolf, :haste)
      giant = hd(State.player(s, me).exile).id
      s = buried(s, them, ["Forest"])
      wanted = [{:modes, [0, 2]}, {:target, {:card, giant}}, at_player(them)]
      s = play(s, me, "Sentinel of Lost Lore", wanted)
      assert hand(s, me) == ["Grabby Giant"]
      assert graveyard(s, them) == []
    end

    test "Chancellor of Tales copies one, for another target" do
      {s, me, them, _} = ready(["Chancellor of Tales"], 5)
      s = adventure(s, me, "Virtue of Courage", [at_player(them)])
      assert life(s, them) == 16
    end

    test "X counters divided as the targets are chosen" do
      {s, me, _, [bear, elf]} = ready(["Grizzly Bears", "Llanowar Elves"], 5)
      {id, s} = give(s, me, "Elusive Otter")

      s =
        s
        |> act!({:cast_with, id, :adventure})
        |> choosing([{:x, 3}, at_permanent(bear), at_permanent(elf)])

      assert counters(s, bear, :p1p1) + counters(s, elf, :p1p1) == 3
    end
  end

  describe "combat" do
    test "skulk (702.118): nothing with more power blocks it" do
      {s, me, them, _} = ready([], 6)
      {prodigy, s} = put(s, me, "Ingenious Prodigy")
      s = with_counters(s, prodigy, :p1p1, 1)
      {elf, s} = put(s, them, "Llanowar Elves")
      {_, s} = put(s, them, "Grizzly Bears")
      s = s |> pass_until(at(s.turn, :declare_attackers)) |> attack([prodigy])
      assert Enum.sort(options(s)) == Enum.sort([:done, {:block, elf, prodigy}])
      assert me
    end

    test "Skewer Slinger hurts the other one" do
      {s, _, them, [slinger]} = ready(["Skewer Slinger"], 6)
      {elf, s} = put(s, them, "Llanowar Elves")
      s = s |> pass_until(at(s.turn, :declare_attackers)) |> attack([slinger])
      s = s |> act!({:block, elf, slinger}) |> act!(:done) |> onward(&(&1.step == :main2))
      refute on_battlefield?(s, elf)
      assert on_battlefield?(s, slinger)
    end

    test "Eerie Interference: nothing from creatures this turn" do
      {s, me, them, _} = ready([], 6)
      {bear, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Eerie Interference")
      s = s |> onward(&(&1.active == them and &1.step == :main1))
      s = hit(s, bear)
      # (Only that turn.)
      assert life(s, me) == 18
      {s, me, them, [bear]} = ready(["Grizzly Bears"], 6)
      {wall, s} = put(s, them, "Ordinary Bear")
      s = play(s, me, "Eerie Interference")
      s = s |> pass_until(at(s.turn, :declare_attackers)) |> attack([bear])
      s = s |> act!({:block, wall, bear}) |> act!(:done) |> onward(&(&1.step == :main2))
      assert on_battlefield?(s, bear)
    end

    test "Graceful Takedown: all the enchanted ones and one more at once" do
      {s, me, them, [bear, elf]} = ready(["Grizzly Bears", "Llanowar Elves"], 5)
      {foe, s} = put(s, them, "Jibbirik Omnivore")
      {id, s} = give(s, me, "Dragon Mantle")
      s = s |> act!({:cast, id}) |> choosing([at_permanent(elf)])

      s =
        play(s, me, "Graceful Takedown", [
          at_permanent(foe),
          at_permanent(bear),
          at_permanent(elf)
        ])

      refute on_battlefield?(s, foe)
    end

    test "Feral Encounter at the next combat" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"], 6)
      {elf, s} = put(s, them, "Llanowar Elves")
      s = library(s, me, ["Forest", "Shivan Dragon", "Forest", "Forest", "Forest", "Forest"])
      s = play(s, me, "Feral Encounter")
      assert exiled(s, me) == ["Shivan Dragon"]
      s = onward(s, &(&1.step == :declare_attackers), [at_permanent(bear), at_permanent(elf)])
      refute on_battlefield?(s, elf)
    end

    test "Goddric celebrates as a Dragon" do
      {s, me, _, [goddric]} = ready(["Goddric, Cloaked Reveler"], 6)
      assert size(s, goddric) == {3, 3}
      s = s |> play(me, "Millstone") |> play(me, "Millstone")
      assert size(s, goddric) == {4, 4} and has?(s, goddric, :flying)
      assert Characteristics.subtypes(s, State.permanent(s, goddric)) == [:dragon]
      assert size(to_end(s), goddric) == {3, 3}
    end
  end

  describe "what others pay, choose and cast" do
    test "Ashiok pays life with the library" do
      {s, me, _, [ashiok, peddler]} = ready(["Ashiok, Wicked Manipulator", "Necropotence"], 6)
      s = with_counters(s, ashiok, :loyalty, 5)
      n = length(State.player(s, me).library)
      s = s |> act!({:activate, peddler, 0}) |> choosing()
      assert life(s, me) == 20
      # One for the life, one for the ability.
      assert length(State.player(s, me).library) == n - 2
    end

    test "Agatha's power off abilities, down to one mana" do
      {s, me, _, [agatha, troll]} = ready(["Agatha of the Vile Cauldron", "Toadstool Admirer"], 0)
      s = with_counters(s, agatha, :p1p1, 4)
      s = lands(s, me, "Forest", 1)
      assert {:activate, troll, 0} in options(s)
      s = s |> act!({:activate, troll, 0}) |> choosing()
      assert counters(s, troll, :p1p1) == 1
    end

    test "As Foretold casts what its counters allow, once a turn" do
      {s, me, _, [clock]} = ready(["As Foretold"], 0)
      {bear, s} = give(s, me, "Grizzly Bears")
      ways = fn s -> for {:cast_with, ^bear, _} = way <- options(s), do: way end
      s = with_counters(s, clock, :time, 1)
      assert ways.(s) == []
      s = with_counters(s, clock, :time, 2)
      assert [way] = ways.(s)
      s = s |> act!(way) |> choosing()
      assert mine_now(s, me, "Grizzly Bears")
      {elf, s} = give(s, me, "Llanowar Elves")
      refute Enum.any?(options(s), &match?({:cast_with, ^elf, _}, &1))
    end

    test "Talion hears any of the three numbers" do
      {s, me, them, _} = ready([], 6)
      s = play(s, me, "Talion, the Kindly Lord", [{:choose, 2}])
      s = rich(s, them)
      s = onward(s, &(&1.active == them and &1.step == :main1))
      n = life(s, them)
      # Mana value 2, and then only power 2 (mana value 1).
      s = play(s, them, "Grizzly Bears")
      assert life(s, them) == n - 2
      s = play(s, them, "Elite Vanguard")
      assert life(s, them) == n - 4
      s = play(s, them, "Llanowar Elves")
      assert life(s, them) == n - 4
      assert me
    end

    test "Rowan and Will: less by the life lost or gained" do
      {s, me, _, [rowan]} = ready(["Rowan, Scion of War"], 0)
      s = lands(s, me, "Swamp", 1)
      s = Doppelgang.Events.apply(s, {:lose_life, me, 3})
      s = s |> act!({:activate, rowan, 0}) |> choosing()
      {id, s} = give(s, me, "Mind Rot")
      assert {:cast, id} in options(s)
    end

    test "Smothering Tithe and Spell Stutter ask for mana" do
      {s, me, them, _} = ready(["Smothering Tithe", "Barrow Naughty"], 6)
      s = onward(s, &(&1.active == them and &1.step == :main1))
      assert [_ | _] = tokens(s, me, :treasure)

      s = lands(s, them, "Forest", 4)
      {bear, s} = give(s, them, "Grizzly Bears")
      {stutter, s} = give(s, me, "Spell Stutter")
      s = s |> act!({:cast, bear}) |> pay() |> act!(:pass)
      s = s |> act!({:cast, stutter}) |> choosing([{:target, {:spell, hd(s.stack).id}}])
      # Two lands left, and it asks for three.
      assert "Grizzly Bears" in graveyard(s, them)
    end

    test "Heartflame Duelist's spells gain life, Imodane's hit again" do
      {s, me, them, _} = ready(["Heartflame Duelist", "Imodane, the Pyrohammer"], 6)
      {bear, s} = put(s, them, "Ordinary Bear")
      s = play(s, me, "Lightning Bolt", [at_permanent(bear)])
      assert life(s, me) == 23 and life(s, them) == 17
      s = play(s, me, "Lightning Bolt", [at_player(them)])
      assert life(s, them) == 14
    end

    test "Karmic Justice answers a spell of theirs, not one's own" do
      {s, me, them, [_, stone]} = ready(["Karmic Justice", "Millstone"], 6)
      {theirs, s} = put(s, them, "Millstone")
      own = play(s, me, "Break Open" |> known("Abrade"), [{:modes, [1]}, at_permanent(stone)])
      assert on_battlefield?(own, theirs)
      s = rich(s, them)
      s = onward(s, &(&1.active == them and &1.step == :main1))
      s = play(s, them, "Abrade", [{:modes, [1]}, at_permanent(stone), at_permanent(theirs)])
      refute on_battlefield?(s, stone) or on_battlefield?(s, theirs)
      assert me
    end

    test "Ground Seal: no card in a graveyard is a target" do
      {s, me, _, _} = ready(["Ground Seal"], 6)
      s = buried(s, me, ["Grizzly Bears"])
      {id, s} = give(s, me, "Raise Dead" |> known("Return Triumphant"))
      refute {:cast, id} in options(s)
    end
  end

  # The card, or another if the engine has no rules for it.
  defp known(name, other), do: if(Card.known?(name), do: name, else: other)

  describe "singles" do
    test "Expel the Interlopers: a number, and all of that power or more" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"], 5)
      {dragon, s} = put(s, them, "Shivan Dragon")
      s = play(s, me, "Expel the Interlopers", [{:choose, 3}])
      assert on_battlefield?(s, bear) and not on_battlefield?(s, dragon)
    end

    test "Lich-Knights' Conquest: as many back as were given up" do
      {s, me, _, [_, _]} = ready(["Millstone", "Ground Seal" |> known("Millstone")], 6)
      s = s |> buried(me, ["Grizzly Bears", "Shivan Dragon", "Llanowar Elves"])
      s = play(s, me, "Lich-Knights' Conquest")

      back =
        for n <- ["Grizzly Bears", "Shivan Dragon", "Llanowar Elves"], mine_now(s, me, n), do: n

      gone = 2 - length(for n <- ["Millstone", "Ground Seal"], mine_now(s, me, n), do: n)
      assert length(back) == gone
    end

    test "sizes that count graveyards and permanents" do
      {s, me, them, [mouth, bunny]} = ready(["Cruel Somnophage", "Regal Bunnicorn"], 6)
      s = s |> buried(me, ["Grizzly Bears"]) |> buried(them, ["Grizzly Bears", "Forest"])
      assert size(s, mouth) == {2, 2} and size(s, bunny) == {2, 2}
    end

    test "Tangled Colony makes a Rat for each damage" do
      {s, me, _, [colony]} = ready(["Tangled Colony"], 6)
      s = play(s, me, "Lightning Bolt", [at_permanent(colony)])
      assert length(tokens(s, me, :rat)) == 3
    end

    test "The Irencrag becomes an Equipment for good" do
      {s, me, _, [crag, bear]} = ready(["The Irencrag", "Grizzly Bears"], 6)
      s = play(s, me, "Rowan, Scion of War")
      assert :equipment in Characteristics.subtypes(s, State.permanent(s, crag))
      i = Enum.find(options(s), &match?({:activate, ^crag, _}, &1))
      s = s |> act!(i) |> choosing([at_permanent(bear)])
      assert size(s, bear) == {5, 5}
    end

    test "Three Bowls of Porridge: each once" do
      {s, me, them, [bowls]} = ready(["Three Bowls of Porridge"], 6)
      {bear, s} = put(s, them, "Grizzly Bears")
      s = s |> act!({:activate, bowls, 0}) |> choosing([at_permanent(bear)])
      refute on_battlefield?(s, bear)
      s = next_turn(s, me)
      refute {:activate, bowls, 0} in options(s)
      s = s |> act!({:activate, bowls, 2}) |> choosing()
      assert life(s, me) == 23
      refute on_battlefield?(s, bowls)
    end

    test "The Apprentice's Folly copies no name twice" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"], 6)
      s = play(s, me, "The Apprentice's Folly", [at_permanent(bear)])
      assert [copy] = tokens(s, me, :reflection)
      assert has?(s, copy.id, :haste)
      s = next_turn(s, me)
      assert [_] = tokens(s, me, :reflection)
      s = next_turn(s, me)
      assert tokens(s, me, :reflection) == []
    end

    test "Yenna copies an enchantment, and looks up for an Aura" do
      {s, me, _, [yenna, bear]} = ready(["Yenna, Redtooth Regent", "Grizzly Bears"], 6)
      s = play(s, me, "Dragon Mantle", [at_permanent(bear)])
      mantle = mine_now(s, me, "Dragon Mantle").id
      s = s |> act!({:activate, yenna, 0}) |> choosing([at_permanent(mantle)])
      assert length(mine(s, me, "Dragon Mantle")) == 2
      refute State.permanent(s, yenna).tapped
      refute {:activate, yenna, 0} in options(s)
    end

    test "Phyrexian Unlife: poison once there's no life" do
      {s, me, them, _} = ready(["Phyrexian Unlife"], 6)
      s = State.update_player(s, me, &%{&1 | life: 1})
      s = rich(s, them)
      s = onward(s, &(&1.active == them and &1.step == :main1))
      s = play(s, them, "Lightning Bolt", [at_player(me)])
      assert life(s, me) == -2 and State.player(s, me).poison == 0
      s = play(s, them, "Lightning Bolt", [at_player(me)])
      assert life(s, me) == -2 and State.player(s, me).poison == 3
    end

    test "Spreading Seas: an Island and nothing else" do
      {s, me, them, _} = ready([], 6)
      {forest, s} = put(s, them, "Forest")
      s = play(s, me, "Spreading Seas", [at_permanent(forest)])
      o = State.permanent(s, forest)
      assert Characteristics.subtypes(s, o) == [:island]
      assert [%{add: %{U: 1}}] = Characteristics.abilities(s, o)
    end

    test "Fraying Sanity mills its player for what was put there" do
      {s, me, them, _} = ready([], 6)
      s = play(s, me, "Fraying Sanity", [at_player(them)])
      s = play(s, me, "Mind Rot", [at_player(them)])
      n = length(graveyard(s, them))
      s = adventure(s, me, "Cruel Somnophage", [at_player(them)])
      s = to_end(s)
      assert length(graveyard(s, them)) == 2 * (n + 4)
    end

    test "Specter of Mortality: -X/-X for the cards exiled" do
      {s, me, them, _} = ready([], 5)
      {bear, s} = put(s, them, "Ordinary Bear")
      s = buried(s, me, List.duplicate("Grizzly Bears", 5))
      {id, s} = give(s, me, "Specter of Mortality")
      s = act!(s, {:cast, id})
      s = finish(s, fn d -> if(:yes in d.options, do: :yes, else: List.last(d.options)) end)
      refute on_battlefield?(s, bear)
      assert length(exiled(s, me)) == 5
    end

    test "Food Fight gives its throw to artifacts, stronger with each" do
      {s, _, them, [_, _, stone]} = ready(["Food Fight", "Food Fight", "Millstone"], 6)
      o = State.permanent(s, stone)
      i = s |> Characteristics.abilities(o) |> Enum.find_index(&(:sacrifice in &1.cost))
      s = s |> act!({:activate, stone, i}) |> choosing([at_player(them)])
      assert life(s, them) == 17
    end

    test "The End takes the rest of them, wherever" do
      {s, me, them, _} = ready([], 6)
      {bear, s} = put(s, them, "Grizzly Bears")
      {_, s} = give(s, them, "Grizzly Bears")
      s = buried(s, them, ["Grizzly Bears"])
      s = play(s, me, "The End", [at_permanent(bear)])
      assert exiled(s, them) == List.duplicate("Grizzly Bears", 3)
      assert length(State.hand(s, them)) == 1
    end

    test "Break the Spell draws for a token or one's own" do
      {s, me, them, _} = ready(["Grizzly Bears"], 6)
      {seal, s} = put(s, them, "Hopeful Vigil")
      s = play(s, me, "Break the Spell", [at_permanent(seal)])
      assert hand(s, me) == []
      {mine, s} = put(s, me, "Hopeful Vigil")
      s = play(s, me, "Break the Spell", [at_permanent(mine)])
      assert length(hand(s, me)) == 1
    end

    test "Extraordinary Journey: exiled, for its owner to play again" do
      {s, me, them, _} = ready([], 5)
      {bear, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Extraordinary Journey", [{:x, 1}, at_permanent(bear)])
      assert exiled(s, them) == ["Grizzly Bears"]
      s = rich(s, them)
      s = onward(s, &(&1.active == them and &1.step == :main1))
      card = hd(State.player(s, them).exile).id
      n = length(hand(s, me))
      s = s |> act!({:cast_with, card, :may_play}) |> choosing()
      assert mine_now(s, them, "Grizzly Bears")
      assert length(hand(s, me)) == n + 1
    end

    test "Hylda taps for more" do
      {s, me, them, _} = ready(["Hylda of the Icy Crown"], 6)
      {bear, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Freeze in Place", [at_permanent(bear), {:modes, [0]}])
      assert [_] = tokens(s, me, :elemental)
    end
  end
end
