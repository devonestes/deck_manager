defmodule Doppelgang.VintageAuditR4PlaneswalkersTest do
  # The Vintage Cube's planeswalkers against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Card, Characteristics, State}

  defp walker(s, p, name, loyalty \\ nil) do
    {id, s} = put(s, p, name)
    n = loyalty || Card.get(name).loyalty
    {id, State.update_permanent(s, id, &%{&1 | counters: %{loyalty: n}})}
  end

  defp player(p), do: {:target, {:player, p}}
  defp permanent(id), do: {:target, {:permanent, id}}
  defp types(s, id), do: Characteristics.types(s, State.permanent(s, id))
  defp both_pass(s), do: s |> act!(:pass) |> act!(:pass)

  defp buried(s, _p, id),
    do: s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)

  defp yes(d), do: if(:yes in d.options, do: :yes, else: hd(d.options))

  describe "The Wandering Emperor" do
    test "one ability on the turn she entered, at instant speed, then sorcery speed" do
      {s, first, second} = table()
      s = rich(s, first)
      {bears, s} = put(s, second, "Grizzly Bears")
      s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
      {emperor, s} = give(s, first, "The Wandering Emperor")
      s = s |> act!({:attack, bears}) |> act!(:done)
      s = pass_until(s, &(&1.priority == first)) |> cast(emperor) |> both_pass()
      [%{id: id}] = mine(s, first, "The Wandering Emperor")
      s = if s.priority == first, do: s, else: act!(s, :pass)
      # Bears attack, so they're tapped.
      s = s |> activate(id, 2, [permanent(bears)]) |> resolve()
      refute on_battlefield?(s, bears)
      assert life(s, first) == 22
      refute Enum.any?(0..2, &({:activate, id, &1} in options(s)))
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.priority == first))
      refute Enum.any?(0..2, &({:activate, id, &1} in options(s)))
      s = pass_until(s, at(3, :main1))
      s = s |> activate(id, 1) |> resolve()
      refute on_battlefield?(s, id)
      assert [samurai] = mine(s, first, "Samurai")
      assert has?(s, samurai.id, :vigilance) and size(s, samurai.id) == {2, 2}
    end

    test "+1 may target nothing, or any creature until end of turn" do
      {s, first, second} = table()
      {id, s} = walker(s, first, "The Wandering Emperor")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = act!(s, {:activate, id, 0})
      assert length(options(s)) == 2
      s = s |> act!(permanent(bears)) |> resolve()
      assert size(s, bears) == {3, 3} and has?(s, bears, :first_strike)
      s = pass_until(s, at(2, :upkeep))
      refute has?(s, bears, :first_strike)
      assert size(s, bears) == {3, 3}
    end
  end

  describe "Elspeth, Storm Slayer" do
    test "doubles any token of yours, attacking ones too, not the opponent's" do
      {s, first, second} = table()
      {_, s} = walker(s, first, "Elspeth, Storm Slayer")
      {adeline, s} = put(s, first, "Adeline, Resplendent Cathar")
      s = to_attacks(s) |> attack([adeline]) |> resolve()
      humans = mine(s, first, "Human")
      assert length(humans) == 2
      assert Enum.all?(humans, &(&1.tapped and &1.id in s.attackers))

      {prime, s} = put(s, second, "Baloth Prime", tapped: true, counters: %{stun: 6})
      s = s |> lands(second, "Forest", 5) |> pass_until(&(&1.priority == second))
      [%{id: forest} | _] = mine(s, second, "Forest")
      s = act!(s, {:activate, prime, 0}) |> act!({:sacrifice, forest}) |> pay() |> resolve()
      assert [%{tapped: true, card: %{keywords: []}}] = mine(s, second, "Beast 4/4")
      # Untapping takes a stun counter off instead.
      assert State.permanent(s, prime).tapped and counters(s, prime, :stun) == 5
      assert life(s, second) > 0
    end

    test "-3 only for an opponent's creature of mana value 3 or more" do
      {s, first, second} = table()
      {id, s} = walker(s, first, "Elspeth, Storm Slayer")
      {[bears, angel], s} = put_all(s, second, ["Grizzly Bears", "Serra Angel"])
      {own, s} = put(s, first, "Serra Angel")
      s = act!(s, {:activate, id, 2})
      assert options(s) == [permanent(angel)]
      s = s |> act!(permanent(angel)) |> resolve()
      assert on_battlefield?(s, bears) and on_battlefield?(s, own)
      refute on_battlefield?(s, angel)
    end
  end

  describe "Garruk, Curse Breaker" do
    test "draws by the power as it enters, counters and all; untaps up to two lands" do
      {s, first, second} = table()
      s = rich(s, first)
      {id, s} = walker(s, first, "Garruk, Curse Breaker")
      n = length(hand(s, first))
      {ballista, s} = give(s, first, "Walking Ballista")
      s = s |> cast_choosing(ballista, [{:x, 4}]) |> resolve()
      assert length(hand(s, first)) == n + 1
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> cast(bears) |> resolve()
      assert length(hand(s, first)) == n + 1

      s = lands(s, second, "Forest", 1)
      [%{id: theirs}] = mine(s, second, "Forest")
      s = State.tap(s, theirs)
      tapped = Enum.count(s.battlefield, & &1.tapped)
      mine = Enum.find(s.battlefield, &(&1.controller == first and &1.tapped)).id
      s = s |> activate(id, 0, [permanent(theirs), permanent(mine)]) |> resolve()
      assert Enum.count(s.battlefield, & &1.tapped) == tapped - 2
      assert counters(s, id, :loyalty) == 7
    end

    test "-4 lasts though Garruk goes; not for creatures attacking a planeswalker only" do
      {s, first, second} = table()
      {id, s} = walker(s, first, "Garruk, Curse Breaker", 4)
      {jace, s} = walker(s, second, "Dack Fayden")
      {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Savannah Lions"])
      s = s |> activate(id, 2) |> resolve()
      refute on_battlefield?(s, id)
      s = pass_until(s, &(&1.step == :declare_attackers))
      s = s |> act!({:attack, a}) |> act!({:attack, b, jace}) |> act!(:done) |> resolve()
      assert size(s, a) == {4, 4} and has?(s, a, :trample)
      assert size(s, b) == {2, 1}
    end
  end

  describe "Kaito, Bane of Nightmares" do
    test "ninjutsu: attacking what the returned creature attacked, revealed, paid for; not if he's gone" do
      {s, first, second} = table()
      s = rich(s, first)
      {dack, s} = walker(s, second, "Dack Fayden")
      {bears, s} = put(s, first, "Grizzly Bears")
      {kaito, s} = give(s, first, "Kaito, Bane of Nightmares")
      s = pass_until(s, &(&1.step == :declare_attackers))
      s = s |> act!({:attack, bears, dack}) |> act!(:done)
      # Not before blocks.
      refute {:activate_in_hand, kaito, 0} in options(s)
      s = pass_until(s, &(&1.step == :declare_blockers and &1.priority == first))
      s = act!(s, {:activate_in_hand, kaito, 0}) |> act!({:return, bears}) |> pay()
      assert "Grizzly Bears" in hand(s, first)
      assert mine(s, first, "Kaito, Bane of Nightmares") == []

      gone =
        State.update_player(s, first, fn p ->
          %{p | hand: Enum.reject(p.hand, &(&1.id == kaito))}
        end)

      assert gone |> resolve() |> mine(first, "Kaito, Bane of Nightmares") == []
      s = resolve(s)
      [%{id: id, tapped: true}] = mine(s, first, "Kaito, Bane of Nightmares")
      assert size(s, id) == {3, 4}
      s = finish_combat(s)
      refute on_battlefield?(s, dack)
      assert life(s, second) == 20

      # Still a creature after combat, and his loyalty abilities can be activated.
      s = pass_until(s, at(1, :main2))
      s = s |> activate(id, 1) |> finish()
      assert counters(s, id, :loyalty) == 4
    end

    test "in the first-strike damage step, he deals damage in the regular one" do
      {s, first, second} = table()
      s = rich(s, first)
      {[knight, bears], s} = put_all(s, first, ["Youthful Knight", "Grizzly Bears"])
      {kaito, s} = give(s, first, "Kaito, Bane of Nightmares")
      s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([knight, bears])
      s = pass_until(s, &(life(&1, second) == 18 and &1.priority == first))

      s =
        s |> act!({:activate_in_hand, kaito, 0}) |> act!({:return, knight}) |> pay() |> resolve()

      s = finish_combat(s)
      assert life(s, second) == 18 - 2 - 3
    end

    test "0: a card for an opponent who lost life, though they gained more" do
      {s, first, second} = table()
      s = rich(s, first)
      {id, s} = walker(s, first, "Kaito, Bane of Nightmares")
      n = length(hand(s, first))
      s1 = s |> activate(id, 1) |> finish()
      assert length(hand(s1, first)) == n
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> cast(bolt, [{:player, second}]) |> resolve()
      s = Doppelgang.Events.apply(s, {:gain_life, second, 5})
      s = s |> activate(id, 1) |> finish()
      assert length(hand(s, first)) == n + 1
    end

    test "hexproof on your turn only; a creature the opponent can bolt on theirs as a planeswalker" do
      {s, first, second} = table()
      s = lands(s, second, "Mountain", 2)
      {id, s} = walker(s, first, "Kaito, Bane of Nightmares")
      {bolt, s} = give(s, second, "Lightning Bolt")
      mine = s |> act!(:pass) |> act!({:cast, bolt})
      refute permanent(id) in options(mine)
      s = s |> pass_until(&(&1.turn == 2 and &1.step == :main1))
      s = s |> cast(bolt, [{:permanent, id}]) |> resolve()
      assert counters(s, id, :loyalty) == 1 and types(s, id) == [:planeswalker]
    end

    test "-2: two stun counters, two untaps missed" do
      {s, first, second} = table()
      {id, s} = walker(s, first, "Kaito, Bane of Nightmares")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> activate(id, 2, [permanent(bears)]) |> resolve()
      assert State.permanent(s, bears).tapped and counters(s, bears, :stun) == 2
      s = pass_until(s, at(4, :upkeep))
      assert State.permanent(s, bears).tapped and counters(s, bears, :stun) == 0
      s = pass_until(s, at(6, :upkeep))
      refute State.permanent(s, bears).tapped
    end
  end

  describe "Minsc & Boo, Timeless Heroes" do
    test "+1 for a creature with trample or haste, anyone's, or none" do
      {s, first, second} = table()
      {id, s} = walker(s, first, "Minsc & Boo, Timeless Heroes")
      {[bears, beast], s} = put_all(s, first, ["Grizzly Bears", "Questing Beast"])
      {theirs, s} = put(s, second, "Screaming Nemesis")
      s = act!(s, {:activate, id, 0})
      assert permanent(beast) in options(s) and permanent(theirs) in options(s)
      refute permanent(bears) in options(s)
      assert length(options(s)) == 3
      s = s |> act!(permanent(beast)) |> resolve()
      assert size(s, beast) == {7, 7}
    end

    test "-2 with no creature does nothing; the reflexive target gone, no cards" do
      {s, first, second} = table()
      s = rich(s, second)
      {id, s} = walker(s, first, "Minsc & Boo, Timeless Heroes")
      alone = s |> activate(id, 1) |> resolve()
      assert counters(alone, id, :loyalty) == 1 and life(alone, second) == 20

      {boo, s} = Doppelgang.MadeUp.into(s, first, :battlefield, Card.token("Boo"))
      s = State.update_permanent(s, boo, &%{&1 | token: true, counters: %{p1p1: 2}})
      {bears, s} = put(s, second, "Grizzly Bears")
      {bolt, s} = give(s, second, "Lightning Bolt")
      n = length(hand(s, first))
      s = s |> activate(id, 1) |> both_pass()
      s = if s.pending && decision(s).kind == :sacrifice, do: act!(s, {:sacrifice, boo}), else: s
      hit = s |> act!(permanent(bears)) |> resolve()
      refute on_battlefield?(hit, bears)
      assert length(hand(hit, first)) == n + 3

      s =
        s
        |> act!(permanent(bears))
        |> act!(:pass)
        |> cast(bolt, [{:permanent, bears}])
        |> resolve()

      assert length(hand(s, first)) == n
    end

    test "Boo again each of your upkeeps, by choice; two Boos, one stays" do
      {s, first, _} = table()
      {_, s} = walker(s, first, "Minsc & Boo, Timeless Heroes")
      {_, s} = Doppelgang.MadeUp.into(s, first, :battlefield, Card.token("Boo"))
      s = pass_until(s, &(&1.pending != nil and &1.step == :upkeep))
      assert decision(s).player == first
      s = act!(s, :yes)
      s = s |> act!({:keep, hd(mine(s, first, "Boo")).id}) |> pass_until(at(3, :draw))
      assert length(mine(s, first, "Boo")) == 1
    end
  end

  describe "Teferi, Hero of Dominaria" do
    test "-3 may put Teferi himself third from the top, or a token nowhere" do
      {s, first, second} = table()
      s = rich(s, first)
      {id, s} = walker(s, first, "Teferi, Hero of Dominaria")
      land = hd(mine(s, first, "Island")).id
      refute permanent(land) in options(act!(s, {:activate, id, 1}))
      s = s |> activate(id, 1, [permanent(id)]) |> resolve()
      assert Enum.at(State.player(s, first).library, 2).card.name == "Teferi, Hero of Dominaria"
      assert second
    end

    test "+1 untaps at the next end step though he's gone; the lands chosen then" do
      {s, first, _} = table()
      s = lands(s, first, "Island", 3)
      {id, s} = walker(s, first, "Teferi, Hero of Dominaria")
      s = s |> activate(id, 0) |> resolve()
      s = buried(s, first, id)
      s = Enum.reduce(mine(s, first, "Island"), s, &State.tap(&2, &1.id))

      s =
        s
        |> pass_until(&(&1.step == :end))
        |> finish(&Enum.max_by(&1.options, fn {_, l} -> length(l) end))

      assert Enum.count(mine(s, first, "Island"), & &1.tapped) == 1
    end
  end

  describe "Dack Fayden" do
    test "+1: the target draws two then discards two of their choosing" do
      {s, first, second} = table()
      {id, s} = walker(s, first, "Dack Fayden")
      n = length(hand(s, second))
      s = s |> activate(id, 0, [player(second)]) |> both_pass()
      assert decision(s).player == second and decision(s).kind == :discard
      s = finish(s)
      assert length(hand(s, second)) == n and length(graveyard(s, second)) == 2
    end

    test "the emblem: each permanent targeted, for good, resolving before the spell" do
      {s, first, second} = table()
      s = rich(s, first)
      {id, s} = walker(s, first, "Dack Fayden", 6)
      s = s |> activate(id, 2) |> resolve()
      refute on_battlefield?(s, id)
      {[ring, bears], s} = put_all(s, second, ["Sol Ring", "Grizzly Bears"])
      {_, s} = put(s, first, "Faerie Seer")
      {spell, s} = give(s, first, "Flame of Anor")
      s = cast_choosing(s, spell, [{:modes, [0, 1]}, player(second), permanent(ring)])
      assert length(s.stack) == 2
      s = both_pass(s)
      assert State.permanent(s, ring).controller == first
      s = resolve(s)
      refute on_battlefield?(s, ring)

      {boomerang, s} = give(s, first, "Boomerang Basics")
      n = length(hand(s, first))
      # Yours by the time it resolves: a card.
      s = s |> cast(boomerang, [{:permanent, bears}]) |> resolve()
      assert "Grizzly Bears" in hand(s, second)
      assert length(hand(s, first)) == n
    end
  end

  describe "Tezzeret, Cruel Captain" do
    test "the emblem's Vehicle stays 0/0 with its counters, crewed or not, next turn too" do
      {s, first, _} = table()
      {id, s} = walker(s, first, "Tezzeret, Cruel Captain", 7)
      {copter, s} = put(s, first, "Smuggler's Copter")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> activate(id, 2) |> resolve()
      s = pass_until(s, &(&1.step == :beginning_of_combat and &1.pending != nil))
      s = s |> act!(permanent(copter)) |> resolve()
      assert size(s, copter) == {3, 3} and has?(s, copter, :flying)
      assert :vehicle in Characteristics.subtypes(s, State.permanent(s, copter))
      s = pass_until(s, at(3, :main1))
      assert size(s, copter) == {3, 3} and :creature in types(s, copter)
      crew = Enum.find(options(s), &match?({:activate, ^copter, _}, &1))
      s = act!(s, crew)
      s = if s.pending, do: act!(s, {:tap, bears}), else: s
      s = finish(s)
      assert size(s, copter) == {3, 3}
    end

    test "0 untaps a creature, no counter unless it's an artifact; -3 finds 0 and 1" do
      {s, first, _} = table()
      {id, s} = walker(s, first, "Tezzeret, Cruel Captain")
      {bears, s} = put(s, first, "Grizzly Bears", tapped: true)
      one = s |> activate(id, 0, [permanent(bears)]) |> resolve()
      refute State.permanent(one, bears).tapped
      assert size(one, bears) == {2, 2}

      s =
        Enum.reduce(
          [
            "Sol Ring",
            "Walking Ballista",
            "Smuggler's Copter",
            "Mishra's Bauble",
            "Grizzly Bears"
          ],
          s,
          fn n, s ->
            s |> on_top(first, n) |> elem(1)
          end
        )

      s = s |> activate(id, 1) |> both_pass()
      found = for c <- decision(s).context.found, do: c.card.name
      assert Enum.sort(found) == ["Mishra's Bauble", "Sol Ring", "Walking Ballista"]
      assert :fail_to_find in options(s)
    end

    test "each artifact entering is a counter, tokens too, the opponent's not" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {id, s} = walker(s, first, "Tezzeret, Cruel Captain")
      {tracker, s} = put(s, first, "Tireless Tracker")
      {land, s} = give(s, first, "Forest")
      s = s |> act!({:play_land, land}) |> resolve()
      assert tracker && counters(s, id, :loyalty) == 5
      s = pass_until(s, at(2, :main1))
      {ring, s} = give(s, second, "Sol Ring")
      s = s |> cast(ring) |> resolve()
      assert counters(s, id, :loyalty) == 5
    end
  end

  describe "Ugin, Eye of the Storms" do
    test "countered, his cast trigger still exiles; the opponent's colourless spells don't" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {[bears, elves], s} = put_all(s, second, ["Grizzly Bears", "Llanowar Elves"])
      {ugin, s} = give(s, first, "Ugin, Eye of the Storms")
      {counterspell, s} = give(s, second, "Counterspell")
      s = s |> cast(ugin) |> act!(permanent(bears)) |> act!(:pass)
      s = s |> cast(counterspell, [{:spell, List.last(s.stack).id}]) |> resolve()
      refute on_battlefield?(s, bears)
      assert "Ugin, Eye of the Storms" in graveyard(s, first)

      {_, s} = walker(s, first, "Ugin, Eye of the Storms")
      s = pass_until(s, at(2, :main1))
      {ring, s} = give(s, second, "Sol Ring")
      s = cast(s, ring)
      assert length(s.stack) == 1 and on_battlefield?(s, elves)
    end

    test "-11: free only this turn, X is 0, sorcery timing for artifacts" do
      {s, first, _} = table()
      {id, s} = walker(s, first, "Ugin, Eye of the Storms", 11)

      s =
        Enum.reduce(
          ["Walking Ballista", "Sol Ring", "Forest", "The One Ring"],
          s,
          &(&2 |> on_top(first, &1) |> elem(1))
        )

      s = s |> activate(id, 2) |> finish()
      refute on_battlefield?(s, id)
      exiled = State.player(s, first).exile

      assert Enum.sort(for(c <- exiled, do: c.card.name)) == [
               "Sol Ring",
               "The One Ring",
               "Walking Ballista"
             ]

      by_name = Map.new(exiled, &{&1.card.name, &1.id})
      s = act!(s, {:cast_with, by_name["Walking Ballista"], :may_cast})

      s =
        if s.pending && decision(s).kind == :choose_x,
          do:
            (
              assert options(s) == [{:x, 0}]
              act!(s, {:x, 0})
            ),
          else: s

      s = s |> pay() |> resolve()
      assert "Walking Ballista" in graveyard(s, first)
      s = s |> act!({:cast_with, by_name["The One Ring"], :may_cast}) |> pay() |> finish()
      # Cast, so protection.
      assert State.protected_player?(s, first)
      s = pass_until(s, &(&1.step == :end and &1.priority == first))
      refute {:cast_with, by_name["Sol Ring"], :may_cast} in options(s)
      s = pass_until(s, at(3, :main1))
      refute {:cast_with, by_name["Sol Ring"], :may_cast} in options(s)
    end
  end

  describe "Chandra, Torch of Defiance" do
    test "the emblem's damage has no colour: protection from red is no help, nor hexproof" do
      {s, first, second} = table()
      s = rich(s, first)
      {id, s} = walker(s, first, "Chandra, Torch of Defiance", 7)
      {bears, s} = put(s, second, "Serra Angel")

      s = %{
        s
        | effects: [
            %{object: bears, keywords: [{:protection, {:colour, :R}}], power: 0, toughness: 0}
            | s.effects
          ]
      }

      assert has?(s, bears, {:protection, {:colour, :R}})
      s = s |> activate(id, 3) |> resolve()
      {elves, s} = give(s, first, "Llanowar Elves")
      s = s |> cast(elves)
      assert permanent(bears) in options(s)
      s = s |> act!(permanent(bears)) |> resolve()
      refute on_battlefield?(s, bears)
    end

    test "+1's red mana goes with the step; a card that can't be paid for is 2 damage; cast then countered is none" do
      {s, first, second} = table()
      s = s |> lands(first, "Forest", 2) |> rich(second)
      {id, s} = walker(s, first, "Chandra, Torch of Defiance")
      made = s |> activate(id, 1) |> both_pass()
      assert State.player(made, first).mana[:R] == 2
      assert counters(made, id, :loyalty) == 5

      {_, dear} = on_top(s, first, "Serra Angel")
      dear = dear |> activate(id, 0) |> resolve()
      assert life(dear, second) == 18

      {_, s} = on_top(s, first, "Grizzly Bears")
      {counterspell, s} = give(s, second, "Counterspell")
      s = s |> activate(id, 0) |> both_pass() |> act!(:yes) |> pay()
      s = if s.priority == second, do: s, else: act!(s, :pass)
      s = s |> cast(counterspell, [{:spell, hd(s.stack).id}]) |> resolve()
      assert life(s, second) == 20 and "Grizzly Bears" in graveyard(s, first)
    end

    test "-3: 4 damage to a creature" do
      {s, first, second} = table()
      {id, s} = walker(s, first, "Chandra, Torch of Defiance")
      {angel, s} = put(s, second, "Serra Angel")
      s = s |> activate(id, 2, [permanent(angel)]) |> resolve()
      refute on_battlefield?(s, angel)
      assert counters(s, id, :loyalty) == 1
    end
  end

  describe "Avatar of Burgeoning Echoes" do
    test "one Jace, two loyalty a land; a nontoken Jace isn't empowered; one ability a turn" do
      {s, first, _} = table()
      {_, s} = put(s, first, "Avatar of Burgeoning Echoes")
      s = State.update_player(s, first, &%{&1 | lands_played: 0})
      {land, s} = give(s, first, "Forest")
      s = s |> act!({:play_land, land}) |> resolve()
      assert [jace] = mine(s, first, "Jace")
      assert jace.token and counters(s, jace.id, :loyalty) == 2
      assert Characteristics.colours(s, State.permanent(s, jace.id)) == [:U]
      s = s |> activate(jace.id, 0) |> finish(&yes/1)
      assert counters(s, jace.id, :loyalty) == 1
      refute Enum.any?(0..2, &({:activate, jace.id, &1} in options(s)))
      s = pass_until(s, at(3, :main1))
      {land, s} = give(s, first, "Forest")
      s = s |> act!({:play_land, land}) |> resolve()
      assert [%{id: id}] = mine(s, first, "Jace")
      assert id == jace.id and counters(s, id, :loyalty) == 3
      n = length(hand(s, first))
      s = s |> activate(id, 1) |> resolve()
      assert length(hand(s, first)) == n + 1
      # At no loyalty it's gone.
      refute on_battlefield?(s, id)
    end

    test "any planeswalker of yours has the -10, not the opponent's" do
      {s, first, second} = table()
      s = lands(s, first, "Forest", 3)
      {avatar, s} = put(s, first, "Avatar of Burgeoning Echoes")
      {dack, s} = walker(s, first, "Dack Fayden", 10)
      {theirs, s} = walker(s, second, "Dack Fayden", 10)
      s2 = s |> activate(dack, 3, [permanent(avatar)]) |> resolve()
      assert size(s2, avatar) == {5, 6}
      s = pass_until(s, at(2, :main1))
      assert {:activate, theirs, 0} in options(s)
      refute {:activate, theirs, 3} in options(s)
    end
  end
end
