defmodule Doppelgang.NextSharedMilledTest do
  # Cards taken from among those just milled: by any player, with an even mana value, or a card
  # that's neither a creature nor a land.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  defp choose(kinds) do
    fn d ->
      case Map.get(kinds, d.kind) do
        nil -> hd(d.options)
        f when is_function(f) -> f.(d)
        option -> option
      end
    end
  end

  test "Gyruda: a creature card with an even mana value from either graveyard, under your control" do
    {s, a, b} = table()
    s = lands(s, a, "Island", 6)
    # Mana values 2 (Bears) and 1 (Vanguard): only the Bears may be taken.
    {_, s} = on_top(s, a, "Elite Vanguard")
    {_, s} = on_top(s, b, "Grizzly Bears")
    {gyruda, s} = give(s, a, "Gyruda, Doom of Depths")
    s = s |> cast(gyruda) |> resolve()
    s = if s.pending == nil, do: resolve(s), else: s
    # (A card has a new id in each zone, 400.7.)
    assert %{kind: :graveyard_take, options: [take: [id]], context: %{cards: [card]}} =
             decision(s)

    assert card.card.name == "Grizzly Bears" and card.owner == b
    s = s |> act!({:take, [id]}) |> finish()
    assert [%{controller: ^a, owner: ^b}] = mine(s, a, "Grizzly Bears")
    assert "Elite Vanguard" in graveyard(s, a)
    assert length(State.player(s, b).graveyard) == 3
  end

  test "Fallaji Archaeologist: a noncreature, nonland card milled, or a +1/+1 counter" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 2)
    {_, s} = on_top(s, a, "Grizzly Bears")
    {_, s} = on_top(s, a, "Lightning Bolt")
    {scout, s} = give(s, a, "Fallaji Archaeologist")
    s = s |> cast(scout) |> resolve()

    taken = finish(s, choose(%{may: :yes}))
    assert "Lightning Bolt" in hand(taken, a)
    assert "Grizzly Bears" in graveyard(taken, a)
    assert [o] = mine(taken, a, "Fallaji Archaeologist")
    assert o.counters == %{}

    left = finish(s, choose(%{may: :no}))
    assert "Lightning Bolt" in graveyard(left, a)
    assert [o] = mine(left, a, "Fallaji Archaeologist")
    assert o.counters == %{p1p1: 1}
  end

  test "Fallaji Archaeologist: with no such card milled there's nothing to take, so a counter" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 2)
    {scout, s} = give(s, a, "Fallaji Archaeologist")
    s = s |> cast(scout) |> finish()
    assert [o] = mine(s, a, "Fallaji Archaeologist")
    assert o.counters == %{p1p1: 1}
  end
end
