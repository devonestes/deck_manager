defmodule Doppelgang.Agents.BlockHorizonTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State
  alias Doppelgang.Agents.Rules

  @deck List.duplicate("Mountain", 17) ++ List.duplicate("Grizzly Bears", 23)

  # The second player, at 2 life and without lands (so nothing it holds can be cast), attacks with Grizzly Bears into the first player's Grizzly Bears.
  # Blocking trades the two; not blocking costs 2 life, and the Bears kept home then attack a tapped creature's
  # controller for the game.
  defp table do
    {s, a, b} = start([@deck, @deck])
    {mine, s} = put(s, a, "Grizzly Bears")
    {theirs, s} = put(s, b, "Grizzly Bears")
    s = State.update_player(s, b, &%{&1 | life: 2})
    s = s |> pass_until(at(2, :declare_attackers)) |> attack([theirs])
    {s, a, mine, theirs}
  end

  defp choice(s, p, opts) do
    deck = ["Grizzly Bears" | @deck]
    agent = Rules.init(p, [deck: deck, opponent_deck: deck] ++ opts)
    {choice, _} = Rules.choose(Doppelgang.view(s, p), Doppelgang.decision(s), agent)
    choice
  end

  test "the rules trade; blocks played out through its own next combat keep the creature that wins there" do
    {s, a, mine, theirs} = table()
    assert Doppelgang.decision(s).kind == :block

    assert choice(s, a, consider: false) == {:block, mine, theirs}
    assert choice(s, a, learn: true) == :done
  end

  test "a decklist that can't account for what has been seen leaves the rules' block, and raises nothing" do
    {s, a, mine, theirs} = table()
    agent = Rules.init(a, deck: @deck, opponent_deck: List.duplicate("Mountain", 40), learn: true)
    {choice, _} = Rules.choose(Doppelgang.view(s, a), Doppelgang.decision(s), agent)

    assert choice == {:block, mine, theirs}
  end

  test "by default blocks are played out through the blocker's next combat on three guesses" do
    config = Rules.init(0, [])
    assert config.block_horizon == :next_combat
    assert config.block_worlds == 3
    assert Rules.init(0, block_horizon: :combat, block_worlds: 1).block_worlds == 1
  end
end
