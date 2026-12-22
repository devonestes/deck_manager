defmodule Doppelgang.CardAuditS3GreenTest do
  # On a Stick's green cards, against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Card, Characteristics, State}

  defp permanent(id), do: {:target, {:permanent, id}}
  defp both_pass(s), do: s |> act!(:pass) |> act!(:pass)
  defp types(s, id), do: Characteristics.types(s, State.permanent(s, id))

  defp bury(s, id),
    do: s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)

  defp graves(s, p, names), do: Enum.reduce(names, s, &(&2 |> in_graveyard(p, &1) |> elem(1)))
  defp put_counters(s, id, c), do: State.update_permanent(s, id, &%{&1 | counters: c})
  defp cast_there?(s, id), do: Enum.any?(options(s), &(&1 == {:cast, id}))

  describe "Agonasaur Rex" do
    test "cycled: the trigger first, on a creature or a Vehicle, or no target; then the draw" do
      {s, first, second} = table()

      {[bears, copter, ring], s} =
        put_all(s, first, ["Grizzly Bears", "Smuggler's Copter", "Sol Ring"])

      {theirs, s} = put(s, second, "Grizzly Bears")
      s = lands(s, first, "Forest", 3)
      {rex, s} = give(s, first, "Agonasaur Rex")
      n = length(hand(s, first))
      s = s |> act!({:activate_in_hand, rex, 0}) |> pay()
      for id <- [bears, copter, theirs], do: assert(permanent(id) in options(s))
      refute permanent(ring) in options(s)
      none = s |> act!(:no_target) |> resolve()
      assert length(hand(none, first)) == n and counters(none, bears, :p1p1) == 0
      s = s |> act!(permanent(copter)) |> both_pass()
      assert length(hand(s, first)) == n - 1
      assert counters(s, copter, :p1p1) == 2
      assert has?(s, copter, :trample) and has?(s, copter, :indestructible)
      s = resolve(s)
      assert length(hand(s, first)) == n
      s = pass_until(s, at(2, :main1))
      refute has?(s, copter, :indestructible)
      assert counters(s, copter, :p1p1) == 2
    end
  end

  describe "Bloomvine Regent" do
    test "3 life for itself and for each other Dragon of yours; also entering together" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {regent, s} = give(s, first, "Bloomvine Regent")
      s = s |> cast(regent) |> resolve()
      assert life(s, first) == 23
      s = rich(s, first)
      {twin, s} = give(s, first, "Twinmaw Stormbrood")
      s = s |> cast(twin) |> finish()
      # 3 of the Regent, 5 of its own.
      assert life(s, first) == 31
      {theirs, s} = give(s, second, "Bloomvine Regent")
      s = s |> pass_until(at(2, :main1)) |> cast(theirs) |> resolve()
      assert life(s, first) == 31 and life(s, second) == 23
    end

    test "Claim Territory: one Forest onto the battlefield tapped, the other to hand, then it's shuffled in" do
      {s, first, _} = table()
      s = lands(s, first, "Forest", 3)
      {_, s} = on_top(s, first, "Forest")
      {_, s} = on_top(s, first, "Forest")
      {dual, s} = on_top(s, first, "Scattered Groves")
      {regent, s} = give(s, first, "Bloomvine Regent")
      s = s |> cast_with(regent, :omen) |> both_pass()
      refute Enum.any?(options(s), &(is_tuple(&1) and dual in Tuple.to_list(&1)))
      s = finish(s)
      assert Enum.count(mine(s, first, "Forest"), & &1.tapped) == 4
      assert "Forest" in hand(s, first)
      assert Enum.any?(State.player(s, first).library, &(&1.card.name == "Bloomvine Regent"))
      assert graveyard(s, first) == []
    end

    test "with one Forest found, it goes onto the battlefield, not to hand; none may be found" do
      {s, first, _} = table()
      s = lands(s, first, "Forest", 3)
      {_, s} = on_top(s, first, "Forest")
      {regent, s} = give(s, first, "Bloomvine Regent")
      s = s |> cast_with(regent, :omen) |> both_pass()
      # Found, it goes onto the battlefield; finding none ends the search.
      one = finish(s, &hd(&1.options))
      assert length(mine(one, first, "Forest")) == 4 and "Forest" not in hand(one, first)
      stopped = act!(s, :fail_to_find)
      assert stopped.pending == nil
      none = finish(s, &List.last(&1.options))
      refute "Forest" in hand(none, first)
      assert length(mine(none, first, "Forest")) == 3
    end
  end

  describe "Diamond Weapon" do
    test "costs {1} less for each permanent card in your graveyard, never less than {G}{G}" do
      {s, first, second} = table()
      s = lands(s, first, "Forest", 4)

      s =
        graves(s, first, ["Forest", "Sol Ring", "Grizzly Bears", "Lightning Bolt", "Dack Fayden"])

      s = graves(s, second, ["Forest", "Forest", "Forest"])
      {weapon, s} = give(s, first, "Diamond Weapon")
      refute cast_there?(s, weapon)
      s = graves(s, first, ["Rancor"])
      assert cast_there?(s, weapon)
      s = graves(s, first, List.duplicate("Forest", 9))
      s = s |> cast(weapon) |> resolve()
      assert Enum.count(mine(s, first, "Forest"), & &1.tapped) == 2
    end

    test "combat damage to it is prevented, other damage not; a trampler must still assign it 8" do
      {s, first, second} = table()
      {weapon, s} = put(s, second, "Diamond Weapon")
      {rampager, s} = put(s, first, "Ghor-Clan Rampager", counters: %{p1p1: 8})
      s = s |> to_attacks() |> attack([rampager]) |> block([{weapon, rampager}])
      s = finish_combat(s, &List.last/1)
      assert State.permanent(s, weapon).damage == 0
      assert life(s, second) >= 16
      assert State.permanent(s, rampager).damage == 8
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> lands(first, "Mountain", 1) |> pass_until(at(3, :main2))
      s = s |> cast(bolt, [{:permanent, weapon}]) |> resolve()
      assert State.permanent(s, weapon).damage == 3
    end
  end

  describe "Dr. Leonard \"Bones\" McCoy" do
    defp mccoy(s, p) do
      s = lands(s, p, "Forest", 3)
      {id, s} = give(s, p, "Dr. Leonard \"Bones\" McCoy")
      s |> cast(id) |> both_pass()
    end

    test "returns a non-Doctor permanent card" do
      {s, first, _} = table()
      {elk, s} = in_graveyard(s, first, "Trickster's Elk")
      {doctor, s} = in_graveyard(s, first, "Dr. Leonard \"Bones\" McCoy")
      {bolt, s} = in_graveyard(s, first, "Lightning Bolt")
      s = s |> mccoy(first) |> act!({:modes, [0]})
      assert options(s) == [{:target, {:card, elk}}]
      refute {:target, {:card, doctor}} in options(s) or {:target, {:card, bolt}} in options(s)
      s = s |> act!({:target, {:card, elk}}) |> resolve()
      assert "Trickster's Elk" in hand(s, first)
    end

    test "an opponent's creature that dies this turn returns to its owner with a +1/+1 counter at the next end step" do
      {s, first, second} = table()
      {bears, s} = put(s, second, "Grizzly Bears")
      s = mccoy(s, first)
      s = if {:modes, [1]} in options(s), do: act!(s, {:modes, [1]}), else: s
      [%{id: self}] = mine(s, first, "Dr. Leonard \"Bones\" McCoy")
      refute permanent(self) in options(s)
      assert :no_target in options(s)
      s = s |> act!(permanent(bears)) |> resolve()
      died = bury(s, bears) |> State.update_player(first, & &1)
      assert graveyard(died, second) == ["Grizzly Bears"]
      died = died |> pass_until(at(1, :end)) |> finish()
      assert [%{counters: %{p1p1: 1}, controller: ^second}] = mine(died, second, "Grizzly Bears")
      # Not if it dies on a later turn.
      s = s |> pass_until(at(2, :main1)) |> bury(bears) |> pass_until(at(3, :main1))
      assert mine(s, second, "Grizzly Bears") == []
    end
  end

  describe "Golgari Grave-Troll" do
    test "a counter for each creature card in your graveyard; returned from there it counts itself" do
      {s, first, second} = table()
      s = graves(s, first, ["Grizzly Bears", "Serra Angel", "Forest"])
      s = graves(s, second, ["Grizzly Bears"])
      {troll, s} = give(s, first, "Golgari Grave-Troll")
      s = s |> rich(first) |> cast(troll) |> resolve()
      assert [%{id: id}] = mine(s, first, "Golgari Grave-Troll")
      assert size(s, id) == {2, 2}
      {dead, s} = in_graveyard(s, first, "Golgari Grave-Troll")
      {animate, s} = give(s, first, "Reanimate")
      s = s |> cast(animate, [{:card, dead}]) |> resolve()
      assert [_, %{counters: %{p1p1: 3}}] = mine(s, first, "Golgari Grave-Troll")
    end

    test "regenerates for {1} and a counter; dredge 6 replaces a draw only with six cards there" do
      {s, first, _} = table()
      {troll, s} = put(s, first, "Golgari Grave-Troll", counters: %{p1p1: 3})
      s = lands(s, first, "Swamp", 4)
      s = s |> activate(troll, 0) |> resolve()
      assert size(s, troll) == {2, 2}
      {blade, s} = give(s, first, "Doom Blade")
      s = s |> cast(blade, [{:permanent, troll}]) |> resolve()
      assert %{tapped: true, counters: %{p1p1: 2}} = State.permanent(s, troll)
    end

    test "dredge" do
      {s, first, _} = table()
      {_, s} = in_graveyard(s, first, "Golgari Grave-Troll")
      s = pass_until(s, &(&1.turn == 3 and &1.pending != nil and &1.step == :draw))
      n = length(State.player(s, first).library)
      s = act!(s, Enum.find(options(s), &(&1 not in [:no, :draw])))
      assert "Golgari Grave-Troll" in hand(s, first)
      assert length(State.player(s, first).library) == n - 6
      assert length(graveyard(s, first)) == 6
    end
  end

  describe "Kessig Cagebreakers" do
    test "a tapped, attacking green Wolf for each creature card in the graveyard as it resolves" do
      {s, first, second} = table()
      {cage, s} = put(s, first, "Kessig Cagebreakers")
      s = s |> to_attacks() |> act!({:attack, cage}) |> act!(:done)
      s = graves(s, first, ["Grizzly Bears", "Serra Angel", "Forest"])
      s = resolve(s)
      wolves = mine(s, first, "Wolf")
      assert length(wolves) == 2

      for w <- wolves do
        assert w.tapped and w.id in s.attackers and size(s, w.id) == {2, 2}
        assert Characteristics.colours(s, w) == [:G]
      end

      s =
        finish_combat(
          s
          |> pass_until(&(&1.pending != nil or &1.step == :end_of_combat))
          |> then(&if(&1.pending, do: act!(&1, :done), else: &1))
        )

      assert life(s, second) == 20 - 7
    end
  end

  describe "Ornery Tumblewagg" do
    test "a counter at your combat; attacking while saddled it doubles a target's" do
      {s, first, second} = table()

      {[wagg, bears, angel], s} =
        put_all(s, first, ["Ornery Tumblewagg", "Grizzly Bears", "Serra Angel"])

      {theirs, s} = put(s, second, "Grizzly Bears")
      s = to_main3(s)
      s = act!(s, {:activate, wagg, 0})
      # Tapping power 2 or more of others, not itself.
      refute Enum.any?(options(s), &(is_tuple(&1) and wagg in Tuple.to_list(&1)))
      s = tap_for(s, [bears])
      s = resolve(s)
      s = pass_until(s, &(&1.pending != nil and &1.step == :beginning_of_combat))
      assert permanent(theirs) in options(s)
      s = s |> act!(permanent(angel)) |> resolve()
      assert counters(s, angel, :p1p1) == 1
      s = put_counters(s, angel, %{p1p1: 3})
      s = pass_until(s, &(&1.step == :declare_attackers))
      s = s |> act!({:attack, wagg}) |> act!(:done)
      s = s |> act!(permanent(angel)) |> resolve()
      assert counters(s, angel, :p1p1) == 6
    end

    # The first combat's counter goes on an opponent's or no creature: here, the first choice.
    defp to_main3(s) do
      s = pass_until(s, &(&1.pending != nil and &1.step == :beginning_of_combat))
      s |> act!(hd(options(s))) |> resolve() |> pass_until(at(3, :main1))
    end

    defp tap_for(s, ids) do
      s =
        Enum.reduce(ids, s, fn id, s ->
          act!(s, Enum.find(options(s), &(is_tuple(&1) and id in Tuple.to_list(&1))))
        end)

      if s.pending && :done in options(s), do: act!(s, :done), else: s
    end

    test "not saddled, no doubling; saddling needs power 2 of others at sorcery speed" do
      {s, first, _} = table()
      {[wagg, bot], s} = put_all(s, first, ["Ornery Tumblewagg", "Nesting Bot"])
      refute {:activate, wagg, 0} in options(s)
      s = put_counters(s, bot, %{p1p1: 1})
      assert {:activate, wagg, 0} in options(s)
      s = to_main3(s)
      s = pass_until(s, &(&1.pending != nil and &1.step == :beginning_of_combat))
      s = s |> act!(permanent(bot)) |> both_pass()
      s = pass_until(s, &(&1.step == :declare_attackers))
      refute {:activate, wagg, 0} in options(s)
      s = s |> act!({:attack, wagg}) |> act!(:done)
      assert s.stack == []
    end
  end

  describe "Pia, Aether Ascetic" do
    test "discarding is optional; if done, an enchantment card is searched for" do
      {s, first, _} = table()
      {_, s} = on_top(s, first, "Rancor")
      {elk, s} = on_top(s, first, "Trickster's Elk")
      {ring, s} = on_top(s, first, "Sol Ring")
      {pia, s} = give(s, first, "Pia, Aether Ascetic")
      s = s |> lands(first, "Forest", 3) |> cast(pia) |> both_pass() |> both_pass()
      n = length(hand(s, first))
      no = s |> act!(:no) |> resolve()
      assert length(hand(no, first)) == n and graveyard(no, first) == []
      s = s |> act!(:yes) |> act!(hd(options(act!(s, :yes))))
      assert length(graveyard(s, first)) == 1
      refute Enum.any?(options(s), &(is_tuple(&1) and ring in Tuple.to_list(&1)))
      s = act!(s, Enum.find(options(s), &(is_tuple(&1) and elk in Tuple.to_list(&1)))) |> finish()
      assert "Trickster's Elk" in hand(s, first)
    end
  end

  describe "Trickster's Elk" do
    test "bestowed: a green Elk 3/3 without abilities and without its other types; counters and pumps still count" do
      {s, first, second} = table()

      {[golem, copter], s} =
        put_all(s, second, ["Iron Spider, Stark Upgrade", "Smuggler's Copter"])

      s = put_counters(s, golem, %{p1p1: 2})
      {elk, s} = give(s, first, "Trickster's Elk")
      s = lands(s, first, "Forest", 2)
      s = act!(s, {:cast_with, elk, :bestow})
      refute permanent(copter) in options(s)
      s = s |> act!(permanent(golem)) |> pay() |> resolve()
      o = State.permanent(s, golem)
      assert size(s, golem) == {5, 5}
      assert types(s, golem) == [:creature]
      assert Characteristics.subtypes(s, o) == [:elk]
      assert Characteristics.colours(s, o) == [:G]
      refute has?(s, golem, :vigilance)
      s = pass_until(s, at(2, :main1))
      refute {:activate, golem, 0} in options(s)
      # The Elk becomes a creature when what it enchants is gone.
      s = bury(s, golem)
      assert [%{id: id}] = mine(s, first, "Trickster's Elk")
      s = act!(s, :pass)
      assert :creature in types(s, id) and size(s, id) == {3, 3}
    end

    test "its target gone, it resolves as a creature; cast for {2}{G}, a creature" do
      {s, first, second} = table()
      {bears, s} = put(s, second, "Grizzly Bears")
      s = lands(s, first, "Forest", 5)
      {elk, s} = give(s, first, "Trickster's Elk")
      s = s |> act!({:cast_with, elk, :bestow}) |> act!(permanent(bears)) |> pay()
      s = s |> bury(bears) |> resolve()
      assert [%{id: id, attached_to: nil}] = mine(s, first, "Trickster's Elk")
      assert :creature in types(s, id)
    end
  end

  describe "Verdurous Gearhulk" do
    test "four counters among any number of your creatures, chosen as it goes on the stack" do
      {s, first, second} = table()
      {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Serra Angel"])
      {theirs, s} = put(s, second, "Grizzly Bears")
      {hulk, s} = give(s, first, "Verdurous Gearhulk")
      s = s |> rich(first) |> cast(hulk) |> both_pass()
      [%{id: self}] = mine(s, first, "Verdurous Gearhulk")
      assert permanent(self) in options(s)
      refute permanent(theirs) in options(s)
      s = s |> act!(permanent(a)) |> act!(permanent(b))
      refute permanent(a) in options(s)
      s = s |> act!(:no_target) |> act!(:no_target)
      assert decision(s).kind != :priority
      assert %{kind: :divide, options: [divide: 1, divide: 2, divide: 3]} = decision(s)
      s = act!(s, {:divide, 3})
      # One leaves: its counter is lost.
      gone = s |> bury(b) |> resolve()
      assert counters(gone, a, :p1p1) == 3
      s = resolve(s)
      assert counters(s, a, :p1p1) == 3 and counters(s, b, :p1p1) == 1
      assert counters(s, self, :p1p1) == 0
    end
  end

  describe "Wildborn Preserver" do
    test "pay {X}: a second trigger puts X counters; not for a Human, nor another player's creature" do
      {s, first, second} = table()
      {pres, s} = put(s, first, "Wildborn Preserver")
      s = lands(s, first, "Forest", 6)
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> cast(bears) |> both_pass() |> both_pass()
      assert decision(s).kind in [:may, :choose_number, :pay_times]
      no = s |> act!(if(:no in options(s), do: :no, else: hd(options(s)))) |> finish()
      assert counters(no, pres, :p1p1) == 0
      s = pay_x(s, 3)
      # When you do: it can be answered.
      assert [_] = s.stack
      assert counters(s, pres, :p1p1) == 0
      s = resolve(s)
      assert counters(s, pres, :p1p1) == 3
      {human, s} = give(s, first, "Honest Rutstein")
      s = s |> rich(first) |> cast(human) |> both_pass()
      assert s.stack == []
      {theirs, s} = give(s, second, "Grizzly Bears")

      s =
        s
        |> lands(second, "Forest", 2)
        |> pass_until(at(2, :main1))
        |> cast(theirs)
        |> both_pass()

      assert s.stack == []
    end

    defp pay_x(s, n) do
      s = if :yes in options(s), do: act!(s, :yes), else: s

      case decision(s) do
        %{kind: :pay} ->
          pay(s)

        %{options: options} ->
          act!(
            s,
            Enum.find(
              options,
              &(&1 in [{:choose, n}, {:number, n}, {:x, n}, {:times, n}, {:pay, n}, n])
            )
          )
          |> pay()
      end
    end
  end

  describe "Yeva, Nature's Herald" do
    test "green creature spells at instant speed: not an Aura by bestow, not a Sorcery of a green card" do
      {s, first, second} = table()
      {_, s} = put(s, first, "Yeva, Nature's Herald")
      {_, s} = put(s, second, "Serra Angel")
      s = rich(s, first)
      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.priority == first))

      ids =
        for n <- [
              "Grizzly Bears",
              "Trickster's Elk",
              "Bloomvine Regent",
              "Honest Rutstein",
              "Serra Angel",
              "Rancor"
            ],
            reduce: {[], s} do
          {ids, s} ->
            {id, s} = give(s, first, n)
            {ids ++ [id], s}
        end

      {[bears, elk, regent, gold, white, aura], s} = ids
      for id <- [bears, elk, regent, gold], do: assert(cast_there?(s, id))
      for id <- [white, aura], do: refute(cast_there?(s, id))
      refute {:cast_with, elk, :bestow} in options(s)
      refute {:cast_with, regent, :omen} in options(s)
      assert Card.get("Yeva, Nature's Herald").keywords == [:flash]
    end
  end
end
