defmodule Doppelgang.NeoAuditA1MoreTest do
  # Cards of Kamigawa: Neon Dynasty with each other and in combat, against their text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, MadeUp, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)

  defp say(answers),
    do: fn %{options: options} -> Enum.find(answers, hd(options), &(&1 in options)) end

  defp respond(s, p, name, targets) do
    {id, s} = give(s, p, name)
    s = s |> rich(p) |> pass_until(&(&1.priority == p)) |> cast(id, targets)
    depth = length(s.stack)
    pass_until(s, &(length(&1.stack) < depth or &1.pending != nil))
  end

  # The first player's second turn, their hand empty.
  defp later do
    {s, a, b} = start()
    s = pass_until(s, at(3, :main1))
    {State.update_player(s, a, &%{&1 | hand: []}), a, b}
  end

  defp ninjutsu(s, card, attacker),
    do: s |> act!({:activate_in_hand, card, 0}) |> act!({:return, attacker}) |> pay()

  describe "Hidetsugu, Devouring Chaos" do
    test "with an empty library nothing is exiled and nothing damaged" do
      {s, a, _} = later()
      {hide, s} = put(s, a, "Hidetsugu, Devouring Chaos")
      s = State.update_player(s, a, &%{&1 | library: []})
      s = s |> rich(a) |> activate(hide, 1) |> act!(:pass) |> act!(:pass)
      assert s.stack == [] and s.pending == nil
    end

    test "gone before the damage, it's still what deals it" do
      {s, a, b} = later()
      {hide, s} = put(s, a, "Hidetsugu, Devouring Chaos")
      {_, s} = on_top(s, a, "Serra Angel")
      s = s |> rich(a) |> activate(hide, 1) |> act!(:pass) |> act!(:pass)
      s = act!(s, {:target, {:player, b}})
      s = s |> respond(a, "Murder", [{:permanent, hide}]) |> resolve()
      assert life(s, b) == 15
    end
  end

  describe "ninjutsu" do
    test "attacks the planeswalker the returned creature attacked" do
      {s, a, b} = later()
      s = rich(s, a)
      {bears, s} = put(s, a, "Grizzly Bears")
      {lili, s} = put(s, b, "Liliana of the Veil", counters: %{loyalty: 6})
      {card, s} = give(s, a, "Mukotai Ambusher")
      s = to_attacks(s)
      s = act!(s, Enum.find(options(s), &match?({:attack, ^bears, _}, &1))) |> act!(:done)
      s = pass_until(s, &(&1.step == :declare_blockers and &1.priority == a))
      s = s |> ninjutsu(card, bears) |> resolve() |> pass_until(&(&1.step == :end_of_combat))
      assert counters(s, lili, :loyalty) == 3
      assert {life(s, a), life(s, b)} == {23, 20}
    end

    test "in the first-strike damage step, the Prowler deals damage in the second" do
      {s, a, b} = later()
      s = rich(s, a)
      first = MadeUp.card("Quick One {W}\nCreature — Knight 1/1\nFirst strike")
      {quick, s} = MadeUp.into(s, a, :battlefield, first)
      {card, s} = give(s, a, "Nezumi Prowler")
      s = s |> to_attacks() |> act!({:attack, quick}) |> act!(:done)
      s = pass_until(s, &(life(&1, b) == 19 and &1.priority == a))
      s = ninjutsu(s, card, quick)
      s = finish(s)
      [prowler] = mine(s, a, "Nezumi Prowler")
      assert has?(s, prowler.id, :deathtouch)
      s = pass_until(s, &(&1.step == :end_of_combat))
      assert {life(s, a), life(s, b)} == {23, 16}
    end
  end

  test "Leech Gauntlet on a lifelinker: life once; the Vehicle it's on stops being a creature" do
    {s, a, b} = later()
    s = rich(s, a)
    {leech, s} = put(s, a, "Leech Gauntlet")
    {suit, s} = put(s, a, "Brute Suit")
    {bears, s} = put(s, a, "Grizzly Bears")
    s = act!(s, {:activate, suit, 0})
    s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "#{bears}")))
    s = if s.pending, do: act!(s, :done), else: s
    s = s |> resolve() |> activate(leech, 0, [perm(suit)]) |> resolve()
    assert State.permanent(s, leech).attached_to == suit
    s = s |> to_attacks() |> act!({:attack, suit}) |> act!(:done)
    s = pass_until(s, &(&1.step == :end_of_combat))
    assert {life(s, a), life(s, b)} == {24, 16}
    s = pass_until(s, at(4, :upkeep))
    refute Characteristics.creature?(s, State.permanent(s, suit))
    assert State.permanent(s, leech).attached_to == nil
    assert Characteristics.creature?(s, State.permanent(s, leech))
  end

  test "Mukotai Soulripper gone, the sacrifice may still be made for nothing" do
    {s, a, _} = later()
    {ripper, s} = put(s, a, "Mukotai Soulripper")
    {bears, s} = put(s, a, "Grizzly Bears")
    {mox, s} = put(s, a, "Mox Pearl")
    s = act!(s, {:activate, ripper, 0})
    s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "#{bears}")))
    s = if s.pending, do: act!(s, :done), else: s
    s = s |> resolve() |> to_attacks() |> act!({:attack, ripper}) |> act!(:done)
    s = respond(s, a, "Disenchant", [{:permanent, ripper}])
    s = finish(s, say([:yes, {:sacrifice, mox}]))
    refute on_battlefield?(s, mox) or on_battlefield?(s, ripper)
  end

  test "Assassin's Ink: one permanent that's both takes off {2}, never the {B}{B}" do
    {s, a, b} = table()
    {_, s} = MadeUp.into(s, a, :battlefield, MadeUp.card("Odd Shrine {2}\nArtifact Enchantment"))
    {_, s} = put(s, b, "Grizzly Bears")
    {ink, s} = give(s, a, "Assassin's Ink")
    refute {:cast, ink} in options(lands(s, a, "Swamp", 1))
    refute {:cast, ink} in options(lands(s, a, "Island", 4))
    assert {:cast, ink} in options(lands(s, a, "Swamp", 2))
  end

  test "Undercity Scrounger: a creature exiled instead of dying doesn't count" do
    {s, a, b} = later()
    {scrounger, s} = put(s, a, "Undercity Scrounger")
    {_, s} = put(s, b, "Grizzly Bears")
    {mal, s} = give(s, a, "Malicious Malfunction")
    s = s |> rich(a) |> cast(mal) |> resolve()
    assert mine(s, b, "Grizzly Bears") == []
    refute {:activate, scrounger, 0} in options(s)
    {token, s} = put(s, a, "Ornithopter", token: true)
    s = %{s | effects: []}
    s = s |> respond(a, "Murder", [{:permanent, token}])
    s = s |> activate(scrounger, 0) |> resolve()
    assert [%{card: %{name: "Treasure"}}] = tokens(s, a)
  end

  test "High-Speed Hoverbike in the opponent's combat, tapping nothing or a creature" do
    {s, a, b} = start()
    {serra, s} = put(s, b, "Serra Angel")
    s = pass_until(s, &(&1.turn == 2 and &1.step == :beginning_of_combat and &1.priority == a))
    {bike, s} = give(s, a, "High-Speed Hoverbike")
    s = lands(s, a, "Island", 2)
    s = s |> cast(bike) |> act!(:pass) |> act!(:pass)
    assert length(options(s)) == 2
    s = s |> act!(perm(serra)) |> resolve()
    assert State.permanent(s, serra).tapped
  end

  test "Patchwork Automaton: its ward unpaid, the spell is countered; grows only for artifacts" do
    {s, a, b} = table()
    {auto, s} = put(s, b, "Patchwork Automaton")
    {murder, s} = give(s, a, "Murder")
    s = s |> lands(a, "Swamp", 3) |> cast(murder, [{:permanent, auto}]) |> finish()
    assert on_battlefield?(s, auto)

    {mine, s} = put(s, a, "Patchwork Automaton")
    {beetle, s} = give(s, a, "Virus Beetle")
    {chef, s} = give(s, a, "Dockside Chef")
    s = s |> rich(a) |> cast(beetle) |> finish() |> cast(chef) |> finish()
    assert counters(s, mine, :p1p1) == 1 and counters(s, auto, :p1p1) == 0
  end

  test "small ones: what enters, pumps, crews and finds as printed" do
    {s, a, b} = later()
    {infil, s} = put(s, a, "Inkrise Infiltrator")

    s =
      s
      |> rich(a)
      |> activate(infil, 0)
      |> resolve()
      |> rich(a)
      |> activate(infil, 0)
      |> resolve()

    assert size(s, infil) == {5, 6}

    {beetle, s} = give(s, a, "Virus Beetle")
    n = length(hand(s, b))
    s = s |> rich(a) |> cast(beetle) |> finish()
    assert length(hand(s, b)) == n - 1

    {drone, s} = give(s, a, "Searchlight Companion")
    s = s |> rich(a) |> cast(drone) |> finish()
    assert [%{card: %{name: "Spirit" <> _}} = spirit] = tokens(s, a)
    refute has?(s, spirit.id, :flying)
    assert Characteristics.colours(s, spirit) == []

    {ground, s} = give(s, a, "Ecologist's Terrarium")
    {_, s} = on_top(s, a, "Eiganjo, Seat of the Empire")
    s = s |> rich(a) |> cast(ground) |> finish(say([:yes]))
    assert "Plains" in hand(s, a) and "Eiganjo, Seat of the Empire" not in hand(s, a)
    [ground] = mine(s, a, "Ecologist's Terrarium")
    s = s |> rich(a) |> activate(ground.id, 0, [perm(spirit.id)]) |> resolve()
    assert size(s, spirit.id) == {2, 2}
    assert mine(s, a, "Ecologist's Terrarium") == []

    s = pass_until(s, at(4, :main1))
    {suit, s} = put(s, a, "Brute Suit")
    s = pass_until(s, at(5, :main1))
    s = act!(s, {:activate, suit, 0})
    s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "#{infil}")))
    s = if s.pending, do: act!(s, :done), else: s

    s =
      s
      |> resolve()
      |> pass_until(&(&1.step == :declare_attackers))
      |> act!({:attack, suit})
      |> act!(:done)

    refute State.permanent(s, suit).tapped
  end

  test "Twisted Embrace on an Equipment creature stays as it's attached, without the bonus" do
    {s, a, b} = table()
    {leech, s} = put(s, a, "Leech Gauntlet")
    {bears, s} = put(s, a, "Grizzly Bears")
    {_, s} = put(s, b, "Serra Angel")
    {embrace, s} = give(s, a, "Twisted Embrace")
    s = s |> rich(a) |> cast(embrace, [{:permanent, leech}]) |> finish()
    assert size(s, leech) == {3, 3}
    s = s |> activate(leech, 0, [perm(bears)]) |> resolve()
    assert length(mine(s, a, "Twisted Embrace")) == 1
    assert size(s, bears) == {2, 2}
    # The Aura is on the Equipment, but the Equipment modifies the Bears.
    assert State.permanent(s, leech).attached_to == bears
  end

  test "Return to Action on a Saga that became a creature: it's back as the Saga, its lore anew" do
    {s, a, _} = later()
    {memory, s} = put(s, a, "Memory of Toshiro")
    {ret, s} = give(s, a, "Return to Action")
    s = s |> rich(a) |> cast(ret, [{:permanent, memory}]) |> resolve()
    s = s |> respond(a, "Murder", [{:permanent, memory}]) |> finish()
    assert [%{tapped: true, counters: %{lore: 1}}] = mine(s, a, "Life of Toshiro Umezawa")
  end

  test "Roadside Reliquary: a card for each" do
    for {names, n} <- [{[], 0}, {["Mox Pearl"], 1}, {["Mox Pearl", "Dockside Chef"], 2}] do
      {s, a, _} = table()
      {land, s} = put(s, a, "Roadside Reliquary")
      {_, s} = put_all(s, a, names)
      before = length(hand(s, a))
      s = s |> rich(a) |> activate(land, 1) |> resolve()
      assert length(hand(s, a)) == before + n
    end
  end

  test "Mirror Box: two of a legendary creature get +1/+1 for that and +1/+1 for each other" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Mirror Box")
    {[x, _y], s} = put_all(s, a, ["Tatsunari, Toad Rider", "Tatsunari, Toad Rider"])
    {theirs, s} = put(s, b, "Tatsunari, Toad Rider")
    s = act!(s, :pass)
    assert size(s, x) == {5, 5} and size(s, theirs) == {3, 3}
    {nameless, s} = put(s, a, "Grizzly Bears")
    {_, s} = put(s, a, "Grizzly Bears", token: true)
    assert size(s, nameless) == {3, 3}
  end

  test "Reckoner Shakedown with an empty hand and nothing to put counters on" do
    {s, a, b} = table()
    s = State.update_player(s, b, &%{&1 | hand: []})
    {shake, s} = give(s, a, "Reckoner Shakedown")
    s = s |> rich(a) |> cast(shake, [{:player, b}]) |> finish()
    assert "Reckoner Shakedown" in graveyard(s, a)
  end
end
