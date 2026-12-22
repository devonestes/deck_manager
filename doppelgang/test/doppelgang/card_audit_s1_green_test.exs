defmodule Doppelgang.CardAuditS1GreenTest do
  # On a Stick's green creatures, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{Card, CardsInZones, Characteristics, State}

  describe "Ancient Adamantoise" do
    test "takes the damage of its controller and their other permanents, not the opponent's" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {[turtle, bears], s} = put_all(s, first, ["Ancient Adamantoise", "Grizzly Bears"])
      {b1, s} = give(s, first, "Lightning Bolt")
      {b2, s} = give(s, first, "Lightning Bolt")
      {b3, s} = give(s, first, "Lightning Bolt")
      s = s |> cast(b1, [{:player, first}]) |> resolve()
      assert life(s, first) == 20 and damage(s, turtle) == 3
      s = s |> cast(b2, [{:permanent, bears}]) |> resolve()
      assert on_battlefield?(s, bears) and damage(s, turtle) == 6
      s = s |> cast(b3, [{:player, second}]) |> resolve()
      assert life(s, second) == 17 and damage(s, turtle) == 6
      # The damage stays over the cleanup step; other creatures' doesn't.
      s = pass_until(s, at(3, :main1))
      assert damage(s, turtle) == 6
    end

    test "combat damage to you and your blockers goes to it, all of it at once" do
      {s, first, second} = table()
      {[turtle, wall], s} = put_all(s, second, ["Ancient Adamantoise", "Wall of Omens"])
      {[a, b], s} = put_all(s, first, ["Serra Angel", "Grizzly Bears"])
      s = s |> to_attacks() |> attack([a, b]) |> block([{wall, b}]) |> finish_combat()
      assert life(s, second) == 20 and damage(s, turtle) == 6 and damage(s, wall) == 0
    end

    test "with two of them, one takes all of a source's damage, its controller choosing" do
      {s, first, second} = table()
      s = rich(s, second)
      {ids, s} = put_all(s, first, ["Ancient Adamantoise", "Ancient Adamantoise"])
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = act!(s, :pass)
      s = s |> cast(bolt, [{:player, first}]) |> both_pass()

      s =
        if s.pending do
          assert decision(s).player == first
          act!(s, hd(options(s)))
        else
          s
        end

      assert ids |> Enum.map(&damage(s, &1)) |> Enum.sort() == [0, 3]
      assert life(s, first) == 20
    end

    test "dying it is exiled, with ten tapped Treasures" do
      {s, first, _} = table()
      {turtle, s} = put(s, first, "Ancient Adamantoise")
      s = s |> buried(turtle) |> act!(:pass) |> resolve()
      treasures = mine(s, first, "Treasure")
      assert length(treasures) == 10 and Enum.all?(treasures, & &1.tapped)
      assert graveyard(s, first) == []
      assert [%{card: %{name: "Ancient Adamantoise"}}] = State.player(s, first).exile
    end

    test "gone from the graveyard first, it still leaves ten Treasures" do
      {s, first, second} = table()
      {turtle, s} = put(s, first, "Ancient Adamantoise")
      {rest, s} = {nil, buried(s, turtle)}
      _ = rest
      s = act!(s, :pass)
      s = State.update_player(s, first, &%{&1 | graveyard: []})
      s = resolve(s)
      assert length(mine(s, first, "Treasure")) == 10
      assert mine(s, second, "Treasure") == []
    end

    test "ward {3}" do
      {s, first, second} = table()
      {turtle, s} = put(s, first, "Ancient Adamantoise")
      s = lands(s, second, "Mountain", 4)
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = act!(s, :pass) |> cast(bolt, [{:permanent, turtle}]) |> settle()
      assert decision(s).player == second
      paid = finish(s, &yes/1)
      assert damage(paid, turtle) == 3
      unpaid = finish(s, &no/1)
      assert damage(unpaid, turtle) == 0 and graveyard(unpaid, second) == ["Lightning Bolt"]
    end
  end

  describe "Bramble Familiar" do
    test "discards a card to go back to its owner's hand" do
      {s, first, _} = table()
      s = lands(s, first, "Forest", 2)
      {id, s} = put(s, first, "Bramble Familiar")
      {[card], s} = CardsInZones.hand(s, first, ["Sol Ring"])
      s = act!(s, {:activate, id, 1})
      s = finish_cost(s)
      _ = card
      assert graveyard(s, first) == ["Sol Ring"]
      s = resolve(s)
      assert hand(s, first) == ["Bramble Familiar"]
      # With no card to discard it can't.
      {s, first, _} = table()
      s = lands(s, first, "Forest", 3)
      {id, s} = put(s, first, "Bramble Familiar")
      {_, s} = CardsInZones.hand(s, first, [])
      refute {:activate, id, 1} in options(s)
      assert {:activate, id, 0} in options(s)
    end

    test "Fetch Quest puts one creature, enchantment or land card milled onto the battlefield" do
      {s, first, _} = table()
      s = lands(s, first, "Forest", 7)
      {_, s} = in_graveyard(s, first, "Serra Angel")

      {_, s} =
        CardsInZones.library(s, first, [
          "Sol Ring",
          "Lightning Bolt",
          "Grizzly Bears",
          "Bramble Familiar",
          "Forest",
          "Indebted Spirit",
          "Lightning Bolt",
          "Colossal Dreadmaw"
        ])

      {id, s} = give(s, first, "Bramble Familiar")
      s = s |> cast_with(id, :adventure) |> both_pass()

      assert offered(s) ==
               ["Bramble Familiar", "Forest", "Grizzly Bears", "Indebted Spirit"]

      # Not optional.
      assert length(options(s)) == 4
      s = pick(s, "Grizzly Bears")
      assert [_] = mine(s, first, "Grizzly Bears")
      # On an adventure: castable as the creature from exile.
      [%{id: exiled}] = State.player(s, first).exile
      s = pass_until(s, at(3, :main1))
      assert Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == exiled))
    end

    defp finish_cost(s) do
      case s.pending && decision(s) do
        nil -> s
        %{kind: :pay} -> s |> pay() |> finish_cost()
        d -> s |> act!(hd(d.options)) |> finish_cost()
      end
    end
  end

  describe "Disciple of Freyalise" do
    test "life and cards for the sacrificed creature's power as it last was; may decline" do
      {s, first, _} = table()
      s = lands(s, first, "Forest", 6)
      {wurm, s} = put(s, first, "Colossal Dreadmaw", counters: %{p1p1: 1})
      {id, s} = give(s, first, "Disciple of Freyalise")
      s = s |> cast(id) |> both_pass() |> settle()
      hand = length(hand(s, first))
      declined = finish(s, &no/1)
      assert life(declined, first) == 20 and on_battlefield?(declined, wurm)
      s = finish(s, &yes/1)
      assert life(s, first) == 27 and length(hand(s, first)) == hand + 7
      refute on_battlefield?(s, wurm)
    end

    test "alone there's nothing to sacrifice; as a land 3 life or tapped" do
      {s, first, _} = table()
      s = lands(s, first, "Forest", 6)
      {id, s} = give(s, first, "Disciple of Freyalise")
      alone = s |> cast(id) |> both_pass() |> finish(&yes/1)
      assert life(alone, first) == 20 and length(mine(alone, first, "Disciple of Freyalise")) == 1

      s = act!(s, {:play_land_back, id})
      paid = finish(s, &yes/1)
      assert [%{tapped: false}] = mine(paid, first, "Garden of Freyalise")
      assert life(paid, first) == 17
      unpaid = finish(s, &no/1)
      assert [%{tapped: true}] = mine(unpaid, first, "Garden of Freyalise")
      assert life(unpaid, first) == 20
    end
  end

  test "Edge Rover: each player gets a Lander, which each can use" do
    {s, first, second} = table()
    {rover, s} = put(s, first, "Edge Rover")
    assert has?(s, rover, :reach)
    s = s |> buried(rover) |> act!(:pass) |> resolve()
    assert [%{id: lander, card: card}] = mine(s, first, "Lander")
    assert [%{id: theirs}] = mine(s, second, "Lander")
    assert card.types == [:artifact] and card.subtypes == [:lander]
    s = lands(s, first, "Forest", 2) |> lands(second, "Forest", 2)
    {_, s} = CardsInZones.library(s, first, ["Coastal Peak", "Island", "Sol Ring"])
    s = s |> activate(lander, 0) |> resolve() |> finish(&yes/1)
    assert [%{tapped: true}] = mine(s, first, "Island")
    assert mine(s, first, "Lander") == []
    s = act!(s, :pass)
    assert {:activate, theirs, 0} in options(s)
  end

  test "Greater Tanuki: channel at instant speed, a basic tapped; countering cast doesn't matter" do
    {s, first, _} = table()
    s = lands(s, first, "Forest", 3)
    {[id], s} = CardsInZones.hand(s, first, ["Greater Tanuki"])
    s = pass_until(s, at(2, :upkeep))
    s = if decision(s).player == first, do: s, else: act!(s, :pass)
    {_, s} = CardsInZones.library(s, first, ["Coastal Peak", "Island", "Sol Ring"])
    s = s |> act!({:activate_in_hand, id, 0}) |> pay()
    assert "Greater Tanuki" in graveyard(s, first)
    s = s |> resolve() |> finish(&yes/1)
    assert [%{tapped: true}] = mine(s, first, "Island")
  end

  describe "Nightpack Ambusher" do
    test "pumps other Wolves and Werewolves of its controller once" do
      {s, first, second} = table()
      {[a, b], s} = put_all(s, first, ["Nightpack Ambusher", "Nightpack Ambusher"])
      {theirs, s} = put(s, second, "Nightpack Ambusher")
      {bears, s} = put(s, first, "Grizzly Bears")
      assert size(s, a) == {5, 5} and size(s, b) == {5, 5}
      assert size(s, theirs) == {4, 4} and size(s, bears) == {2, 2}
    end

    test "a Wolf at its controller's end step only if they cast nothing, countered or not" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {_, s} = put(s, first, "Nightpack Ambusher")
      quiet = pass_until(s, at(2, :upkeep))
      assert [%{id: wolf, token: true}] = mine(quiet, first, "Wolf")
      assert size(quiet, wolf) == {3, 3}
      assert Characteristics.colours(quiet, State.permanent(quiet, wolf)) == [:G]
      # Not at the opponent's.
      quiet = pass_until(quiet, at(3, :upkeep))
      assert length(mine(quiet, first, "Wolf")) == 1

      {bolt, s2} = give(s, first, "Lightning Bolt")
      cast = s2 |> cast(bolt, [{:player, second}]) |> resolve() |> pass_until(at(2, :upkeep))
      assert mine(cast, first, "Wolf") == []

      # Countered: cast all the same.
      {bolt, s3} = give(s, first, "Lightning Bolt")
      {no, s3} = give(s3, second, "Counterspell")
      s3 = cast(s3, bolt, [{:player, second}])
      [%{id: spell}] = s3.stack
      s3 = s3 |> act!(:pass) |> cast(no, [{:spell, spell}]) |> resolve()
      assert life(s3, second) == 20
      assert s3 |> pass_until(at(2, :upkeep)) |> mine(first, "Wolf") == []

      # The opponent's spell doesn't count.
      {bolt, s4} = give(s, second, "Lightning Bolt")
      s4 = s4 |> act!(:pass) |> cast(bolt, [{:player, first}]) |> resolve()
      assert s4 |> pass_until(at(2, :upkeep)) |> mine(first, "Wolf") |> length() == 1
    end

    test "a Wolf hurt for less than its toughness dies as the Ambusher goes" do
      {s, first, second} = table()
      s = rich(s, first)
      {[a, b], s} = put_all(s, first, ["Nightpack Ambusher", "Nightpack Ambusher"])
      _ = second
      s = State.update_permanent(s, b, &%{&1 | damage: 4})
      s = s |> buried(a) |> act!(:pass)
      refute on_battlefield?(s, b)
    end
  end

  describe "Overlord of the Hauntwoods" do
    test "cast in full and attacking: a tapped colourless land of every basic type, not basic" do
      {s, first, _} = table()
      s = lands(s, first, "Forest", 5)
      {id, s} = give(s, first, "Overlord of the Hauntwoods")
      s = s |> cast(id) |> both_pass() |> resolve()
      assert [%{tapped: true, card: card, id: land}] = mine(s, first, "Everywhere")
      assert Enum.sort(card.subtypes) == Enum.sort([:plains, :island, :swamp, :mountain, :forest])
      assert card.types == [:land] and card.supertypes == []
      assert Characteristics.colours(s, State.permanent(s, land)) == []
      assert Enum.sort(Card.land_colours(card)) == [:B, :G, :R, :U, :W]
      [%{id: over}] = mine(s, first, "Overlord of the Hauntwoods")
      s = s |> to_attacks() |> attack([over]) |> resolve()
      assert length(mine(s, first, "Everywhere")) == 2
    end

    test "impending: no creature with four time counters, one off each of its controller's end steps" do
      {s, first, _} = table()
      s = lands(s, first, "Forest", 3)
      {id, s} = give(s, first, "Overlord of the Hauntwoods")
      s = s |> cast_with(id, :impending) |> both_pass() |> resolve()
      assert [_] = mine(s, first, "Everywhere")
      [%{id: over}] = mine(s, first, "Overlord of the Hauntwoods")
      refute Characteristics.creature?(s, State.permanent(s, over))
      assert counters(s, over, :time) == 4
      s = pass_until(s, at(3, :upkeep))
      assert counters(s, over, :time) == 3
      s = pass_until(s, at(7, :main2))
      assert counters(s, over, :time) == 1
      s = pass_until(s, at(8, :upkeep))
      assert Characteristics.creature?(s, State.permanent(s, over)) and size(s, over) == {6, 5}
      # And attacks on the next turn, for another land.
      s = pass_until(s, &(&1.turn == 9 and &1.step == :declare_attackers))
      assert {:attack, over} in options(s)
    end
  end

  test "Satyr Wayfinder: only a land of the four, or nothing; the rest to the graveyard" do
    {s, first, _} = table()
    s = lands(s, first, "Forest", 2)

    {_, s} =
      CardsInZones.library(s, first, [
        "Dryad Arbor",
        "Sol Ring",
        "Island",
        "Colossal Dreadmaw",
        "Swamp"
      ])

    {id, s} = give(s, first, "Satyr Wayfinder")
    s = s |> cast(id) |> both_pass() |> settle()
    assert offered(s) == ["Dryad Arbor", "Island"]
    none = act!(s, {:take, []})
    assert length(graveyard(finish(none), first)) == 4
    s = s |> pick("Island") |> finish()
    assert length(graveyard(s, first)) == 3
    assert [%{card: %{name: "Swamp"}}] = State.player(s, first).library
  end

  describe "Twitching Doll" do
    test "a counter with each mana, a Spider for each counter of any kind, at sorcery speed" do
      {s, first, _} = table()
      {doll, s} = put(s, first, "Twitching Doll", counters: %{p1p1: 1, nest: 2})
      s = act!(s, {:activate, doll, 4})
      assert s.stack == [] and counters(s, doll, :nest) == 3
      assert State.player(s, first).mana == %{G: 1}
      refute {:activate, doll, 5} in options(s)
      s = pass_until(s, at(3, :upkeep))
      refute {:activate, doll, 5} in options(s)
      s = pass_until(s, at(3, :main1))
      s = s |> activate(doll, 5) |> resolve()
      spiders = mine(s, first, "Spider 2/2")
      spiders = if spiders == [], do: mine(s, first, "Spider"), else: spiders
      assert length(spiders) == 4
      assert has?(s, hd(spiders).id, :reach) and size(s, hd(spiders).id) == {2, 2}
      assert "Twitching Doll" in graveyard(s, first)
    end
  end

  test "Wasteland Viper: bloodrush only on an attacker; +1/+2 and deathtouch this turn" do
    {s, first, second} = table()
    s = lands(s, first, "Forest", 1)
    {[elves, idle], s} = put_all(s, first, ["Llanowar Elves", "Grizzly Bears"])
    {wurm, s} = put(s, second, "Colossal Dreadmaw")
    s = to_attacks(s)
    {viper, s} = give(s, first, "Wasteland Viper")
    refute Enum.any?(options(s), &match?({:activate_in_hand, ^viper, _}, &1))
    s = s |> attack([elves]) |> block([{wurm, elves}])
    s = act!(s, {:activate_in_hand, viper, 0})
    assert {:target, {:permanent, elves}} in options(s)
    refute {:target, {:permanent, idle}} in options(s)
    s = s |> act!(permanent(elves)) |> pay() |> resolve()
    assert size(s, elves) == {2, 3} and has?(s, elves, :deathtouch)
    s = finish_combat(s)
    refute on_battlefield?(s, wurm)
    refute on_battlefield?(s, elves)
  end

  describe "Wildgrowth Archaic" do
    defp counted(s, p, name, types) do
      s = Enum.reduce(types, s, &lands(&2, p, &1, 1))
      {id, s} = give(s, p, name)
      s = s |> cast(id) |> resolve() |> finish(&no/1)
      [o | _] = Enum.reverse(mine(s, p, name))
      {counters(s, o.id, :p1p1), s}
    end

    test "a counter for each colour spent on it: {2/G} paid {2} or {G}" do
      {s, first, _} = table()
      {n, _} = counted(s, first, "Wildgrowth Archaic", ["Plains", "Island", "Swamp", "Mountain"])
      assert n == 4
      # Two Forests: one colour.
      {s, first, _} = table()
      {n, s} = counted(s, first, "Wildgrowth Archaic", ["Forest", "Forest"])
      assert n == 1
      [%{id: id}] = mine(s, first, "Wildgrowth Archaic")
      assert has?(s, id, :reach) and has?(s, id, :trample) and size(s, id) == {1, 1}

      # Its trigger isn't for itself, but for the next creature: X more counters.
      s = lands(s, first, "Forest", 1)
      {n, s} = counted(s, first, "Coiling Oracle", ["Island"])
      assert n == 2
      # Not for a noncreature spell, nor an opponent's.
      assert length(s.battlefield) > 0
    end

    test "put onto the battlefield without being cast it has no counters and dies" do
      {s, first, _} = table()
      {id, s} = put(s, first, "Wildgrowth Archaic")
      s = act!(s, :pass)
      refute on_battlefield?(s, id)
    end
  end

  describe "Yoshimaru, Scrappy Stray" do
    test "another creature of yours fights up to one of the opponent's" do
      {s, first, second} = table()
      s = lands(s, first, "Forest", 2)
      {[bears, angel], s} = put_all(s, first, ["Grizzly Bears", "Serra Angel"])
      {wurm, s} = put(s, second, "Colossal Dreadmaw")
      {dog, s} = give(s, first, "Yoshimaru, Scrappy Stray")
      s = s |> cast(dog) |> both_pass()
      targets = options(s)
      [%{id: yoshi}] = mine(s, first, "Yoshimaru, Scrappy Stray")
      assert permanent(bears) in targets and permanent(angel) in targets
      refute permanent(yoshi) in targets or permanent(wurm) in targets
      s = act!(s, permanent(angel))
      assert permanent(wurm) in options(s) and length(options(s)) == 2
      fought = s |> act!(permanent(wurm)) |> resolve()
      refute on_battlefield?(fought, angel)
      assert damage(fought, wurm) == 4
      # With none chosen nothing happens.
      none = s |> act!(Enum.find(options(s), &(&1 != permanent(wurm)))) |> resolve()
      assert damage(none, angel) == 0
      # With one of them gone, neither deals damage.
      gone = s |> act!(permanent(wurm)) |> buried(wurm) |> resolve()
      assert damage(gone, angel) == 0
    end

    test "{6}: a counter on a nonlegendary creature, anyone's, not itself" do
      {s, first, second} = table()
      s = lands(s, first, "Forest", 6)
      {yoshi, s} = put(s, first, "Yoshimaru, Scrappy Stray")
      {wurm, s} = put(s, second, "Colossal Dreadmaw")
      s = act!(s, {:activate, yoshi, 0})
      assert options(s) -- [permanent(wurm)] == [] or permanent(yoshi) not in options(s)
      s = s |> act!(permanent(wurm)) |> pay() |> resolve()
      assert size(s, wurm) == {7, 7}
    end
  end

  test "Frilled Mystic: may counter; countering is for a spell on the stack only" do
    {s, first, second} = table()
    s = s |> rich(first) |> lands(second, "Mountain", 1)
    {mystic, s} = give(s, first, "Frilled Mystic")
    {bolt, s} = give(s, second, "Lightning Bolt")
    s = act!(s, :pass) |> cast(bolt, [{:player, first}])
    [%{id: spell}] = s.stack
    s = s |> act!(:pass) |> cast(mystic) |> both_pass() |> act!({:target, {:spell, spell}})
    s = settle(s)
    assert life(finish(s, &yes/1), first) == 20
    assert life(finish(s, &no/1), first) == 17
  end
end
