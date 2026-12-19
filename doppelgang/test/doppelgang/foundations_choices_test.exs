defmodule Doppelgang.FoundationsChoicesTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Object, Oracle, State}

  defp card(text) do
    {:ok, card, _} = Oracle.parse(text)
    struct!(Card, card)
  end

  defp bear(name \\ "Test Bear", power \\ 2),
    do: card("#{name} {1}{G}\nCreature — Bear #{power}/2")

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp hand(s, p, card) do
    object = %Object{id: s.next_id, card: card, owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | hand: [object | &1.hand]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  defp creature(s, p, card) do
    {id, s} = put(s, p, "Plains")
    {id, State.update_permanent(s, id, &%{&1 | card: card})}
  end

  defp named(s, name), do: Enum.find(s.battlefield, &(&1.card.name == name))

  defp passes(s, n), do: Enum.reduce(1..n, s, fn _, s -> act!(s, :pass) end)

  describe "attach it to target creature" do
    test "an Equipment attaches itself as it enters" do
      armor =
        card("""
        Celestial Armor {2}{W}
        Artifact — Equipment
        When this Equipment enters, attach it to target creature you control. That creature gains hexproof and indestructible until end of turn.
        Equipped creature gets +2/+0 and has flying.
        Equip {3}{W}
        """)

      {s, first, _} = start()
      s = lands(s, first, "Plains", 3)
      {bear, s} = creature(s, first, bear())
      {id, s} = hand(s, first, armor)
      s = main(s, first)
      s = s |> cast(id) |> passes(2)
      s = act!(s, {:target, {:permanent, bear}}) |> passes(2)
      assert named(s, "Celestial Armor").attached_to == bear
      assert Characteristics.power(s, State.permanent(s, bear)) == 4
    end
  end

  describe "have it fight" do
    test "its controller may have the creature fight a creature they don't control" do
      indrik =
        card("""
        Affectionate Indrik {5}{G}
        Creature — Beast 4/4
        When this creature enters, you may have it fight target creature you don't control.
        """)

      {s, first, second} = start()
      s = lands(s, first, "Forest", 6)
      {victim, s} = creature(s, second, bear("Victim", 3))
      {id, s} = hand(s, first, indrik)
      s = main(s, first)
      s = s |> cast(id) |> passes(2)
      s = act!(s, {:target, {:permanent, victim}}) |> passes(2)
      s = act!(s, :yes)
      refute on_battlefield?(s, victim)
      assert named(s, "Affectionate Indrik").damage == 3
    end
  end

  defp bury(s, p, card) do
    object = %Object{id: s.next_id, card: card, owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  describe "all the cards of a graveyard zone" do
    test "returns every creature card with a mana value limit from your graveyard" do
      raise_the_past =
        card("""
        Raise the Past {2}{W}{W}
        Sorcery
        Return all creature cards with mana value 2 or less from your graveyard to the battlefield.
        """)

      {s, first, second} = start()
      s = lands(s, first, "Plains", 4)
      {id, s} = hand(s, first, raise_the_past)
      {_, s} = bury(s, first, bear("Cheap One"))
      {_, s} = bury(s, first, card("Big One {3}{G}\nCreature — Beast 4/4"))
      {_, s} = bury(s, second, bear("Their Cheap"))
      s = main(s, first)
      s = s |> cast(id) |> passes(2)
      assert named(s, "Cheap One").controller == first
      assert named(s, "Big One") == nil
      assert named(s, "Their Cheap") == nil
    end

    test "puts every creature card from all graveyards onto the battlefield under your control" do
      rise =
        card("""
        Rise of the Dark Realms {7}{B}{B}
        Sorcery
        Put all creature cards from all graveyards onto the battlefield under your control.
        """)

      {s, first, second} = start()
      s = lands(s, first, "Swamp", 9)
      {id, s} = hand(s, first, rise)
      {_, s} = bury(s, first, bear("Mine"))
      {_, s} = bury(s, second, bear("Theirs"))
      s = main(s, first)
      s = s |> cast(id) |> passes(2)
      assert named(s, "Mine").controller == first
      assert named(s, "Theirs").controller == first
      assert graveyard(s, second) == []
    end
  end

  describe "double target creature's power" do
    test "gives it +X/+0 until end of turn, X its power" do
      bulk_up =
        card("""
        Bulk Up {1}{R}
        Instant
        Double target creature's power until end of turn.
        """)

      {s, first, _} = start()
      s = lands(s, first, "Mountain", 2)
      {target, s} = creature(s, first, bear("Target", 3))
      {id, s} = hand(s, first, bulk_up)
      s = main(s, first)
      s = s |> cast(id, [{:permanent, target}]) |> passes(2)
      assert Characteristics.power(s, State.permanent(s, target)) == 6
    end
  end

  describe "return all attacking creatures to their owner's hand" do
    test "only the attackers go back" do
      aetherize =
        card("""
        Aetherize {3}{U}
        Instant
        Return all attacking creatures to their owner's hand.
        """)

      {s, first, second} = start()
      s = lands(s, first, "Island", 4)
      {attacker, s} = creature(s, first, bear("Attacker"))
      {_, s} = creature(s, first, bear("Home"))
      s = to_attacks(s)
      {id, s} = hand(s, first, aetherize)
      s = act!(s, {:attack, attacker}) |> act!(:done)
      s = cast(s, id) |> passes(2)
      assert named(s, "Attacker") == nil
      assert named(s, "Home")
      assert Enum.any?(State.hand(s, first), &(&1.card.name == "Attacker"))
      assert second
    end
  end

  describe "end the turn" do
    test "exiles the stack and the turn passes to the next player" do
      time_stop =
        card("""
        Time Stop {4}{U}{U}
        Instant
        End the turn.
        """)

      {s, first, second} = start()
      s = lands(s, first, "Island", 6)
      {id, s} = hand(s, first, time_stop)
      s = main(s, first)
      s = s |> cast(id) |> passes(2)
      assert s.stack == []
      assert s.turn == 2 and s.active == second
      assert Enum.any?(State.player(s, first).exile, &(&1.card.name == "Time Stop"))
    end
  end

  describe "mana value no greater than the source's power" do
    test "the card's limit is the power the dying creature last had" do
      panda =
        card("""
        Fiendish Panda {2}{W}{B}
        Creature — Bear Demon 3/2
        When this creature dies, return another target non-Bear creature card with mana value less than or equal to this creature's power from your graveyard to the battlefield.
        """)

      {s, first, _} = start()
      {_, s} = creature(s, first, panda)
      s = State.update_permanent(s, named(s, "Fiendish Panda").id, &%{&1 | damage: 2})
      {_, s} = bury(s, first, card("Cheap One {1}{B}\nCreature — Human 1/1"))
      {_, s} = bury(s, first, card("Pricey One {3}{B}\nCreature — Human 1/1"))
      {_, s} = bury(s, first, bear("A Bear"))
      s = pass_until(s, &(&1.pending != nil or &1.stack != []))
      options = for {:target, {:card, id}} <- options(s), do: id
      names = for o <- State.player(s, first).graveyard, o.id in options, do: o.card.name
      assert names == ["Cheap One"]
    end
  end

  describe "its controller creates" do
    test "the controller of a destroyed permanent gets the token" do
      stroke =
        card("""
        Stroke of Midnight {2}{W}
        Instant
        Destroy target nonland permanent. Its controller creates a 1/1 white Soldier creature token.
        """)

      {s, first, second} = start()
      s = lands(s, first, "Plains", 3)
      {victim, s} = creature(s, second, bear("Victim"))
      {id, s} = hand(s, first, stroke)
      s = main(s, first)
      s = s |> cast(id, [{:permanent, victim}]) |> passes(2)
      refute on_battlefield?(s, victim)
      assert [token] = for(o <- s.battlefield, o.card.name == "Soldier", do: o)
      assert token.controller == second
    end

    test "the controller of a countered spell gets the Treasures" do
      offer =
        card("""
        An Offer You Can't Refuse {U}
        Instant
        Counter target noncreature spell. Its controller creates two Treasure tokens.
        """)

      bolt = card("Test Bolt {R}\nInstant\nTest Bolt deals 3 damage to any target.")

      {s, first, second} = start()
      s = s |> lands(first, "Mountain", 1) |> lands(second, "Island", 1)
      {bolt_id, s} = hand(s, first, bolt)
      {offer_id, s} = hand(s, second, offer)
      s = main(s, first)
      s = cast(s, bolt_id, [{:player, second}])
      s = act!(s, :pass)
      s = cast(s, offer_id, [{:spell, hd(s.stack).id}])
      s = passes(s, 2)

      assert Enum.count(s.battlefield, &(&1.card.name == "Treasure" and &1.controller == first)) ==
               2
    end
  end

  describe "double each kind of counter" do
    test "every kind of counter on each target creature or artifact is doubled" do
      zimone =
        card("""
        Zimone, Paradox Sculptor {2}{G}{U}
        Legendary Creature — Human Wizard 1/4
        {G}{U}, {T}: Double the number of each kind of counter on up to two target creatures and/or artifacts you control.
        """)

      {s, first, _} = start()
      s = s |> lands(first, "Forest", 1) |> lands(first, "Island", 1)
      {zimone_id, s} = creature(s, first, zimone)
      {target, s} = creature(s, first, bear("Target"))
      s = State.update_permanent(s, target, &%{&1 | counters: %{p1p1: 2, stun: 1}})
      s = pass_until(s, at(1, :main1))
      s = act!(s, {:activate, zimone_id, 0})
      s = act!(s, {:target, {:permanent, target}}) |> act!(:no_target)
      s = s |> pay() |> passes(2)
      assert State.permanent(s, target).counters == %{p1p1: 4, stun: 2}
    end
  end

  describe "targets controlled by different players" do
    test "the second target can't be controlled by the first one's controller" do
      run_away =
        card("""
        Run Away Together {1}{U}
        Instant
        Choose two target creatures controlled by different players. Return those creatures to their owners' hands.
        """)

      {s, first, second} = start()
      s = lands(s, first, "Island", 2)
      {mine, s} = creature(s, first, bear("Mine"))
      {_, s} = creature(s, first, bear("Mine Too"))
      {theirs, s} = creature(s, second, bear("Theirs"))
      {id, s} = hand(s, first, run_away)
      s = main(s, first)
      s = act!(s, {:cast, id})
      assert {:target, {:permanent, mine}} in options(s)
      s = act!(s, {:target, {:permanent, mine}})
      assert options(s) == [{:target, {:permanent, theirs}}]
      s = act!(s, {:target, {:permanent, theirs}}) |> pay() |> passes(2)
      assert named(s, "Mine") == nil and named(s, "Theirs") == nil
      assert named(s, "Mine Too")
    end

    test "can't be cast when every creature has the same controller" do
      run_away =
        card("""
        Run Away Together {1}{U}
        Instant
        Choose two target creatures controlled by different players. Return those creatures to their owners' hands.
        """)

      {s, first, _} = start()
      s = lands(s, first, "Island", 2)
      {_, s} = creature(s, first, bear("Mine"))
      {_, s} = creature(s, first, bear("Mine Too"))
      {id, s} = hand(s, first, run_away)
      s = main(s, first)
      refute {:cast, id} in options(s)
    end
  end

  describe "Fiery Annihilation" do
    test "exiles the Equipment attached to the creature, and the creature if it dies" do
      annihilation =
        card("""
        Fiery Annihilation {2}{R}
        Instant
        Fiery Annihilation deals 5 damage to target creature. Exile up to one target Equipment attached to that creature. If that creature would die this turn, exile it instead.
        """)

      sword = card("Test Sword {1}\nArtifact — Equipment\nEquip {2}")
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 3)
      {victim, s} = creature(s, second, bear("Victim"))
      {other, s} = creature(s, second, sword)
      {unattached, s} = creature(s, second, sword)
      s = State.update_permanent(s, other, &%{&1 | attached_to: victim})
      {id, s} = hand(s, first, annihilation)
      s = main(s, first)
      s = act!(s, {:cast, id})
      s = act!(s, {:target, {:permanent, victim}})
      assert options(s) == [{:target, {:permanent, other}}, :no_target]
      assert unattached
      s = act!(s, {:target, {:permanent, other}}) |> pay() |> passes(2)
      refute on_battlefield?(s, victim)
      refute on_battlefield?(s, other)
      assert graveyard(s, second) == []
      assert Enum.any?(State.player(s, second).exile, &(&1.card.name == "Victim"))
    end
  end

  describe "search, shuffle and put on top" do
    test "the found basic land ends up on top of the library" do
      guide =
        card("""
        Campus Guide {2}
        Artifact Creature — Golem 2/1
        When this creature enters, you may search your library for a basic land card, reveal it, then shuffle and put that card on top.
        """)

      deck = List.duplicate("Plains", 30) ++ ["Forest"] ++ List.duplicate("Plains", 29)
      {s, first, _} = start([deck, deck])
      s = lands(s, first, "Plains", 2)
      {id, s} = hand(s, first, guide)
      s = main(s, first)
      s = s |> cast(id) |> passes(4)
      s = act!(s, :yes)
      forest = Enum.find(State.player(s, first).library, &(&1.card.name == "Forest"))
      s = act!(s, {:search, forest.id})
      assert hd(State.player(s, first).library).card.name == "Forest"
    end
  end

  describe "reveal until a kind of card" do
    test "the first creature card goes to hand and the cards revealed before it to the bottom" do
      spinner =
        card("""
        Spinner of Souls {2}{G}
        Creature — Spider Spirit 4/3
        Whenever another nontoken creature you control dies, you may reveal cards from the top of your library until you reveal a creature card. Put that card into your hand and the rest on the bottom of your library in a random order.
        """)

      deck = List.duplicate("Plains", 9) ++ ["Grizzly Bears"] ++ List.duplicate("Plains", 40)
      {s, first, _} = start([deck, deck])
      {_, s} = creature(s, first, spinner)
      {dying, s} = creature(s, first, bear("Dying"))
      s = State.update_permanent(s, dying, &%{&1 | damage: 2})
      library = for o <- State.player(s, first).library, do: o.card.name
      assert Enum.take(library, 3) == ["Plains", "Plains", "Grizzly Bears"]
      s = pass_until(s, &(&1.pending != nil or &1.stack != []))
      s = if s.stack != [], do: passes(s, 2), else: s
      s = act!(s, :yes)
      assert Enum.any?(State.hand(s, first), &(&1.card.name == "Grizzly Bears"))
      bottom = State.player(s, first).library |> Enum.take(-2) |> Enum.map(& &1.card.name)
      assert bottom == ["Plains", "Plains"]
      assert hd(State.player(s, first).library).card.name == "Plains"
    end
  end

  describe "reveal a creature card from among the top cards and put it onto the battlefield" do
    test "its mana value can't exceed the number of lands you control" do
      loot =
        card("""
        Loot, Exuberant Explorer {2}{G}
        Legendary Creature — Beast Noble 1/4
        {4}{G}{G}, {T}: Look at the top six cards of your library. You may reveal a creature card with mana value less than or equal to the number of lands you control from among them and put it onto the battlefield. Put the rest on the bottom in a random order.
        """)

      big = card("Big One {8}\nCreature — Golem 9/9")
      deck = List.duplicate("Plains", 7) ++ ["Grizzly Bears"] ++ List.duplicate("Plains", 40)
      {s, first, _} = start([deck, deck])
      s = lands(s, first, "Forest", 6)
      {loot_id, s} = creature(s, first, loot)
      object = %Object{id: s.next_id, card: big, owner: first, controller: first}
      s = %{s | next_id: s.next_id + 1}
      s = State.update_player(s, first, &%{&1 | library: [object | &1.library]})
      s = pass_until(s, at(1, :main1))
      s = act!(s, {:activate, loot_id, 0}) |> pay() |> passes(2)
      assert %{kind: :dig, options: options} = decision(s)
      bears = Enum.find(State.player(s, first).library, &(&1.card.name == "Grizzly Bears"))
      assert options == [{:take, []}, {:take, [bears.id]}]
      s = act!(s, {:take, [bears.id]})
      assert named(s, "Grizzly Bears").controller == first
    end
  end

  describe "reveal a creature or land card from among the top cards" do
    test "either kind can be taken into hand" do
      dig =
        card("""
        Test Dig {1}{G}
        Sorcery
        Look at the top four cards of your library. You may reveal a creature or land card from among them and put it into your hand. Put the rest on the bottom of your library in a random order.
        """)

      deck =
        List.duplicate("Plains", 7) ++
          ["Lightning Bolt", "Grizzly Bears"] ++ List.duplicate("Forest", 40)

      {s, first, _} = start([deck, deck])
      s = lands(s, first, "Forest", 2)
      {id, s} = hand(s, first, dig)
      s = main(s, first)
      s = s |> cast(id) |> passes(2)
      assert %{kind: :dig, options: options} = decision(s)
      assert length(options) == 4
    end
  end

  describe "put one of the cards looked at back on top" do
    test "the card kept stays on top and the rest go to the graveyard" do
      look =
        card("""
        Test Look {1}{B}
        Sorcery
        Look at the top three cards of your library. You may put one of those cards back on top of your library. Put the rest into your graveyard.
        """)

      deck =
        List.duplicate("Plains", 7) ++
          ["Lightning Bolt", "Grizzly Bears", "Giant Growth"] ++ List.duplicate("Forest", 40)

      {s, first, _} = start([deck, deck])
      s = lands(s, first, "Swamp", 2)
      {id, s} = hand(s, first, look)
      s = main(s, first)
      s = s |> cast(id) |> passes(2)
      assert %{kind: :dig, options: options} = decision(s)
      keep = Enum.find(State.player(s, first).library, &(&1.card.name == "Grizzly Bears"))
      s = act!(s, {:take, [keep.id]})
      assert hd(State.player(s, first).library).card.name == "Grizzly Bears"
      assert Enum.sort(graveyard(s, first)) == ["Giant Growth", "Lightning Bolt", "Test Look"]
      assert length(options) == 4
    end
  end

  describe "as it enters, choose" do
    test "a creature type: it enters with a counter for each creature of that type" do
      banner =
        card("""
        Banner of Kinship {5}
        Artifact
        As this artifact enters, choose a creature type. This artifact enters with a fellowship counter on it for each creature you control of the chosen type.
        Creatures you control of the chosen type get +1/+1 for each fellowship counter on this artifact.
        """)

      {s, first, second} = start()
      {goblin_a, s} = creature(s, first, card("Goblin A {R}\nCreature — Goblin 1/1"))
      {_, s} = creature(s, first, card("Goblin B {R}\nCreature — Goblin 1/1"))
      {elf, s} = creature(s, first, card("Elf {G}\nCreature — Elf 1/1"))
      {_, s} = creature(s, second, card("Goblin C {R}\nCreature — Goblin 1/1"))
      {banner_id, s} = creature(s, first, banner)
      s = Doppelgang.Turn.give_priority(s, first)
      assert %{kind: :creature_type, options: options} = decision(s)
      assert {:creature_type, :goblin} in options
      s = act!(s, {:creature_type, :goblin})
      assert State.permanent(s, banner_id).counters == %{fellowship: 2}
      assert Characteristics.power(s, State.permanent(s, goblin_a)) == 3
      assert Characteristics.power(s, State.permanent(s, elf)) == 1
    end

    test "a colour: creatures of that colour get the bonus" do
      heraldic =
        card("""
        Heraldic Banner {3}
        Artifact
        As this artifact enters, choose a color.
        Creatures you control of the chosen color get +1/+0.
        {T}: Add one mana of the chosen color.
        """)

      {s, first, _} = start()
      {green, s} = creature(s, first, bear("Green Bear"))
      {red, s} = creature(s, first, card("Red One {R}\nCreature — Goblin 1/1"))
      {_, s} = creature(s, first, heraldic)
      s = Doppelgang.Turn.give_priority(s, first)
      s = act!(s, {:colour, :G})
      assert Characteristics.power(s, State.permanent(s, green)) == 3
      assert Characteristics.power(s, State.permanent(s, red)) == 1
    end
  end

  describe "return that card as an Angel" do
    test "a nontoken, non-Angel creature comes back with a counter, flying and the Angel type" do
      call =
        card("""
        Valkyrie's Call {3}{W}{W}
        Enchantment
        Whenever a nontoken, non-Angel creature you control dies, return that card to the battlefield under its owner's control with a +1/+1 counter on it. It has flying and is an Angel in addition to its other types.
        """)

      {s, first, _} = start()
      {_, s} = creature(s, first, call)
      {dying, s} = creature(s, first, bear("Dying Bear"))
      s = State.update_permanent(s, dying, &%{&1 | damage: 2})
      s = pass_until(s, &(&1.pending != nil or &1.stack != []))
      s = passes(s, 2)
      returned = named(s, "Dying Bear")
      assert returned.counters == %{p1p1: 1}
      assert Characteristics.has?(s, returned, :flying)
      assert :angel in Characteristics.subtypes(s, returned)
      assert Characteristics.power(s, returned) == 3
    end
  end

  describe "each opponent chooses a permanent of each type and sacrifices the rest" do
    test "keeps one permanent of each type, lands included, and only for opponents" do
      ultimate =
        card("""
        Test Ultimate {4}{B}{B}
        Sorcery
        Each opponent chooses a permanent they control of each permanent type and sacrifices the rest.
        """)

      {s, first, second} = start()
      s = lands(s, first, "Swamp", 6)
      {mine, s} = creature(s, first, bear("Mine"))
      {_, s} = creature(s, second, bear("Theirs A"))
      {_, s} = creature(s, second, bear("Theirs B"))
      {_, s} = put(s, second, "Plains")
      {_, s} = put(s, second, "Plains")
      {id, s} = hand(s, first, ultimate)
      s = main(s, first)
      s = s |> cast(id) |> passes(2)
      assert %{kind: :keep, player: ^second} = decision(s)
      s = act!(s, hd(options(s)))
      s = if decision(s).kind == :keep, do: act!(s, hd(options(s))), else: s
      theirs = Enum.filter(s.battlefield, &(&1.controller == second))
      assert length(theirs) == 2
      assert on_battlefield?(s, mine)
    end
  end

  describe "exile the top cards, choose one of them" do
    test "only the chosen card may be played" do
      raider =
        card("""
        Test Raider {1}{R}
        Creature — Orc 2/2
        When this creature enters, exile the top two cards of your library. Choose one of them. Until the end of your next turn, you may play that card.
        """)

      deck =
        List.duplicate("Plains", 7) ++
          ["Lightning Bolt", "Grizzly Bears"] ++ List.duplicate("Forest", 40)

      {s, first, _} = start([deck, deck])
      s = lands(s, first, "Mountain", 2)
      {id, s} = hand(s, first, raider)
      s = main(s, first)
      s = s |> cast(id) |> passes(4)
      assert %{kind: :choose_exiled, options: options} = decision(s)
      assert length(options) == 2
      [{:choose, chosen} | _] = options
      s = act!(s, {:choose, chosen})
      exiled = State.player(s, first).exile
      assert length(exiled) == 2
      assert [%{may_cast: may}] = Enum.filter(exiled, &(&1.id == chosen))
      assert may != nil
      assert [%{may_cast: nil}] = Enum.reject(exiled, &(&1.id == chosen))
    end
  end

  describe "cards from a single graveyard" do
    test "the second target is in the same graveyard, and a creature exiled drains" do
      zombie =
        card("""
        Test Zombie {3}{B}
        Creature — Zombie 4/2
        When this creature enters, exile up to two target cards from a single graveyard. If at least one creature card was exiled this way, each opponent loses 2 life and you gain 2 life.
        """)

      {s, first, second} = start()
      s = lands(s, first, "Swamp", 4)
      {mine, s} = bury(s, first, bear("My Bear"))
      {theirs, s} = bury(s, second, bear("Their Bear"))

      {their_other, s} =
        bury(
          s,
          second,
          card("Their Spell {R}\nInstant\nTheir Spell deals 1 damage to any target.")
        )

      {id, s} = hand(s, first, zombie)
      s = main(s, first)
      s = s |> cast(id) |> passes(2)
      s = act!(s, {:target, {:card, theirs}})
      assert Enum.sort(for {:target, {:card, c}} <- options(s), do: c) == [their_other]
      s = act!(s, {:target, {:card, their_other}}) |> passes(2)
      assert graveyard(s, second) == []
      assert graveyard(s, first) == ["My Bear"]
      assert mine
      assert life(s, second) == 18
      assert life(s, first) == 22
    end
  end
end
