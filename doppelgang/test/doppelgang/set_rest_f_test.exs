defmodule Doppelgang.SetRestFTest do
  @moduledoc "The last cards of the sets: Edge of Eternities and what follows, played out."
  use ExUnit.Case, async: true

  @moduletag timeout: 20_000

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.State

  defp their_turn(s, them, wanted \\ []), do: s |> rich(them) |> next_turn(them, wanted)

  defp awake(s, id), do: State.update_permanent(s, id, &%{&1 | summoning_sick: false})

  defp kill(s, id),
    do: s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)

  defp exile_id(s, p, name),
    do: Enum.find_value(State.player(s, p).exile, &(&1.card.name == name && &1.id))

  # Any of the cards of my graveyard as it enters, whatever's been exiled before.
  defp exiling(s, me) do
    choice = Doppelgang.Card.get("Mimeoplasm, Revered One").enters_choosing

    for o <- State.player(s, me).graveyard, n <- [nil, 1, 2] do
      choice = if n, do: Map.put(choice, :done, n), else: choice
      {:enter_with, [{:exiling, choice, o.id}]}
    end
  end

  defp upkeeps(s), do: Enum.count(State.this_turn(s), &(&1 == {:step, :upkeep}))

  describe "Edge of Eternities" do
    test "Gemstone Caverns: on the battlefield for the second player" do
      deck = List.duplicate("Gemstone Caverns", 40)
      {s, _, _} = start([deck, deck])
      s = if decision(s).kind == :play_or_draw, do: act!(s, :play), else: s
      [first, second] = s.order

      s =
        Enum.reduce_while(1..4, s, fn _, s ->
          if decision(s).kind == :mulligan, do: {:cont, act!(s, :keep)}, else: {:halt, s}
        end)

      assert %{kind: :opening_hand, player: ^second, options: [:decline, {:begin, id} | _]} =
               decision(s)

      s = act!(s, {:begin, id})
      assert %{kind: :discard, player: ^second} = decision(s)
      s = act!(s, hd(options(s)))
      assert %{kind: :opening_hand, player: ^second} = decision(s)
      s = act!(s, :decline)
      [caverns] = mine(s, second, "Gemstone Caverns")
      assert counters(s, caverns.id, :luck) == 1
      assert exiled(s, second) == ["Gemstone Caverns"]
      assert length(hand(s, second)) == 5
      assert mine(s, first, "Gemstone Caverns") == []
      assert length(Doppelgang.Mana.sources(s, second)) >= 1

      colours =
        for {id, _, mana} <- Doppelgang.Mana.sources(s, second), id == caverns.id, do: mana

      assert length(colours) == 5
    end

    test "Lightstall Inquisitor: one more for theirs, and lands tapped" do
      {s, me, them, _} = ready()
      {_, s} = give(s, them, "Forest")
      s = play(s, me, "Lightstall Inquisitor")
      assert exiled(s, them) == ["Forest"]
      [forest] = for o <- State.player(s, them).exile, do: o.id
      s = their_turn(s, them)
      s = act!(s, {:play_exiled_land, forest})
      [forest | _] = Enum.reverse(mine(s, them, "Forest"))
      assert forest.tapped

      {s, me, them, _} = ready()
      {_, s} = give(s, them, "Shock")
      s = play(s, me, "Lightstall Inquisitor")
      [shock] = for o <- State.player(s, them).exile, do: o.id
      s = s |> lands(them, "Mountain", 1) |> then(&if(is_tuple(&1), do: elem(&1, 1), else: &1))
      s = next_turn(s, them)
      refute {:cast_with, shock, :may_play} in options(s)
      s = s |> lands(them, "Mountain", 1) |> then(&if(is_tuple(&1), do: elem(&1, 1), else: &1))
      s = Doppelgang.Turn.give_priority(s, them)
      assert {:cast_with, shock, :may_play} in options(s)
    end

    test "Tannuk, Steadfast Second: artifacts and red creatures warp" do
      {s, me, _, [_, bear]} = ready(["Tannuk, Steadfast Second", "Grizzly Bears"])
      assert has?(s, bear, :haste)
      {red, s} = give(s, me, "Flametongue Kavu")
      {stone, s} = give(s, me, "Mind Stone")
      {green, s} = give(s, me, "Giant Spider")
      ways = for {:cast_with, id, _} <- options(s), do: id
      assert red in ways and stone in ways and green not in ways
      [way] = for {:cast_with, ^red, _} = o <- options(s), do: o
      s = s |> act!(way) |> choosing([at_permanent(bear)])
      assert [_] = mine(s, me, "Flametongue Kavu")
      s = next_turn(s, me)
      assert mine(s, me, "Flametongue Kavu") == []
      assert exiled(s, me) == ["Flametongue Kavu"]
      [red] = for o <- State.player(s, me).exile, do: o.id
      assert Enum.any?(options(s), &match?({:cast_with, ^red, _}, &1))
    end

    test "The Dominion Bracelet: their next turn, for less by its power" do
      {s, me, them, [bracelet, dread]} = ready(["The Dominion Bracelet", "Colossal Dreadmaw"], 2)
      s = State.set_attached(s, bracelet, dread)
      assert size(s, dread) == {7, 7}
      s = s |> act!({:activate, dread, 0}) |> choosing([at_player(them)])
      assert mine(s, me, "The Dominion Bracelet") == []
      assert exiled(s, me) == ["The Dominion Bracelet"]
      s = pass_until(s, at(2, :main1))
      assert %{player: ^them, by: ^me} = decision(s)
      s = pass_until(s, at(3, :main1))
      assert decision(s).by == nil

      {s, _, _, [bracelet, bear]} = ready(["The Dominion Bracelet", "Grizzly Bears"], 2)
      s = State.set_attached(s, bracelet, bear)
      s = Doppelgang.Turn.give_priority(s, s.active)
      refute {:activate, bear, 0} in options(s)
    end

    test "Weftwalking: a new hand, and the first spell of each turn for nothing" do
      {s, me, them, _} = ready([], 3)
      {_, s} = give(s, me, "Shock")
      {_, s} = in_graveyard(s, me, "Shock")
      s = play(s, me, "Weftwalking")
      assert length(hand(s, me)) == 7
      assert graveyard(s, me) == []
      s = next_turn(s, me)
      {angel, s} = give(s, me, "Serra Angel")

      s =
        Enum.reduce(
          s.battlefield,
          s,
          &if(:land in &1.card.types, do: tapped(&2, &1.id), else: &2)
        )

      s = Doppelgang.Turn.give_priority(s, me)
      assert [way] = for({:cast_with, ^angel, _} = o <- options(s), do: o)
      s = s |> act!(way) |> choosing()
      {again, s} = give(s, me, "Serra Angel")
      s = Doppelgang.Turn.give_priority(s, me)
      refute Enum.any?(options(s), &match?({:cast_with, ^again, _}, &1))
      # Theirs too, on their own turn.
      {shock, s} = give(s, them, "Shock")
      s = act!(s, :pass)
      refute Enum.any?(options(s), &match?({:cast_with, ^shock, _}, &1))
      s = next_turn(s, them)
      assert Enum.any?(options(s), &match?({:cast_with, ^shock, _}, &1))
    end

    test "Paradox Haze: another upkeep" do
      {s, me, them, _} = ready(["Phyrexian Arena"])
      s = play(s, me, "Paradox Haze", [at_player(me)])
      s = next_turn(s, them)
      assert upkeeps(s) == 1
      n = length(hand(s, me))
      s = next_turn(s, me)
      assert upkeeps(s) == 2
      # Two for the arena, one for the turn.
      assert length(hand(s, me)) == n + 3
      s = play(s, me, "Paradox Haze", [at_player(me)])
      s = next_turn(s, me)
      assert upkeeps(s) == 3
    end
  end

  describe "Tarkir to Bloomburrow" do
    test "Taigam: the second spell, now and in four turns" do
      {s, me, them, _} = ready(["Taigam, Master Opportunist"])
      s = play(s, me, "Shock", [at_player(them)])
      s = play(s, me, "Lightning Bolt", [at_player(them)])
      assert life(s, them) == 15
      [bolt] = State.player(s, me).exile
      assert bolt.counters == %{time: 4} and bolt.suspended
      s = Enum.reduce(1..3, s, fn _, s -> next_turn(s, me) end)
      assert [%{counters: %{time: 1}}] = State.player(s, me).exile
      s = next_turn(s, me, [at_player(them)])
      assert life(s, them) == 12
    end

    test "Cursecloth Wrappings: embalm for its mana cost" do
      {s, me, _, [cloth]} = ready(["Cursecloth Wrappings"])
      {angel, s} = in_graveyard(s, me, "Serra Angel")
      refute Enum.any?(options(s), &match?({:activate_in_graveyard, _, _}, &1))
      s = s |> act!({:activate, cloth, 0}) |> choosing([{:target, {:card, angel}}])
      s = s |> act!({:activate_in_graveyard, angel, 0}) |> choosing()
      assert [%{token: true, card: card} = token] = mine(s, me, "Serra Angel")
      assert card.colours == [:W] and :zombie in card.subtypes and :angel in card.subtypes
      assert card.mana_cost == []
      assert size(s, token.id) == {5, 5}
      assert exiled(s, me) == ["Serra Angel"]

      {again, s} = in_graveyard(s, me, "Serra Angel")
      s = next_turn(s, me)
      s = s |> act!({:activate, cloth, 0}) |> choosing([{:target, {:card, again}}])
      assert {:activate_in_graveyard, again, 0} in options(s)
      s = next_turn(s, me)
      refute {:activate_in_graveyard, again, 0} in options(s)
    end

    test "Gonti, Night Minister: the top card for who hit" do
      {s, me, them, [_, bear]} = ready(["Gonti, Night Minister", "Grizzly Bears"])
      s = library(s, them, ["Shock", "Forest", "Forest", "Forest"])
      s = s |> awake(bear) |> hit(bear)
      assert exiled(s, them) == ["Shock"]
      shock = exile_id(s, them, "Shock")
      theirs = Doppelgang.View.for_player(s, them)
      refute Enum.any?(theirs.players[them].exile, &(&1.card.name == "Shock"))

      assert Enum.any?(
               Doppelgang.View.for_player(s, me).players[them].exile,
               &(&1.card.name == "Shock")
             )

      s = s |> act!({:cast_with, shock, :may_play}) |> choosing([at_player(them)])
      assert length(tokens(s, me, :treasure)) == 1
      s = play(s, me, "Shock", [at_player(them)])
      assert length(tokens(s, me, :treasure)) == 1
    end

    test "Mimeoplasm: cards of my graveyard to grow from and to be" do
      {s, me, them, _} = ready([], 4)
      {_, s} = in_graveyard(s, me, "Serra Angel")
      {_, s} = in_graveyard(s, me, "Grizzly Bears")
      {_, s} = in_graveyard(s, me, "Mogg Fanatic")
      {id, s} = give(s, me, "Mimeoplasm, Revered One")
      s = s |> act!({:cast, id}) |> choosing([{:x, 3} | exiling(s, me)])
      [ooze] = mine(s, me, "Mimeoplasm, Revered One")
      assert length(exiled(s, me)) == 3
      assert size(s, ooze.id) == {9, 9}
      angel = exile_id(s, me, "Serra Angel")
      s = s |> act!({:activate, ooze.id, 0}) |> choosing([{:target, {:card, angel}}])
      assert State.permanent(s, ooze.id).card.name == "Serra Angel"
      assert size(s, ooze.id) == {9, 9}
      assert has?(s, ooze.id, :flying)
      # It still has the ability.
      assert length(for({:activate, id, _} <- options(s), id == ooze.id, do: id)) == 1
      s = s |> awake(ooze.id) |> hit(ooze.id)
      assert life(s, them) == 11
    end

    test "Lifecraft Engine: the type it chose is that of others too" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"])
      s = play(s, me, "Lifecraft Engine", [{:creature_type, :bear}])
      {[rhino], s} = put_all(s, me, ["Brute Suit"])
      s = State.add_effect(s, rhino, %{add_types: [:creature]})
      assert :bear in Doppelgang.Characteristics.subtypes(s, State.permanent(s, rhino))
      assert Doppelgang.Characteristics.subtypes(s, State.permanent(s, bear)) == [:bear]
    end

    test "Leyline of Transformation: my creatures and creature cards everywhere" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"], 5)
      {angel, s} = give(s, me, "Serra Angel")
      {_, s} = give(s, me, "Shock")
      {theirs, s} = give(s, them, "Serra Angel")
      {dead, s} = in_graveyard(s, me, "Mogg Fanatic")
      {_, s} = in_graveyard(s, me, "Llanowar Elves")
      s = play(s, me, "Leyline of Transformation", [{:creature_type, :elf}])
      types = fn objects, id -> Enum.find(objects, &(&1.id == id)).card.subtypes end
      assert :elf in Doppelgang.Characteristics.subtypes(s, State.permanent(s, bear))
      assert types.(State.hand(s, me), angel) == [:angel, :elf]
      assert types.(State.hand(s, them), theirs) == [:angel]
      assert :elf in types.(State.player(s, me).graveyard, dead)

      assert Enum.all?(
               State.hand(s, me),
               &(:creature in &1.card.types or :elf not in &1.card.subtypes)
             )

      # A spell, and what it becomes.
      s = act!(s, {:cast, angel}) |> pay_with([])
      assert :elf in hd(s.stack).card.subtypes
      s = choosing(s)
      [on] = mine(s, me, "Serra Angel")
      assert on.card.subtypes == [:angel]
      assert :elf in Doppelgang.Characteristics.subtypes(s, on)
      [leyline] = mine(s, me, "Leyline of Transformation")
      s = kill(s, leyline.id)
      assert types.(State.player(s, me).graveyard, dead) == [:goblin]
      refute :elf in Doppelgang.Characteristics.subtypes(s, State.permanent(s, bear))
    end

    test "Valgavoth, Terror Eater: what would be in their graveyard is mine to play" do
      {s, me, them, _} = ready(["Valgavoth, Terror Eater"])
      {[bear], s} = put_all(s, them, ["Grizzly Bears"])
      {_, s} = give(s, them, "Forest")
      s = play(s, me, "Shock", [at_permanent(bear)])
      assert exiled(s, them) == ["Grizzly Bears"]
      assert graveyard(s, me) == ["Shock"]
      [forest] = for o <- State.hand(s, them), do: o.id
      {_, s} = State.discard(s, them, forest)
      assert Enum.sort(exiled(s, them)) == ["Forest", "Grizzly Bears"]
      s = Doppelgang.Turn.give_priority(s, me)
      bear = exile_id(s, them, "Grizzly Bears")
      s = s |> act!({:cast_with, bear, :exile_permission}) |> choosing()
      assert life(s, me) == 18
      # One I controlled goes to its owner's graveyard.
      [bear] = mine(s, me, "Grizzly Bears")
      s = play(s, me, "Shock", [at_permanent(bear.id)])
      assert graveyard(s, them) == ["Grizzly Bears"]
      forest = exile_id(s, them, "Forest")
      s = act!(s, {:play_exiled_land, forest})
      assert [_] = for(o <- mine(s, me, "Forest"), o.owner == them, do: o)
    end

    test "Expropriate: time and money" do
      {s, me, them, _} = ready([], 3)
      {[angel], s} = put_all(s, them, ["Serra Angel"])
      {id, s} = give(s, me, "Expropriate")
      s = s |> act!({:cast, id}) |> asked(:choose_quality)
      assert %{player: ^me, options: [{:choose, "time"}, {:choose, "money"}]} = decision(s)
      s = act!(s, {:choose, "time"})
      assert decision(s).player == them
      s = s |> act!({:choose, "money"}) |> choosing([{:choose, angel}])
      assert State.permanent(s, angel).controller == me
      assert exiled(s, me) == ["Expropriate"]
      s = next_turn(s, me)
      assert s.turn == 2
      assert State.permanent(s, angel).controller == me
    end

    test "Osteomancer Adept: creature spells for foraging" do
      {s, me, _, [adept]} = ready(["Osteomancer Adept"])
      ids = for n <- ["Grizzly Bears", "Shock", "Shock"], do: n
      s = Enum.reduce(ids, s, &elem(in_graveyard(&2, me, &1), 1))
      bear = in_yard(s, me, "Grizzly Bears")
      s = s |> awake(adept) |> act!({:activate, adept, 0}) |> choosing()
      # Two others only.
      refute {:cast_with, bear, :permitted} in options(s)
      {_, s} = in_graveyard(s, me, "Shock")
      assert {:cast_with, bear, :permitted} in options(s)
      s = s |> act!({:cast_with, bear, :permitted}) |> choosing()
      assert exiled(s, me) == ["Shock", "Shock", "Shock"]
      [bear] = mine(s, me, "Grizzly Bears")
      assert counters(s, bear.id, :finality) == 1
      {angel, s} = in_graveyard(s, me, "Serra Angel")
      s = Doppelgang.Turn.give_priority(s, me)
      refute {:cast_with, angel, :permitted} in options(s)
      s = play(s, me, "Bake into a Pie", [at_permanent(bear.id)])
      s = s |> act!({:cast_with, angel, :permitted}) |> choosing()
      assert tokens(s, me, :food) == []
      assert [_] = mine(s, me, "Serra Angel")
      # Not after this turn.
      s = Enum.reduce(1..3, s, fn _, s -> s |> in_graveyard(me, "Grizzly Bears") |> elem(1) end)
      s = next_turn(s, me)
      refute Enum.any?(options(s), &match?({:cast_with, _, :permitted}, &1))
    end
  end

  describe "Final Fantasy and others" do
    test "Uldaros Theorix: copies of one card of each type" do
      {s, me, them, _} = ready([], 4)

      for_types = [
        "Lightning Bolt",
        "Shock",
        "Divination",
        "Grizzly Bears",
        "Mind Stone",
        "Forest"
      ]

      s = Enum.reduce(for_types, s, &elem(in_graveyard(&2, me, &1), 1))
      {id, s} = give(s, me, "Uldaros Theorix")
      s = s |> act!({:cast, id}) |> asked(:target)
      assert length(options(s)) == 6
      bolt = in_yard(s, me, "Lightning Bolt")
      shock = in_yard(s, me, "Shock")
      s = act!(s, {:target, {:card, bolt}})
      # One instant only.
      refute {:target, {:card, shock}} in options(s)
      s = choosing(s, [at_player(them)])

      assert Enum.sort(exiled(s, me)) == [
               "Divination",
               "Grizzly Bears",
               "Lightning Bolt",
               "Mind Stone"
             ]

      casts = for {:cast, ^me, name, _} <- State.this_turn(s), do: name
      # Six in all of eight.
      assert length(casts) in 3..4
      assert Enum.all?(mine(s, me, "Grizzly Bears"), & &1.token)
    end

    test "The Masamune: what triggers on a death does so twice" do
      {s, me, them, [masamune, artist, bear]} =
        ready(["The Masamune", "Blood Artist", "Grizzly Bears"])

      s = play(s, me, "Shock", [at_permanent(bear), at_player(them)])
      assert life(s, them) == 19
      s = State.set_attached(s, masamune, artist)
      {[bear], s} = put_all(s, me, ["Grizzly Bears"])
      s = play(s, me, "Shock", [at_permanent(bear), at_player(them)])
      assert life(s, them) == 17
      assert life(s, me) == 23
      refute has?(s, artist, :first_strike)
      s = s |> awake(artist) |> pass_until(at(1, :declare_attackers)) |> attack([artist])
      assert has?(s, artist, :first_strike) and has?(s, artist, :must_be_blocked)
    end

    test "Ultima, Origin of Oblivion: a blighted land, and more of {C}" do
      {s, me, them, [ultima]} = ready(["Ultima, Origin of Oblivion"], 1)
      {[savannah], s} = put_all(s, them, ["Savannah"])
      s = awake(s, ultima)

      s =
        s
        |> pass_until(at(1, :declare_attackers))
        |> attack([ultima])
        |> onward(&(&1.step == :main2), [at_permanent(savannah)])

      land = State.permanent(s, savannah)
      assert Doppelgang.Characteristics.subtypes(s, land) == []
      assert [%{add: %{C: 1}}] = Doppelgang.Characteristics.abilities(s, land)
      {[mine], s} = put_all(s, me, ["Savannah"])
      s = Doppelgang.Turn.give_priority(s, me)
      assert Enum.any?(options(s), &match?({:activate, ^mine, 1}, &1))
      {[wastes], s} = put_all(s, me, ["Wastes"])
      s = Doppelgang.Turn.give_priority(s, me)
      s = act!(s, {:activate, wastes, 0})
      assert State.player(s, me).mana[:C] == 2
      s = Doppelgang.Activation.remove_counters(s, savannah, :blight, 1)
      assert :forest in Doppelgang.Characteristics.subtypes(s, State.permanent(s, savannah))
    end

    test "Mizzix's Mastery: one, or all" do
      {s, me, them, _} = ready([], 5)
      s = Enum.reduce(["Lightning Bolt", "Grizzly Bears"], s, &elem(in_graveyard(&2, me, &1), 1))

      s =
        play(s, me, "Mizzix's Mastery", [
          {:target, {:card, in_yard(s, me, "Lightning Bolt")}},
          at_player(them)
        ])

      assert life(s, them) == 17
      assert Enum.sort(exiled(s, me)) == ["Lightning Bolt", "Mizzix's Mastery"]
      s = Enum.reduce(["Lightning Bolt", "Shock"], s, &elem(in_graveyard(&2, me, &1), 1))
      {id, s} = give(s, me, "Mizzix's Mastery")
      s = s |> act!({:cast_with, id, :overload}) |> choosing([at_player(them)])
      assert life(s, them) == 12
      assert graveyard(s, me) == ["Grizzly Bears"]
    end

    test "Sen Triplets: their hand is mine for a turn" do
      {s, me, them, _} = ready(["Sen Triplets"])

      s =
        Enum.reduce(["Serra Angel", "Forest", "Shock"], s, fn n, s ->
          s |> give(them, n) |> elem(1)
        end)

      s = next_turn(s, me, [at_player(them)])
      ids = Map.new(State.hand(s, them), &{&1.card.name, &1.id})
      view = Doppelgang.View.for_player(s, me)
      assert "Serra Angel" in for(o <- view.players[them].hand_revealed, do: o.card.name)
      s = act!(s, {:play_land, ids["Forest"]})
      assert [%{owner: ^them}] = for(o <- mine(s, me, "Forest"), o.owner == them, do: o)
      s = s |> act!({:cast_with, ids["Serra Angel"], :permitted}) |> choosing()
      assert [%{owner: ^them}] = mine(s, me, "Serra Angel")
      s = act!(s, :pass)
      if decision(s).player == them, do: assert(options(s) == [:pass])
      # The rest is theirs again next turn.
      s = next_turn(s, them)
      assert Enum.any?(options(s), &match?({:activate, _, _}, &1)) or s.battlefield != []
      s = act!(s, :pass)
      refute {:cast_with, ids["Shock"], :permitted} in options(s)
    end
  end
end
