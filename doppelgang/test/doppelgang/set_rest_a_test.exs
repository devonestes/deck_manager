defmodule Doppelgang.SetRestATest do
  @moduledoc "The last cards of the sets: Star Trek, The Hobbit and what's chosen as a card enters, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Characteristics, State}

  # To the opponent's first main phase, with mana of theirs.
  defp their_turn(s, them, wanted \\ []), do: s |> rich(them) |> next_turn(them, wanted)

  defp library(s, p, names) do
    s = State.update_player(s, p, &%{&1 | library: [], known_top: 0})
    names |> Enum.reverse() |> Enum.reduce(s, fn name, s -> s |> on_top(p, name) |> elem(1) end)
  end

  describe "chosen as it enters (614.12, 201.3)" do
    test "Kai Winn: a name, of spells and of abilities" do
      {s, me, them, _} = ready()
      {_, s} = in_graveyard(s, them, "Shock")
      s = play(s, me, "Kai Winn, Faithless Leader", [{:choose, "Shock"}])
      s = their_turn(s, them)
      s = play(s, them, "Lightning Strike", [at_player(me)])
      assert life(s, them) == 20
      s = play(s, them, "Shock", [at_player(me)])
      assert life(s, them) == 17

      {s, me, them, _} = ready()
      {[elves], s} = put_all(s, them, ["Prodigal Sorcerer"])
      s = play(s, me, "Kai Winn, Faithless Leader", [{:choose, "Prodigal Sorcerer"}])
      s = their_turn(s, them)
      s = s |> act!({:activate, elves, 0}) |> choosing([at_player(me)])
      assert life(s, them) == 17
    end

    test "Nyota Uhura: a number" do
      {s, me, them, _} = ready()
      s = play(s, me, "Nyota Uhura, Communications", [{:choose, 2}])
      s = their_turn(s, them)
      s = play(s, them, "Shock", [at_player(me)])
      assert hand(s, me) == []
      s = play(s, them, "Grizzly Bears")
      assert length(hand(s, me)) == 1
    end

    test "Gollum: odd or even, each mode once" do
      {s, me, them, _} = ready()
      s = play(s, me, "Gollum, Riddle Master", [{:choose, :odd}])
      gollum = mine_now(s, me, "Gollum, Riddle Master").id
      s = s |> rich(them) |> their_turn(them)
      s = play(s, them, "Grizzly Bears")
      assert counters(s, gollum, :p1p1) == 0
      s = Enum.reduce(1..4, s, fn _, s -> play(s, them, "Shock", [at_player(me)]) end)
      assert counters(s, gollum, :p1p1) == 1
      assert life(s, them) == 18
      assert length(hand(s, me)) == 1
    end

    test "Disruptor Flute: dearer, and its abilities stopped but for mana" do
      {s, me, them, _} = ready([], 3)
      {[tim], s} = put_all(s, them, ["Prodigal Sorcerer"])
      s = play(s, me, "Disruptor Flute", [{:choose, "Prodigal Sorcerer"}])
      s = s |> lands(them, "Island", 5) |> next_turn(them)
      refute {:activate, tim, 0} in options(s)
      {card, s} = give(s, them, "Prodigal Sorcerer")
      refute {:cast, card} in options(s)
      s = lands(s, them, "Island", 1)
      assert {:cast, card} in options(s)
      assert me != them
    end

    test "Skyseer's Chariot: abilities of that name cost {2} more" do
      {s, me, them, _} = ready()
      {[tim], s} = put_all(s, them, ["Prodigal Sorcerer"])
      s = play(s, me, "Skyseer's Chariot", [{:choose, "Prodigal Sorcerer"}])
      s = next_turn(s, them)
      refute {:activate, tim, 0} in options(s)
      s = lands(s, them, "Island", 2)
      assert {:activate, tim, 0} in options(s)
      s = s |> act!({:activate, tim, 0}) |> choosing([at_player(me)])
      assert life(s, me) == 19
    end

    test "Arachne looks at a hand, then makes a card type dearer" do
      {s, me, them, _} = ready()
      {_, s} = give(s, them, "Shock")
      {arachne, s} = give(s, me, "Arachne, Psionic Weaver")
      s = act!(s, {:cast, arachne})
      s = onward(s, &(&1.pending == nil), [{:choose, :instant}])
      assert {them, :hand, "Shock"} in s.seen[me]
      refute is_map_key(s.seen, them)
      {bolt, s} = give(s, me, "Shock")

      s =
        Enum.reduce(
          for(o <- s.battlefield, o.card.name != "Mountain", do: o.id),
          s,
          &tapped(&2, &1)
        )

      s = s |> act!({:cast, bolt}) |> choosing([at_player(them)])
      assert Enum.count(mine(s, me, "Mountain"), & &1.tapped) == 2
    end
  end

  describe "Star Trek" do
    test "Kira Nerys: what enters while she attacks attacks too" do
      {s, me, them, [kira]} = ready(["Kira Nerys, Firebrand"], 4)
      {bear, s} = give(s, me, "Nightpack Ambusher")
      s = s |> pass_until(at(1, :declare_attackers)) |> attack([kira])
      s = s |> act!({:cast, bear}) |> choosing()
      assert [%{tapped: true, id: id}] = mine(s, me, "Nightpack Ambusher")
      assert id in s.attackers
      assert size(s, id) == {5, 5}
      s = onward(s, &(&1.step == :main2))
      assert life(s, them) == 20 - 4 - 5

      # Not one that enters while nothing attacks.
      s = play(s, me, "Grizzly Bears")
      assert [%{tapped: false}] = mine(s, me, "Grizzly Bears")
    end

    test "Lwaxana Troi stays tapped, and that creature's abilities trigger twice" do
      {s, me, them, [troi, _bear, elf]} =
        ready(["Lwaxana Troi, Charming Guest", "Grizzly Bears", "Elvish Visionary"])

      s = State.update_permanent(s, troi, &%{&1 | summoning_sick: false})
      {[teller], s} = put_all(s, me, ["Soul Warden"])
      s = s |> act!({:activate, troi, 0}) |> choosing([at_permanent(teller)])
      s = play(s, me, "Grizzly Bears")
      assert life(s, me) == 22
      assert elf

      s = next_turn(s, me, [{:stay_tapped, troi}])
      assert State.permanent(s, troi).tapped
      s = play(s, me, "Grizzly Bears")
      assert life(s, me) == 24

      s = next_turn(s, me, [{:untap, [troi]}])
      refute State.permanent(s, troi).tapped
      s = play(s, me, "Grizzly Bears")
      assert life(s, me) == 25
      assert them != me
    end

    test "Nog rises through the ranks" do
      {s, me, _, [nog]} = ready(["Nog, Ambitious Cadet"])
      {_, s} = in_graveyard(s, me, "Forest")
      s = s |> act!({:activate, nog, 1}) |> choosing()
      assert size(s, nog) == {2, 2}
      s = s |> act!({:activate, nog, 0}) |> choosing()
      assert size(s, nog) == {3, 4}
      assert Characteristics.subtypes(s, State.permanent(s, nog)) == [:ferengi, :scout]
      s = s |> act!({:activate, nog, 1}) |> choosing()
      assert Characteristics.subtypes(s, State.permanent(s, nog)) == [:ferengi, :officer]
      assert [land] = for({:play_graveyard_land, id} <- options(s), do: id)
      s = act!(s, {:play_graveyard_land, land})
      {second, s} = give(s, me, "Swamp")
      assert {:play_land, second} in options(s)
      s = act!(s, {:play_land, second})
      {third, s} = give(s, me, "Swamp")
      refute {:play_land, third} in options(s)

      # A copy of it isn't what it has become (707.2).
      assert has?(s, nog, :menace)
      refute Doppelgang.Copy.copiable(State.permanent(s, nog)).lands_from_graveyard
    end

    test "Peace in Our Time: a card for not attacking, and twelve win" do
      {s, me, them, [peace, _]} = ready(["Peace in Our Time", "Grizzly Bears"])
      s = onward(s, &(&1.step == :main2))
      assert life(s, them) == 20
      assert counters(s, peace, :peace) == 1
      assert length(hand(s, me)) == 1
      s = s |> with_counters(peace, :peace, 11) |> onward(&(&1.result != nil))
      assert s.result.winner == me
    end

    test "Q: a copy of the exiled card for each card of the hand" do
      {s, me, them, _} = ready()
      s = library(s, me, ["Shock", "Forest", "Forest"])
      s = play(s, me, "Q, Stacking the Deck")
      assert "Shock" in exiled(s, me)
      [shock] = for o <- State.player(s, me).exile, o.card.name == "Shock", do: o.id
      refute Enum.any?(options(s), &match?({:activate_in_exile, _, _}, &1))
      {_, s} = give(s, me, "Island")
      assert {:activate_in_exile, shock, 0} in options(s)
      s = s |> act!({:activate_in_exile, shock, 0}) |> choosing([at_player(them)])
      assert life(s, them) == 18
      assert Enum.count(exiled(s, me), &(&1 == "Shock")) == 1
      assert "Island" in exiled(s, me)
      {_, s} = give(s, me, "Island")
      s = next_turn(s, them)
      refute Enum.any?(options(s), &match?({:activate_in_exile, _, _}, &1))
    end

    test "Quark's Treasures aren't sacrificed" do
      {s, me, _, [_quark]} = ready(["Quark, Humble Proprietor"], 0)
      s = s |> next_turn(me)
      assert [treasure | _] = tokens(s, me, :treasure)
      refute Enum.any?(options(s), &match?({:activate, id, _} when id == treasure.id, &1))
      s = State.sacrifice(s, me, treasure)
      assert on_battlefield?(s, treasure.id)
    end

    test "The City on the Edge of Forever keeps everything phased out" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"])
      {[stone], s} = put_all(s, them, ["Mind Stone"])
      s = play(s, me, "The City on the Edge of Forever")
      refute on_battlefield?(s, bear) or on_battlefield?(s, stone)
      assert [human] = tokens(s, me, :human)
      s = next_turn(s, me)
      refute on_battlefield?(s, bear) or on_battlefield?(s, stone)
      assert {life(s, me), life(s, them)} == {18, 18}
      {_, s} = State.leave_battlefield(s, human, :graveyard)
      s = next_turn(s, me)
      assert on_battlefield?(s, bear) and on_battlefield?(s, stone)
    end

    test "Vulcan Mind-Meld: each plays what they exiled, which nobody else sees" do
      {s, me, them, _} = ready()

      s =
        s
        |> library(me, ["Shock", "Forest", "Forest"])
        |> library(them, ["Divination", "Grizzly Bears", "Forest", "Forest"])

      s = play(s, me, "Vulcan Mind-Meld", [at_player(them)])
      seen = fn p -> for o <- Doppelgang.view(s, p).players[them].exile, do: o.card.name end
      assert Enum.sort(seen.(me)) == ["Divination", "Grizzly Bears"]
      refute "Divination" in seen.(them)
      [bears] = for o <- State.player(s, them).exile, o.card.name == "Grizzly Bears", do: o.id
      s = s |> act!({:cast_with, bears, :may_play}) |> choosing()
      assert [%{owner: ^them}] = mine(s, me, "Grizzly Bears")
      s = next_turn(s, them)
      [shock] = for o <- State.player(s, me).exile, o.card.name == "Shock", do: o.id
      s = lands(s, them, "Plains", 1)
      s = s |> act!({:cast_with, shock, :may_play}) |> choosing([at_player(me)])
      assert life(s, me) == 18
    end

    test "Thada Adel plays an artifact from their library" do
      {s, me, them, [thada]} = ready(["Thada Adel, Acquisitor"])
      s = library(s, them, ["Mind Stone", "Forest", "Forest"])
      s = hit(s, thada)
      [stone] = for o <- State.player(s, them).exile, do: o.id
      s = s |> act!({:cast_with, stone, :may_play}) |> choosing()
      assert [_] = mine(s, me, "Mind Stone")
    end

    test "Infinite Diversity: as many copies as creature types" do
      {s, me, them, _} = ready(["Grizzly Bears", "Savannah Lions"])
      {shock, s} = in_graveyard(s, me, "Shock")
      s = play(s, me, "Infinite Diversity", [{:target, {:card, shock}}, at_player(them)])
      assert life(s, them) == 20 - 2 * 2
      assert Enum.sort(exiled(s, me)) == ["Infinite Diversity", "Shock"]
    end
  end

  describe "The Hobbit" do
    test "Burglar's Plot swaps two of a type" do
      {s, me, them, [bear, stone]} = ready(["Grizzly Bears", "Mind Stone"])
      {[dread], s} = put_all(s, them, ["Colossal Dreadmaw"])
      {bilbo, s} = give(s, me, "Bilbo, Luckwearer")
      s = act!(s, {:cast_with, bilbo, :adventure})
      s = act!(s, at_permanent(bear))
      refute at_permanent(stone) in options(s)
      s = s |> act!(at_permanent(dread)) |> choosing()
      assert State.permanent(s, dread).controller == me
      assert State.permanent(s, bear).controller == them
      assert "Bilbo, Luckwearer" in exiled(s, me)
    end

    test "Dáin: attacking costs {1} each, once there's a story" do
      {s, me, them, _} = ready(["Dáin, Lord of the Iron Hills", "Mind Stone", "Mind Stone"])
      {[a, b], s} = put_all(s, them, ["Grizzly Bears", "Grizzly Bears"])

      s =
        s |> lands(them, "Forest", 1) |> next_turn(them) |> pass_until(at(2, :declare_attackers))

      assert {:attack, b} in options(s)
      s = act!(s, {:attack, b})
      # Two artifacts and Dáin himself: a story. One land pays for one attacker.
      refute {:attack, a} in options(s)
      s = act!(s, :done)
      assert decision(s).kind == :pay
      s = s |> pay() |> onward(&(&1.step == :main2))
      assert life(s, me) == 18
    end

    test "Head of the Hunt: a Wolf for each of theirs exiled" do
      {s, me, them, [_]} = ready(["Head of the Hunt"])
      {[bear], s} = put_all(s, them, ["Grizzly Bears"])
      s = play(s, me, "Shock", [at_permanent(bear)])
      assert exiled(s, them) == ["Grizzly Bears"]
      assert length(tokens(s, me, :wolf)) == 1
      wolf = hd(tokens(s, me, :wolf))
      s = play(s, me, "Shock", [at_permanent(wolf.id)])
      assert tokens(s, me, :wolf) == []
    end

    test "Last Light of Durin's Day finds a Dragon" do
      {s, me, _, [light]} = ready(["Last Light of Durin's Day"])
      s = library(s, me, ["Shivan Dragon", "Forest"])
      s = with_counters(s, light, :quest, 5)
      {mountain, s} = give(s, me, "Mountain")
      s = s |> act!({:play_land, mountain}) |> choosing()
      refute on_battlefield?(s, light)
      assert [_] = mine(s, me, "Shivan Dragon")
    end

    test "Part in Friendship: onto the battlefield, or to the hand, once a turn" do
      for {lands, there?} <- [{1, true}, {0, false}] do
        {s, me, _, [_, bear, other]} =
          ready(["Part in Friendship", "Grizzly Bears", "Grizzly Bears"], lands)

        s = library(s, me, ["Forest", "Savannah Lions", "Shock"])
        {_, s} = State.leave_battlefield(s, State.permanent(s, bear), :graveyard)
        s = Doppelgang.Turn.give_priority(s, me) |> choosing()
        assert mine(s, me, "Savannah Lions") != [] == there?
        assert "Savannah Lions" in hand(s, me) == not there?
        {_, s} = State.leave_battlefield(s, State.permanent(s, other), :graveyard)
        s = Doppelgang.Turn.give_priority(s, me)
        assert s.stack == []
      end
    end

    test "Settle the Wreckage: attackers exiled, lands for them" do
      {s, me, them, _} = ready()
      {[a, b, home], s} = put_all(s, them, ["Grizzly Bears", "Savannah Lions", "Grizzly Bears"])
      s = library(s, them, ["Forest", "Forest", "Forest", "Shock", "Shock"])
      s = next_turn(s, them) |> pass_until(at(2, :declare_attackers)) |> attack([a, b])
      {settle, s} = give(s, me, "Settle the Wreckage")
      s = act!(s, :pass)
      s = s |> act!({:cast, settle}) |> choosing([at_player(them)])
      refute on_battlefield?(s, a) or on_battlefield?(s, b)
      assert on_battlefield?(s, home)
      assert [%{tapped: true}, %{tapped: true}] = mine(s, them, "Forest")
    end

    test "Smaug: Treasure for theirs, a card for each spell it pays for" do
      {s, me, them, _} = ready([], 1)
      {_, s} = put_all(s, them, ["Mind Stone", "Mind Stone"])
      s = play(s, me, "Smaug, Wicked Worm")
      assert [a, _] = tokens(s, me, :treasure)
      assert a.tapped
      {_, s} = State.leave_battlefield(s, a, :graveyard)
      s = next_turn(s, me)
      [treasure] = tokens(s, me, :treasure)
      n = length(hand(s, me))
      s = play(s, me, "Shock", [at_player(them)])
      assert {length(hand(s, me)), life(s, me)} == {n, 20}
      s = act!(s, {:activate, treasure.id, 3})

      s =
        Enum.reduce(
          for(o <- s.battlefield, o.controller == me and :land in o.card.types, do: o.id),
          s,
          &tapped(&2, &1)
        )

      s = play(s, me, "Shock", [at_player(them)])
      assert {length(hand(s, me)), life(s, me)} == {n + 1, 19}
    end

    test "Supper for Spiders: they are Food and nothing else" do
      {s, me, them, _} = ready(["Soul Warden"])
      {[visionary], s} = put_all(s, them, ["Grizzly Bears"])
      {_, s} = in_graveyard(s, them, "Colossal Dreadmaw")
      s = play(s, me, "Shock", [at_permanent(visionary)])
      s = play(s, me, "Supper for Spiders")
      assert [food] = mine(s, me, "Grizzly Bears")
      assert Characteristics.types(s, food) == [:artifact]
      assert Characteristics.subtypes(s, food) == [:food]
      assert life(s, me) == 20
      s = s |> act!({:activate, food.id, 0}) |> choosing()
      assert life(s, me) == 23
      assert in_yard(s, them, "Grizzly Bears")
      assert mine(s, me, "Colossal Dreadmaw") == []
    end

    test "The Eagles Are Coming!: one, or any number if kicked, and as many Birds" do
      for {kick, n} <- [{:no_kick, 1}, {:kick, 2}] do
        {s, me, _, [a, b]} = ready(["Grizzly Bears", "Grizzly Bears"])
        s = play(s, me, "The Eagles Are Coming!", [kick, at_permanent(a), at_permanent(b)])
        assert length(hand(s, me)) == n
        assert tokens(s, me, :bird) == []
        s = onward(s, &(&1.step == :draw))
        assert length(tokens(s, me, :bird)) == n
        assert size(s, hd(tokens(s, me, :bird)).id) == {4, 4}
        s = next_turn(s, me)
        assert length(tokens(s, me, :bird)) == n
      end
    end

    test "Thorin arms someone, who then strikes" do
      {s, me, them, [bear, a, b]} = ready(["Grizzly Bears", "Bonesplitter", "Bonesplitter"])
      {[dread], s} = put_all(s, them, ["Colossal Dreadmaw"])

      s =
        play(s, me, "Thorin, Mountain-king", [
          at_permanent(dread),
          at_permanent(bear),
          at_permanent(a),
          at_permanent(b)
        ])

      assert size(s, bear) == {6, 2}
      refute on_battlefield?(s, dread)

      # With nothing to attach, nobody strikes.
      {s, me, them, [bear]} = ready(["Grizzly Bears"])
      {[dread], s} = put_all(s, them, ["Savannah Lions"])
      s = play(s, me, "Thorin, Mountain-king", [at_permanent(bear)])
      assert on_battlefield?(s, dread)
    end

    test "Thranduil does what the Elves of the graveyard did" do
      {s, me, _, [thranduil]} = ready(["Thranduil, the Elvenking"], 0)
      assert Characteristics.abilities(s, State.permanent(s, thranduil)) == []
      {_, s} = in_graveyard(s, me, "Llanowar Elves")
      {_, s} = in_graveyard(s, me, "Prodigal Sorcerer")
      assert [%{kind: :mana}] = Characteristics.abilities(s, State.permanent(s, thranduil))
      s = State.update_permanent(s, thranduil, &%{&1 | summoning_sick: false})
      s = act!(s, {:activate, thranduil, 0})
      assert State.player(s, me).mana == %{G: 1}
    end
  end

  test "Bribery takes a creature out of their library" do
    {s, me, them, _} = ready()
    s = library(s, them, ["Colossal Dreadmaw", "Shock", "Forest"])
    s = play(s, me, "Bribery", [at_player(them)])
    assert [%{owner: ^them}] = mine(s, me, "Colossal Dreadmaw")
    assert length(State.player(s, them).library) == 2
  end
end
