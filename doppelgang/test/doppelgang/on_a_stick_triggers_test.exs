defmodule Doppelgang.OnAStickTriggersTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp counters(s, id), do: State.permanent(s, id).counters

  describe "removing counters (122.8)" do
    test "Guiding Hydra: may remove a +1/+1 counter; if it does, counters on the others" do
      {s, first, second} = start()
      {hydra, s} = put(s, first, "Guiding Hydra", counters: %{p1p1: 2})
      {bears, s} = put(s, first, "Grizzly Bears")
      {elves, s} = put(s, second, "Llanowar Elves")
      s = pass_until(s, &(&1.step == :beginning_of_combat and &1.stack != []))
      s = s |> act!(:pass) |> act!(:pass)
      assert %{kind: :may} = decision(s)
      s = act!(s, :yes)
      assert counters(s, hydra) == %{p1p1: 1}
      assert counters(s, bears) == %{p1p1: 1}
      assert counters(s, elves) == %{}
    end
  end

  describe "more trigger events" do
    test "another artifact you control enters (Machinesmith Automaton)" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 2)
      {automaton, s} = put(s, first, "Machinesmith Automaton")
      {myr, s} = give(s, first, "Perilous Myr")
      {bears, s} = give(s, first, "Grizzly Bears")
      {_theirs, s} = put(s, second, "Llanowar Elves")
      s = s |> main(first) |> cast(myr) |> resolve()
      assert counters(s, automaton) == %{p1p1: 1}
      # A creature that isn't an artifact doesn't count.
      s = s |> State.update_player(first, &%{&1 | lands_played: 0})
      s = lands(s, first, "Forest", 2)
      s = s |> cast(bears) |> resolve()
      assert counters(s, automaton) == %{p1p1: 1}
    end

    test "whenever you draw a card (Data, New Life): each card, the draw step's too" do
      {s, first, second} = start()
      {data, s} = put(s, second, "Data, New Life")
      # The second player's first draw step.
      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.stack == []))
      assert counters(s, data) == %{p1p1: 1}
      _ = first
    end

    test "you cast a spell during an opponent's turn (Brineborn Cutthroat)" do
      {s, first, second} = start()
      s = lands(s, second, "Mountain", 1)
      {cutthroat, s} = put(s, second, "Brineborn Cutthroat")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = pass_until(s, at(1, :main1))
      # The first player passes; the second casts in the first player's turn.
      s = s |> act!(:pass)
      s = s |> cast(bolt, [{:player, first}]) |> resolve()
      assert counters(s, cutthroat) == %{p1p1: 1}
    end
  end
end
