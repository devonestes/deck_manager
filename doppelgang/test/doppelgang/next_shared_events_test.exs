defmodule Doppelgang.NextSharedEventsTest do
  # Events the cards of the shared list watch for, and choices declined.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  test "Murktide Regent: a counter as an instant or sorcery card leaves its controller's graveyard" do
    {s, a, _} = table()
    s = lands(s, a, "Forest", 2)
    {regent, s} = put(s, a, "Murktide Regent")
    {curator, s} = put(s, a, "Keen-Eyed Curator")
    {shock, s} = in_graveyard(s, a, "Shock")
    {bears, s} = in_graveyard(s, a, "Grizzly Bears")
    s = s |> activate(curator, 0, [{:target, {:card, shock}}]) |> finish()
    assert counters(s, regent, :p1p1) == 1
    # Not for a card of another type.
    s = s |> activate(curator, 0, [{:target, {:card, bears}}]) |> finish()
    assert counters(s, regent, :p1p1) == 1
  end

  test "Ultimecia, Time Sorceress: surveil 2 as it enters (701.25)" do
    {s, a, _} = table()
    s = rich(s, a)
    {ultimecia, s} = give(s, a, "Ultimecia, Time Sorceress")
    {_, s} = on_top(s, a, "Shock")
    {_, s} = on_top(s, a, "Grizzly Bears")
    s = s |> cast(ultimecia) |> resolve()
    s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :surveil))
    assert decision(s).player == a
    s = act!(s, Enum.find(options(s), &match?({:surveil, [], [_, _]}, &1)))
    assert Enum.sort(graveyard(s, a)) == ["Grizzly Bears", "Shock"]
  end

  test "The Ozolith: its counters stay if the move is declined" do
    {s, a, _} = table()
    s = lands(s, a, "Mountain", 1)
    {ozolith, s} = put(s, a, "The Ozolith")
    {mystic, s} = put(s, a, "Elvish Mystic", counters: %{p1p1: 1})
    {other, s} = put(s, a, "Elvish Mystic")
    {shock, s} = give(s, a, "Shock")
    s = s |> cast(shock, [{:permanent, mystic}]) |> finish()
    assert counters(s, ozolith, :p1p1) == 1
    s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :target))
    s = act!(s, {:target, {:permanent, other}})
    s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
    s = s |> act!(:no) |> finish()
    assert counters(s, ozolith, :p1p1) == 1
    assert counters(s, other, :p1p1) == 0
  end

  describe "Zidane: an opponent gaining control of a permanent from its controller" do
    setup do
      {s, a, b} = table()
      {_, s} = put(s, a, "Zidane, Tantalus Thief")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = lands(s, b, "Island", 4)
      s = pass_until(s, &(&1.active == b and &1.step == :main1 and &1.priority == b))
      %{s: s, a: a, b: b, bears: bears}
    end

    test "by an Aura (613.1b)", c do
      {magic, s} = give(c.s, c.b, "Control Magic")
      s = s |> cast(magic, [{:permanent, c.bears}]) |> finish()
      assert State.permanent(s, c.bears).controller == c.b
      assert [_] = mine(s, c.a, "Treasure")
    end

    test "by an exchange of control (701.12)", c do
      {oko, s} = put(c.s, c.b, "Oko, Thief of Crowns", counters: %{loyalty: 5})
      {theirs, s} = put(s, c.b, "Elvish Mystic")
      choices = [{:target, {:permanent, theirs}}, {:target, {:permanent, c.bears}}]
      s = s |> activate(oko, 2, choices) |> finish()
      assert State.permanent(s, c.bears).controller == c.b
      assert State.permanent(s, theirs).controller == c.a
      # Once: what its controller gained is no control an opponent gained.
      assert [_] = mine(s, c.a, "Treasure")
    end
  end
end
