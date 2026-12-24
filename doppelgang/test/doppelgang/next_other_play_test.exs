defmodule Doppelgang.NextOtherPlayTest do
  # Whole games with the cards of `priv/cards/next_other.txt`: nothing they ask of a player or of
  # the rules agent stops a game.
  use ExUnit.Case, async: true

  alias Doppelgang.Card

  @names "../../priv/cards/next_other.txt"
         |> Path.expand(__DIR__)
         |> File.read!()
         |> String.split(~r/\n\s*\n/, trim: true)
         |> Enum.map(
           &(&1
             |> String.split("\n")
             |> hd()
             |> String.replace(~r/ \{.*$/, "")
             |> String.trim())
         )

  test "every card is there" do
    assert length(@names) >= 181
    assert Enum.all?(@names, &Card.card?/1)
  end

  # Decks of these cards with a land base of all five colours.
  defp deck(names, k) do
    lands = for l <- ~w(Plains Island Swamp Mountain Forest), _ <- 1..4, do: l
    names |> Enum.drop(k) |> Enum.take(20) |> Kernel.++(lands)
  end

  for k <- Enum.to_list(0..175//25) do
    test "random players, from card #{k}" do
      names = @names ++ @names
      play([deck(names, unquote(k)), deck(names, unquote(k) + 12)], Doppelgang.Agents.Random, 40)
    end

    test "the rules agent, from card #{k}" do
      names = @names ++ @names
      play([deck(names, unquote(k)), deck(names, unquote(k) + 12)], Doppelgang.Agents.Rules, 3)
    end
  end

  defp play(decks, agent, n) do
    for seed <- 1..n do
      agents = [{agent, seed: seed}, {agent, seed: seed + 100}]
      assert %{result: %{winner: _}} = Doppelgang.Game.play(decks, agents, seed: seed)
    end
  end
end
