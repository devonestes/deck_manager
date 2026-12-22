defmodule Doppelgang.CardAuditS1RedTest do
  # On a Stick's red creatures, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{CardsInZones, Characteristics, State}

  describe "Agate Instigator" do
    test "offspring: a 1/1 token copy, whose entering pings, as other creatures' does" do
      {s, first, second} = table()
      s = lands(s, first, "Mountain", 4)
      {id, s} = give(s, first, "Agate Instigator")
      s = act!(s, {:cast, id})
      kicked = s |> act!({:offspring, 1}) |> pay()
      s = both_pass(kicked)
      [%{id: original}] = mine(s, first, "Agate Instigator")
      assert length(s.stack) == 1

      gone = s |> buried(original) |> resolve()
      assert [%{token: true}] = mine(gone, first, "Agate Instigator")
      assert life(gone, second) == 20

      s = resolve(s)
      assert [token] = Enum.filter(mine(s, first, "Agate Instigator"), & &1.token)
      assert size(s, token.id) == {1, 1} and size(s, original) == {1, 3}
      # The original sees the token enter; the token doesn't see itself.
      assert life(s, second) == 19
      {rover, s} = give(s, first, "Edge Rover")
      s = s |> lands(first, "Forest", 1) |> cast(rover) |> resolve()
      assert life(s, second) == 17
    end

    test "cast without it there's no copy; an opponent's creature doesn't set it off" do
      {s, first, second} = table()
      s = s |> lands(first, "Mountain", 2) |> lands(second, "Forest", 1)
      {id, s} = give(s, first, "Agate Instigator")
      s = cast(s, id)
      s = resolve(s)
      assert length(mine(s, first, "Agate Instigator")) == 1
      {rover, s} = give(s, second, "Edge Rover")
      s = s |> pass_until(at(2, :main1)) |> cast(rover) |> resolve()
      assert life(s, second) == 20 and life(s, first) == 20
    end
  end

  test "Captain Lannery Storm: a Treasure attacking, +1/+0 for each sacrificed this turn" do
    {s, first, second} = table()
    {captain, s} = put(s, first, "Captain Lannery Storm", summoning_sick: true)
    {_, s} = put(s, second, "Captain Lannery Storm")
    s = pass_until(s, &(&1.step == :declare_attackers))
    s = s |> act!({:attack, captain}) |> act!(:done) |> resolve()
    [%{id: treasure, tapped: false}] = mine(s, first, "Treasure")
    assert size(s, captain) == {2, 2}
    s = act!(s, {:activate, treasure, 0})
    s = resolve(s)
    assert size(s, captain) == {3, 2}
    [%{id: theirs}] = mine(s, second, "Captain Lannery Storm")
    assert size(s, theirs) == {2, 2}
    s = pass_until(s, at(2, :upkeep))
    assert size(s, captain) == {2, 2}
  end

  test "Fear of Being Hunted must be blocked if able, by one creature at least" do
    {s, first, second} = table()
    {fear, s} = put(s, first, "Fear of Being Hunted")
    {bears, s} = put(s, second, "Grizzly Bears")
    s = s |> to_attacks() |> attack([fear])
    refute :done in options(s)
    s = s |> act!({:block, bears, fear}) |> act!(:done) |> finish_combat()
    refute on_battlefield?(s, bears) or on_battlefield?(s, fear)

    # A tapped creature isn't able to.
    {s, first, second} = table()
    {fear, s} = put(s, first, "Fear of Being Hunted")
    {bears, s} = put(s, second, "Grizzly Bears")
    s = to_attacks(s)
    s = State.update_permanent(s, bears, &%{&1 | tapped: true})
    s = s |> attack([fear]) |> finish_combat()
    assert life(s, second) == 16
  end

  test "Flametongue Kavu must hit a creature, itself when it's alone" do
    {s, first, second} = table()
    s = lands(s, first, "Mountain", 4)
    {id, s} = give(s, first, "Flametongue Kavu")
    alone = s |> cast(id) |> both_pass()
    alone = if alone.pending, do: act!(alone, hd(options(alone))), else: alone
    assert graveyard(resolve(alone), first) == ["Flametongue Kavu"]

    {angel, s} = put(s, second, "Serra Angel")
    s = s |> cast(id) |> both_pass()
    assert length(options(s)) == 2
    s = s |> act!(permanent(angel)) |> resolve()
    refute on_battlefield?(s, angel)
  end

  test "Grim Lavamancer exiles exactly two cards of its controller's graveyard as a cost" do
    {s, first, second} = table()
    s = lands(s, first, "Mountain", 1)
    {mancer, s} = put(s, first, "Grim Lavamancer")
    {_, s} = in_graveyard(s, first, "Sol Ring")
    {_, s} = in_graveyard(s, second, "Sol Ring")
    refute {:activate, mancer, 0} in options(s)
    {_, s} = in_graveyard(s, first, "Grizzly Bears")
    {_, s} = in_graveyard(s, first, "Forest")
    s = act!(s, {:activate, mancer, 0})
    assert player(second) in options(s) and permanent(mancer) in options(s)
    s = s |> act!(player(second)) |> pick("Sol Ring") |> pick("Forest") |> pay()
    assert graveyard(s, first) == ["Grizzly Bears"]
    # Dead in response, it still deals the damage.
    assert life(s |> buried(mancer) |> resolve(), second) == 18
    assert life(resolve(s), second) == 18
  end

  test "Krenko, Tin Street Kingpin: the counter first, then Goblins for its power; gone, its last" do
    {s, first, _} = table()
    {krenko, s} = put(s, first, "Krenko, Tin Street Kingpin", counters: %{p1p1: 2})
    s = to_attacks(s)
    s = s |> act!({:attack, krenko}) |> act!(:done)
    gone = s |> buried(krenko) |> resolve()
    assert length(mine(gone, first, "Goblin")) == 3
    s = resolve(s)
    assert counters(s, krenko, :p1p1) == 3
    goblins = mine(s, first, "Goblin")
    assert length(goblins) == 4 and Enum.all?(goblins, &(not &1.tapped))
    assert Characteristics.colours(s, hd(goblins)) == [:R]
  end

  describe "Magda, Brazen Outlaw" do
    test "a Treasure for each Dwarf that becomes tapped, not one already tapped" do
      {s, first, second} = table()
      {[magda, _], s} = put_all(s, first, ["Magda, Brazen Outlaw", "Grizzly Bears"])
      s = lands(s, second, "Plains", 2)
      {killer, s} = put(s, second, "Giant Killer")
      s = s |> to_attacks() |> act!({:attack, magda}) |> act!(:done) |> resolve()
      assert length(mine(s, first, "Treasure")) == 1
      s = s |> act!(:pass) |> act!({:activate, killer, 0}) |> act!(permanent(magda)) |> pay()
      s = resolve(s)
      assert length(mine(s, first, "Treasure")) == 1
    end

    test "sacrifices five Treasures for an artifact or Dragon card" do
      {s, first, _} = table()
      {magda, s} = put(s, first, "Magda, Brazen Outlaw")
      s = Enum.reduce(1..4, s, fn _, s -> s |> token(first, "Treasure") end)

      {_, s} =
        CardsInZones.library(s, first, [
          "Sol Ring",
          "Junji, the Midnight Sky",
          "Forest",
          "Pinnacle Emissary",
          "Grizzly Bears"
        ])

      refute {:activate, magda, 0} in options(s)
      s = token(s, first, "Treasure")
      s = act!(s, {:activate, magda, 0})

      s =
        Enum.reduce_while(1..5, s, fn _, s ->
          if s.pending, do: {:cont, pick(s, "Treasure")}, else: {:halt, s}
        end)

      assert mine(s, first, "Treasure") == []
      s = settle(s)
      assert offered(s) == ["Junji, the Midnight Sky", "Pinnacle Emissary", "Sol Ring"]
      s = pick(s, "Junji, the Midnight Sky")
      assert [%{tapped: false}] = mine(s, first, "Junji, the Midnight Sky")
    end
  end

  test "Overlord of the Boilerbilges: 4 damage entering, also impending, and attacking" do
    {s, first, second} = table()
    s = lands(s, first, "Mountain", 4)
    {id, s} = give(s, first, "Overlord of the Boilerbilges")
    refute {:cast, id} in options(s)
    s = s |> cast_with(id, :impending) |> both_pass() |> act!(player(second)) |> resolve()
    assert life(s, second) == 16
    [%{id: over}] = mine(s, first, "Overlord of the Boilerbilges")
    refute Characteristics.creature?(s, State.permanent(s, over))
    s = pass_until(s, at(8, :upkeep))
    assert size(s, over) == {5, 5}
    s = pass_until(s, &(&1.turn == 9 and &1.step == :declare_attackers))
    s = s |> act!({:attack, over}) |> act!(:done) |> act!(player(second)) |> resolve()
    assert life(s, second) == 12
  end

  describe "Professional Face-Breaker" do
    test "one Treasure for each time creatures of its controller hit, however many" do
      {s, first, second} = table()

      {ids, s} =
        put_all(s, first, ["Professional Face-Breaker", "Grizzly Bears", "Grizzly Bears"])

      {solo, s} = put(s, second, "Grizzly Bears")
      s = s |> to_attacks() |> attack(ids)
      # Menace: not by one creature.
      refute {:block, solo, hd(ids)} in options(s)
      s = s |> act!(:done) |> finish_combat()
      assert length(mine(s, first, "Treasure")) == 1
    end

    test "a Treasure for the top card, land or spell, this turn only, paid for" do
      {s, first, _} = table()
      {breaker, s} = put(s, first, "Professional Face-Breaker")
      s = s |> token(first, "Treasure") |> token(first, "Treasure")

      {_, s} =
        CardsInZones.library(s, first, ["Forest", "Llanowar Elves" | List.duplicate("Swamp", 5)])

      s = s |> act!({:activate, breaker, 0}) |> pick("Treasure") |> resolve()

      s =
        s
        |> act!({:activate, breaker, 0})
        |> then(&if(&1.pending, do: pick(&1, "Treasure"), else: &1))
        |> resolve()

      assert length(State.player(s, first).exile) == 2
      # Nothing to pay for the Elves with until the exiled Forest is played.
      assert "Forest" in offered(s)
      refute "Llanowar Elves" in offered(s)
      unused = pass_until(s, at(3, :main1))
      refute "Llanowar Elves" in offered(unused) or "Forest" in offered(unused)
      s = pick(s, "Forest")
      s = s |> pick("Llanowar Elves") |> pay() |> resolve()
      assert [_] = mine(s, first, "Llanowar Elves")
    end
  end

  test "Squee, Goblin Nabob may return at its owner's upkeep only" do
    {s, first, _} = table()
    {squee, s} = in_graveyard(s, first, "Squee, Goblin Nabob")
    s = pass_until(s, at(2, :main1))
    assert Enum.any?(State.player(s, first).graveyard, &(&1.id == squee))
    s = pass_until(s, &(&1.turn == 3 and &1.pending != nil))
    assert "Squee, Goblin Nabob" in graveyard(finish(s, &no/1), first)
    back = finish(s, &yes/1)
    assert "Squee, Goblin Nabob" in hand(back, first)
  end

  describe "Summon: Kujata" do
    test "3 damage to each of up to two, can't block, then discard, draw two, that much damage" do
      {s, first, second} = table()
      s = lands(s, first, "Mountain", 6)
      {[a, b, c], s} = put_all(s, second, ["Grizzly Bears", "Serra Angel", "Wall of Omens"])
      {id, s} = give(s, first, "Summon: Kujata")
      s = s |> cast(id) |> both_pass()
      s = s |> act!(permanent(a)) |> act!(permanent(b)) |> resolve()
      [%{id: ox}] = mine(s, first, "Summon: Kujata")
      assert has?(s, ox, :haste) and has?(s, ox, :trample)
      refute on_battlefield?(s, a)
      assert damage(s, b) == 3

      s = pass_until(s, &(&1.turn == 3 and &1.pending != nil))
      assert s.step == :main1 and counters(s, ox, :lore) == 2
      s = s |> act!(permanent(b)) |> act!(permanent(c)) |> then(&finish(&1, fn d -> no(d) end))
      s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([ox])
      assert s.pending == nil or options(s) == [:done]
      s = finish_combat(s)
      assert life(s, second) == 13

      s = pass_until(s, &(&1.turn == 5 and &1.stack != []))
      assert counters(s, ox, :lore) == 3
      {_, s} = CardsInZones.hand(s, first, ["Serra Angel"])
      s = resolve(s)
      s = finish(s)
      assert "Serra Angel" in graveyard(s, first) and length(hand(s, first)) == 2
      assert life(s, second) == 8
      refute on_battlefield?(s, ox)
    end

    test "with no hand: two cards and no damage" do
      {s, first, second} = table()
      {ox, s} = put(s, first, "Summon: Kujata", counters: %{lore: 2})
      s = pass_until(s, &(&1.turn == 3 and &1.stack != []))
      {_, s} = CardsInZones.hand(s, first, [])
      s = finish(s)
      assert length(hand(s, first)) == 2 and life(s, second) == 20
      refute on_battlefield?(s, ox)
    end
  end

  test "Twinshot Sniper: 2 damage entering, or by channel at instant speed" do
    {s, first, second} = table()
    s = lands(s, first, "Mountain", 4)
    {id, s} = give(s, first, "Twinshot Sniper")
    cast = s |> cast(id) |> both_pass() |> act!(player(second)) |> resolve()
    assert life(cast, second) == 18
    s = act!(s, {:activate_in_hand, id, 0})
    s = s |> act!(player(second)) |> pay()
    assert graveyard(s, first) == ["Twinshot Sniper"]
    assert life(resolve(s), second) == 18
  end

  describe "Pinnacle Emissary" do
    test "a Drone for each artifact spell, before it, countered or not; blocks fliers only" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {emissary, s} = give(s, first, "Pinnacle Emissary")
      s = s |> cast(emissary) |> resolve()
      assert mine(s, first, "Drone") == []
      {ring, s} = give(s, first, "Sol Ring")
      s = cast(s, ring)
      assert length(s.stack) == 2
      s = both_pass(s)
      assert [%{id: drone, card: card}] = mine(s, first, "Drone")
      assert Enum.sort(card.types) == [:artifact, :creature] and length(s.stack) == 1
      assert has?(s, drone, :flying) and size(s, drone) == {1, 1}
      assert Characteristics.colours(s, State.permanent(s, drone)) == []
      s = resolve(s)

      {[angel, bears], s} = put_all(s, second, ["Serra Angel", "Grizzly Bears"])
      s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
      s = attack(s, [angel, bears])
      assert {:block, drone, angel} in options(s)
      refute {:block, drone, bears} in options(s)
    end

    test "warp for one {U} or {R}: exiled at the end step, castable later for its mana cost" do
      {s, first, _} = table()
      s = lands(s, first, "Island", 1)
      {id, s} = give(s, first, "Pinnacle Emissary")
      s = s |> cast_with(id, :warp) |> resolve()
      [_] = mine(s, first, "Pinnacle Emissary")
      s = pass_until(s, at(2, :upkeep))
      assert mine(s, first, "Pinnacle Emissary") == []
      [%{id: exiled}] = State.player(s, first).exile
      s = s |> lands(first, "Mountain", 1) |> pass_until(at(3, :main1))
      refute about?(s, exiled)
      s = lands(s, first, "Mountain", 1)
      assert about?(s, exiled)
    end
  end

  defp token(s, p, name) do
    card = Doppelgang.Card.token(name)
    o = %Doppelgang.Object{id: s.next_id, card: card, owner: p, controller: p, token: true}
    %{State.put_battlefield(s, s.battlefield ++ [o]) | next_id: s.next_id + 1}
  end
end
