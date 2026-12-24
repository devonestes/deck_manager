defmodule Doppelgang.NextSharedOpponentsTest do
  # "For each opponent, ... up to one target ... that player controls" (115.1), and what each
  # opponent loses or exiles by an amount.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  defp entering(s, a, name, target) do
    {card, s} = give(s, a, name)
    s = cast(s, card)
    s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :target))
    {decision(s).options, s |> act!({:target, {:permanent, target}}) |> finish()}
  end

  test "Hapatra, the Desert Frost: taps an opponent's creature and stuns it" do
    {s, a, b} = table()
    s = rich(s, a)
    {mine, s} = put(s, a, "Grizzly Bears")
    {theirs, s} = put(s, b, "Grizzly Bears")
    {options, s} = entering(s, a, "Hapatra, the Desert Frost", theirs)
    refute {:target, {:permanent, mine}} in options
    assert State.permanent(s, theirs).tapped and counters(s, theirs, :stun) == 1
  end

  test "Omega, Heartless Evolution: X stun counters and X life, X the nonbasic lands" do
    {s, a, b} = table()
    s = s |> rich(a) |> lands(a, "Evolving Wilds", 2)
    {theirs, s} = put(s, b, "Sol Ring")
    {_, s} = entering(s, a, "Omega, Heartless Evolution", theirs)
    assert State.permanent(s, theirs).tapped and counters(s, theirs, :stun) == 2
    assert life(s, a) == 22
  end

  test "Golbez, Crystal Collector: with eight artifacts, the returned card's power in life" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Golbez, Crystal Collector")
    {_, s} = put_all(s, a, List.duplicate("Sol Ring", 8))
    {maw, s} = in_graveyard(s, a, "Colossal Dreadmaw")
    s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :target))
    s = s |> act!({:target, {:card, maw}}) |> finish()
    assert "Colossal Dreadmaw" in hand(s, a) and life(s, b) == 14
  end

  test "Tasha's Hideous Laughter: exiles from the top until 20 or more mana value is exiled" do
    {s, a, b} = table()
    s = rich(s, a)
    s = Enum.reduce(1..5, s, fn _, s -> s |> on_top(b, "Colossal Dreadmaw") |> elem(1) end)
    {_, s} = on_top(s, b, "Forest")
    {spell, s} = give(s, a, "Tasha's Hideous Laughter")
    s = s |> cast(spell) |> finish()
    exiled = for o <- State.player(s, b).exile, do: o.card.name
    assert Enum.frequencies(exiled) == %{"Forest" => 1, "Colossal Dreadmaw" => 4}
  end
end
