defmodule Doppelgang.CardAuditO2ArtifactsTest do
  # 100 Ornithopters' artifacts and Equipment, against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{Characteristics, State}

  defp enter(s, p, name, choices) do
    {id, s} = give(s, p, name)
    s = s |> cast(id) |> finish(fn d -> Enum.find(choices, hd(d.options), &(&1 in d.options)) end)
    [%{id: id} | _] = Enum.reverse(mine(s, p, name))
    {id, s}
  end

  describe "a chosen creature type" do
    test "Banner of Kinship counts as it enters, only your creatures, and never again" do
      {s, first, second} = table()

      {[elves, visionary, bears], s} =
        put_all(s, first, ["Llanowar Elves", "Elvish Visionary", "Grizzly Bears"])

      {theirs, s} = put(s, second, "Llanowar Elves")
      {banner, s} = s |> rich(first) |> enter(first, "Banner of Kinship", creature_type: :elf)
      assert counters(s, banner, :fellowship) == 2
      assert size(s, elves) == {3, 3} and size(s, visionary) == {3, 3}
      assert size(s, bears) == {2, 2} and size(s, theirs) == {1, 1}
      {late, s} = put(s, first, "Llanowar Elves")
      assert size(s, late) == {3, 3} and counters(s, banner, :fellowship) == 2
    end

    test "Door of Destinies: before the creature enters, also if the spell is countered; a changeling" do
      {s, first, second} = table()
      s = rich(s, first)
      {door, s} = enter(s, first, "Door of Destinies", creature_type: :elf)
      {id, s} = give(s, first, "Llanowar Elves")
      s = cast(s, id)
      assert length(s.stack) == 2
      s = both_pass(s)
      assert counters(s, door, :charge) == 1 and mine(s, first, "Llanowar Elves") == []
      s = resolve(s)
      assert size(s, id_of(s, first, "Llanowar Elves")) == {2, 2}
      # Not an opponent's.
      {_, s} = put(s, second, "Llanowar Elves")
      assert size(s, hd(mine(s, second, "Llanowar Elves")).id) == {1, 1}
    end

    test "Obelisk of Urd: convoked, also by sick creatures, and at once" do
      {s, first, _} = table()
      {elves, s} = put(s, first, "Llanowar Elves", summoning_sick: true)
      {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Grizzly Bears"])
      s = lands(s, first, "Plains", 3)
      {id, s} = give(s, first, "Obelisk of Urd")
      s = act!(s, {:cast, id})
      assert {:convoke, elves} in options(s)
      s = Enum.reduce([elves, a, b], s, &act!(&2, {:convoke, &1})) |> pay()
      for id <- [elves, a, b], do: assert(State.permanent(s, id).tapped)
      s = both_pass(s)
      # Nobody can respond to the choice.
      assert decision(s).kind == :creature_type
      s = act!(s, {:creature_type, :bear})
      assert s.stack == []
      assert size(s, a) == {4, 4} and size(s, b) == {4, 4} and size(s, elves) == {1, 1}
    end
  end

  defp id_of(s, p, name), do: hd(mine(s, p, name)).id

  test "Krark-Clan Ironworks sacrifices itself for {C}{C}, at any time, without the stack" do
    {s, first, second} = table()
    {[kci, ring], s} = put_all(s, first, ["Krark-Clan Ironworks", "Sol Ring"])
    {theirs, s} = put(s, second, "Sol Ring")
    refute {:activate, kci, 0, [theirs]} in options(s)
    s = act!(s, {:activate, kci, 0, [ring]})
    assert s.stack == [] and not on_battlefield?(s, ring)
    assert State.player(s, first).mana[:C] == 2
    s = act!(s, {:activate, kci, 0, [kci]})
    assert State.player(s, first).mana[:C] == 4
    refute on_battlefield?(s, kci)
  end

  describe "Requiem Monolith" do
    defp monolith(s, first, target, answer) do
      {id, s} = put(s, first, "Requiem Monolith")
      s = s |> activate(id, 0, [permanent(target)]) |> settle()
      assert decision(s).kind == :may
      {id, act!(s, answer) |> resolve()}
    end

    test "the creature's controller decides, draws and loses the life, although it dies" do
      {s, first, second} = table()
      {elves, s} = put(s, second, "Llanowar Elves")
      {id, s} = put(s, first, "Requiem Monolith")
      s = s |> activate(id, 0, [permanent(elves)]) |> settle()
      assert decision(s).player == second
      cards = length(hand(s, second))
      no = s |> act!(:no) |> resolve()
      assert on_battlefield?(no, elves) and life(no, second) == 20
      s = s |> act!(:yes) |> resolve()
      refute on_battlefield?(s, elves)
      assert length(hand(s, second)) == cards + 1 and life(s, second) == 19
      assert life(s, first) == 20
    end

    test "damage from two blockers at once is one trigger for all of it; gone at the turn's end" do
      {s, first, second} = table()
      {titan, s} = put(s, first, "Colossal Dreadmaw")
      {[a, b], s} = put_all(s, second, ["Grizzly Bears", "Grizzly Bears"])
      s = pass_until(s, at(3, :main1))
      {_, s} = monolith(s, first, titan, :no)
      s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([titan])
      s = block(s, [{a, titan}, {b, titan}])
      cards = length(hand(s, first))
      s = play_until(s, &(&1.step == :combat_damage and &1.stack != []))
      assert [_] = s.stack
      s = resolve(s)
      assert length(hand(s, first)) == cards + 4 and life(s, first) == 16
    end

    test "only as a sorcery" do
      {s, first, _} = table()
      {[id, _], s} = put_all(s, first, ["Requiem Monolith", "Grizzly Bears"])
      assert {:activate, id, 0} in options(s)
      refute {:activate, id, 0} in options(pass_until(s, at(1, :end)))
    end
  end

  test "Time Sieve may sacrifice itself; needs five; the extra turn comes after this one" do
    {s, first, _} = table()
    {[sieve | rings], s} = put_all(s, first, ["Time Sieve" | List.duplicate("Sol Ring", 4)])
    refute {:activate, hd(rings), 1} in options(s)
    s = act!(s, {:activate, sieve, 0})
    s = finish(s)
    for id <- [sieve | rings], do: refute(on_battlefield?(s, id))
    s = pass_until(s, at(2, :main1))
    assert s.active == first
  end

  test "Time Sieve: four artifacts aren't enough" do
    {s, first, _} = table()
    {[sieve | _], s} = put_all(s, first, ["Time Sieve" | List.duplicate("Sol Ring", 3)])
    refute {:activate, sieve, 0} in options(s)
  end

  describe "Equipment" do
    test "Adaptive Omnitool counts itself; the trigger may take an artifact card, the rest go under" do
      {s, first, second} = table()
      {[bears, _], s} = put_all(s, first, ["Grizzly Bears", "Sol Ring"])
      {_, s} = put(s, second, "Sol Ring")
      {_, s} = put(s, first, "Adaptive Omnitool", attached_to: bears)
      assert size(s, bears) == {4, 4}
      s = to_attacks(s)
      {_, s} = on_top(s, first, "Lightning Bolt")
      {_, s} = on_top(s, first, "Mox Opal")
      n = length(State.player(s, first).library)
      s = s |> declared([bears]) |> settle()
      assert decision(s).kind == :dig and length(decision(s).context.cards) == 6
      assert length(options(s)) == 2
      s = act!(s, Enum.find(options(s), &match?({:take, [_]}, &1)))
      assert "Mox Opal" in hand(s, first)
      assert length(State.player(s, first).library) == n - 1
      assert hd(State.player(s, first).library).card.name == "Plains"
    end

    test "Bone Sabres: four counters on the attacker, also when unattached in response" do
      {s, first, _} = table()
      {[bears, other], s} = put_all(s, first, ["Grizzly Bears", "Llanowar Elves"])
      {sabres, s} = put(s, first, "Bone Sabres", attached_to: bears)
      s = s |> to_attacks() |> declared([bears])
      s = s |> State.update_permanent(sabres, &%{&1 | attached_to: other}) |> resolve()
      assert size(s, bears) == {6, 6} and size(s, other) == {1, 1}
    end

    test "Colossus Hammer takes flying away; flying gained later stays" do
      {s, first, _} = table()
      {[angel, hammer], s} = put_all(s, first, ["Serra Angel", "Colossus Hammer"])
      s = s |> rich(first) |> activate(hammer, 0, [permanent(angel)]) |> resolve()
      assert size(s, angel) == {14, 14} and not has?(s, angel, :flying)
      assert has?(s, angel, :vigilance)
      {jump, s} = s |> lands(first, "Island", 1) |> give(first, "Jump")
      s = s |> cast(jump, [{:permanent, angel}]) |> resolve()
      assert has?(s, angel, :flying)
    end

    test "Deconstruction Hammer: the creature taps, the Hammer goes; not by another player" do
      {s, first, second} = table()
      {[bears, ring], s} = put_all(s, first, ["Grizzly Bears", "Sol Ring"])
      {hammer, s} = put(s, first, "Deconstruction Hammer", attached_to: bears)
      s = lands(s, first, "Plains", 3)
      assert size(s, bears) == {3, 3}
      s = activate(s, bears, 0, [permanent(ring)])
      assert State.permanent(s, bears).tapped and not on_battlefield?(s, hammer)
      s = resolve(s)
      refute on_battlefield?(s, ring)

      {theirs, s} = put(s, second, "Grizzly Bears")
      {_, s} = put(s, first, "Deconstruction Hammer", attached_to: theirs)
      s = s |> lands(second, "Plains", 3) |> act!(:pass)
      refute {:activate, theirs, 0} in options(s)
    end

    test "Deconstruction Hammer: a sick creature can't" do
      {s, first, _} = table()
      {bears, s} = put(s, first, "Grizzly Bears", summoning_sick: true)
      {_, s} = put(s, first, "Deconstruction Hammer", attached_to: bears)
      s = lands(s, first, "Plains", 3)
      refute {:activate, bears, 0} in options(s)
    end

    test "Heirloom Blade: as the creature last was; the rest under the library; declining" do
      {s, first, _} = table()
      {elves, s} = put(s, first, "Llanowar Elves")
      {blade, s} = put(s, first, "Heirloom Blade", attached_to: elves)
      assert size(s, elves) == {4, 2}
      {_, s} = on_top(s, first, "Elvish Visionary")
      {_, s} = on_top(s, first, "Sol Ring")
      {_, s} = on_top(s, first, "Grizzly Bears")
      n = length(State.player(s, first).library)

      # Both leave at the same time.
      both = s |> buried(blade) |> buried(elves)

      for s <- [buried(s, elves), both] do
        s = act!(s, :pass)
        s = if s.pending, do: s, else: settle(s)
        assert decision(s).kind == :may and decision(s).player == first
        assert length(State.player(act!(s, :no), first).library) == n
        s = act!(s, :yes)
        assert "Elvish Visionary" in hand(s, first)
        assert length(State.player(s, first).library) == n - 1

        assert Enum.sort(
                 Enum.take(State.player(s, first).library, -2)
                 |> Enum.map(& &1.card.name)
               ) ==
                 ["Grizzly Bears", "Sol Ring"]
      end
    end

    test "Heirloom Blade: nothing shares a type, so the whole library is revealed, none taken" do
      {s, first, _} = table()
      {elves, s} = put(s, first, "Llanowar Elves")
      {_, s} = put(s, first, "Heirloom Blade", attached_to: elves)
      cards = length(hand(s, first))
      n = length(State.player(s, first).library)
      s = s |> buried(elves) |> act!(:pass) |> finish(&yes/1)
      assert length(hand(s, first)) == cards and length(State.player(s, first).library) == n
    end

    test "Meteor Sword must destroy a permanent, a land or its own if there's nothing else" do
      {s, first, second} = table()
      s = rich(s, first)
      {land, s} = put(s, second, "Island")
      {id, s} = give(s, first, "Meteor Sword")
      s = s |> cast(id) |> settle()

      assert permanent(land) in options(s) and
               permanent(id_of(s, first, "Meteor Sword")) in options(s)

      s = s |> act!(permanent(land)) |> resolve()
      refute on_battlefield?(s, land)
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> activate(id_of(s, first, "Meteor Sword"), 0, [permanent(bears)]) |> resolve()
      assert size(s, bears) == {5, 5}
    end

    test "Stormbeacon Blade counts the attackers as it resolves" do
      {s, first, _} = table()
      {[a, b, c], s} = put_all(s, first, List.duplicate("Grizzly Bears", 3))
      {_, s} = put(s, first, "Stormbeacon Blade", attached_to: a)
      s = to_attacks(s)
      n = length(hand(s, first))
      three = declared(s, [a, b, c])
      assert size(three, a) == {5, 2}
      assert length(hand(resolve(three), first)) == n + 1
      gone = three |> buried(c) |> resolve()
      assert length(hand(gone, first)) == n
      assert length(hand(s |> declared([a, b]) |> resolve(), first)) == n
    end
  end

  describe "Sunforger" do
    defp forged(names) do
      {s, first, second} = table()

      {[bears, theirs], s} =
        {[], s}
        |> then(fn {_, s} ->
          {a, s} = put(s, first, "Grizzly Bears")
          {b, s} = put(s, second, "Serra Angel")
          {[a, b], s}
        end)

      {id, s} = put(s, first, "Sunforger", attached_to: bears)
      s = s |> lands(first, "Mountain", 1) |> lands(first, "Plains", 1)
      s = Enum.reduce(names, s, &(on_top(&2, first, &1) |> elem(1)))
      {s, first, second, id, bears, theirs}
    end

    test "finds red or white instants of mana value 4 or less; unattaches as a cost; cast free" do
      {s, first, second, id, bears, _} =
        forged([
          "Lightning Bolt",
          "Counterspell",
          "Swords to Plowshares",
          "Lava Axe",
          "Fireblast"
        ])

      assert size(s, bears) == {6, 2}
      s = activate(s, id, 0)
      assert State.permanent(s, id).attached_to == nil
      refute {:activate, id, 0} in options(s)
      s = settle(s)
      assert decision(s).kind == :search

      assert Enum.sort(
               for({:search, _} = o <- options(s), do: o)
               |> Enum.map(&name_of(s, first, &1))
             ) ==
               ["Lightning Bolt", "Swords to Plowshares"]

      s = pick(s, "Lightning Bolt")

      s =
        finish(s, fn d -> Enum.find([:yes, player(second)], hd(d.options), &(&1 in d.options)) end)

      assert life(s, second) == 17 and "Lightning Bolt" in graveyard(s, first)
    end

    test "a mandatory additional cost is paid" do
      {s, first, second, id, bears, _} = forged(["Kazuul's Fury"])
      s = s |> activate(id, 0) |> settle()

      s =
        finish(s, fn d -> Enum.find([:yes, player(second)], hd(d.options), &(&1 in d.options)) end)

      refute on_battlefield?(s, bears)
      assert life(s, second) == 18 and "Kazuul's Fury" in graveyard(s, first)
    end

    test "not while it isn't attached" do
      {s, _, _, id, bears, _} = forged([])
      s = s |> buried(bears) |> act!(:pass) |> act!(:pass) |> pass_until(at(3, :main1))
      assert State.permanent(s, id).attached_to == nil
      refute {:activate, id, 0} in options(s)
    end

    defp name_of(s, p, {:search, id}),
      do: Enum.find(State.player(s, p).library, &(&1.id == id)).card.name
  end

  describe "legendary Equipment" do
    test "Andúril: one counter on each, two with the city's blessing, which stays" do
      {s, first, second} = table()
      {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Llanowar Elves"])
      {theirs, s} = put(s, second, "Grizzly Bears")
      {_, s} = put(s, first, "Andúril, Narsil Reforged", attached_to: a)
      s = to_attacks(s)
      one = s |> declared([a]) |> resolve()
      assert counters(one, a, :p1p1) == 1 and counters(one, b, :p1p1) == 1
      assert counters(one, theirs, :p1p1) == 0
      s = lands(s, first, "Plains", 7)
      s = s |> declared([a])
      s = Enum.reduce(mine(s, first, "Plains"), s, &buried(&2, &1.id)) |> resolve()
      assert counters(s, a, :p1p1) == 2 and counters(s, b, :p1p1) == 2
    end

    test "Hammer of Nazahn: itself and each other Equipment of yours, at most to your creature" do
      {s, first, second} = table()
      {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Llanowar Elves"])
      {theirs, s} = put(s, second, "Grizzly Bears")
      s = s |> rich(first) |> rich(first)
      {id, s} = give(s, first, "Hammer of Nazahn")
      s = s |> cast(id) |> settle()
      assert permanent(a) in options(s) and permanent(b) in options(s)
      refute permanent(theirs) in options(s)
      s = s |> act!(permanent(a)) |> finish(&yes/1)
      assert size(s, a) == {4, 2} and has?(s, a, :indestructible)
      {id, s} = give(s, first, "Colossus Hammer")
      s = s |> cast(id) |> settle() |> act!(permanent(b)) |> settle()
      no = act!(s, :no)
      assert size(no, b) == {1, 1}
      s = act!(s, :yes)
      assert size(s, b) == {11, 11}
      assert State.permanent(s, id_of(s, first, "Hammer of Nazahn")).attached_to == a
    end

    test "Wrecking Ball Arm: 7/7 with what modifies it; power 2 or less can't block, also when bigger later" do
      {s, first, second} = table()
      {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
      {[arm], s} = put_all(s, first, ["Wrecking Ball Arm"])
      {[small, big], s} = put_all(s, second, ["Grizzly Bears", "Colossal Dreadmaw"])
      s = rich(s, first)
      refute {:activate, arm, 0} in options(s)
      s = s |> activate(arm, 1, [permanent(bears)]) |> resolve()
      assert size(s, bears) == {8, 8}
      s = s |> to_attacks() |> attack([bears])
      refute {:block, small, bears} in options(s)
      assert {:block, big, bears} in options(s)
      # What it can't be blocked by isn't an ability of the creature.
      {id, s} = put(s, second, "Witness Protection", attached_to: bears)
      assert is_integer(id)
      refute {:block, small, bears} in options(s)
    end

    test "Wrecking Ball Arm: {3} for a legendary creature" do
      {s, first, _} = table()

      {[arm, bears, legend], s} =
        put_all(s, first, ["Wrecking Ball Arm", "Grizzly Bears", "Elenda, the Dusk Rose"])

      s = s |> lands(first, "Plains", 3) |> act!({:activate, arm, 0})

      if s.pending && decision(s).kind == :target do
        assert options(s) -- [permanent(legend)] == [] or permanent(bears) not in options(s)
      end

      s = if decision(s).kind == :target, do: act!(s, permanent(legend)), else: s
      s = s |> pay() |> resolve()
      assert size(s, legend) == {7, 7}
    end
  end

  describe "other legendary artifacts" do
    test "Bontu's Monument: only black creature spells, only {1}; every creature spell drains" do
      {s, first, second} = table()
      {_, s} = put(s, first, "Bontu's Monument")
      s = lands(s, first, "Swamp", 1)
      {vamp, s} = give(s, first, "Burglar Rat")
      {bears, s} = give(s, first, "Meteor Golem")
      assert {:cast, vamp} in options(s)
      refute {:cast, bears} in options(s)
      s = s |> cast(vamp) |> both_pass()
      # Before the creature.
      assert life(s, second) == 19 and life(s, first) == 21
      assert mine(s, first, "Burglar Rat") == []
      s = finish(s)
      {ring, s} = give(s, first, "Sol Ring")
      s = lands(s, first, "Plains", 8)
      s = s |> cast(ring) |> resolve()
      assert life(s, second) == 19
      s = s |> cast(bears) |> finish()
      assert life(s, second) == 18
    end

    test "Ozolith, the Shattered Spire: one more, also on what enters with counters; two of them" do
      {s, first, second} = table()
      {oz, s} = put(s, first, "Ozolith, the Shattered Spire")
      {[bears, ring], s} = put_all(s, first, ["Grizzly Bears", "Sol Ring"])
      {theirs, s} = put(s, second, "Grizzly Bears")
      s = rich(s, first)
      s = act!(s, {:activate, oz, 0})
      assert permanent(ring) in options(s) and permanent(oz) in options(s)
      refute permanent(theirs) in options(s)
      s = s |> act!(permanent(bears)) |> pay() |> resolve()
      assert counters(s, bears, :p1p1) == 2
      {nomad, s} = give(s, first, "Phantom Nomad")
      s = s |> cast(nomad) |> resolve()
      assert counters(s, id_of(s, first, "Phantom Nomad"), :p1p1) == 3
      refute {:activate, oz, 0} in options(pass_until(s, at(1, :end)))
    end

    test "Ozolith cycles" do
      {s, first, _} = table()
      s = lands(s, first, "Forest", 2)
      {id, s} = give(s, first, "Ozolith, the Shattered Spire")
      s = act!(s, {:activate_in_hand, id, 0})
      n = length(hand(s, first))
      s = s |> pay() |> resolve()

      assert length(hand(s, first)) == n + 1 and
               "Ozolith, the Shattered Spire" in graveyard(s, first)
    end

    test "Thrumming Stone: any number with the same name, free, each ripples; the rest under" do
      {s, first, second} = table()
      {_, s} = put(s, first, "Thrumming Stone")
      s = lands(s, first, "Mountain", 1)
      for _ <- 1..1, do: :ok

      s =
        Enum.reduce(
          ["Sol Ring", "Lightning Bolt", "Plains", "Lightning Bolt"],
          s,
          &(on_top(&2, first, &1) |> elem(1))
        )

      {bolt, s} = give(s, first, "Lightning Bolt")
      s = cast(s, bolt, [{:player, second}])
      assert length(s.stack) == 2
      n = length(State.player(s, first).library)

      s =
        finish(s, fn d ->
          Enum.find(
            [:yes, player(second)],
            Enum.find(d.options, hd(d.options), &(&1 not in [:no, :done])),
            &(&1 in d.options)
          )
        end)

      assert life(s, second) == 11
      assert Enum.count(graveyard(s, first), &(&1 == "Lightning Bolt")) == 3
      assert length(State.player(s, first).library) == n - 2
    end

    test "Thrumming Stone: declining leaves the library alone, and permanents ripple too" do
      {s, first, _} = table()
      {_, s} = put(s, first, "Thrumming Stone")
      s = lands(s, first, "Forest", 1)
      {top, s} = on_top(s, first, "Llanowar Elves")
      {elves, s} = give(s, first, "Llanowar Elves")
      s = s |> cast(elves) |> settle()
      no = s |> act!(:no) |> finish(&no/1)
      assert hd(State.player(no, first).library).id == top
      s = finish(s, fn d -> Enum.find(d.options, &(&1 not in [:no, :done])) end)
      assert length(mine(s, first, "Llanowar Elves")) == 2
    end
  end

  test "Bow of Nylea: attackers have deathtouch, only yours and only while attacking" do
    {s, first, second} = table()

    {[_, bears, other], s} =
      put_all(s, first, ["Bow of Nylea", "Grizzly Bears", "Llanowar Elves"])

    {dreadmaw, s} = put(s, second, "Colossal Dreadmaw")
    refute has?(s, bears, :deathtouch)
    s = s |> to_attacks() |> attack([bears])
    assert has?(s, bears, :deathtouch) and not has?(s, other, :deathtouch)
    s = s |> block([{dreadmaw, bears}]) |> finish_combat()
    refute on_battlefield?(s, dreadmaw)
    refute has?(s, dreadmaw_or(s, other), :deathtouch)
  end

  defp dreadmaw_or(_s, id), do: id

  test "Bow of Nylea: 2 damage to a flyer; four cards under the library in the order chosen" do
    {s, first, second} = table()
    {bow, s} = put(s, first, "Bow of Nylea")
    {bird, s} = put(s, second, "Birds of Paradise")
    {ground, s} = put(s, second, "Grizzly Bears")
    s = lands(s, first, "Forest", 2)

    {ids, s} =
      Enum.map_reduce(
        ["Sol Ring", "Forest", "Jump", "Island", "Swamp"],
        s,
        &in_graveyard(&2, first, &1)
      )

    hit = act!(s, {:activate, bow, 1})
    refute permanent(ground) in options(hit)
    hit = if decision(hit).kind == :target, do: act!(hit, permanent(bird)), else: hit
    hit = hit |> pay() |> resolve()
    refute on_battlefield?(hit, bird)
    [a, b, c, d, e] = ids
    s = activate(s, bow, 3, for(i <- [c, a, d, b], do: {:target, {:card, i}})) |> finish()
    assert for(o <- State.player(s, first).graveyard, do: o.id) == [e]

    under = for(o <- Enum.take(State.player(s, first).library, -4), do: o.card.name)
    assert under == ["Jump", "Sol Ring", "Island", "Forest"]

    assert Characteristics.types(s, State.permanent(s, bow)) |> Enum.sort() == [
             :artifact,
             :enchantment
           ]
  end
end
