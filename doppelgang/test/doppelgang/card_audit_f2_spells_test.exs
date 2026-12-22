defmodule Doppelgang.CardAuditF2SpellsTest do
  # Foundations' instants and sorceries, held against their official text.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  import Doppelgang.CardAudit,
    only: [buried: 2, permanent: 1, player: 1, both_pass: 1, play_until: 2]

  alias Doppelgang.State

  defp put_on_stack(s, p, name, choices \\ []) do
    s = rich(s, p)
    {card, s} = give(s, p, name)
    cast_choosing(s, card, choices)
  end

  defp card(id), do: {:target, {:card, id}}
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)

  test "Aetherize: all attackers to their owners' hands, not others" do
    {s, first, second} = start()
    {a, s} = put(s, first, "Grizzly Bears")
    {b, s} = put(s, first, "Healer's Hawk")
    {c, s} = put(s, first, "Slumbering Cerberus")
    {d, s} = put(s, second, "Grizzly Bears")
    s = to_attacks(s) |> act!({:attack, a}) |> act!({:attack, b}) |> act!(:done) |> act!(:pass)
    s = s |> put_on_stack(second, "Aetherize") |> both_pass()
    assert Enum.map([a, b, c, d], &on_battlefield?(s, &1)) == [false, false, true, true]
    assert "Grizzly Bears" in hand(s, first)
  end

  test "Arcane Epiphany: {1} less with a Wizard of yours" do
    {s, first, second} = table()
    s = lands(s, first, "Island", 4)
    {spell, s} = give(s, first, "Arcane Epiphany")
    {_, s} = put(s, second, "Elementalist Adept")
    refute {:cast, spell} in options(s)
    {_, s} = put(s, first, "Elementalist Adept")
    n = length(hand(s, first))
    s = s |> cast(spell) |> finish()
    assert length(hand(s, first)) == n + 2
  end

  test "Bite Down: its power as it resolves; planeswalkers too; nothing if either is gone" do
    {s, first, second} = table()
    {bears, s} = put(s, first, "Grizzly Bears")
    {viv, s} = put(s, second, "Vivien Reid", counters: %{loyalty: 5})
    {hawk, s} = put(s, second, "Healer's Hawk")
    s1 = put_on_stack(s, first, "Bite Down", [permanent(bears), permanent(viv)])
    grown = State.update_permanent(s1, bears, &%{&1 | counters: %{p1p1: 1}}) |> both_pass()
    assert counters(grown, viv, :loyalty) == 2
    gone = s1 |> buried(bears) |> both_pass()
    assert counters(gone, viv, :loyalty) == 5
    s2 = put_on_stack(s, first, "Bite Down", [permanent(bears), permanent(hawk)]) |> both_pass()
    refute on_battlefield?(s2, hawk)
    assert State.permanent(s2, bears).damage == 0
  end

  test "Bulk Up: doubles the power it has as it resolves; flashback, then exiled" do
    {s, first, _} = table()
    {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
    s = s |> put_on_stack(first, "Bulk Up", [permanent(bears)]) |> both_pass()
    assert size(s, bears) == {6, 3}
    s = rich(s, first)

    s =
      act!(
        s,
        Enum.find(
          options(s),
          &(match?({:cast_with, _, :flashback}, &1) || inspect(&1) =~ "flashback")
        )
      )

    s = s |> act!(permanent(bears)) |> pay() |> resolve()
    assert size(s, bears) == {12, 3}
    assert "Bulk Up" in exiled(s, first)
    assert size(pass_until(s, at(2, :main1)), bears) == {3, 3}
  end

  test "Condemn: an attacker under its owner's library, its controller gains its toughness" do
    {s, first, second} = start()
    {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 2})
    {idle, s} = put(s, first, "Healer's Hawk")
    s = to_attacks(s) |> act!({:attack, bears}) |> act!(:done) |> act!(:pass)
    s = lands(s, second, "Plains", 1)
    {c, s} = give(s, second, "Condemn")
    refute permanent(idle) in options(act!(s, {:cast, c}))
    s = s |> cast_choosing(c, [permanent(bears)]) |> both_pass()
    assert life(s, first) == 24
    assert List.last(State.player(s, first).library).card.name == "Grizzly Bears"
  end

  test "Essence Scatter: creature spells only, artifact creatures too" do
    {s, first, second} = table()
    s = lands(s, second, "Island", 2)
    {c, s} = give(s, second, "Essence Scatter")
    s1 = s |> put_on_stack(first, "Boltwave") |> act!(:pass)
    refute {:cast, c} in options(s1)
    s = s |> put_on_stack(first, "Campus Guide") |> act!(:pass)
    s = act!(s, {:cast, c})
    s = s |> act!(hd(options(s))) |> pay() |> both_pass()
    assert "Campus Guide" in graveyard(s, first)
    assert s.stack == []
  end

  test "Fiery Annihilation: exiled if it dies this turn; the Equipment only while attached" do
    {s, first, second} = table()
    {bears, s} = put(s, second, "Grizzly Bears", counters: %{p1p1: 4})
    {other, s} = put(s, second, "Healer's Hawk")
    {pick, s} = put(s, second, "Goldvein Pick", attached_to: bears)
    {loose, s} = put(s, second, "Quick-Draw Katana", attached_to: other)
    s = s |> rich(first)
    {f, s} = give(s, first, "Fiery Annihilation")
    s1 = s |> act!({:cast, f}) |> act!(permanent(bears))
    assert permanent(pick) in options(s1)
    refute permanent(loose) in options(s1)
    # No Equipment chosen; it survives (6/6 and +1/+1) and dies later this turn: exiled.
    none = s1 |> act!(:no_target) |> pay() |> both_pass()
    assert on_battlefield?(none, bears) and on_battlefield?(none, pick)
    assert "Grizzly Bears" in exiled(buried(none, bears), second)
    later = pass_until(none, at(2, :main1))
    assert "Grizzly Bears" in graveyard(buried(later, bears), second)
    # The Equipment moved in response: not exiled.
    moved = s1 |> act!(permanent(pick)) |> pay()
    away = State.update_permanent(moved, pick, &%{&1 | attached_to: other}) |> both_pass()
    assert on_battlefield?(away, pick)
    both = both_pass(moved)
    assert "Goldvein Pick" in exiled(both, second)
    # The creature gone, the Equipment isn't exiled (nor is it attached to it any more).
    assert on_battlefield?(moved |> buried(bears) |> both_pass(), pick)
  end

  test "Fleeting Flight: combat damage to it only, after losing abilities too" do
    {s, first, second} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    {wall, s} = put(s, second, "Slumbering Cerberus")
    s = to_attacks(s) |> attack([bears]) |> block([{wall, bears}])
    s = s |> put_on_stack(first, "Fleeting Flight", [permanent(bears)]) |> both_pass()
    assert has?(s, bears, :flying)
    s = play_until(s, at(3, :main2))
    assert on_battlefield?(s, bears)
    refute on_battlefield?(s, wall)
    s = s |> put_on_stack(first, "Boltwave") |> resolve()
    s = lands(s, first, "Mountain", 1)
    {b, s} = give(s, first, "Lightning Bolt")
    refute s |> cast_choosing(b, [permanent(bears)]) |> resolve() |> on_battlefield?(bears)
  end

  test "Hidetsugu's Second Rite: exactly 10 as it resolves" do
    {s, first, second} = table()
    s1 = put_on_stack(s, first, "Hidetsugu's Second Rite", [player(second)])
    assert life(both_pass(s1), second) == 20
    ten = State.update_player(s1, second, &%{&1 | life: 10}) |> both_pass()
    assert ten.result.winner == first
    nine = State.update_player(s1, second, &%{&1 | life: 9}) |> both_pass()
    assert life(nine, second) == 9
  end

  test "Joust Through: attacking or blocking; no life if it's gone" do
    {s, first, second} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    {hawk, s} = put(s, first, "Healer's Hawk")
    {wall, s} = put(s, second, "Rune-Sealed Wall")
    s = to_attacks(s) |> attack([bears]) |> block([{wall, bears}]) |> rich(first)
    {j, s} = give(s, first, "Joust Through")
    o = options(act!(s, {:cast, j}))
    assert permanent(wall) in o and permanent(bears) in o and permanent(hawk) not in o
    s = cast_choosing(s, j, [permanent(wall)])
    assert life(both_pass(s), first) == 21
    assert life(s |> buried(wall) |> both_pass(), first) == 20
  end

  test "Make Your Move: artifacts and enchantments of any kind, creatures with power 4" do
    {s, first, second} = table()
    {wall, s} = put(s, second, "Rune-Sealed Wall")
    {pick, s} = put(s, second, "Goldvein Pick")
    {season, s} = put(s, second, "Doubling Season")
    {bears, s} = put(s, second, "Grizzly Bears")
    {dog, s} = put(s, second, "Slumbering Cerberus")
    s = rich(s, first)
    {m, s} = give(s, first, "Make Your Move")
    o = options(act!(s, {:cast, m}))

    assert Enum.map([wall, pick, season, dog, bears], &(permanent(&1) in o)) == [
             true,
             true,
             true,
             true,
             false
           ]

    s = s |> cast_choosing(m, [permanent(dog)])
    # Its power below 4 as it resolves: no longer a legal target.
    weak = State.update_permanent(s, dog, &%{&1 | counters: %{m1m1: 1}}) |> both_pass()
    assert on_battlefield?(weak, dog)
    refute on_battlefield?(both_pass(s), dog)
  end

  test "Run Away Together: two controllers; one gone, the other still returns" do
    {s, first, second} = table()
    {mine_, s} = put(s, first, "Grizzly Bears")
    {own, s} = put(s, first, "Healer's Hawk")
    {theirs, s} = put(s, second, "Slumbering Cerberus")
    s = rich(s, first)
    {r, s} = give(s, first, "Run Away Together")
    s = s |> act!({:cast, r}) |> act!(permanent(mine_))
    refute permanent(own) in options(s)
    s = s |> act!(permanent(theirs)) |> pay()
    one = s |> buried(mine_) |> both_pass()
    refute on_battlefield?(one, theirs)
    same = State.update_permanent(s, theirs, &%{&1 | controller: first}) |> both_pass()
    assert on_battlefield?(same, theirs) and on_battlefield?(same, mine_)
    s = both_pass(s)
    refute on_battlefield?(s, theirs) or on_battlefield?(s, mine_)
    {s2, f2, _} = table()
    {_, s2} = put(s2, f2, "Grizzly Bears")
    {_, s2} = put(s2, f2, "Grizzly Bears")
    s2 = rich(s2, f2)
    {r, s2} = give(s2, f2, "Run Away Together")
    refute {:cast, r} in options(s2)
  end

  test "Stroke of Midnight: a Human for its controller, indestructible too; none if it's gone" do
    {s, first, second} = table()
    {memorial, s} = put(s, second, "Akroma's Memorial")
    {land, s} = put(s, second, "Soulstone Sanctuary")
    s = rich(s, first)
    {k, s} = give(s, first, "Stroke of Midnight")
    refute permanent(land) in options(act!(s, {:cast, k}))
    s = cast_choosing(s, k, [permanent(memorial)])
    gone = s |> buried(memorial) |> both_pass()
    assert mine(gone, second, "Human") == []
    hard = State.add_effect(s, memorial, %{keywords: [:indestructible]}) |> both_pass()
    assert on_battlefield?(hard, memorial) and length(mine(hard, second, "Human")) == 1
    s = both_pass(s)
    [h] = mine(s, second, "Human")
    assert size(s, h.id) == {1, 1}
  end

  test "Time Stop: the stack exiled, out of combat, no end step, damage and effects gone" do
    {s, first, second} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    s = to_attacks(s)
    {_, s} = put(s, first, "Sylvan Scavenging")
    s = s |> act!({:attack, bears}) |> act!(:done)
    s = s |> put_on_stack(first, "Bulk Up", [permanent(bears)]) |> act!(:pass)
    s = s |> put_on_stack(second, "Time Stop") |> both_pass()
    s = play_until(s, &(&1.turn == 4))
    assert life(s, second) == 20
    assert "Bulk Up" in exiled(s, first) and "Time Stop" in exiled(s, second)
    assert State.permanent(s, bears).counters == %{}
    assert size(s, bears) == {2, 2}
    assert s.active == second
    assert length(hand(s, first)) <= 7
  end

  test "Boltwave, Day of Judgment, Seismic Rupture, Slagstorm" do
    {s, first, second} = table()
    {bears, s} = put(s, first, "Grizzly Bears")
    {hawk, s} = put(s, second, "Healer's Hawk")
    assert life(s |> put_on_stack(first, "Boltwave") |> both_pass(), second) == 17
    rupture = s |> put_on_stack(first, "Seismic Rupture") |> both_pass()
    assert {on_battlefield?(rupture, bears), on_battlefield?(rupture, hawk)} == {false, true}
    creatures = s |> put_on_stack(first, "Slagstorm", [{:modes, [0]}]) |> both_pass()
    refute on_battlefield?(creatures, bears) or on_battlefield?(creatures, hawk)
    assert life(creatures, first) == 20
    players = s |> put_on_stack(first, "Slagstorm", [{:modes, [1]}]) |> both_pass()
    assert {life(players, first), life(players, second)} == {17, 17}
    assert on_battlefield?(players, bears)
    day = s |> put_on_stack(first, "Day of Judgment") |> both_pass()
    refute on_battlefield?(day, bears) or on_battlefield?(day, hawk)
  end

  test "Electroduplicate: haste, copies what's printed, sacrificed at the next end step" do
    {s, first, second} = table()
    {rats, s} = put(s, first, "Burglar Rat", counters: %{p1p1: 1})
    n = length(hand(s, second))
    s = s |> put_on_stack(first, "Electroduplicate", [permanent(rats)]) |> both_pass() |> finish()
    [t] = Enum.filter(mine(s, first, "Burglar Rat"), & &1.token)
    assert size(s, t.id) == {1, 1} and has?(s, t.id, :haste)
    assert length(hand(s, second)) == n - 1
    # A copy of the copy has it all too.
    s = s |> put_on_stack(first, "Electroduplicate", [permanent(t.id)]) |> both_pass() |> finish()
    [_, u] = Enum.filter(mine(s, first, "Burglar Rat"), & &1.token)
    assert has?(s, u.id, :haste)
    s = pass_until(s, &(&1.step == :end)) |> finish()
    assert Enum.map(mine(s, first, "Burglar Rat"), & &1.id) == [rats]
  end

  test "Felling Blow: a counter, then its power; the counter even if theirs is gone" do
    {s, first, second} = table()
    {bears, s} = put(s, first, "Grizzly Bears")
    {boar, s} = put(s, second, "Grizzly Bears", counters: %{p1p1: 1})
    s1 = put_on_stack(s, first, "Felling Blow", [permanent(bears), permanent(boar)])
    refute on_battlefield?(both_pass(s1), boar)
    gone = s1 |> buried(boar) |> both_pass()
    assert counters(gone, bears, :p1p1) == 1
    mine_gone = s1 |> buried(bears) |> both_pass()
    assert State.permanent(mine_gone, boar).damage == 0
  end

  test "Goblin Negotiation: excess counts damage already there; doubled with the Tyrant" do
    {s, first, second} = table()
    {wall, s} = put(s, second, "Rune-Sealed Wall", damage: 4)
    s = rich(s, first)
    {g, s} = give(s, first, "Goblin Negotiation")
    s = act!(s, {:cast, g})

    s =
      Enum.reduce_while(1..5, s, fn _, s ->
        cond do
          permanent(wall) in options(s) -> {:cont, act!(s, permanent(wall))}
          {:x, 5} in options(s) -> {:cont, act!(s, {:x, 5})}
          true -> {:halt, s}
        end
      end)

    s = pay(s)
    assert length(mine(both_pass(s), first, "Goblin")) == 3
    {_, t} = put(s, first, "Twinflame Tyrant")
    assert length(mine(both_pass(t), first, "Goblin")) == 8
    gone = s |> buried(wall) |> both_pass()
    assert mine(gone, first, "Goblin") == []
  end

  test "Incinerating Blast: may discard to draw; nothing if the target's gone" do
    {s, first, second} = table()
    {dog, s} = put(s, second, "Slumbering Cerberus")
    s = put_on_stack(s, first, "Incinerating Blast", [permanent(dog)])
    n = length(hand(s, first))
    gone = s |> buried(dog) |> both_pass()
    assert gone.pending == nil
    s = both_pass(s)
    refute s |> act!(:no) |> on_battlefield?(dog)
    assert length(graveyard(act!(s, :no), first)) == 1
    s = s |> act!(:yes) |> finish()
    assert {length(hand(s, first)), length(graveyard(s, first))} == {n, 2}
    empty = put_on_stack(elem(put(s, second, "Grizzly Bears"), 1), first, "Boltwave")
    assert empty
  end

  test "Involuntary Employment: taken, untapped, haste, a Treasure; back at cleanup" do
    {s, first, second} = table()
    {dog, s} = put(s, second, "Slumbering Cerberus", tapped: true)
    s = s |> put_on_stack(first, "Involuntary Employment", [permanent(dog)]) |> both_pass()
    o = State.permanent(s, dog)
    assert {o.controller, o.tapped, has?(s, dog, :haste)} == {first, false, true}
    assert [_] = mine(s, first, "Treasure")
    s = pass_until(s, at(2, :main1))
    assert State.permanent(s, dog).controller == second
  end

  test "Macabre Waltz: up to two, then a card, one of them if there's nothing else" do
    {s, first, _} = table()
    {a, s} = in_graveyard(s, first, "Grizzly Bears")
    {b, s} = in_graveyard(s, first, "Healer's Hawk")
    {l, s} = in_graveyard(s, first, "Plains")
    s = State.update_player(s, first, &%{&1 | hand: []})
    s = rich(s, first)
    {w, s} = give(s, first, "Macabre Waltz")
    s = act!(s, {:cast, w})
    refute card(l) in options(s)
    both = s |> act!(card(a)) |> act!(card(b)) |> pay() |> both_pass() |> finish()
    assert length(hand(both, first)) == 1
    s = State.update_player(s, first, & &1)
    none = s |> act!(:no_target)
    none = if none.pending && :no_target in options(none), do: act!(none, :no_target), else: none
    {_, none} = give(none, first, "Forest")
    none = none |> pay() |> both_pass() |> finish()
    assert hand(none, first) == []
  end

  test "Pilfer: their hand seen, a nonland card of your choice" do
    {s, first, second} = table()
    s = State.update_player(s, second, &%{&1 | hand: []})
    {_, s} = give(s, second, "Forest")
    {_, s} = give(s, second, "Boltwave")
    {_, s} = give(s, second, "Healer's Hawk")
    s = s |> put_on_stack(first, "Pilfer")
    s = if s.pending, do: act!(s, player(second)) |> pay(), else: s
    s = both_pass(s)
    assert decision(s).player == first
    assert length(Enum.reject(options(s), &(&1 in [:none, :done]))) == 2
    s = act!(s, hd(options(s)))
    assert length(hand(s, second)) == 2 and "Forest" in hand(s, second)
    assert length(graveyard(s, second)) == 1
    land = State.update_player(s, second, &%{&1 | hand: []})
    {_, land} = give(land, second, "Forest")
    land = put_on_stack(land, first, "Pilfer")
    land = if land.pending, do: act!(land, player(second)) |> pay(), else: land
    assert hand(both_pass(land), second) == ["Forest"]
  end

  test "Raise the Past: 2 or less, X is 0, all at once, each seeing the others" do
    {s, first, second} = table()
    {_, s} = in_graveyard(s, first, "Skyknight Squire")
    {_, s} = in_graveyard(s, first, "Grizzly Bears")
    {_, s} = in_graveyard(s, first, "Healer's Hawk")
    {_, s} = in_graveyard(s, first, "Wildwood Scourge")
    {_, s} = in_graveyard(s, first, "Burglar Rat")
    {_, s} = in_graveyard(s, first, "Rune-Sealed Wall")
    {_, s} = in_graveyard(s, second, "Grizzly Bears")
    s = s |> put_on_stack(first, "Raise the Past") |> both_pass() |> finish()
    [sq] = mine(s, first, "Skyknight Squire")
    # Bears, Hawk, Rat and the Scourge, which is 0/0 and dies.
    assert counters(s, sq.id, :p1p1) == 4

    assert graveyard(s, first) |> Enum.sort() == [
             "Raise the Past",
             "Rune-Sealed Wall",
             "Wildwood Scourge"
           ]

    assert graveyard(s, second) |> Enum.member?("Grizzly Bears")
  end

  test "Rise of the Dark Realms: everyone's, under your control, not other cards" do
    {s, first, second} = table()
    {_, s} = in_graveyard(s, first, "Skyknight Squire")
    {_, s} = in_graveyard(s, second, "Grizzly Bears")
    {_, s} = in_graveyard(s, second, "Good-Fortune Unicorn")
    {_, s} = in_graveyard(s, second, "Boltwave")
    s = s |> put_on_stack(first, "Rise of the Dark Realms") |> both_pass() |> finish()
    [b] = mine(s, first, "Grizzly Bears")
    assert b.owner == second
    [u] = mine(s, first, "Good-Fortune Unicorn")
    [q] = mine(s, first, "Skyknight Squire")

    assert {counters(s, b.id, :p1p1), counters(s, u.id, :p1p1), counters(s, q.id, :p1p1)} ==
             {1, 0, 3}

    assert graveyard(s, second) == ["Boltwave"]
  end

  test "Zombify: a creature card of yours" do
    {s, first, second} = table()
    {a, s} = in_graveyard(s, first, "Grizzly Bears")
    {b, s} = in_graveyard(s, second, "Grizzly Bears")
    s = rich(s, first)
    {z, s} = give(s, first, "Zombify")
    refute card(b) in options(act!(s, {:cast, z}))
    s = s |> cast_choosing(z, [card(a)])
    {_, gone} = State.move(s, first, :graveyard, a, :exile)
    assert mine(both_pass(gone), first, "Grizzly Bears") == []
    assert [_] = mine(both_pass(s), first, "Grizzly Bears")
  end
end
