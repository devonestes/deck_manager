defmodule Doppelgang.PlayHorizonTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.{Consider, Rules, Waiting}

  @deck Enum.flat_map(1..20, fn _ -> ["Forest", "Grizzly Bears"] end)

  # The first player's second turn, a land down and a creature to cast.
  defp main_phase do
    {s, first, second} = start([@deck, @deck])
    s = pass_until(s, at(3, :main1))
    # Two lands more than the deck holds: its list in `config` has them too.
    s = lands(s, first, "Forest", 2)
    decision = decision(s)
    id = Enum.find_value(decision.options, fn o -> match?({:cast, _}, o) && elem(o, 1) end)
    {s, first, second, id}
  end

  test "waiting keeps the mana: the creature isn't cast on its own turn" do
    {s, first, _, id} = main_phase()
    view = Doppelgang.view(s, first)
    decision = decision(s)
    assert {:cast, id} in decision.options
    assert {:pass, _} = Waiting.choose(view, decision, Waiting.init(first, []))
  end

  defp scores(pass_line) do
    {s, first, _, id} = main_phase()

    config =
      Rules.init(first,
        deck: ["Forest", "Forest" | @deck],
        opponent_deck: @deck,
        pass_line: pass_line
      )

    view = Doppelgang.view(s, first)

    assert [{[{:cast, ^id}], cast}, {[:pass], pass}] =
             Consider.score(view, config, [[{:cast, id}], [:pass]], :their_turn)

    assert is_float(cast) and is_float(pass)
    {cast, pass}
  end

  test "a play and waiting are both judged after the opponent's turn, and differ" do
    {cast, wait} = scores(:waiting)
    assert cast != wait
  end

  # From the review: a creature with nothing to gain before combat scored below passing in the first main phase,
  # because passing was imagined as a turn with nothing cast at all.
  test "passing is the rest of the turn as it would be played: the creature is cast after combat instead" do
    {cast, later} = scores(:normal)
    assert_in_delta cast, later, 1.0e-6
  end

  test "passing is worth the better of going on with the turn and keeping the mana" do
    {_, wait} = scores(:waiting)
    {cast, later} = scores(:normal)
    {^cast, pass} = scores(:both)
    assert_in_delta pass, max(later, wait), 1.0e-9
  end

  describe "close calls" do
    defp position(opts) do
      {s, first, _, id} = main_phase()
      deck = ["Forest", "Forest" | @deck]
      config = Rules.init(first, [deck: deck, opponent_deck: @deck] ++ opts)
      {Doppelgang.view(s, first), config, [[{:cast, id}], [:pass]]}
    end

    # From the review: one guess of the hidden cards moved a play's value by more than the margin it had to beat.
    test "an option that might replace the rules' is imagined on more guesses, the same for both" do
      {view, config, lists} = position([])
      two = Consider.score(view, %{config | consider_worlds: 2}, lists, :their_turn)
      assert two != Consider.score(view, config, lists, :their_turn)

      # Casting now or after combat is the same: as close as a call gets.
      assert Consider.score(view, config, lists, :their_turn, refine: {[:pass], 0.04}) == two
    end

    test "a call that isn't close is left at one guess" do
      {view, config, lists} = position([])
      one = Consider.score(view, config, lists, :their_turn)
      assert Consider.score(view, config, lists, :their_turn, refine: {[:pass], 0.5}) == one

      assert Consider.score(view, %{config | refine_worlds: 1}, lists, :their_turn,
               refine: {[:pass], 0.04}
             ) == one
    end

    # From the review: with the network sure of the game every option was worth 0.001 to 0.01, and none could
    # beat another by 0.04.
    test "values are compared by what they do to the odds" do
      odds = &Consider.on_scale(%{}, &1)
      assert odds.(0.008) > odds.(0.002) + 0.04
      assert odds.(0.998) > odds.(0.992) + 0.04
      refute Consider.on_scale(%{compare: :chance}, 0.008) > 0.002 + 0.04

      # Near an even game the scale is the chance of winning.
      assert odds.(0.5) == 0.5
      assert odds.(0.55) > odds.(0.5) + 0.04
      refute odds.(0.53) > odds.(0.5) + 0.04
      assert_in_delta odds.(0.55), 0.55, 0.001
    end
  end
end
