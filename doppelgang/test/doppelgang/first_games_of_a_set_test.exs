defmodule Doppelgang.FirstGamesOfASetTest do
  @moduledoc "What broke in the first games bots played with a set's cards."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.Agents.Spells
  alias Doppelgang.Card

  test "a trick that divides its counters is worth them all on one creature" do
    card = Card.get("Pure Energy")
    assert {2, 2, _} = Spells.boost(card)
  end

  test "a game with hundreds of permanents that copy themselves is a draw when the turn ends" do
    {s, me, _} = table()
    few = Enum.reduce(1..10, s, fn _, s -> s |> put(me, "Grizzly Bears") |> elem(1) end)
    refute drawn?(few)
    many = Enum.reduce(1..401, s, fn _, s -> s |> put(me, "Grizzly Bears") |> elem(1) end)
    assert drawn?(many)
  end

  # Both pass until the turn is over.
  defp drawn?(s) do
    turn = s.turn

    s =
      Enum.reduce_while(1..200, s, fn _, s ->
        if s.turn > turn or Doppelgang.result(s) != nil, do: {:halt, s}, else: {:cont, pass(s)}
      end)

    match?(%{winner: nil}, Doppelgang.result(s))
  end

  defp pass(s) do
    options = Doppelgang.decision(s).options
    act!(s, Enum.find([:pass, :done], hd(options), &(&1 in options)))
  end
end
