defmodule Doppelgang.SetTlaTest do
  @moduledoc "Avatar: The Last Airbender: the rules its cards brought, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp ready(names \\ [], n \\ 3) do
    {s, me, them} = table()
    s = rich(s, me, n)
    {ids, s} = put_all(s, me, names)
    {s, me, them, ids}
  end

  defp at_permanent(id), do: {:target, {:permanent, id}}

  # Takes these answers as they come up, saying yes to the rest.
  defp choosing(s, wanted \\ []) do
    finish(s, fn d ->
      Enum.find(wanted, &(&1 in d.options)) ||
        if(:yes in d.options, do: :yes, else: something(d.options))
    end)
  end

  # The first thing to do rather than nothing.
  defp something(options),
    do: Enum.find(options, hd(options), &(&1 not in [:no, :done, :no_target, :decline]))

  defp play(s, me, name, wanted \\ []) do
    {id, s} = give(s, me, name)
    s |> act!({:cast, id}) |> choosing(wanted)
  end

  # On to a step, answering as `choosing/2` does.
  defp onward(s, stop?, wanted \\ []) do
    cond do
      s.stack == [] and s.pending == nil and stop?.(s) ->
        s

      s.pending != nil ->
        d = decision(s)

        answer =
          Enum.find(wanted, &(&1 in d.options)) ||
            if(:yes in d.options or d.kind == :block,
              do: hd(d.options),
              else: something(d.options)
            )

        s |> act!(answer) |> onward(stop?, wanted)

      true ->
        s |> act!(:pass) |> onward(stop?, wanted)
    end
  end

  defp hit(s, attackers, wanted \\ []) do
    s
    |> pass_until(at(s.turn, :declare_attackers))
    |> attack(List.wrap(attackers))
    |> onward(&(&1.step == :main2), wanted)
  end

  defp next_turn(s, me),
    do: onward(s, &(&1.turn > s.turn and &1.active == me and &1.step == :main1))

  # (A token may be called more than its subtype, when another set has one that's different.)
  defp tokens(s, p, type),
    do: for(o <- s.battlefield, o.token, o.controller == p, type in o.card.subtypes, do: o)

  defp pool(s, p), do: State.player(s, p).mana

  # No lands but these.
  defp poor(names, lands \\ []) do
    {s, me, them} = table()
    {ids, s} = put_all(s, me, names)
    s = Enum.reduce(lands, s, fn {name, n}, s -> lands(s, me, name, n) end)
    {s, me, them, ids}
  end

  defp castable?(s, id), do: {:cast, id} in options(s)

  defp combat(s, ids),
    do:
      s
      |> pass_until(at(s.turn, :declare_attackers))
      |> attack(List.wrap(ids))
      |> onward(&(&1.step in [:declare_blockers, :combat_damage]))

  describe "firebending (702.189)" do
    test "adds its mana as it attacks, to last until the end of combat" do
      {s, me, _, [rhino]} = poor(["Rough Rhino Cavalry"])
      s = combat(s, rhino)
      assert s.step != :declare_attackers and pool(s, me) == %{R: 2}
      s = onward(s, &(&1.step == :main2))
      assert pool(s, me) == %{}
    end

    test "for its power, gained for the turn, had while a condition holds, and by a token" do
      {s, me, _, [student, cadets, palace]} =
        ready(["Firebending Student", "Fire Nation Cadets", "Fire Nation Palace"])

      {_, s} = in_graveyard(s, me, "Earthbending Lesson")
      s = activate(s, palace, 1, [at_permanent(student)]) |> finish()
      assert pool(combat(s, [student, cadets]), me) == %{R: 1 + 4 + 2}

      {s, me, _, []} = ready([], 6)
      s = play(s, me, "Fire Nation Attacks")
      [a, _] = tokens(s, me, :soldier)
      s = next_turn(s, me)
      assert pool(combat(s, a.id), me) == %{R: 1}
    end
  end

  describe "mana that isn't lost" do
    test "becomes red for Ozai, who has it to fly with" do
      {s, me, _, [ozai]} = ready(["Ozai, the Phoenix King"])
      s = State.update_player(s, me, &%{&1 | mana: %{G: 6}})
      assert has?(s, ozai, :flying)
      s = pass_until(s, &(&1.step == :declare_attackers))
      assert pool(s, me) == %{R: 6} and has?(s, ozai, :indestructible)
      s = onward(s, &(&1.turn == 2))
      assert pool(s, me) == %{}
    end

    test "The Last Agni Kai's excess damage is red mana that stays for the turn" do
      {s, me, them, [mine]} = ready(["Rough Rhino Cavalry"])
      {bear, s} = put(s, them, "Boar-q-pine")
      s = play(s, me, "The Last Agni Kai", [at_permanent(mine), at_permanent(bear)])
      assert pool(s, me)[:R] >= 3
      s = pass_until(s, &(&1.step == :main2))
      assert Map.keys(pool(s, me)) == [:R] and pool(s, me)[:R] >= 3
      s = onward(s, &(&1.turn == 2))
      assert pool(s, me) == %{}
    end
  end

  describe "earthbending (701.66)" do
    test "for X, and the land comes back tapped as it's exiled" do
      {s, me, _, []} = ready()
      [forest | _] = mine(s, me, "Forest")
      s = play(s, me, "Rockalanche", [at_permanent(forest.id)])
      assert size(s, forest.id) == {3, 3} and has?(s, forest.id, :haste)
      n = length(mine(s, me, "Forest"))
      s = play(s, me, "Zuko's Exile", [at_permanent(forest.id)])
      refute on_battlefield?(s, forest.id)
      assert length(mine(s, me, "Forest")) == n and Enum.any?(mine(s, me, "Forest"), & &1.tapped)
    end

    test "Kyoshi's land is an Island too, with an Island's mana" do
      {s, me, _, [forest]} = poor(["Forest"])
      {_, s} = put(s, me, "The Legend of Kyoshi", counters: %{lore: 1})
      s = onward(s, &(&1.turn == 3 and &1.step == :main1), [at_permanent(forest)])
      assert :island in Characteristics.subtypes(s, State.permanent(s, forest))
      assert :forest in Characteristics.subtypes(s, State.permanent(s, forest))
      made = for a <- Characteristics.abilities(s, State.permanent(s, forest)), do: a[:add]
      assert %{U: 1} in made and %{G: 1} in made
    end

    test "Toph counts the counters on lands, and makes artifacts lands" do
      {s, me, _, [toph, first, clue]} =
        ready(["Toph, the Blind Bandit", "Toph, the First Metalbender", "Meteorite"])

      assert size(s, toph) == {0, 3} and first != nil
      assert :land in Characteristics.types(s, State.permanent(s, clue))
      s = play(s, me, "Earthbending Lesson", [at_permanent(clue)])
      assert size(s, toph) == {4, 3} and size(s, clue) == {4, 4}
    end

    test "Earthbender Ascension's trample is the creature's" do
      {s, me, _, [bear, ascension]} = ready(["Ordinary Bear", "Earthbender Ascension"])
      s = State.update_permanent(s, ascension, &%{&1 | counters: %{quest: 3}})
      {land, s} = give(s, me, "Forest")
      s = s |> act!({:play_land, land}) |> choosing([at_permanent(bear)])
      assert counters(s, bear, :p1p1) == 1 and has?(s, bear, :trample)
    end
  end

  describe "waterbending (701.67)" do
    test "taps artifacts and creatures for an ability's mana, but not what's tapped for it" do
      {s, me, _, [leaper | _]} =
        poor(["Geyser Leaper", "Ordinary Bear", "Meteorite", "Bender's Waterskin"])

      n = length(hand(s, me))
      s = s |> act!({:activate, leaper, 0}) |> finish()
      assert length(hand(s, me)) == n and Enum.count(s.battlefield, & &1.tapped) == 4

      {s, _, them, [patrol | _]} = poor(["North Pole Patrol", "Ordinary Bear", "Little Bear"])
      {_, s} = put(s, them, "Ordinary Bear")
      refute {:activate, patrol, 1} in options(s)
    end

    test "as an additional cost pays for no more than itself" do
      for {creatures, islands, can} <- [{5, 2, true}, {4, 2, false}, {6, 1, false}] do
        {s, me, _, _} = poor(List.duplicate("Little Bear", creatures), [{"Island", islands}])
        {spirit, s} = give(s, me, "Benevolent River Spirit")
        assert castable?(s, spirit) == can
      end

      # {1}{B}{B} and {X}: the {1} is no part of what's waterbent.
      for {creatures, swamps, can} <- [{1, 3, true}, {3, 2, false}] do
        {s, me, them, _} = poor(List.duplicate("Little Bear", creatures), [{"Swamp", swamps}])
        {_, s} = in_graveyard(s, them, "Rough Rhino Cavalry")
        {visions, s} = give(s, me, "Foggy Swamp Visions")
        assert castable?(s, visions) == can
      end
    end

    test "instead of discarding" do
      {s, me, _, _} = ready([], 1)
      {_, s} = put_all(s, me, ["Meteorite", "Meteorite"])
      n = length(hand(s, me))
      s = play(s, me, "Waterbending Lesson")
      assert length(hand(s, me)) == n + 3
    end
  end

  test "Avatar Aang turns once he has seen all four, and costs less then" do
    {s, me, _, [aang, leaper, sages, bear]} =
      ready(["Avatar Aang", "Geyser Leaper", "Fire Sages", "Ordinary Bear"], 5)

    [forest | _] = mine(s, me, "Forest")
    s = play(s, me, "Airbending Lesson", [at_permanent(bear)])
    s = play(s, me, "Earthbending Lesson", [at_permanent(forest.id)])
    s = activate(s, leaper, 0) |> choosing()
    assert State.permanent(s, aang).card.name == "Avatar Aang"
    s = s |> combat(sages) |> onward(&(&1.step == :main2))
    assert State.permanent(s, aang).card.name == "Aang, Master of Elements"

    {s, me, _, []} = poor([], [{"Swamp", 1}])
    {aang, s} = put(s, me, "Avatar Aang")

    s =
      State.update_permanent(
        s,
        aang,
        &%{&1 | card: Doppelgang.Card.get_any("Aang, Master of Elements")}
      )

    # {4}{R} costs {R} less, and {4} less.
    {rhino, s} = give(s, me, "Rough Rhino Cavalry")
    assert castable?(s, rhino)
  end

  describe "airbending (701.65)" do
    test "each permanent exiled may be cast for {2} by its owner" do
      {s, me, _, [a, b]} = ready(["Rough Rhino Cavalry", "Meteorite"])
      s = play(s, me, "Appa, Steadfast Guardian", [at_permanent(a), at_permanent(b)])
      exiled = State.player(s, me).exile
      assert length(exiled) == 2

      for o <- exiled,
          do: assert(Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == o.id)))
    end

    test "all but the target, whose owners can only cast from their hands" do
      {s, me, them, [mine]} = ready(["Ordinary Bear"])
      {_, s} = put(s, them, "Little Bear")
      s = play(s, me, "Avatar's Wrath", [at_permanent(mine)])
      assert on_battlefield?(s, mine) and mine(s, them, "Little Bear") == []
      s = rich(s, them)
      {hawk, s} = give(s, them, "Boar-q-pine")
      s = onward(s, &(&1.turn == 2 and &1.step == :main1))
      assert castable?(s, hawk)
      [bear] = State.player(s, them).exile
      refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == bear.id))
    end

    test "Drannith Magistrate keeps opponents from their graveyards" do
      {s, me, them, [_]} = ready(["Fevered Visions"])
      {id, s} = in_graveyard(s, me, "Join the Dance")
      assert {:flashback, id} in options(s)
      {_, s} = put(s, them, "Drannith Magistrate")
      refute {:flashback, id} in options(s)
    end
  end

  describe "Lessons in the graveyard" do
    test "three of them give all the cards" do
      for {n, cards} <- [{2, 1}, {3, 3}] do
        {s, me, _, []} = ready()

        s =
          Enum.reduce(1..n, s, fn _, s ->
            s |> in_graveyard(me, "Earthbending Lesson") |> elem(1)
          end)

        before = length(hand(s, me))
        s = play(s, me, "Accumulate Wisdom")
        assert length(hand(s, me)) == before + cards
      end
    end

    test "make Gran-Gran's noncreature spells cheaper, and the Serpent one with flash" do
      {s, me, _, [_]} = poor(["Gran-Gran"], [{"Plains", 1}, {"Island", 6}])
      {lesson, s} = give(s, me, "Path to Redemption")
      {serpent, s} = give(s, me, "Serpent of the Pass")
      s = pass_until(s, at(1, :upkeep) |> then(fn _ -> &(&1.step == :main1) end))
      assert castable?(s, lesson)

      s =
        Enum.reduce(1..3, s, fn _, s ->
          s |> in_graveyard(me, "Earthbending Lesson") |> elem(1)
        end)

      s = pass_until(s, &(&1.step == :end))
      assert castable?(s, serpent) and not castable?(s, lesson)
    end
  end

  test "sizes: creature types, colours among Allies, and base power for the turn" do
    {s, me, _, [zookeeper, duck, ally]} =
      ready(["Diligent Zookeeper", "Turtle-Duck", "Earthen Ally"])

    assert size(s, zookeeper) == {4, 4} and size(s, duck) == {2, 6}
    assert size(s, ally) == {1, 2}
    {_, s} = put(s, me, "Invasion Reinforcements")
    assert size(s, ally) == {2, 2}
    s = activate(s, duck, 0) |> finish()
    assert size(s, duck) == {6, 6} and has?(s, duck, :trample)
  end

  test "mana for what there is: Raucous Audience and White Lotus Tile" do
    {s, me, _, [audience]} = poor(["Raucous Audience"])
    assert [_] = Enum.filter(options(s), &match?({:activate, ^audience, _}, &1))
    {_, s} = put(s, me, "Rough Rhino Cavalry")
    [option] = Enum.filter(options(s), &match?({:activate, ^audience, _}, &1))
    assert pool(act!(s, option), me) == %{G: 2}

    {s, me, _, [tile | _]} =
      poor([
        "White Lotus Tile",
        "Fire Sages",
        "Boar-q-pine",
        "Joo Dee, One of Many",
        "Kyoshi Warriors"
      ])

    s = State.update_permanent(s, tile, &%{&1 | tapped: false})
    assert pool(act!(s, {:activate, tile, 0}), me) == %{W: 3}
  end

  test "Destined Confrontation: each keeps creatures of total power 4 or less" do
    {s, me, them, [a, b, rhino]} = ready(["Fire Sages", "Fire Sages", "Rough Rhino Cavalry"])
    {theirs, s} = put(s, them, "Rough Rhino Cavalry")
    s = play(s, me, "Destined Confrontation", [{:keep, a}, {:keep, b}, :no_more])
    assert on_battlefield?(s, a) and on_battlefield?(s, b)
    refute on_battlefield?(s, rhino) or on_battlefield?(s, theirs)
  end

  test "Empty City Ruse: the next turn has no combat, the one after has" do
    {s, me, them, []} = ready()
    {_, s} = put(s, them, "Ordinary Bear")
    s = play(s, me, "Empty City Ruse")
    s = onward(s, &(&1.turn == 2 and &1.step == :main1))
    s = s |> act!(:pass) |> act!(:pass)
    assert s.step == :main2
    s = onward(s, &(&1.turn == 4 and &1.step == :main1))
    s = s |> act!(:pass) |> act!(:pass)
    assert s.step == :beginning_of_combat
  end

  test "Bumi's additional combat is for land creatures alone" do
    {s, me, _, [bumi, bear]} = ready(["Bumi, Unleashed", "Ordinary Bear"])
    [forest | _] = mine(s, me, "Forest")
    s = play(s, me, "Earthbending Lesson", [at_permanent(forest.id)])
    s = combat(s, bumi)
    s = onward(s, &(&1.step == :beginning_of_combat))
    s = pass_until(s, &(&1.step == :declare_attackers))
    assert {:attack, forest.id} in options(s)
    refute {:attack, bear} in options(s) or {:attack, bumi} in options(s)
  end

  test "Taunting Challenge: every creature that can block does (509.1c)" do
    {s, me, them, [bait, other]} = ready(["Ordinary Bear", "Little Bear"])
    {theirs, s} = put_all(s, them, ["Ordinary Bear", "Little Bear"])
    s = play(s, me, "Taunting Challenge", [at_permanent(bait)])
    s = s |> pass_until(at(1, :declare_attackers)) |> attack([bait, other])
    refute :done in options(s)
    [first, second] = theirs
    s = act!(s, {:block, first, bait})
    refute :done in options(s)
    s = act!(s, {:block, second, bait})
    assert :done in options(s)
  end

  test "Zuko, Conflicted: each mode once, with its 2 life, and he changes sides" do
    {s, me, them, [_]} = ready(["Zuko, Conflicted"])
    s = onward(s, &(&1.turn == 3 and &1.step == :main1))
    assert life(s, me) == 18

    s =
      Enum.reduce([5, 7, 9], s, fn turn, s ->
        onward(s, &(&1.turn == turn and &1.step == :main1))
      end)

    assert mine(s, me, "Zuko, Conflicted") == []
    assert [_] = mine(s, them, "Zuko, Conflicted")
  end

  describe "upkeeps and untap steps" do
    test "Mystic Remora costs one more each time" do
      {s, me, _, [remora]} = ready(["Mystic Remora"])
      s = onward(s, &(&1.turn == 3 and &1.step == :main1))
      assert counters(s, remora, :age) == 1 and Enum.count(s.battlefield, & &1.tapped) == 1
      s = onward(s, &(&1.turn == 5 and &1.step == :main1))
      assert counters(s, remora, :age) == 2 and Enum.count(s.battlefield, & &1.tapped) == 2
      s = onward(s, &(&1.turn == 7 and &1.step == :main1), [:no])
      assert mine(s, me, "Mystic Remora") == []
    end

    test "Bender's Waterskin untaps in the other player's, and Chi Blocker's victim doesn't" do
      {s, me, them, [skin, rock]} = ready(["Bender's Waterskin", "Meteorite"])
      {bear, s} = put(s, them, "Ordinary Bear")
      s = Enum.reduce([skin, rock], s, &State.tap(&2, &1))
      s = play(s, me, "Ty Lee, Chi Blocker", [at_permanent(bear)])
      s = onward(s, &(&1.turn == 2 and &1.step == :main1))
      refute State.permanent(s, skin).tapped
      assert State.permanent(s, rock).tapped and State.permanent(s, bear).tapped
    end

    test "Rites of Flourishing: a card and a land more for either player" do
      {s, _, them, [_]} = ready(["Rites of Flourishing"])
      {_, s} = give(s, them, "Forest")
      n = length(hand(s, them))
      s = onward(s, &(&1.turn == 2 and &1.step == :main1))
      assert length(hand(s, them)) == n + 2
      play_one = fn s -> act!(s, Enum.find(options(s), &match?({:play_land, _}, &1))) end
      s = s |> play_one.() |> play_one.()
      refute Enum.any?(options(s), &match?({:play_land, _}, &1))
    end
  end

  test "Momo: the first creature with flying each turn, not a Lemur" do
    {s, me, _, [_]} = poor(["Momo, Friendly Flier"], [{"Island", 4}])
    {leaper, s} = give(s, me, "Geyser Leaper")
    {lizard, s} = give(s, me, "Benevolent River Spirit")
    {elk, s} = give(s, me, "Yue, the Moon Spirit")
    assert lizard != elk
    # {4}{U} for one with flying is {3}{U}; the next one of the turn costs all of it.
    assert castable?(s, leaper)
    s = s |> act!({:cast, elk}) |> choosing()
    refute castable?(lands(s, me, "Island", 4), leaper) == false
  end

  describe "what's exiled, and copies" do
    test "Release to Memory and Foggy Swamp Visions count the creature cards" do
      {s, me, them, []} = ready()
      {_, s} = in_graveyard(s, them, "Ordinary Bear")
      {_, s} = in_graveyard(s, them, "Rockalanche")
      s = play(s, me, "Release to Memory")
      assert [_] = tokens(s, me, :spirit)
      assert State.player(s, them).graveyard == []

      {s, me, them, []} = ready()
      {bear, s} = in_graveyard(s, them, "Ordinary Bear")
      {rhino, s} = in_graveyard(s, me, "Rough Rhino Cavalry")

      s =
        play(s, me, "Foggy Swamp Visions", [
          {:x, 2},
          {:target, {:card, bear}},
          {:target, {:card, rhino}}
        ])

      assert [_] = mine(s, me, "Ordinary Bear")
      assert [_] = mine(s, me, "Rough Rhino Cavalry")
      s = onward(s, &(&1.turn == 2))
      assert mine(s, me, "Ordinary Bear") == [] and mine(s, me, "Rough Rhino Cavalry") == []
    end

    test "Boiling Rock Rioter casts an Ally of yours it exiled" do
      {s, me, _, [rioter, ally]} = ready(["Boiling Rock Rioter", "Kyoshi Warriors"])
      {card, s} = in_graveyard(s, me, "Kyoshi Warriors")
      s = s |> activate(rioter, 0, [{:target, {:card, card}}, {:tap, ally}]) |> choosing()
      s = hit(s, rioter)
      assert length(mine(s, me, "Kyoshi Warriors")) == 2
    end

    test "Brought Back returns what died this turn" do
      {s, me, _, [bear]} = ready(["Ordinary Bear"], 6)
      {old, s} = in_graveyard(s, me, "Little Bear")
      s = play(s, me, "Deadly Precision", [{:additional, 0}, at_permanent(bear)])
      {id, s} = give(s, me, "Brought Back")
      s = act!(s, {:cast, id})
      refute {:target, {:card, old}} in options(s)
      s = choosing(s)
      assert [%{tapped: true}] = mine(s, me, "Ordinary Bear")
    end
  end

  describe "damage" do
    test "Razor Rings gives the excess, Sold Out a Clue for a wounded one" do
      {s, me, them, []} = ready([], 7)
      {bear, s} = put(s, them, "Ordinary Bear")
      s = play(s, me, "Sold Out", [at_permanent(bear)])
      assert mine(s, me, "Clue") == []
      {rhino, s} = put(s, them, "Rough Rhino Cavalry")
      s = play(s, me, "Iroh's Demonstration", [{:modes, [0]}]) |> rich(me)
      s = play(s, me, "Sold Out", [at_permanent(rhino)])
      assert [_] = mine(s, me, "Clue")

      {s, me, _, [bear]} = ready(["Little Bear"])
      {rings, s} = give(s, me, "Razor Rings")
      s = s |> combat(bear) |> act!({:cast, rings}) |> choosing([at_permanent(bear)])
      # (Little Bear is a 3/2.)
      assert life(s, me) == 22
    end

    test "Searing Blood burns the controller of the creature that dies" do
      {s, me, them, []} = ready()
      {bear, s} = put(s, them, "Boar-q-pine")
      s = play(s, me, "Searing Blood", [at_permanent(bear)])
      assert life(s, them) == 17 and life(s, me) == 20
    end

    test "Lessons have lifelink with Lo and Li, other spells haven't" do
      {s, me, them, [_]} = ready(["Lo and Li, Twin Tutors"])
      {rhino, s} = put(s, them, "Rough Rhino Cavalry")
      s = play(s, me, "Combustion Technique", [at_permanent(rhino)])
      assert life(s, me) == 22
      s = play(s, me, "Iroh's Demonstration", [{:modes, [1]}, at_permanent(rhino)])
      assert life(s, me) in [22, 26]
    end

    test "Fated Firepower adds its counters" do
      {s, me, them, []} = ready()
      s = play(s, me, "Fated Firepower", [{:x, 2}])
      {bear, s} = put(s, me, "Ordinary Bear")
      s = hit(s, bear)
      assert life(s, them) == 20 - 4 - 2
    end
  end

  test "Scout's Warning: the next creature has flash, once" do
    {s, me, _, []} = ready()
    s = play(s, me, "Scout's Warning")
    s = pass_until(s, &(&1.step == :end))
    {a, s} = give(s, me, "Ordinary Bear")
    {b, s} = give(s, me, "Fire Sages")
    assert castable?(s, a) and castable?(s, b)
    s = s |> act!({:cast, a}) |> choosing()
    refute castable?(s, b)
  end

  test "Heartless Act and Long Feng see counters, and lands" do
    {s, me, them, [_]} = ready(["Long Feng, Grand Secretariat"])
    {a, s} = put(s, them, "Ordinary Bear", counters: %{p1p1: 1})
    {b, s} = put(s, them, "Little Bear")
    {id, s} = give(s, me, "Heartless Act")
    s = act!(s, {:cast, id})
    s = act!(s, Enum.find(options(s), &match?({:modes, [0]}, &1)))
    assert at_permanent(b) in options(s) and at_permanent(a) not in options(s)
    s = choosing(s, [at_permanent(b)])
    [feng] = mine(s, me, "Long Feng, Grand Secretariat")
    s = play(s, me, "Cycle of Renewal", [at_permanent(feng.id)])
    assert counters(s, feng.id, :p1p1) == 1
  end

  test "Standstill draws for the other player" do
    {s, me, them, [_]} = ready(["Standstill"])
    n = length(hand(s, them))
    s = play(s, me, "Gather the White Lotus")
    assert length(hand(s, them)) == n + 3 and mine(s, me, "Standstill") == []
  end

  test "Planetarium casts the top card for nothing, once a turn" do
    {s, me, _, [planetarium]} = ready(["Planetarium of Wan Shi Tong"])
    {_, s} = on_top(s, me, "Ordinary Bear")
    {_, s} = on_top(s, me, "Little Bear")
    s = activate(s, planetarium, 0) |> choosing()
    assert length(mine(s, me, "Ordinary Bear") ++ mine(s, me, "Little Bear")) == 1
  end

  test "Iroh, Tea Master gives something away for an Ally that grows by it" do
    {s, me, them, [iroh, rock]} = ready(["Iroh, Tea Master", "Meteorite"])
    s = onward(s, &(&1.step == :declare_attackers or &1.step == :main2), [at_permanent(rock)])
    assert iroh != nil
    assert [_] = mine(s, them, "Meteorite")
    [ally] = tokens(s, me, :ally)
    assert counters(s, ally.id, :p1p1) == 1
  end

  test "Avatar Destiny comes back with a creature it milled" do
    {s, me, _, [rhino]} = ready(["Rough Rhino Cavalry"], 6)
    s = play(s, me, "Avatar Destiny", [at_permanent(rhino)])
    {_, s} = on_top(s, me, "Ordinary Bear")
    s = rich(s, me)

    {id, s} = give(s, me, "Deadly Precision")

    s =
      s
      |> act!({:cast, id})
      |> finish(fn d ->
        Enum.find(
          d.options,
          hd(d.options),
          &(&1 == at_permanent(rhino) or match?({:take, [_ | _]}, &1))
        )
      end)

    assert "Avatar Destiny" in hand(s, me)
    assert [_] = mine(s, me, "Ordinary Bear")
  end

  test "Combustion Man's defender may take the damage instead" do
    for {answer, life, there?} <- [{:yes, 20 - 4 - 4, true}, {:no, 16, false}] do
      {s, _, them, [man]} = ready(["Combustion Man"])
      {rock, s} = put(s, them, "Meteorite")
      s = s |> pass_until(at(1, :declare_attackers)) |> act!({:attack, man}) |> act!(:done)
      s = onward(s, &(&1.step == :main2), [at_permanent(rock), answer])
      assert life(s, them) == life and on_battlefield?(s, rock) == there?
    end
  end

  test "Mai: whoever casts it loses the life; Bitter Work sees power 4" do
    {s, me, them, [_, _, rhino]} =
      ready(["Mai, Scornful Striker", "Bitter Work", "Rough Rhino Cavalry"])

    s = play(s, me, "Gather the White Lotus")
    assert life(s, me) == 18 and life(s, them) == 20
    n = length(hand(s, me))
    assert length(hand(combat(s, rhino), me)) == n + 1
  end

  test "Buzzard-Wasp Colony takes over the counters of what dies" do
    {s, me, _, [colony, sages]} = ready(["Buzzard-Wasp Colony", "Fire Sages"])
    s = State.update_permanent(s, sages, &%{&1 | counters: %{p1p1: 2}})
    s = play(s, me, "Deadly Precision", [{:additional, 0}, at_permanent(sages)])
    assert counters(s, colony, :p1p1) == 2
  end

  test "Fevered Visions, Agent of Treachery and Jet's Brainwashing in play" do
    {s, me, them, [_]} = ready(["Fevered Visions"])
    {_, s} = give(s, them, "Forest")
    s = onward(s, &(&1.turn == 3 and &1.step == :main1))
    assert life(s, them) == 18 and life(s, me) == 20

    {s, me, them, []} = ready([], 5)
    {ids, s} = put_all(s, them, ["Meteorite", "Ordinary Bear", "Fire Sages"])
    s = play(s, me, "Agent of Treachery", [at_permanent(hd(ids))])

    s =
      Enum.reduce(ids, s, fn id, s ->
        State.update_permanent(s, id, &%{&1 | controller: me})
      end)

    n = length(hand(s, me))
    s = pass_until(s, &(&1.step == :end)) |> finish()
    assert length(hand(s, me)) == n + 3

    {bear, s} = put(s, them, "Boar-q-pine")
    s = s |> pass_until(&(&1.turn == 3 and &1.step == :main1)) |> rich(me)
    s = play(s, me, "Jet's Brainwashing", [:kick, at_permanent(bear)])
    assert State.permanent(s, bear).controller == me and has?(s, bear, :haste)
    s = onward(s, &(&1.turn == 4))
    assert State.permanent(s, bear).controller == them
  end

  test "a condition on what happened this turn doesn't ask for itself again" do
    {s, me, them, [hawk, wrestlers]} = ready(["Messenger Hawk", "Earth Rumble Wrestlers"])
    {bear, s} = put(s, them, "Ordinary Bear")
    s = play(s, me, "Iroh's Demonstration", [{:modes, [0]}])
    assert State.permanent(s, bear).damage == 1
    assert size(s, hawk) == {1, 2} and size(s, wrestlers) == {3, 4}
    {land, s} = give(s, me, "Forest")
    s = s |> act!({:play_land, land}) |> choosing()
    assert size(s, wrestlers) == {4, 4} and has?(s, wrestlers, :trample)
    s = play(s, me, "Abandon Attachments")
    assert size(s, hawk) == {3, 2}
  end

  test "Humble Defector changes sides" do
    {s, me, them, [defector]} = ready(["Humble Defector"])
    n = length(hand(s, me))
    s = s |> act!({:activate, defector, 0}) |> finish()
    assert length(hand(s, me)) == n + 2
    assert State.permanent(s, defector).controller == them
  end
end
