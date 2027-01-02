defmodule Doppelgang.RuleAmountsTest do
  @moduledoc "Amounts wherever a number may stand (`Doppelgang.Oracle.Amount`), played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Card, Casting, State}
  alias Doppelgang.Oracle.Amount

  defp cards(s, p, name, n),
    do: Enum.reduce(1..n//1, s, fn _, s -> s |> give(p, name) |> elem(1) end)

  defp buried(s, p, name, n),
    do: Enum.reduce(1..n//1, s, fn _, s -> s |> in_graveyard(p, name) |> elem(1) end)

  describe "a sentence with X for its amount" do
    test "whatever its verb and wherever the amount is" do
      for {said, x} <- [
            {"you gain life equal to its power", "you gain X life"},
            {"~ deals damage equal to its power to any target", "~ deals X damage to any target"},
            {"~ deals damage to that player equal to your life total",
             "~ deals X damage to that player"},
            {"put a number of +1/+1 counters on ~ equal to its toughness",
             "put X +1/+1 counters on ~"},
            {"create a Treasure token for each opponent you have", "create X Treasure tokens"},
            {"target creature gets +2/+0 until end of turn for each card in your hand",
             "target creature gets +X/+0 until end of turn"}
          ],
          do: assert([{^x, _, _}] = Amount.as_x(said))
    end

    test "not of several things done for each" do
      assert Amount.as_x("for each card in your hand, add {C} and you gain 1 life") == []
      assert Amount.as_x("for each card in your hand, exile it") == []
    end
  end

  describe "a measure of what's spoken of" do
    test "the creature sacrificed as a cost" do
      {s, me, them, [mine]} = ready(["Daring Mechanic"])
      {theirs, s} = put(s, them, "Grizzly Bears")
      n = life(s, me)
      s = play(s, me, "Severed Strands", [{:sacrifice, mine}, at_permanent(theirs)])
      assert life(s, me) == n + 3
      refute on_battlefield?(s, theirs)
    end

    test "and as it resolves, known to what that sets off" do
      {s, me, them, [mine]} = ready(["Daring Mechanic"])
      {small, s} = put(s, them, "Grizzly Bears")
      {big, s} = put(s, them, "Serra Angel")
      s = play(s, me, "Tip the Scales", [{:sacrifice, mine}])
      refute on_battlefield?(s, small)
      assert size(s, big) == {1, 1}
    end

    test "a target, its power and its toughness together" do
      {s, me, _, [giant]} = ready(["Serra Angel"])
      n = life(s, me)
      s = play(s, me, "Soul's Grace", [at_permanent(giant)])
      s = play(s, me, "Predator's Rapport", [at_permanent(giant)])
      assert life(s, me) == n + 4 + 8
    end

    test "a target as it last was" do
      {s, me, them, _} = ready([], 5)
      {id, s} = put(s, them, "Daring Mechanic")
      s = with_counters(s, id, :p1p1, 2)
      n = life(s, them)
      s = play(s, me, "Phthisis", [at_permanent(id)])
      refute on_battlefield?(s, id)
      assert life(s, them) == n - 10
    end

    test "the card just milled" do
      {s, me, _, _} = ready([], 5)
      s = library(s, me, ["Daring Mechanic" | List.duplicate("Grizzly Bears", 9)])
      s = play(s, me, "Heed the Mists")
      assert length(hand(s, me)) == 3
    end

    test "what triggered it" do
      {s, me, _, [pair, artifact]} = ready(["Joven and Chandler", "Beast of Burden"])
      s = play(s, me, "Lightning Bolt", [at_permanent(artifact)])
      assert mine(s, me, "Beast of Burden") == []
      assert counters(s, pair, :p1p1) == 6
    end
  end

  describe "another player's" do
    test "graveyard, creatures and hand" do
      {s, me, them, _} = ready([], 5)
      s = buried(s, them, "Grizzly Bears", 2)
      s = State.update_player(s, them, &%{&1 | hand: []})
      n = life(s, them)
      s = play(s, me, "Eldritch Pact", [at_player(them)])
      assert length(hand(s, them)) == 2 and life(s, them) == n - 2

      {a, s} = put(s, them, "Daring Mechanic")
      {_, s} = put(s, them, "Daring Mechanic")
      s = s |> tapped(a) |> play(me, "Borrowing 100,000 Arrows", [at_player(them)])
      assert length(hand(s, me)) == 1
    end

    test "fewer cards than a number, never less than none" do
      {s, me, them, _} = ready(["Rackling"])
      n = life(s, them)
      s = s |> cards(them, "Forest", 2) |> onward(&(&1.turn > s.turn and &1.step == :draw))
      assert life(s, them) == n - 1
    end

    test "life lost this turn" do
      {s, me, them, _} = ready(["Wound Reflection"])
      n = life(s, them)
      s = play(s, me, "Lightning Bolt", [at_player(them)])
      assert s |> to_end() |> life(them) == n - 6
    end
  end

  test "the damage dealt this way" do
    {s, me, them, [giant]} = ready(["Daring Mechanic"])
    {a, b} = {life(s, me), life(s, them)}
    s = play(s, me, "Rite of Consumption", [{:sacrifice, giant}, at_player(them)])
    assert {life(s, me), life(s, them)} == {a + 3, b - 3}
  end

  test "so much for each: two for each of its name in the graveyard" do
    {s, me, _, [bear]} = ready(["Grizzly Bears"])
    s = buried(s, me, "Growth Cycle", 2)
    s = play(s, me, "Growth Cycle", [at_permanent(bear)])
    assert size(s, bear) == {2 + 3 + 4, 2 + 3 + 4}
  end

  describe "counted all the time (Doppelgang.Tally)" do
    test "cards in hand, in all graveyards, creatures" do
      {s, me, them, [maro, lord, beast]} =
        ready(["Maro", "Lord of Extinction", "Beast of Burden"])

      s = s |> cards(me, "Forest", 4) |> buried(me, "Forest", 1) |> buried(them, "Forest", 2)
      assert size(s, maro) == {4, 4}
      assert size(s, lord) == {3, 3}
      assert size(s, beast) == {3, 3}
    end

    test "the Auras on it" do
      {s, me, _, [spirit]} = ready(["Kor Spiritdancer"])
      s = play(s, me, "Petrify", [at_permanent(spirit)])
      assert size(s, spirit) == {2, 4}
    end
  end

  describe "a party (700.8)" do
    test "one of each, as many as there can be" do
      {s, me, them, _} = ready(["Malakir Blood-Priest", "Malakir Blood-Priest"])
      s = State.update_player(s, me, &%{&1 | hand: []})
      assert Doppelgang.Tally.party(s, me) == 1
      n = life(s, them)
      s = play(s, me, "Malakir Blood-Priest")
      assert life(s, them) == n - 1
      {_, s} = put(s, me, "Gerrard Capashen")
      assert Doppelgang.Tally.party(s, me) == 1
      {_, s} = put(s, me, "Kor Spiritdancer")
      assert Doppelgang.Tally.party(s, me) == 2
      card = Card.get("Spoils of Adventure")
      [full] = for n when is_integer(n) <- card.mana_cost, do: n
      {mana, _} = Casting.reduced(s, me, card, {card.mana_cost, []})
      assert Enum.sum(for n when is_integer(n) <- mana, do: n) == full - 2
    end
  end

  describe "as it enters" do
    test "cards in graveyards, spells cast before it" do
      {s, me, them, _} = ready([], 4)
      s = s |> buried(me, "Lightning Bolt", 1) |> buried(them, "Lightning Bolt", 2)
      s = play(s, me, "Academy Elite")
      assert counters(s, mine_now(s, me, "Academy Elite").id, :p1p1) == 3
      s = play(s, me, "Storm Entity")
      assert counters(s, mine_now(s, me, "Storm Entity").id, :p1p1) == 1
    end
  end

  test "done this way: of those kinds only" do
    {s, me, them, _} = ready([], 4)
    s = s |> buried(them, "Forest", 2) |> buried(them, "Lightning Bolt", 3)
    s = play(s, me, "Canoptek Scarab Swarm", [at_player(them)])
    assert length(tokens(s, me, :insect)) == 2
  end

  test "a target no bigger than an amount" do
    {s, me, them, _} = ready([], 0)
    s = lands(s, me, "Plains", 3)
    {small, s} = put(s, them, "Grizzly Bears")
    {big, s} = put(s, them, "Serra Angel")
    {id, s} = give(s, me, "Lay Down Arms")
    s = act!(s, {:cast, id})
    assert at_permanent(small) in options(s)
    refute at_permanent(big) in options(s)
    s = choosing(s, [at_permanent(small)])
    refute on_battlefield?(s, small)
  end

  describe "each player's own" do
    test "twice their nonbasic lands; Swamps in their upkeep" do
      {s, me, them, _} = ready(["Karma"])
      {_, s} = put_all(s, them, ["Arid Mesa", "Arid Mesa"])
      {_, s} = put(s, me, "Arid Mesa")
      {a, b} = {life(s, me), life(s, them)}
      s = play(s, me, "Price of Progress")
      assert {life(s, me), life(s, them)} == {a - 2, b - 4}
      s = s |> lands(them, "Swamp", 2) |> onward(&(&1.turn > s.turn and &1.step == :draw))
      assert {life(s, me), life(s, them)} == {a - 2, b - 6}
    end

    test "for each destroyed, its controller" do
      {s, me, them, _} = ready(["Karma", "Wound Reflection"])
      {_, s} = put_all(s, them, ["Beast of Burden", "Karma", "Wound Reflection"])
      s = play(s, me, "Rampage of the Clans")
      assert length(tokens(s, me, :centaur)) == 2 and length(tokens(s, them, :centaur)) == 3
    end
  end

  test "tapped this way" do
    {s, me, _, _} = ready(["Grizzly Bears", "Grizzly Bears", "Grizzly Bears"])
    n = life(s, me)

    before =
      MapSet.new(for o <- s.battlefield, not o.tapped, o.card.name == "Grizzly Bears", do: o.id)

    s = play(s, me, "Marshaling the Troops")
    now = for id <- before, State.permanent(s, id).tapped, do: id
    assert now != [] and life(s, me) == n + 4 * length(now)
  end

  test "everything no tougher than an amount" do
    {s, me, them, _} = ready([], 2)
    {small, s} = put(s, them, "Grizzly Bears")
    {big, s} = put(s, them, "Serra Angel")
    s = play(s, me, "Engulf the Shore")
    refute on_battlefield?(s, small)
    assert on_battlefield?(s, big)
  end

  test "as it was cast" do
    {s, me, them, [angel]} = ready(["Serra Angel"])
    {bear, s} = put(s, them, "Grizzly Bears")
    {id, s} = give(s, me, "Monstrous Onslaught")
    s = s |> act!({:cast, id}) |> pay_with([at_permanent(bear), :done])
    s = s |> with_counters(angel, :m1m1, 3) |> choosing()
    refute on_battlefield?(s, bear)
    assert Enum.any?(s.events, &match?({:damage, _, {:permanent, ^bear}, 4}, &1))
  end

  test "so much mana" do
    {s, me, _, [rancher, _]} = ready(["Bighorner Rancher", "Serra Angel"])
    n = life(s, me)
    {_, s} = {nil, s |> act!({:activate, rancher, 1}) |> choosing()}
    assert life(s, me) == n + 4
  end

  test "a token the size of what was sacrificed; the counters it had" do
    {s, me, _, [geralf, angel, hatchery]} =
      ready(["Geralf, Visionary Stitcher", "Serra Angel", "Eumidian Hatchery"])

    s = s |> activate(geralf, 0, [{:sacrifice, angel}]) |> choosing()
    assert [zombie] = tokens(s, me, :zombie)
    assert size(s, zombie.id) == {4, 4}

    s = with_counters(s, hatchery, :hatchling, 3)
    s = State.sacrifice(s, me, State.permanent(s, hatchery)) |> act!(:pass) |> choosing()
    assert length(tokens(s, me, :insect)) == 3
  end

  test "of a spell another player casts" do
    {s, me, _, _} = ready(["Pure Reflection"])
    s = play(s, me, "Serra Angel")
    assert [reflection] = tokens(s, me, :reflection)
    assert size(s, reflection.id) == {5, 5}
  end

  test "the card just discarded" do
    {s, me, them, _} = ready([], 4)
    {_, s} = give(s, them, "Serra Angel")
    n = life(s, them)
    s = play(s, me, "Hellhole Rats", [at_player(them)])
    assert life(s, them) == n - 5
  end

  test "a card for each of theirs" do
    {s, me, them, _} = ready([], 5)
    {_, s} = put_all(s, me, ["Beast of Burden"])
    s = s |> lands(me, "Swamp", 2) |> cards(them, "Forest", 7)
    n = length(for o <- s.battlefield, o.controller == me, :swamp in o.card.subtypes, do: o)
    s = play(s, me, "Mind Sludge", [at_player(them)])
    assert length(hand(s, them)) == max(7 - n, 0)
  end

  test "how many cards are looked at, and what comes after" do
    {s, me, _, [dealer, _]} = ready(["Information Dealer", "Kor Spiritdancer"])
    s = library(s, me, ["Forest", "Island", "Swamp"])
    s = s |> next_turn(me) |> act!({:activate, dealer, 0}) |> asked(:order_top)
    assert decision(s).player == me
  end

  test "X of a cost, and a target with that power or less" do
    {s, me, _, [technomancer | artifacts]} =
      ready(["Ruthless Technomancer", "Beast of Burden", "Sol Ring", "Sol Ring"])

    {bear, s} = in_graveyard(s, me, "Grizzly Bears")
    {_, s} = in_graveyard(s, me, "Serra Angel")
    s = s |> act!({:activate, technomancer, 0}) |> choosing([{:x, 2}, {:target, {:card, bear}}])
    assert mine_now(s, me, "Grizzly Bears") != nil
    assert Enum.count(artifacts, &on_battlefield?(s, &1)) == 1
  end

  test "the spell countered" do
    {s, me, _, _} = ready([], 6)
    {angel, s} = give(s, me, "Serra Angel")
    {denied, s} = give(s, me, "Access Denied")
    s = cast(s, angel)
    s = s |> act!({:cast, denied}) |> choosing()
    assert mine(s, me, "Serra Angel") == [] and length(tokens(s, me, :thopter)) == 5
  end

  test "so much for each, or sacrifice it" do
    {s, me, _, [geist, _, _]} = ready(["Fettergeist", "Grizzly Bears", "Grizzly Bears"], 1)
    s = onward(s, &(&1.turn > s.turn and &1.active == me and &1.step == :draw))
    assert on_battlefield?(s, geist)
    assert Enum.count(s.battlefield, &(&1.controller == me and &1.tapped)) == 2

    {s, me, _, [geist, _, _]} = ready(["Fettergeist", "Grizzly Bears", "Grizzly Bears"], 0)
    s = onward(s, &(&1.turn > s.turn and &1.active == me and &1.step == :draw))
    refute on_battlefield?(s, geist)
  end

  test "of the player who controls a target" do
    {s, me, them, _} = ready([], 3)
    {id, s} = put(s, them, "Serra Angel")
    s = s |> cards(them, "Forest", 5) |> play(me, "Flunk", [at_permanent(id)])
    assert size(s, id) == {2, 2}
  end

  test "yours among those destroyed" do
    {s, me, them, _} = ready(["Grizzly Bears", "Serra Angel"])
    {_, s} = put(s, them, "Serra Angel")
    n = life(s, me)
    s = play(s, me, "Kaya's Wrath")
    assert life(s, me) == n + 2
  end

  test "done this way, known to what comes later" do
    {s, me, _, [bear]} = ready(["Grizzly Bears"])
    s = library(s, me, ["Grizzly Bears", "Forest", "Serra Angel", "Forest", "Forest", "Forest"])
    s = play(s, me, "Song of Blood")

    s =
      s
      |> pass_until(at(s.turn, :declare_attackers))
      |> attack([bear])
      |> onward(&(&1.step != :declare_attackers))

    assert size(s, bear) == {4, 2}
  end

  describe "the controller of what triggered it" do
    test "a creature that enters or blocks, one that's dealt damage" do
      {s, me, them, _} = ready(["Kavu Lair", "Poisonbelly Ogre"])
      {n, k} = {life(s, me), life(s, them)}
      s = play(s, me, "Serra Angel")
      assert length(hand(s, me)) == 1 and life(s, me) == n - 1 and life(s, them) == k

      {s, me, them, [fiend]} = ready(["Bellowing Fiend"])
      {angel, s} = put(s, them, "Serra Angel")
      {n, k} = {life(s, me), life(s, them)}
      s = s |> pass_until(at(s.turn, :declare_attackers)) |> attack([fiend])

      s =
        s
        |> pass_until(&(&1.pending != nil and decision(&1).kind == :block))
        |> block([{angel, fiend}])

      s = onward(s, &(&1.step == :main2))
      assert {life(s, me), life(s, them)} == {n - 3, k - 3}
    end

    test "of a spell countered, by its power" do
      {s, me, _, _} = ready([], 6)
      {angel, s} = give(s, me, "Serra Angel")
      {backlash, s} = give(s, me, "Essence Backlash")
      n = life(s, me)
      s = s |> cast(angel) |> act!({:cast, backlash}) |> choosing()
      assert life(s, me) == n - 4
    end
  end

  test "everyone's: all creatures of a type, each of its colours" do
    {s, me, them, [_, green]} = ready(["Sliver Legion", "Grizzly Bears"])
    {theirs, s} = put(s, them, "Plated Sliver")
    assert size(s, theirs) == {2, 3}
    s = play(s, me, "Blessing of the Nephilim", [at_permanent(green)])
    assert size(s, green) == {3, 3}
  end

  test "each player's among what was destroyed" do
    {s, me, them, _} = ready(["Beast of Burden", "Sol Ring"], 4)
    {_, s} = put(s, them, "Sol Ring")
    {a, b} = {life(s, me), life(s, them)}
    s = play(s, me, "Builder's Bane", [{:x, 3}])
    assert {life(s, me), life(s, them)} == {a - 2, b - 1}
  end

  test "abilities everyone's creatures are given or lose are what may be activated" do
    {s, me, _, [bear, stalker, basal, _]} =
      ready(["Grizzly Bears", "Bighorner Rancher", "Plated Sliver", "Victual Sliver"])

    can = fn s, id -> Enum.any?(options(s), &match?({:activate, ^id, _}, &1)) end
    assert can.(s, basal) and can.(s, stalker) and not can.(s, bear)
    s = play(s, me, "Humility")
    refute can.(s, basal) or can.(s, stalker)
    assert size(s, stalker) == {1, 1}
  end

  test "\"that spell\" is the one that triggered it, not the target" do
    {s, me, them, _} = ready(["Mana Cannons"], 6)
    n = life(s, them)
    {angel, s} = give(s, me, "Serra Angel")
    {backlash, s} = give(s, me, "Essence Backlash")
    s = s |> cast(angel) |> act!({:cast, backlash}) |> choosing([at_player(them)])
    assert life(s, them) == n - 2
  end

  test "as big as its mana value" do
    {s, me, _, [ring, arrows]} = ready(["Sol Ring", "Serrated Arrows"], 4)

    for {id, n} <- [{ring, 1}, {arrows, 4}] do
      assert s |> play(me, "Karn's Touch", [at_permanent(id)]) |> size(id) == {n, n}
    end
  end

  test "for each player, one of theirs" do
    {s, me, them, [bear]} = ready(["Grizzly Bears"])
    {angel, s} = put(s, them, "Serra Angel")
    s = play(s, me, "Battle at the Helvault", [at_permanent(bear), at_permanent(angel)])
    refute on_battlefield?(s, bear) or on_battlefield?(s, angel)
    saga = mine_now(s, me, "Battle at the Helvault")
    s = play(s, me, "Rampage of the Clans")
    assert State.permanent(s, saga.id) == nil
    assert mine_now(s, me, "Grizzly Bears") != nil and mine_now(s, them, "Serra Angel") != nil
  end
end
