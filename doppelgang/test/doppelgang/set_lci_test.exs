defmodule Doppelgang.SetLciTest do
  @moduledoc "The Lost Caverns of Ixalan: the rules its cards brought, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Characteristics, State}

  defp power(s, id), do: Characteristics.power(s, State.permanent(s, id))
  defp named(s, p, name), do: with(%{id: id} <- mine_now(s, p, name), do: id)
  defp at_card(id), do: {:target, {:card, id}}

  defp dies(s, id),
    do: s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)

  # The index of its craft ability.
  defp craft(s, id) do
    s
    |> Characteristics.abilities(State.permanent(s, id))
    |> Enum.find_index(&Map.get(&1, :craft, false))
  end

  defp crafts(s, id, choices), do: s |> activate(id, craft(s, id), choices) |> choosing(choices)

  describe "craft (702.167)" do
    test "exiles a permanent or a card in the graveyard, and comes back transformed" do
      {s, me, _, [needle, map]} = ready(["Lodestone Needle", "Runaway Boulder"])
      {card, s} = in_graveyard(s, me, "Tinker's Tote")
      {other, s} = in_graveyard(s, me, "Grizzly Bears")
      s = act!(s, {:activate, needle, craft(s, needle)})
      assert Enum.sort(for {:exile, id} <- options(s), do: id) == Enum.sort([map, card])
      refute {:exile, other} in options(s)
      s = s |> act!({:exile, card}) |> choosing()
      assert mine_now(s, me, "Guidestone Compass")
      assert exiled(s, me) == ["Tinker's Tote"] and on_battlefield?(s, map)
    end

    test "is not offered with nothing to craft with, nor at instant speed" do
      {s, me, _, [needle]} = ready(["Lodestone Needle"])
      refute {:activate, needle, craft(s, needle)} in options(s)
      {_, s} = put(s, me, "Runaway Boulder")
      assert {:activate, needle, craft(s, needle)} in options(s)
      s = pass_until(s, at(2, :upkeep))
      s = if decision(s).player == me, do: s, else: act!(s, :pass)
      refute {:activate, needle, craft(s, needle)} in options(s)
    end

    test "with one or more: how big it is comes from the cards" do
      {s, me, _, [lattice, _]} = ready(["Saheeli's Lattice", "Colossadactyl"])
      {a, s} = in_graveyard(s, me, "Colossadactyl")
      {b, s} = in_graveyard(s, me, "Pathfinding Axejaw")
      s = crafts(s, lattice, [{:x, 2}, {:exile, a}, {:exile, b}])
      raptor = named(s, me, "Mastercraft Raptor")
      assert size(s, raptor) == {8, 4}
      assert mine_now(s, me, "Colossadactyl")
    end

    test "with one of each, and one of them comes back to attack" do
      {s, me, _, [throne]} = ready(["Throne of the Grim Captain"])

      {ids, s} =
        Enum.map_reduce(
          [
            "Colossadactyl",
            "River Herald Scout",
            "Plundering Pirate",
            "Screaming Phantom",
            "Acolyte of Aclazotz"
          ],
          s,
          &in_graveyard(&2, me, &1)
        )

      [dinosaur, _, _, phantom, _] = ids
      s = crafts(s, throne, [])
      captain = named(s, me, "The Grim Captain")
      refute phantom in for(o <- State.player(s, me).exile, do: o.id)
      s = s |> next_turn(me) |> hit(captain, [{:take, [dinosaur]}])
      assert length(exiled(s, me)) == 3
    end

    test "the colours of the cards are the mana and the size of the effigy" do
      {s, me, _, [standard]} = ready(["Sunbird Standard"])
      {a, s} = in_graveyard(s, me, "Colossadactyl")
      {b, s} = in_graveyard(s, me, "Vito, Fanatic of Aclazotz")
      s = crafts(s, standard, [{:x, 2}, {:exile, a}, {:exile, b}])
      effigy = named(s, me, "Sunbird Effigy")
      assert size(s, effigy) == {3, 3}
      s = act!(s, {:activate, effigy, 0})
      assert %{G: 1, W: 1, B: 1} = State.player(s, me).mana
    end

    test "the abilities of the cards, each once a turn, and copied" do
      {s, me, them, [jewel]} = ready(["The Enigma Jewel"], 5)

      {_, s} =
        Enum.map_reduce(
          ["Panicked Altisaur", "Hotfoot Gnome", "Seeker of Sunlight"],
          s,
          &in_graveyard(&2, me, &1)
        )

      # Three are too few.
      refute {:activate, jewel, craft(s, jewel)} in options(s)
      {_, s} = in_graveyard(s, me, "Vito's Inquisitor")

      s = crafts(s, jewel, [{:x, 4}])
      locus = named(s, me, "Locus of Enlightenment")
      abilities = Characteristics.abilities(s, State.permanent(s, locus))
      assert length(abilities) == 4
      i = Enum.find_index(abilities, &(&1.effects == [{:damage, 2, :each_opponent}]))
      s = s |> activate(locus, i) |> choosing()
      # And the copy.
      assert life(s, them) == 16
      s = State.update_permanent(s, locus, &%{&1 | tapped: false})
      refute {:activate, locus, i} in options(s)
    end

    test "can't be paid for with its own mana" do
      {s, me, _, [standard, _]} = ready(["Sunbird Standard", "Boom Box"], 0)
      s = lands(s, me, "Forest", 4)
      refute {:activate, standard, craft(s, standard)} in options(s)
      s = lands(s, me, "Forest", 1)
      assert {:activate, standard, craft(s, standard)} in options(s)
    end

    test "is seen by a Gnome exiled for it" do
      {s, me, _, [needle, gnome]} = ready(["Lodestone Needle", "Market Gnome"])
      s = crafts(s, needle, [{:exile, gnome}])
      assert life(s, me) == 21 and length(hand(s, me)) == 1
    end

    test "gives the life of the card exiled" do
      {s, me, _, [seeds]} = ready(["Jade Seedstones"], 4)
      {card, s} = in_graveyard(s, me, "Colossadactyl")
      s = crafts(s, seeds, [{:exile, card}])
      assert life(s, me) == 24
    end
  end

  describe "exiling artifacts with total mana value X" do
    test "makes up X exactly and returns a card of at most that" do
      {s, me, _, [foundry, tote, _]} =
        ready(["Fabrication Foundry", "Tinker's Tote", "Careening Mine Cart"])

      {small, s} = in_graveyard(s, me, "Tinker's Tote")
      {big, s} = in_graveyard(s, me, "Runaway Boulder")
      s = act!(s, {:activate, foundry, 1})
      # 3, 3 or 6.
      assert {:x, 6} in options(s) and {:x, 3} in options(s)
      s = act!(s, {:x, 3})
      refute at_card(big) in options(s)
      s = s |> choosing([at_card(small), {:exile, tote}])
      assert exiled(s, me) == ["Tinker's Tote"]
      assert length(mine(s, me, "Tinker's Tote")) == 1 and mine_now(s, me, "Careening Mine Cart")
    end
  end

  describe "exploring (701.44)" do
    test "is seen, by what kind of card it was" do
      {s, me, _, [nicanzil, diver]} = ready(["Nicanzil, Current Conductor", "Merfolk Cave-Diver"])
      s = library(s, me, ["Grizzly Bears", "Forest", "Forest"])
      s = play(s, me, "Cenote Scout")
      assert counters(s, nicanzil, :p1p1) == 1 and power(s, diver) == 3
      s = s |> library(me, ["Forest", "Forest"]) |> play(me, "Cenote Scout")
      assert counters(s, nicanzil, :p1p1) == 1
      # The land put onto the battlefield is the one explored.
      assert hand(s, me) == []
    end

    test "scries first with Twists and Turns" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"])
      s = library(s, me, ["Grizzly Bears", "Forest", "Forest"])
      top = hd(State.player(s, me).library).id
      s = play(s, me, "Twists and Turns", [at_permanent(bear), {:scry, [], [top]}])
      assert hand(s, me) == ["Forest"]
    end
  end

  describe "discovering (701.57)" do
    test "again for the same value, once a turn" do
      {s, me, _, _} = ready(["Curator of Sun's Creation"], 5)
      s = library(s, me, ["Colossadactyl", "Pathfinding Axejaw", "Cenote Scout", "Forest"])
      s = play(s, me, "Walk with the Ancestors")
      assert mine_now(s, me, "Colossadactyl") && mine_now(s, me, "Pathfinding Axejaw")
      refute mine_now(s, me, "Cenote Scout")
    end

    test "Treasures make up the difference" do
      {s, me, _, _} = ready([], 5)
      s = library(s, me, ["Forest", "Colossadactyl", "Forest"])
      s = play(s, me, "Hit the Mother Lode")
      assert length(tokens(s, me, :treasure)) == 6
    end

    test "by the owner of what was shuffled away" do
      {s, me, them, _} = ready()
      {dino, s} = put(s, them, "Colossadactyl")
      s = library(s, them, ["Cenote Scout"])
      s = play(s, me, "Zoyowa's Justice", [at_permanent(dino)])
      assert mine_now(s, them, "Cenote Scout") || mine_now(s, them, "Colossadactyl")
      assert length(State.player(s, them).library) == 1
    end
  end

  describe "the gods (712)" do
    test "come back tapped as lands, one with its counters" do
      {s, me, _, [taq, pak]} =
        ready(["Ojer Taq, Deepest Foundation", "Ojer Pakpatiq, Deepest Epoch"], 4)

      s = play(s, me, "Bedevil", [at_permanent(taq)])
      s = play(s, me, "Bedevil", [at_permanent(pak)])
      temple = mine_now(s, me, "Temple of Civilization")
      assert temple.tapped
      time = mine_now(s, me, "Temple of Cyclical Time")
      assert time.counters == %{time: 3}
      s = next_turn(s, me)
      s = act!(s, {:activate, time.id, 0})
      assert counters(s, time.id, :time) == 2
    end

    test "Ojer Taq makes three creature tokens of one" do
      {s, me, _, _} = ready(["Ojer Taq, Deepest Foundation"])
      s = play(s, me, "Plundering Pirate")
      assert length(tokens(s, me, :treasure)) == 1
      s = play(s, me, "Oltec Cloud Guard")
      assert length(tokens(s, me, :gnome)) == 3
    end

    test "Ojer Axonil raises small red damage to an opponent" do
      {s, me, them, [_, dino]} = ready(["Ojer Axonil, Deepest Might", "Panicked Altisaur"])
      s = s |> activate(dino, 0) |> choosing()
      assert life(s, them) == 16
      # Not from a source of another colour.
      s = play(s, me, "Vault Plunderer", [at_player(them)])
      assert life(s, them) == 15
    end

    test "the temples turn back over once their condition holds" do
      # Few cards in a hand.
      {s, me, _, [god]} = ready(["Aclazotz, Deepest Betrayal"], 4)
      s = play(s, me, "Bedevil", [at_permanent(god)])
      temple = named(s, me, "Temple of the Dead")
      s = State.update_permanent(s, temple, &%{&1 | tapped: false})
      s = s |> activate(temple, 1) |> choosing()
      assert mine_now(s, me, "Aclazotz, Deepest Betrayal")

      # Four noncombat damage from red sources.
      {s, me, them, [god]} = ready(["Ojer Axonil, Deepest Might"], 6)
      s = play(s, me, "Bedevil", [at_permanent(god)])
      temple = named(s, me, "Temple of Power")
      s = State.update_permanent(s, temple, &%{&1 | tapped: false})
      s = play(s, me, "Slick Sequence", [at_player(them)])
      refute {:activate, temple, 1} in options(s)
      s = play(s, me, "Slick Sequence", [at_player(them)])
      s = s |> activate(temple, 1) |> choosing()
      assert mine_now(s, me, "Ojer Axonil, Deepest Might")

      # Three attackers.
      {s, me, _, [god | bears]} =
        ready(["Ojer Taq, Deepest Foundation" | List.duplicate("Grizzly Bears", 3)], 4)

      s = s |> play(me, "Bedevil", [at_permanent(god)]) |> hit(bears)
      temple = named(s, me, "Temple of Civilization")
      s = s |> lands(me, "Plains", 3) |> State.update_permanent(temple, &%{&1 | tapped: false})
      assert {:activate, temple, 1} in options(s)
    end

    test "Ojer Pakpatiq gives an instant rebound" do
      {s, me, _, [_, bear]} = ready(["Ojer Pakpatiq, Deepest Epoch", "Grizzly Bears"])
      s = play(s, me, "Acrobatic Leap", [at_permanent(bear)])
      assert exiled(s, me) == ["Acrobatic Leap"]
      s = next_turn(s, me, [at_permanent(bear)])
      assert "Acrobatic Leap" in graveyard(s, me)
    end

    test "Ojer Kaslem finds a creature and a land" do
      {s, me, _, [kaslem]} = ready(["Ojer Kaslem, Deepest Growth"])

      s =
        library(s, me, [
          "Forest",
          "Forest",
          "Grizzly Bears",
          "Cenote Scout",
          "Boom Box",
          "Boom Box",
          "Boom Box"
        ])

      s = hit(s, kaslem)
      assert Enum.count(s.battlefield, &(&1.card.name in ["Grizzly Bears", "Cenote Scout"])) == 1
      assert length(State.player(s, me).library) == 5
    end
  end

  describe "mana that remembers its source (106.3)" do
    test "bats for mana from Caves" do
      {s, me, _, _} = ready([], 1)
      {_, s} = put_all(s, me, ["Forgotten Monument", "Hidden Courtyard"])
      s = play(s, me, "Bat Colony")
      caves = Enum.count(s.battlefield, &(:cave in &1.card.subtypes and &1.tapped))
      assert caves == 2 or length(tokens(s, me, :bat)) == caves
      assert length(tokens(s, me, :bat)) == caves
    end

    test "a land sees the spell its own mana paid for" do
      {s, me, _, [smithy]} = ready(["Thousand Moons Smithy"], 0)
      s = State.update_permanent(s, smithy, & &1)
      {_, s} = put_all(s, me, List.duplicate("Grizzly Bears", 5))
      s = next_turn(s, me)
      barracks = named(s, me, "Barracks of the Thousand")
      assert barracks
      s = State.update_permanent(s, barracks, &%{&1 | tapped: false})
      s = play(s, me, "Warden of the Inner Sky")
      assert length(tokens(s, me, :gnome)) == 1
    end
  end

  describe "counting" do
    test "times descended and Fungi" do
      {s, me, _, [tyrant]} = ready(["The Mycotyrant"])
      s = play(s, me, "Another Chance")
      n = length(for name <- graveyard(s, me), name != "Another Chance", do: name)
      s = to_end(s)
      assert length(tokens(s, me, :fungus)) == n
      assert size(s, tyrant) == {n + 1, n + 1}
    end

    test "permanent cards in the graveyard" do
      {s, me, _, _} = ready()
      {_, s} = in_graveyard(s, me, "Grizzly Bears")
      {_, s} = in_graveyard(s, me, "Forest")
      {big, s} = in_graveyard(s, me, "Colossadactyl")
      {small, s} = in_graveyard(s, me, "Pathfinding Axejaw")
      {id, s} = give(s, me, "Squirming Emergence")
      s = act!(s, {:cast, id})
      assert at_card(big) in options(s) and at_card(small) in options(s)
      s = choosing(s, [at_card(big)])
      assert mine_now(s, me, "Colossadactyl")

      {s, me, _, _} = ready()
      {big, s} = in_graveyard(s, me, "Colossadactyl")
      {_, s} = in_graveyard(s, me, "Grizzly Bears")
      {small, s} = in_graveyard(s, me, "Cenote Scout")
      {id, s} = give(s, me, "Squirming Emergence")
      s = act!(s, {:cast, id})
      assert at_card(small) in options(s)
      refute at_card(big) in options(s)
    end

    test "Souls of the Lost" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"])
      s = play(s, me, "Souls of the Lost", [{:sacrifice, bear}])
      assert size(s, named(s, me, "Souls of the Lost")) == {1, 2}
    end

    test "the cards kept on top by a surveil" do
      {s, me, _, _} = ready()
      s = library(s, me, ["Forest", "Grizzly Bears", "Island"])
      [a, b | _] = for o <- State.player(s, me).library, do: o.id
      s = play(s, me, "Starving Revenant", [{:surveil, [a], [b]}])
      assert hand(s, me) == ["Forest"] and life(s, me) == 17
    end

    test "damage beyond what kills, and creatures that left" do
      {s, me, them, _} = ready()
      {bear, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Magmatic Galleon", [at_permanent(bear)])
      assert length(tokens(s, me, :treasure)) == 1

      {s, me, _, [bear]} = ready(["Grizzly Bears"])
      s = play(s, me, "Bedevil", [at_permanent(bear)])
      s = play(s, me, "Kutzil's Flanker", [{:modes, [0]}])
      assert counters(s, named(s, me, "Kutzil's Flanker"), :p1p1) == 1
    end

    test "Amalia with exactly 20 power destroys the others" do
      {s, me, _, [amalia, bear]} = ready(["Amalia Benavides Aguirre", "Grizzly Bears"])
      s = s |> library(me, ["Grizzly Bears", "Forest"]) |> with_counters(amalia, :p1p1, 17)
      s = play(s, me, "Holy Cow")
      assert power(s, amalia) == 20
      refute on_battlefield?(s, bear)
    end

    test "the power of the creatures that died" do
      {s, me, _, _} = ready(["The Skullspore Nexus", "Grizzly Bears", "Colossadactyl"])
      s = play(s, me, "Bringer of the Last Gift")
      # Everything but the Bringer: their cards weren't in the graveyard before.
      assert [token] = tokens(s, me, :fungus)
      assert size(s, token.id) == {6, 6}
      refute mine_now(s, me, "Grizzly Bears")
    end

    test "the mana value of a discarded card" do
      {s, me, them, [god]} = ready(["The Ancient One"], 4)
      s = library(s, me, ["Colossadactyl"])
      s = s |> activate(god, 0) |> choosing([at_player(them)])
      assert length(graveyard(s, them)) == 4
    end
  end

  describe "for as long as" do
    test "it remains tapped, its abilities can't be activated" do
      {s, _me, them, [net]} = ready(["Braided Net"])
      s = with_counters(s, net, :net, 3)
      {dino, s} = put(s, them, "Hotfoot Gnome")
      s = s |> activate(net, 0, [at_permanent(dino)]) |> choosing()
      assert has?(s, dino, :cant_activate)

      s =
        State.event(
          State.update_permanent(s, dino, &%{&1 | tapped: false}),
          {:becomes_untapped, dino}
        )

      refute has?(s, dino, :cant_activate)
    end

    test "the Larcenist stays, two permanents are Treasures" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"])
      {dino, s} = put(s, them, "Colossadactyl")
      s = play(s, me, "Kitesail Larcenist", [at_permanent(bear), at_permanent(dino)])

      for id <- [bear, dino] do
        o = State.permanent(s, id)
        assert Characteristics.types(s, o) == [:artifact]
        refute Characteristics.has?(s, o, :reach)
      end

      s = dies(s, named(s, me, "Kitesail Larcenist"))
      assert size(s, dino) == {4, 5}
    end
  end

  describe "singles" do
    test "life lost is doubled on its controller's turn" do
      {s, me, them, _} = ready(["Bloodletter of Aclazotz"])
      s = play(s, me, "Vault Plunderer", [at_player(them)])
      assert life(s, them) == 18
    end

    test "damage costs twice the life, all of it counted" do
      {s, me, them, _} = ready(["Bloodletter of Aclazotz"])
      s = play(s, me, "Slick Sequence", [at_player(them)])
      assert life(s, them) == 16
      assert Doppelgang.Condition.holds?(s, {:opponent_lost_life_at_least, 4}, me, nil)
      refute Doppelgang.Condition.holds?(s, {:opponent_lost_life_at_least, 5}, me, nil)
    end

    test "an equip cost of mana or a card" do
      {s, me, _, [flail, _]} = ready(["Bloodthorn Flail", "Grizzly Bears"], 0)
      refute Enum.any?(options(s), &match?({:activate, ^flail, _}, &1))
      {_, s} = give(s, me, "Forest")
      assert {:activate, flail, 1} in options(s)
    end

    test "the ball goes to the attacking player" do
      {s, _me, them, [ball]} = ready(["Contested Game Ball"])
      {bear, s} = put(s, them, "Grizzly Bears")

      s =
        s
        |> pass_until(at(2, :declare_attackers))
        |> attack([bear])
        |> onward(&(&1.step == :main2))

      assert %{controller: ^them, tapped: false} = State.permanent(s, ball)
    end

    test "a Dinosaur shown gives life" do
      {s, me, _, _} = ready()
      s = play(s, me, "Armored Kincaller")
      assert life(s, me) == 20
      {_, s} = give(s, me, "Colossadactyl")
      s = play(s, me, "Armored Kincaller")
      assert life(s, me) == 23
    end

    test "every creature but one of each player's is destroyed" do
      {s, me, them, _} = ready(["Grizzly Bears", "Colossadactyl"], 4)
      {[_, scout], s} = put_all(s, them, ["Grizzly Bears", "Cenote Scout"])
      s = play(s, me, "Unstable Glyphbridge", [{:choose, scout}])
      assert [%{card: %{name: "Grizzly Bears"}}] = State.creatures(s, me)
      assert [%{id: ^scout}] = State.creatures(s, them)
    end

    test "one who attacked can't cast, and one who cast can't attack" do
      {s, me, them, [bridge, _]} = ready(["Unstable Glyphbridge", "Runaway Boulder"], 4)
      s = crafts(s, bridge, [])
      assert mine_now(s, me, "Sandswirl Wanderglyph")
      {bear, s} = put(s, them, "Grizzly Bears")
      {_, s} = put(s, them, "Forest")
      s = pass_until(s, at(2, :main1))
      s = rich(s, them)
      s = play(s, them, "Acrobatic Leap", [at_permanent(bear)])
      s = pass_until(s, &(&1.step in [:declare_attackers, :end_of_combat, :main2]))
      refute match?(%{kind: :attack}, decision(s)) and {:attack, bear} in options(s)

      s = s |> pass_until(at(4, :declare_attackers)) |> attack([bear])
      {leap, s} = give(rich(s, them), them, "Acrobatic Leap")
      s = if decision(s).kind == :block, do: act!(s, :done), else: s
      assert decision(s).player == them
      refute {:cast, leap} in options(s)
    end

    test "Glowcap Lantern looks and explores" do
      {s, me, _, [lantern, bear]} = ready(["Glowcap Lantern", "Grizzly Bears"])
      s = library(s, me, ["Cenote Scout", "Forest", "Forest"])
      s = s |> activate(lantern, 0, [at_permanent(bear)]) |> choosing()
      s = hit(s, bear)
      assert counters(s, bear, :p1p1) == 1
    end

    test "Hunter's Blowgun changes with the turn" do
      {s, _me, them, [gun, bear]} = ready(["Hunter's Blowgun", "Grizzly Bears"])
      s = s |> activate(gun, 0, [at_permanent(bear)]) |> choosing()
      assert has?(s, bear, :deathtouch) and not has?(s, bear, :reach)
      s = pass_until(s, at(2, :upkeep))
      assert has?(s, bear, :reach) and not has?(s, bear, :deathtouch)
      assert them
    end

    test "the Paleontologist's Dinosaurs come from exile with a finality counter" do
      {s, me, _, [paleo]} = ready(["Intrepid Paleontologist"])
      {card, s} = in_graveyard(s, me, "Colossadactyl")
      s = s |> activate(paleo, 5, [at_card(card)]) |> choosing()
      [%{id: id}] = State.player(s, me).exile
      way = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == id))
      s = s |> act!(way) |> choosing()
      assert counters(s, named(s, me, "Colossadactyl"), :finality) == 1
    end

    test "the Tomb's creature is a Vampire too" do
      {s, me, _, [journal]} = ready(["Tarrian's Journal"])
      s = s |> activate(journal, 1) |> choosing()
      tomb = named(s, me, "The Tomb of Aclazotz")
      {card, s} = in_graveyard(s, me, "Grizzly Bears")
      s = State.update_permanent(s, tomb, &%{&1 | tapped: false})
      s = s |> activate(tomb, 1) |> choosing()
      way = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == card))
      s = s |> act!(way) |> choosing()
      bear = named(s, me, "Grizzly Bears")
      assert counters(s, bear, :finality) == 1
      assert :vampire in Characteristics.subtypes(s, State.permanent(s, bear))
    end

    test "Abuelo's Awakening makes an artifact a Spirit" do
      {s, me, _, _} = ready([], 4)
      {card, s} = in_graveyard(s, me, "Boom Box")
      {_, s} = in_graveyard(s, me, "Dead Weight")
      s = play(s, me, "Abuelo's Awakening", [{:x, 2}, at_card(card)])
      box = named(s, me, "Boom Box")
      assert size(s, box) == {3, 3} and has?(s, box, :flying)
    end

    test "a name is chosen for the Spyglass, its abilities off" do
      {s, me, them, _} = ready()
      {box, s} = put(s, them, "Boom Box")
      {_, s} = give(s, them, "Boom Box")
      {id, s} = give(s, me, "Sorcerous Spyglass")
      s = s |> act!({:cast, id}) |> choosing(["Boom Box"])
      s = s |> pass_until(at(2, :main1)) |> rich(them, 3)
      refute {:activate, box, 0} in options(s)
    end

    test "a permanent becomes a copy of the spell its mana paid for" do
      {s, me, _, [well]} = ready(["The Everflowing Well"], 0)
      {_, s} = Enum.map_reduce(1..8, s, fn _, s -> in_graveyard(s, me, "Forest") end)
      s = next_turn(s, me)
      pools = named(s, me, "The Myriad Pools")
      assert pools == well
      {bear, s} = put(s, me, "Grizzly Bears")
      s = lands(s, me, "Forest", 3)
      {id, s} = give(s, me, "Waterwind Scout")
      s = act!(s, {:activate, pools, 0}) |> act!({:cast, id}) |> choosing([at_permanent(bear)])
      assert has?(s, bear, :flying)
    end

    test "a Cave put onto the battlefield gives life" do
      {s, me, _, _} = ready()
      s = library(s, me, ["Boom Box"])
      {_, s} = give(s, me, "Hidden Courtyard")
      s = play(s, me, "Spelunking")
      assert life(s, me) == 24
      refute mine_now(s, me, "Hidden Courtyard").tapped
    end

    test "a discarded card spares the damage" do
      {s, me, them, _} = ready(["Zoyowa Lava-Tongue"])
      s = play(s, me, "Mephitic Draught")
      s = dies(s, named(s, me, "Mephitic Draught"))
      {_, s} = give(s, them, "Forest")
      before = length(hand(s, them))
      s = to_end(s)
      assert life(s, them) == 20 and length(hand(s, them)) <= before
    end

    test "the Calendar counts what untaps" do
      {s, me, _, [calendar]} = ready(["The Millennium Calendar"], 0)
      {ids, s} = put_all(s, me, ["Grizzly Bears", "Grizzly Bears", "Forest"])
      s = Enum.reduce(ids, s, &tapped(&2, &1))
      s = next_turn(s, me)
      assert counters(s, calendar, :time) == 3
    end

    test "both modes after descending" do
      {s, me, them, [draught]} = ready(["Mephitic Draught"])
      {bear, s} = put(s, them, "Grizzly Bears")
      {ring, s} = put(s, them, "Dire Flail")
      s = dies(s, draught)
      s = s |> act!(:pass) |> choosing()

      s =
        play(s, me, "Molten Collapse", [{:modes, [0, 1]}, at_permanent(bear), at_permanent(ring)])

      refute on_battlefield?(s, bear) or on_battlefield?(s, ring)
    end

    test "a counter of its own kind turns the map over" do
      {s, me, _, [map]} = ready(["Treasure Map"])
      s = with_counters(s, map, :landmark, 2)
      s = s |> activate(map, 0) |> choosing()
      assert mine_now(s, me, "Treasure Cove")
      assert length(tokens(s, me, :treasure)) == 3
    end

    test "the Echo becomes another creature for the turn" do
      {s, me, _, [echo, dino]} = ready(["Deepfathom Echo", "Colossadactyl"])
      s = library(s, me, ["Forest", "Forest", "Forest"])
      s = onward(s, &(&1.step == :declare_attackers or &1.step == :main2), [{:choose, dino}])
      assert has?(s, echo, :reach)
    end
  end
end
