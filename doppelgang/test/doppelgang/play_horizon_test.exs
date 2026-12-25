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
end
