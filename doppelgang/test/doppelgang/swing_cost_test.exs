defmodule Doppelgang.SwingCostTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.Rules

  @deck Enum.flat_map(1..20, fn _ -> ["Forest", "Grizzly Bears"] end)
  @hasty Enum.flat_map(1..20, fn _ -> ["Forest", "Asari Captain"] end)

  # A value model that sees only whether the opponent is down to 5 life.
  defp damage_only(weight) do
    i = Enum.find_index(Doppelgang.Value.names(), &(&1 == "their life <= 5"))
    %{columns: [i], mean: [0.0], sd: [1.0], weights: [0.0, weight]}
  end

  # From the review: at 4 life it attacked with everything into an empty table and died to a creature with haste.
  # Nothing on the table could swing back, so nothing was kept home.
  defp attackers(opts) do
    their_deck = Keyword.get(opts, :their_deck, @hasty)
    # (Decks go by seat, and who starts is found out by starting.)
    {_, starter, _} = start([@deck, their_deck])
    decks = if starter == 0, do: [@deck, their_deck], else: [their_deck, @deck]
    {s, first, second} = start(decks)
    s = pass_until(s, at(3, :main1))
    s = Enum.reduce(1..2, s, fn _, s -> s |> put(first, "Grizzly Bears") |> elem(1) end)
    s = lands(s, second, "Forest", 4)
    s = Doppelgang.State.update_player(s, first, &%{&1 | life: 4})

    s =
      Doppelgang.State.update_player(s, second, &%{&1 | life: Keyword.get(opts, :their_life, 7)})

    s = pass_until(s, &(&1.step == :declare_attackers and &1.pending != nil))

    config =
      Rules.init(
        first,
        [
          deck: ["Grizzly Bears", "Grizzly Bears" | @deck],
          opponent_deck: List.duplicate("Forest", 4) ++ their_deck,
          consider_model: damage_only(Keyword.get(opts, :weight, 0.3))
        ] ++ Keyword.take(opts, [:swing_cost])
      )

    {_, %{attack: {_, plan}}} = Rules.choose(Doppelgang.view(s, first), decision(s), config)
    length(plan)
  end

  test "what a creature with haste from their hand could add to the swing back costs an attack that leaves no blocker" do
    # One attacker gets them to 5 as well as two do, and leaves a blocker for the creature with haste.
    assert attackers([]) == 1
    assert attackers(swing_cost: 0.0) == 2
  end

  test "no such card in their deck, no cost" do
    assert attackers(their_deck: @deck) == 2
  end

  test "it is a cost and not a ban: an attack worth the risk is made" do
    assert attackers(their_life: 8, weight: 2.0) == 2
  end
end
