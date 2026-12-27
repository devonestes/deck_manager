defmodule Doppelgang.SetTrkRulesTest do
  @moduledoc "Star Trek: the set's named mechanics, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  defp ready(names \\ [], n \\ 3) do
    {s, me, them} = table()
    s = rich(s, me, n)
    {ids, s} = put_all(s, me, names)
    {s, me, them, ids}
  end

  defp exiled?(s, p, name), do: Enum.any?(State.player(s, p).exile, &(&1.card.name == name))

  describe "beam me up" do
    test "casts from the graveyard, returning a creature, and exiles the card" do
      {s, me, _, [bear]} = ready(["Moopsy"])
      {id, s} = in_graveyard(s, me, "Open Communications")
      s = act!(s, {:cast_with, id, :beam_up})
      s = act!(s, {:return, bear}) |> pay() |> finish()
      refute on_battlefield?(s, bear)
      assert "Moopsy" in hand(s, me)
      assert exiled?(s, me, "Open Communications")
    end

    test "needs a creature, and not one that's marooned" do
      {s, me, them, []} = ready()
      {id, s} = in_graveyard(s, me, "Open Communications")
      refute {:cast_with, id, :beam_up} in options(s)
      {bear, s} = put(s, me, "Moopsy")
      assert {:cast_with, id, :beam_up} in options(s)
      {_, s} = put(s, them, "Marooned", attached_to: bear)
      refute {:cast_with, id, :beam_up} in options(s)
    end

    test "Scotty gives it to instants and sorceries, but can't be returned for it" do
      {s, me, _, [_scotty]} = ready(["Scotty, Miracle Worker"])
      {id, s} = in_graveyard(s, me, "Command Decision")
      refute {:cast_with, id, :granted_beam_up} in options(s)
      {bear, s} = put(s, me, "Moopsy")
      s = act!(s, {:cast_with, id, :granted_beam_up})
      s = act!(s, {:modes, [1]})
      assert options(s) == [{:return, bear}]
    end
  end

  describe "a dilemma" do
    test "is faced as a mode of a spell, a trigger or an activated ability is chosen" do
      {s, me, _, [melkotian, tea]} = ready(["Melkotian Adjudicator", "Tea, Earl Grey, Hot"])
      {id, s} = give(s, me, "Test of Courage")
      {card, s} = in_graveyard(s, me, "Forest")
      s = cast_choosing(s, id, [{:modes, [0]}, {:target, {:card, card}}]) |> finish()
      assert counters(s, melkotian, :p1p1) == 1
      s = activate(s, tea, 1) |> finish()
      assert counters(s, melkotian, :p1p1) == 2
      {probe, s} = give(s, me, "Federation Probe")
      s = cast(s, probe) |> resolve()
      s = act!(s, {:modes, [1]}) |> finish()
      assert counters(s, melkotian, :p1p1) == 3
    end

    test "is counted over the turn" do
      {s, me, _, [_]} = ready(["Captain Benjamin Sisko"])
      {id, s} = give(s, me, "Command Decision")
      s = cast_choosing(s, id, [{:modes, [1]}]) |> finish()
      s = pass_until(s, at(1, :end)) |> finish()
      assert length(mine(s, me, "Officer")) == 1
    end

    test "Riku may choose as many modes as the spell's" do
      {s, me, _, [riku]} = ready(["Riku of Many Paths"])
      {id, s} = give(s, me, "Command Decision")
      s = cast_choosing(s, id, [{:modes, [1]}])
      assert Enum.sort(options(s)) == [{:modes, []}, {:modes, [0]}, {:modes, [1]}, {:modes, [2]}]
      s = act!(s, {:modes, [1]}) |> finish()
      assert counters(s, riku, :p1p1) == 1
    end
  end

  test "strange new worlds counts lands by name" do
    {s, me, _, [traveler]} = ready(["The Traveler"], 2)
    assert size(s, traveler) == {5, 3}
    {_, s} = put(s, me, "Vulcan")
    assert size(s, traveler) == {6, 3}
    # Costs {6} less {6}.
    {t, s} = put(s, me, "Astute Terraformer")
    s = act!(s, {:activate, t, 0}) |> finish()
    assert size(s, t) == {4, 4}
    {spell, s} = give(s, me, "Deep Space Scan")
    n = length(hand(s, me))
    s = cast(s, spell) |> finish()
    assert length(hand(s, me)) == n - 1 + 6
  end

  test "federation counts creature types among creatures that aren't Borg" do
    {s, me, _, [archer, _]} = ready(["Captain Jonathan Archer", "Assembly Specialist"])
    # Human, Officer.
    s = activate(s, archer, 0, [{:target, {:permanent, archer}}]) |> finish()
    assert size(s, archer) == {5, 5}
    {academy, s} = put(s, me, "Starfleet Academy")
    assert Enum.any?(options(s), &match?({:activate, ^academy, _}, &1))
  end

  test "a New Planet token is a land that gives any colour" do
    {s, me, _, [_]} = ready(["Stable Wormhole"])
    {_, s} = put(s, me, "Moopsy")
    s = pass_until(s, at(1, :declare_attackers))
    [bear] = mine(s, me, "Moopsy")
    s = attack(s, [bear.id]) |> finish()
    [planet] = for o <- s.battlefield, :planet in o.card.subtypes, do: o
    assert planet.tapped and planet.card.types == [:land]
    assert Doppelgang.Characteristics.name(s, planet) == "New Planet"
  end

  test "assimilated, a creature is a Borg artifact with a counter and nothing else" do
    {s, me, them, [_]} = ready(["Death Is Irrelevant"])
    {id, s} = in_graveyard(s, them, "Mugato")
    s = pass_until(s, at(1, :end)) |> act!({:target, {:card, id}}) |> finish()
    [mugato] = mine(s, me, "Mugato")
    assert size(s, mugato.id) == {7, 7}
    assert Doppelgang.Characteristics.subtypes(s, mugato) == [:borg]
    assert Enum.sort(Doppelgang.Characteristics.types(s, mugato)) == [:artifact, :creature]
    assert has?(s, mugato.id, :indestructible)
  end

  test "a Spacecraft is a creature only at its last station" do
    {s, _me, _, [cruiser]} = ready(["D-7 Battle Cruiser"])
    s = State.update_permanent(s, cruiser, &%{&1 | counters: %{charge: 3}})
    refute Doppelgang.Characteristics.creature?(s, State.permanent(s, cruiser))
    s = State.update_permanent(s, cruiser, &%{&1 | counters: %{charge: 8}})
    assert Doppelgang.Characteristics.creature?(s, State.permanent(s, cruiser))
    assert has?(s, cruiser, :flying)
    s = pass_until(s, &(&1.stack != [])) |> resolve()
    assert length(for o <- s.battlefield, :klingon in o.card.subtypes, do: o) == 1
  end
end
