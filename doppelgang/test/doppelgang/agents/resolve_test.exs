defmodule Doppelgang.Agents.ResolveTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State
  alias Doppelgang.Agents.Rules

  # Decks that account for the cards the scenario puts in play and hand on top of the 60 Plains.
  defp choice(s, mine, theirs) do
    decision = decision(s)
    view = Doppelgang.view(s, decision.player)
    plains = List.duplicate("Plains", 68)

    {action, _} =
      Rules.choose(
        view,
        decision,
        Rules.init(decision.player, deck: plains ++ mine, opponent_deck: plains ++ theirs)
      )

    action
  end

  # We hold a board wipe at 3 life; they have four creatures, and maybe a permanent that hurts
  # us for each other creature that dies.
  defp position(trigger?) do
    {s, first, second} = start()
    s = lands(s, first, "Plains", 8) |> lands(second, "Plains", 8)
    {_, s} = if trigger?, do: put(s, second, "Syr Konrad, the Grim"), else: {nil, s}
    s = Enum.reduce(1..4, s, fn _, s -> put(s, second, "Grizzly Bears") |> elem(1) end)
    {wipe, s} = give(s, first, "Crystalline Entity")
    s = pass_until(s, at(1, :main1))
    s = State.update_player(s, first, &%{&1 | life: 3, lands_played: 1})

    theirs =
      List.duplicate("Grizzly Bears", 4) ++ if(trigger?, do: ["Syr Konrad, the Grim"], else: [])

    {s, wipe, theirs}
  end

  test "a wipe that kills enough of their creatures to burn us out through their death trigger isn't cast" do
    {s, wipe, theirs} = position(true)
    refute choice(s, ["Crystalline Entity"], theirs) == {:cast, wipe}
  end

  test "the same wipe without that trigger is cast" do
    {s, wipe, theirs} = position(false)
    assert choice(s, ["Crystalline Entity"], theirs) == {:cast, wipe}
  end
end
