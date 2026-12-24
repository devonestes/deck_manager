defmodule Doppelgang.NextSharedLastTest do
  # Single rules of the last cards of the shared list.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  # Takes the first option of each choice and passes, until a choice of `kind` is asked.
  defp until(s, kind) do
    case decision(s) do
      %{kind: ^kind} -> s
      %{kind: :priority} -> s |> act!(:pass) |> until(kind)
      %{options: [option | _]} -> s |> act!(option) |> until(kind)
    end
  end

  defp library(s, p), do: for(o <- State.player(s, p).library, do: o.card.name)

  describe "Ilharg, the Raze-Boar: into its owner's library third from the top (401.4)" do
    test "when it's put into exile from the battlefield" do
      {s, a, b} = table()
      s = lands(s, b, "Plains", 1)
      {boar, s} = put(s, a, "Ilharg, the Raze-Boar")
      {path, s} = give(s, b, "Path to Exile")
      s = s |> act!(:pass) |> cast(path, [{:permanent, boar}])
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      s = s |> act!(:yes) |> finish()

      assert Enum.at(library(s, a), 2) == "Ilharg, the Raze-Boar" and
               State.player(s, a).exile == []
    end

    test "when it dies, or not" do
      {s, a, b} = table()
      s = lands(s, b, "Mountain", 2)
      {boar, s} = put(s, a, "Ilharg, the Raze-Boar")
      {bolts, s} = Enum.map_reduce(1..2, s, fn _, s -> give(s, b, "Lightning Bolt") end)
      s = act!(s, :pass)
      s = Enum.reduce(bolts, s, &cast(&2, &1, [{:permanent, boar}]))
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      declined = s |> act!(:no) |> finish()
      assert graveyard(declined, a) == ["Ilharg, the Raze-Boar"]
      s = s |> act!(:yes) |> finish()
      assert Enum.at(library(s, a), 2) == "Ilharg, the Raze-Boar" and graveyard(s, a) == []
    end
  end

  test "Jodah, the Unifier: +X/+X for legendary creatures; a legendary spell cascades (702.85a)" do
    {s, a, _} = table()
    s = rich(s, a)
    {jodah, s} = put(s, a, "Jodah, the Unifier")
    {bears, s} = put(s, a, "Grizzly Bears")
    assert size(s, jodah) == {6, 6} and size(s, bears) == {2, 2}
    {_, s} = on_top(s, a, "Emet-Selch, Unsundered")
    {_, s} = on_top(s, a, "Miirym, Sentinel Wyrm")
    {_, s} = on_top(s, a, "Grizzly Bears")
    {_, s} = on_top(s, a, "Forest")
    {boar, s} = give(s, a, "Ilharg, the Raze-Boar")
    s = cast(s, boar)
    s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
    s = s |> act!(:yes) |> finish()
    # Miirym costs six, not less than five: it's passed over with the Forest and the Bears.
    assert [_] = mine(s, a, "Emet-Selch, Unsundered")
    assert [_] = mine(s, a, "Ilharg, the Raze-Boar")
    assert size(s, jodah) == {8, 8}
    bottom = s |> library(a) |> Enum.take(-3) |> Enum.sort()
    assert bottom == ["Forest", "Grizzly Bears", "Miirym, Sentinel Wyrm"]
    # A spell that isn't legendary doesn't.
    {bears, s} = give(s, a, "Grizzly Bears")
    before = length(library(s, a))
    s = s |> cast(bears) |> finish()
    assert length(library(s, a)) == before
  end

  test "Rise of the Witch-king: another permanent card than the creature sacrificed" do
    {s, a, b} = table()
    s = rich(s, a)
    {_, s} = put(s, a, "Grizzly Bears")
    {_, s} = put(s, b, "Colossal Dreadmaw")
    {ring, s} = in_graveyard(s, a, "Sol Ring")
    {_, s} = in_graveyard(s, a, "Lightning Bolt")
    {rise, s} = give(s, a, "Rise of the Witch-king")
    s = s |> cast(rise) |> until(:may)
    assert "Grizzly Bears" in graveyard(s, a) and graveyard(s, b) == ["Colossal Dreadmaw"]
    s = act!(s, :yes)
    assert %{kind: :graveyard_take, options: options} = decision(s)
    assert Enum.reject(options, &(&1 == :done)) == [{:take, [ring]}]
    s = s |> act!({:take, [ring]}) |> finish()
    assert [_] = mine(s, a, "Sol Ring")
  end

  test "Ether: exiled for {U}; the next instant or sorcery cast this turn is copied (603.7c)" do
    {s, a, b} = table()
    {ether, s} = put(s, a, "Ether")
    s = lands(s, a, "Mountain", 2)
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = Doppelgang.Mana.activate(s, a, ether, 0)
    assert State.player(s, a).mana == %{U: 1} and not on_battlefield?(s, ether)
    assert [%{card: %{name: "Ether"}}] = State.player(s, a).exile
    s = s |> cast(bolt, [{:player, b}]) |> finish()
    assert life(s, b) == 14
    # Once: not the spell after it.
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(bolt, [{:player, b}]) |> finish()
    assert life(s, b) == 11
  end

  test "Ether: with no instant or sorcery cast that turn, nothing is copied a turn later" do
    {s, a, b} = table()
    {ether, s} = put(s, a, "Ether")
    s = lands(s, a, "Mountain", 1)
    s = s |> Doppelgang.Mana.activate(a, ether, 0) |> pass_until(at(3, :main1))
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(bolt, [{:player, b}]) |> finish()
    assert life(s, b) == 17
  end

  test "Fblthp, Knows the Way: up to X basic land cards with different names; domain power" do
    {s, a, _} = table()
    s = rich(s, a, 2)
    s = State.update_player(s, a, &%{&1 | library: [], hand: []})

    s =
      Enum.reduce(~w(Forest Forest Island Swamp), s, fn name, s ->
        s |> on_top(a, name) |> elem(1)
      end)

    {_, s} = on_top(s, a, "Grizzly Bears")
    {fblthp, s} = give(s, a, "Fblthp, Knows the Way")
    s = s |> cast_choosing(fblthp, [{:x, 3}]) |> until(:search)

    named = fn s ->
      s |> decision() |> Map.get(:context) |> Map.get(:found) |> Enum.map(& &1.card.name)
    end

    assert Enum.sort(named.(s)) == ["Forest", "Island", "Swamp"]
    s = s |> act!(Enum.find(options(s), &(&1 != :fail_to_find))) |> until(:search)
    assert length(named.(s)) == 2
    s = s |> act!(Enum.find(options(s), &(&1 != :fail_to_find))) |> until(:search)
    assert [last] = named.(s)
    s = s |> act!(hd(options(s))) |> finish()
    # Three found for X = 3, though a second Forest is left.
    assert Enum.sort(hand(s, a)) == ["Forest", "Island", "Swamp"]
    assert last in hand(s, a) and Enum.sort(library(s, a)) == ["Forest", "Grizzly Bears"]
    assert size(s, hd(mine(s, a, "Fblthp, Knows the Way")).id) == {5, 2}
  end

  test "Dragonhawk, Fate's Tempest: 2 damage for each exiled card not played by your end step" do
    {s, a, b} = table()
    s = rich(s, a)
    {_, s} = put(s, a, "Colossal Dreadmaw")
    {_, s} = on_top(s, a, "Lightning Bolt")
    {_, s} = on_top(s, a, "Grizzly Bears")
    {_, s} = on_top(s, a, "Forest")
    {hawk, s} = give(s, a, "Dragonhawk, Fate's Tempest")
    s = s |> cast(hawk) |> finish()
    # Two creatures with power 4 or greater: the Forest and the Bears, not the Bolt.
    assert Enum.sort(for o <- State.player(s, a).exile, do: o.card.name) == [
             "Forest",
             "Grizzly Bears"
           ]

    s = act!(s, Enum.find(options(s), &match?({:play_exiled_land, _}, &1)))
    assert length(mine(s, a, "Forest")) == 4
    s = pass_until(s, &(&1.turn == 2))
    assert life(s, b) == 18
    # Once only.
    s = pass_until(s, &(&1.turn == 4))
    assert life(s, b) == 18
  end

  test "Tax Collector: opponents' spells cost {1} more until your next turn" do
    {s, a, b} = table()
    s = rich(s, a)
    s = lands(s, b, "Mountain", 1)
    {collector, s} = give(s, a, "Tax Collector")
    s = s |> cast(collector) |> finish()
    {bolt, s} = give(s, b, "Lightning Bolt")
    s = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.priority == b))
    refute {:cast, bolt} in options(s)
    s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.priority == b))
    {bolt, s} = give(s, b, "Lightning Bolt")
    assert {:cast, bolt} in options(s)
  end

  test "The Great Henge: costs less by the greatest power; {G}{G} and 2 life; a counter and a card" do
    {s, a, _} = table()
    s = lands(s, a, "Forest", 3)
    {_, s} = put(s, a, "Colossal Dreadmaw")
    {henge, s} = give(s, a, "The Great Henge")
    s = s |> cast(henge) |> finish()
    [henge] = mine(s, a, "The Great Henge")
    s = Doppelgang.Mana.activate(s, a, henge.id, 0)
    assert State.player(s, a).mana == %{G: 2} and life(s, a) == 22
    {bears, s} = give(s, a, "Grizzly Bears")
    cards = length(hand(s, a))
    s = s |> cast(bears) |> finish()
    [bears] = mine(s, a, "Grizzly Bears")
    assert size(s, bears.id) == {3, 3} and length(hand(s, a)) == cards
  end

  describe "Tekuthal, Inquiry Dominus" do
    test "you proliferate twice (701.27, 614.1a)" do
      {s, a, b} = table()
      s = rich(s, a)
      {_, s} = put(s, a, "Tekuthal, Inquiry Dominus")
      {bears, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 1})
      {theirs, s} = put(s, b, "Grizzly Bears")
      {snare, s} = give(s, a, "Serum Snare")
      s = s |> cast(snare, [{:permanent, theirs}]) |> until(:proliferate)
      s = s |> act!({:proliferate, {:permanent, bears}}) |> until(:proliferate)
      assert counters(s, bears, :p1p1) == 2
      s = s |> act!({:proliferate, {:permanent, bears}}) |> finish()
      assert counters(s, bears, :p1p1) == 3
    end

    test "three counters removed from among your other permanents for an indestructible counter" do
      {s, a, _} = table()
      s = rich(s, a)
      {tekuthal, s} = put(s, a, "Tekuthal, Inquiry Dominus", counters: %{p1p1: 5})
      {bears, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 2})
      {ring, s} = put(s, a, "Sol Ring", counters: %{charge: 1})
      s = act!(s, {:activate, tekuthal, 0})
      s = until(s, :priority)
      s = finish(s)
      assert counters(s, tekuthal, :indestructible) == 1 and counters(s, tekuthal, :p1p1) == 5
      assert counters(s, bears, :p1p1) + counters(s, ring, :charge) == 0
      assert has?(s, tekuthal, :indestructible)
    end
  end

  test "Absolute Virtue: you can't be targeted or dealt damage by what opponents control (702.16)" do
    {s, a, b} = table()
    s = lands(s, a, "Mountain", 1)
    s = lands(s, b, "Mountain", 1)
    {_, s} = put(s, a, "Absolute Virtue")
    {bears, s} = put(s, b, "Grizzly Bears")
    {mine, s} = give(s, a, "Lightning Bolt")
    {theirs, s} = give(s, b, "Lightning Bolt")
    s = act!(s, {:cast, mine})
    assert {:target, {:player, a}} in options(s)
    s = s |> act!({:target, {:player, b}}) |> pay() |> finish() |> act!(:pass)
    s = act!(s, {:cast, theirs})
    refute {:target, {:player, a}} in options(s)
    s = s |> act!({:target, {:player, b}}) |> pay() |> finish()
    s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
    s = s |> attack([bears]) |> block([]) |> finish_combat()
    assert life(s, a) == 20 and life(s, b) == 14
  end

  test "Metallic Mimic: it's the chosen type too; others of it enter with a +1/+1 counter" do
    {s, a, _} = table()
    s = rich(s, a)
    {mimic, s} = give(s, a, "Metallic Mimic")
    {bears, s} = give(s, a, "Grizzly Bears")
    s = s |> cast(mimic) |> until(:creature_type)
    s = s |> act!({:creature_type, :bear}) |> finish()
    [mimic] = mine(s, a, "Metallic Mimic")
    assert Enum.sort(Doppelgang.Characteristics.subtypes(s, mimic)) == [:bear, :shapeshifter]
    {maw, s} = give(s, a, "Colossal Dreadmaw")
    s = s |> cast(bears) |> finish() |> cast(maw) |> finish()
    assert size(s, hd(mine(s, a, "Grizzly Bears")).id) == {3, 3}
    assert size(s, hd(mine(s, a, "Colossal Dreadmaw")).id) == {6, 6}
  end

  test "Teferi, Mage of Zhalfir: your creature cards have flash; opponents cast as sorceries" do
    {s, a, b} = table()
    s = rich(s, a)
    s = lands(s, b, "Mountain", 1)
    {_, s} = put(s, a, "Teferi, Mage of Zhalfir")
    {theirs, s} = give(s, b, "Lightning Bolt")
    s = act!(s, :pass)
    assert s.priority == b
    refute {:cast, theirs} in options(s)
    s = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.priority == b))
    assert {:cast, theirs} in options(s)
    s = act!(s, :pass)
    {bears, s} = give(s, a, "Grizzly Bears")
    {rise, s} = give(s, a, "Rise of the Witch-king")
    assert s.priority == a and {:cast, bears} in options(s)
    refute {:cast, rise} in options(s)
  end

  test "Proft, Sinister Mastermind: cast only with seven cards in your graveyard; discarded for -3/-1" do
    {s, a, b} = table()
    s = rich(s, a)
    {maw, s} = put(s, b, "Colossal Dreadmaw")
    {proft, s} = give(s, a, "Proft, Sinister Mastermind")
    s = Enum.reduce(1..6, s, fn _, s -> s |> in_graveyard(a, "Forest") |> elem(1) end)
    refute {:cast, proft} in options(s)
    full = s |> in_graveyard(a, "Forest") |> elem(1)
    assert {:cast, proft} in options(full)
    option = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == proft))
    s = s |> act!(option) |> until(:priority) |> finish()
    assert size(s, maw) == {3, 5} and "Proft, Sinister Mastermind" in graveyard(s, a)
  end

  test "Goblin Guide: the defending player's top card revealed, a land into their hand" do
    {s, a, b} = table()
    {guide, s} = put(s, a, "Goblin Guide")
    s = to_attacks(s)
    {_, land} = on_top(s, b, "Forest")
    cards = length(hand(land, b))
    land = land |> attack([guide]) |> finish_combat()
    assert length(hand(land, b)) == cards + 1 and "Forest" in hand(land, b)
    {_, other} = on_top(s, b, "Grizzly Bears")
    other = other |> attack([guide]) |> finish_combat()
    assert length(hand(other, b)) == cards and hd(library(other, b)) == "Grizzly Bears"
    assert {:reveal, b, "Grizzly Bears", :library} in other.events
    assert life(other, b) == 18
  end

  test "Delver of Secrets: transforms if an instant or sorcery on top is revealed" do
    {s, a, _} = table()
    {delver, s} = put(s, a, "Delver of Secrets")
    s = pass_until(s, at(2, :main1))
    {_, land} = on_top(s, a, "Forest")
    land = pass_until(land, &(decision(&1).kind == :may or (&1.turn == 3 and &1.step == :draw)))
    assert decision(land).kind != :may
    assert State.permanent(land, delver).card.name == "Delver of Secrets"
    {_, s} = on_top(s, a, "Lightning Bolt")
    s = pass_until(s, &(decision(&1).kind == :may or (&1.turn == 3 and &1.step == :draw)))
    assert %{kind: :may, player: ^a} = decision(s)
    kept = s |> act!(:no) |> finish()
    assert State.permanent(kept, delver).card.name == "Delver of Secrets"
    refute Enum.any?(kept.events, &match?({:reveal, _, "Lightning Bolt", _}, &1))
    s = s |> act!(:yes) |> finish()
    assert State.permanent(s, delver).card.name == "Insectile Aberration"
    assert size(s, delver) == {3, 2} and has?(s, delver, :flying)
    assert {:reveal, a, "Lightning Bolt", :library} in s.events
  end
end
