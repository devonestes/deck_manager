defmodule Doppelgang.VintageW1DiscardsTest do
  # Discards as a cost, and what was discarded this way; cards that care about the hand.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.CardsInZones

  alias Doppelgang.{Characteristics, State}

  defp size(s, o) do
    o = State.permanent(s, o.id)
    {Characteristics.power(s, o), Characteristics.toughness(s, o)}
  end

  defp tokens(s, type), do: Enum.count(s.battlefield, &(&1.token and type in &1.card.subtypes))

  defp at_main(name, lands \\ 3) do
    {s, first, second} = start()
    s = Enum.reduce(~w(Tundra Badlands Bayou), s, &lands(&2, first, &1, lands))
    {_, s} = hand(s, first, [])
    {id, s} = give(s, first, name)
    {main(s), id, first, second}
  end

  defp discard(s, name) do
    d = decision(s)
    card = Enum.find(State.player(s, d.player).hand, &(&1.card.name == name))
    act!(s, {:discard, card.id})
  end

  test "Bone Shards: sacrifice a creature or discard a card, whichever can be paid" do
    {s, id, first, second} = at_main("Bone Shards")
    {bears, s} = put(s, second, "Grizzly Bears")
    refute {:cast, id} in options(s)
    {_, with_card} = give(s, first, "Sol Ring")
    d = with_card |> act!({:cast, id})
    assert options(d) == [{:additional, 1}]
    d = d |> act!({:additional, 1}) |> act!({:target, {:permanent, bears}})
    d = d |> discard("Sol Ring") |> pay() |> resolve()
    refute on_battlefield?(d, bears)
    assert Enum.sort(graveyard(d, first)) == ["Bone Shards", "Sol Ring"]

    {thopter, s} = put(s, first, "Ornithopter")
    s = s |> act!({:cast, id}) |> act!({:additional, 0}) |> act!({:target, {:permanent, bears}})
    s = s |> act!({:sacrifice, thopter}) |> pay() |> resolve()
    refute on_battlefield?(s, bears)
  end

  describe "Seasoned Cryomancer" do
    test "as many creatures tapped and stunned as nonland cards discarded" do
      {s, id, first, second} = at_main("Seasoned Cryomancer")
      {a, s} = put(s, second, "Grizzly Bears")
      {b, s} = put(s, second, "Ornithopter")
      {_, s} = give(s, first, "Sol Ring")
      {_, s} = library(s, first, ["Mox Jet", "Forest", "Island"])
      s = s |> cast(id) |> resolve() |> resolve()
      s = s |> discard("Sol Ring") |> discard("Forest")
      # One nonland card: one target.
      assert %{kind: :target} = decision(s)
      s = s |> act!({:target, {:permanent, a}}) |> resolve()
      assert %{tapped: true, counters: %{stun: 1}} = State.permanent(s, a)
      assert %{tapped: false} = State.permanent(s, b)
    end

    test "no nonland card discarded, no ability" do
      {s, id, first, second} = at_main("Seasoned Cryomancer")
      {_, s} = put(s, second, "Grizzly Bears")
      {_, s} = library(s, first, ["Forest", "Forest", "Island"])
      s = s |> cast(id) |> finish()
      assert s.stack == [] and graveyard(s, first) == ["Forest", "Forest"]
    end
  end

  test "Seasoned Pyromancer: an Elemental for each nonland card, and two from the graveyard" do
    {s, id, first, _} = at_main("Seasoned Pyromancer", 6)
    {_, s} = give(s, first, "Sol Ring")
    {_, s} = give(s, first, "Forest")
    s = s |> cast(id) |> finish()
    assert tokens(s, :elemental) == 1
    assert count(s, first, :hand) == 2
    {pyro, s} = in_graveyard(s, first, "Seasoned Pyromancer")
    s = lands(s, first, "Mountain", 5)
    s = s |> act!({:activate_in_graveyard, pyro, 0}) |> pay() |> finish()
    assert tokens(s, :elemental) == 3
    assert "Seasoned Pyromancer" in names(s, first, :exile)
  end

  describe "Phyrexian Dragon Engine" do
    test "from the graveyard, the hand may go for three cards" do
      {s, _, first, _} = at_main("Sol Ring")
      {engine, s} = in_graveyard(s, first, "Phyrexian Dragon Engine")
      s = s |> act!({:activate_in_graveyard, engine, 0}) |> pay() |> resolve() |> resolve()
      assert %{kind: :may} = decision(s)
      s = act!(s, :yes)
      assert graveyard(s, first) == ["Sol Ring"]
      assert count(s, first, :hand) == 3
    end

    test "cast from the hand, nothing" do
      {s, id, _, _} = at_main("Phyrexian Dragon Engine")
      s = s |> cast(id) |> resolve()
      assert s.stack == [] and s.pending == nil
    end
  end

  describe "Astrologian's Planisphere" do
    test "a Hero wears it, and grows with noncreature spells and the third card each turn" do
      {s, id, first, _} = at_main("Astrologian's Planisphere", 5)
      s = s |> cast(id) |> finish()
      [hero] = mine(s, first, "Hero")

      assert State.permanent(s, hd(mine(s, first, "Astrologian's Planisphere")).id).attached_to ==
               hero.id

      assert :wizard in Characteristics.subtypes(s, hero)
      assert :hero in Characteristics.subtypes(s, hero)
      s = lands(s, first, "Island", 1)
      {recall, s} = give(s, first, "Ancestral Recall")
      s = s |> cast(recall, [{:player, first}]) |> finish()
      # One for the spell, one for the third card.
      assert size(s, hero) == {3, 3}
      s = lands(s, first, "Forest", 2)
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> cast(bears) |> finish()
      assert size(s, hero) == {3, 3}
    end
  end
end
