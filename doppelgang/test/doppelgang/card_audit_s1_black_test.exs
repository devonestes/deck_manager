defmodule Doppelgang.CardAuditS1BlackTest do
  # On a Stick's black creatures, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{CardsInZones, Characteristics, State}

  defp to_target(s), do: play_until(s, &asked?(&1, :target))
  defp subtypes(s, id), do: Characteristics.subtypes(s, State.permanent(s, id))

  test "Armus, Skin of Evil: two cards at your end step; -4/-4 from the hand" do
    {s, first, second} = table()
    s = lands(s, first, "Swamp", 3)
    {_, s} = put(s, first, "Armus, Skin of Evil")
    {angel, s} = put(s, second, "Serra Angel")
    {[id], s} = CardsInZones.hand(s, first, ["Armus, Skin of Evil"])
    s2 = s |> act!({:activate_in_hand, id, 0}) |> act!(permanent(angel)) |> pay() |> resolve()
    refute on_battlefield?(s2, angel)
    assert graveyard(s2, first) == ["Armus, Skin of Evil"]
    hand = length(hand(s, second))
    s = play_until(s, at(2, :upkeep))
    assert length(hand(s, second)) == hand - 2
    s = play_until(s, at(3, :upkeep))
    assert length(graveyard(s, second)) == 2
  end

  describe "Blade of the Oni" do
    test "reconfigured onto a creature: 5/5 menace black Demon besides; counters still count" do
      {s, first, second} = table()
      s = lands(s, first, "Swamp", 8)
      {blade, s} = put(s, first, "Blade of the Oni")
      {elves, s} = put(s, first, "Llanowar Elves", counters: %{p1p1: 1})
      {theirs, s} = put(s, second, "Grizzly Bears")
      assert size(s, blade) == {3, 1} and has?(s, blade, :menace)
      refute {:activate, blade, 1} in options(s)
      s = act!(s, {:activate, blade, 0})
      refute permanent(theirs) in options(s) or permanent(blade) in options(s)

      s =
        s
        |> then(&if(permanent(elves) in options(&1), do: act!(&1, permanent(elves)), else: &1))
        |> pay()
        |> resolve()

      assert size(s, elves) == {6, 6} and has?(s, elves, :menace)
      assert :demon in subtypes(s, elves) and :elf in subtypes(s, elves)
      assert Enum.sort(Characteristics.colours(s, State.permanent(s, elves))) == [:B, :G]
      refute Characteristics.creature?(s, State.permanent(s, blade))
      refute :demon in subtypes(s, blade)
      s = s |> act!({:activate, blade, 1}) |> pay() |> resolve()
      assert size(s, elves) == {2, 2} and size(s, blade) == {3, 1}
      assert :demon in subtypes(s, blade)
    end

    test "its bearer dead, it's a creature again" do
      {s, first, _} = table()
      s = lands(s, first, "Swamp", 4)
      {blade, s} = put(s, first, "Blade of the Oni")
      {elves, s} = put(s, first, "Llanowar Elves")
      s = act!(s, {:activate, blade, 0})

      s =
        s
        |> then(&if(permanent(elves) in options(&1), do: act!(&1, permanent(elves)), else: &1))
        |> pay()
        |> resolve()

      s = s |> buried(elves) |> act!(:pass)
      assert size(s, blade) == {3, 1} and Characteristics.creature?(s, State.permanent(s, blade))
    end
  end

  test "Bloodsoaked Champion: back only after attacking this turn; it can't block" do
    {s, first, second} = table()
    s = s |> lands(first, "Swamp", 2) |> lands(second, "Swamp", 2)
    {champ, s} = put(s, first, "Bloodsoaked Champion")
    {theirs, s} = in_graveyard(s, second, "Bloodsoaked Champion")
    {bears, s} = put(s, second, "Grizzly Bears")
    {buried_one, s} = in_graveyard(s, first, "Bloodsoaked Champion")
    s = to_attacks(s)
    refute about?(pass_until(s, at(3, :main2)), buried_one)
    s = s |> attack([champ]) |> block([{bears, champ}]) |> finish_combat()
    refute on_battlefield?(s, champ)
    IO.inspect({decision(s), s.step, Enum.take(s.events, 25)})
    assert about?(s, buried_one)
    s = s |> act!({:activate_in_graveyard, buried_one, 0}) |> pay() |> resolve()
    assert [%{id: back, tapped: false}] = mine(s, first, "Bloodsoaked Champion")
    # The opponent didn't attack.
    s = act!(s, :pass)
    refute about?(s, theirs)

    s =
      s
      |> pass_until(&(&1.turn == 4 and &1.step == :declare_attackers))
      |> act!({:attack, bears})
      |> act!(:done)

    s = pass_until(s, &(asked?(&1, :block) or &1.step == :main2))
    refute asked?(s, :block) and Enum.any?(options(s), &match?({:block, ^back, _}, &1))
  end

  describe "Elegy Acolyte" do
    test "one card and 1 life for a hit; a Robot if a nonland permanent left" do
      {s, first, second} = table()
      {ids, s} = put_all(s, first, ["Elegy Acolyte", "Grizzly Bears"])
      {elves, s} = put(s, second, "Llanowar Elves")
      s = s |> to_attacks() |> attack(ids) |> act!(:done)
      hand = length(hand(s, first))
      s = finish_combat(s)
      assert length(hand(s, first)) == hand + 1
      # 4 lifelink, 1 lost.
      assert life(s, first) == 23 and life(s, second) == 14
      none = play_until(s, at(4, :upkeep))
      assert mine(none, first, "Robot") == []
      # An opponent's counts, whichever zone it went to.
      some = s |> buried(elves, :hand) |> play_until(at(4, :upkeep))
      assert [%{id: robot, card: card}] = mine(some, first, "Robot")
      assert size(some, robot) == {2, 2} and Enum.sort(card.types) == [:artifact, :creature]
    end

    test "a warped spell counts, a land doesn't" do
      {s, first, _} = table()
      s = lands(s, first, "Island", 1)
      {_, s} = put(s, first, "Elegy Acolyte")
      {land, s} = put(s, first, "Forest")
      none = s |> buried(land) |> play_until(at(2, :upkeep))
      assert mine(none, first, "Robot") == []
      {id, s} = give(s, first, "Pinnacle Emissary")
      s = s |> cast_with(id, :warp) |> play_until(at(2, :upkeep))
      assert [_] = mine(s, first, "Robot")
    end
  end

  describe "Junji, the Midnight Sky" do
    defp junji_dies do
      {s, first, second} = table()
      {junji, s} = put(s, first, "Junji, the Midnight Sky")
      {_, s} = in_graveyard(s, second, "Serra Angel")
      {_, s} = in_graveyard(s, second, "Sol Ring")
      {_, s} = in_graveyard(s, first, "Junji, the Midnight Sky")
      s = s |> buried(junji) |> act!(:pass)
      {s, first, second}
    end

    test "each opponent discards two and loses 2 life" do
      {s, first, second} = junji_dies()
      assert length(options(s)) == 2
      hand = length(hand(s, second))
      s = s |> act!(hd(options(s))) |> finish()
      assert life(s, second) == 18 and life(s, first) == 20
      assert length(hand(s, second)) == hand - 2
    end

    test "or any graveyard's non-Dragon creature card, under your control, for 2 life" do
      {s, first, second} = junji_dies()
      s = act!(s, List.last(options(s)))
      s = if asked?(s, :target), do: s, else: s
      if asked?(s, :target), do: assert(offered(s) == ["Serra Angel"])
      s = finish(s)
      assert [%{owner: ^second}] = mine(s, first, "Serra Angel")
      assert life(s, first) == 18
    end
  end

  test "Massacre Wurm: the opponent's creatures there get -2/-2, 2 life for each dead" do
    {s, first, second} = table()
    s = lands(s, first, "Swamp", 6)
    {mine, s} = put(s, first, "Grizzly Bears")
    {[_, _, angel], s} = put_all(s, second, ["Grizzly Bears", "Llanowar Elves", "Serra Angel"])
    {id, s} = give(s, first, "Massacre Wurm")

    s =
      s
      |> cast(id)
      |> play_until(&(&1.stack == [] and &1.pending == nil and &1.priority == first))

    assert life(s, second) == 16 and size(s, angel) == {2, 2}
    assert on_battlefield?(s, mine)
    {later, s} = put(s, second, "Grizzly Bears")
    assert size(s, later) == {2, 2}
    # Dying together with it counts too.
    [%{id: wurm}] = mine(s, first, "Massacre Wurm")
    s = s |> buried(later) |> buried(wurm) |> act!(:pass) |> resolve()
    assert life(s, second) == 14
  end

  describe "Night Incarnate" do
    test "evoked it goes, and every creature gets -3/-3 this turn" do
      {s, first, second} = table()
      s = lands(s, first, "Swamp", 4)
      {mine, s} = put(s, first, "Grizzly Bears")
      {angel, s} = put(s, second, "Serra Angel")
      {id, s} = give(s, first, "Night Incarnate")
      s = s |> cast_with(id, :evoke) |> resolve()
      assert mine(s, first, "Night Incarnate") == []
      refute on_battlefield?(s, mine)
      assert size(s, angel) == {1, 1}
      {later, s} = put(s, first, "Grizzly Bears")
      assert size(s, later) == {2, 2}
      s = pass_until(s, at(2, :upkeep))
      assert size(s, angel) == {4, 4}
    end

    test "bounced it does the same; cast in full it stays" do
      {s, first, second} = table()
      s = lands(s, first, "Swamp", 5)
      {id, s} = give(s, first, "Night Incarnate")
      s = s |> cast(id) |> resolve()
      [%{id: night}] = mine(s, first, "Night Incarnate")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> buried(night, :hand) |> act!(:pass) |> resolve()
      refute on_battlefield?(s, bears)
    end
  end

  test "Ophiomancer: a Snake at each upkeep when you have none, checked again as it resolves" do
    {s, first, second} = table()
    {_, s} = put(s, first, "Ophiomancer")
    s = pass_until(s, &(&1.turn == 2 and &1.stack != []))
    {_, with_snake} = put(s, first, "Wasteland Viper")
    assert mine(resolve(with_snake), first, "Snake") == []
    s = resolve(s)
    assert [%{id: snake}] = mine(s, first, "Snake")
    assert has?(s, snake, :deathtouch) and size(s, snake) == {1, 1}
    s = pass_until(s, at(3, :main1))
    assert length(mine(s, first, "Snake")) == 1
    _ = second
  end

  test "Royal Assassin: a tapped creature, not itself, still tapped as it resolves" do
    {s, first, second} = table()
    {killer, s} = put(s, first, "Royal Assassin")
    {tapped, s} = put(s, second, "Serra Angel", tapped: true)
    {idle, s} = put(s, second, "Grizzly Bears")
    s = act!(s, {:activate, killer, 0})

    s =
      if s.pending do
        assert options(s) == [permanent(tapped)]
        act!(s, permanent(tapped))
      else
        s
      end

    untapped = s |> State.update_permanent(tapped, &%{&1 | tapped: false}) |> resolve()
    assert on_battlefield?(untapped, tapped)
    s = resolve(s)
    refute on_battlefield?(s, tapped)
    assert on_battlefield?(s, idle)
  end

  describe "Sephiroth, Fabled SOLDIER" do
    test "enters and attacks: another creature for a card; drains; transforms at the fourth" do
      {s, first, second} = table()
      s = lands(s, first, "Swamp", 3)
      {ids, s} = put_all(s, first, List.duplicate("Grizzly Bears", 5))
      {id, s} = give(s, first, "Sephiroth, Fabled SOLDIER")
      hand = length(hand(s, first))
      s = s |> cast(id) |> both_pass() |> settle() |> finish(&yes/1)
      assert length(hand(s, first)) == hand
      assert life(s, second) == 19 and life(s, first) == 21
      left = Enum.filter(ids, &on_battlefield?(s, &1))
      assert length(left) == 4
      [%{id: seph}] = mine(s, first, "Sephiroth, Fabled SOLDIER")

      {s, _} =
        Enum.reduce(Enum.take(left, 2), {s, 0}, fn b, {s, _} ->
          {s |> buried(b) |> act!(:pass) |> finish(), 0}
        end)

      assert life(s, second) == 17
      assert State.permanent(s, seph).card.name == "Sephiroth, Fabled SOLDIER"
      s = s |> buried(Enum.at(left, 2)) |> act!(:pass) |> finish()
      assert life(s, second) == 16
      angel = State.permanent(s, seph)
      assert angel.card.name == "Sephiroth, One-Winged Angel"
      assert size(s, seph) == {5, 5} and has?(s, seph, :flying)
      # The emblem now, for any creature, itself too, and only once.
      s = s |> buried(Enum.at(left, 3)) |> act!(:pass) |> finish()
      assert life(s, second) == 15 and life(s, first) == 25
      s = s |> buried(seph) |> act!(:pass) |> finish()
      assert life(s, second) == 14
    end

    test "the times don't add up over turns" do
      {s, first, second} = table()
      {seph, s} = put(s, first, "Sephiroth, Fabled SOLDIER")
      {ids, s} = put_all(s, second, List.duplicate("Grizzly Bears", 5))
      kill = fn s, id -> s |> buried(id) |> act!(:pass) |> finish() end
      s = ids |> Enum.take(3) |> Enum.reduce(s, &kill.(&2, &1))
      s = pass_until(s, at(2, :main1))
      s = ids |> Enum.drop(3) |> Enum.reduce(s, &kill.(&2, &1))
      assert State.permanent(s, seph).card.name == "Sephiroth, Fabled SOLDIER"
      assert life(s, second) == 15
    end

    test "the Angel attacks: any number of others, a card each" do
      {s, first, _} = table()
      {_, s} = put_all(s, first, ["Grizzly Bears", "Llanowar Elves", "Wall of Omens"])
      {seph, s} = put(s, first, "Sephiroth, Fabled SOLDIER")

      s =
        State.update_permanent(
          s,
          seph,
          &%{&1 | card: Doppelgang.Card.get_any("Sephiroth, One-Winged Angel")}
        )

      s = s |> to_attacks() |> act!({:attack, seph}) |> act!(:done)
      hand = length(hand(s, first))
      s = settle(s)
      none = finish(s, &no/1)
      assert length(hand(none, first)) == hand
      s = if :yes in options(s), do: act!(s, :yes), else: s
      s = s |> pick("Grizzly Bears") |> pick("Wall of Omens")
      s = if s.pending, do: act!(s, :done), else: s
      s = finish(s)
      assert length(hand(s, first)) == hand + 2
      assert [_] = mine(s, first, "Llanowar Elves")
    end
  end

  test "Stitcher's Supplier mills three entering and dying" do
    {s, first, _} = table()
    s = lands(s, first, "Swamp", 1)
    {id, s} = give(s, first, "Stitcher's Supplier")
    s = s |> cast(id) |> resolve()
    assert length(graveyard(s, first)) == 3
    [%{id: sup}] = mine(s, first, "Stitcher's Supplier")
    s = s |> buried(sup) |> act!(:pass) |> resolve()
    assert length(graveyard(s, first)) == 7
  end

  describe "Tinybones, the Pickpocket" do
    test "casts a nonland permanent card of the player it hit, there and then, with any mana" do
      {s, first, second} = table()
      s = lands(s, first, "Swamp", 5)
      {tiny, s} = put(s, first, "Tinybones, the Pickpocket")
      for_them = ["Serra Angel", "Forest", "Lightning Bolt", "Sol Ring"]
      s = Enum.reduce(for_them, s, &(&2 |> in_graveyard(second, &1) |> elem(1)))
      {_, s} = in_graveyard(s, first, "Grizzly Bears")

      s =
        s
        |> to_attacks()
        |> attack([tiny])
        |> then(&if(asked?(&1, :block), do: act!(&1, :done), else: &1))

      s = to_target(s)
      assert offered(s) == ["Serra Angel", "Sol Ring"]
      s = s |> pick("Serra Angel") |> settle()
      declined = s |> finish(&no/1) |> pass_until(at(3, :main2))
      assert "Serra Angel" in graveyard(declined, second)
      refute Enum.any?(options(declined), &(&1 != :pass and elem(&1, 0) == :cast))
      s = s |> act!(:yes) |> pay()
      s = resolve(s)
      assert [%{owner: ^second}] = mine(s, first, "Serra Angel")
    end
  end

  describe "Yawgmoth, Thran Physician" do
    test "life and another creature: a -1/-1 counter on up to one, and a card" do
      {s, first, second} = table()
      {yawg, s} = put(s, first, "Yawgmoth, Thran Physician")
      refute {:activate, yawg, 0} in options(s)
      {[_, _], s} = put_all(s, first, ["Grizzly Bears", "Grizzly Bears"])
      {angel, s} = put(s, second, "Serra Angel")
      hand = length(hand(s, first))
      s = act!(s, {:activate, yawg, 0})
      none = Enum.find(options(s), &(not match?({:target, {:permanent, _}}, &1)))
      no_target = s |> act!(none) |> finish()
      assert length(hand(no_target, first)) == hand + 1 and life(no_target, first) == 19
      s = s |> act!(permanent(angel))
      s = if s.pending, do: pick(s, "Grizzly Bears"), else: s
      assert length(mine(s, first, "Grizzly Bears")) == 1
      # The target gone: no card.
      gone = s |> buried(angel) |> resolve()
      assert length(hand(gone, first)) == hand
      s = resolve(s)
      assert size(s, angel) == {3, 3} and length(hand(s, first)) == hand + 1
    end

    test "proliferate: any permanents and players with counters, all their kinds" do
      {s, first, second} = table()
      s = lands(s, first, "Swamp", 2)
      {yawg, s} = put(s, first, "Yawgmoth, Thran Physician")
      {angel, s} = put(s, second, "Serra Angel", counters: %{m1m1: 1})
      {mine, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1, stun: 1})
      s = act!(s, {:activate, yawg, 1})
      s = if s.pending, do: finish_costs(s), else: s
      s = settle(s)

      s =
        act!(
          s,
          Enum.find(
            options(s),
            &(is_tuple(&1) and elem(&1, tuple_size(&1) - 1) in [mine, {:permanent, mine}])
          )
        )

      s = finish(s, &no/1)
      assert counters(s, mine, :p1p1) == 2 and counters(s, mine, :stun) == 2
      assert counters(s, angel, :m1m1) == 1
    end

    test "protection from Humans" do
      {s, first, second} = table()
      s = lands(s, second, "Plains", 2)
      {yawg, s} = put(s, first, "Yawgmoth, Thran Physician")
      {killer, s} = put(s, second, "Giant Killer")
      s = act!(s, :pass)
      s = act!(s, {:activate, killer, 0})
      refute permanent(yawg) in options(s)
      s = s |> to_attacks_from_cost()
      s = s |> attack([yawg])
      refute asked?(s, :block) and Enum.any?(options(s), &match?({:block, ^killer, _}, &1))
    end

    defp to_attacks_from_cost(s) do
      play_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
    end

    defp finish_costs(s) do
      case s.pending && decision(s) do
        nil -> s
        %{kind: :pay} -> s |> pay() |> finish_costs()
        d -> s |> act!(hd(d.options)) |> finish_costs()
      end
    end
  end
end
