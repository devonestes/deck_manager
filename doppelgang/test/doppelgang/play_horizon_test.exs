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

  test "a play and waiting are both judged after the opponent's turn, and differ" do
    {s, first, _, id} = main_phase()
    config = Rules.init(first, deck: ["Forest", "Forest" | @deck], opponent_deck: @deck)
    view = Doppelgang.view(s, first)

    scores = Consider.score(view, config, [[{:cast, id}], [:pass]], :their_turn)
    assert [{[{:cast, ^id}], cast}, {[:pass], wait}] = scores
    assert is_float(cast) and is_float(wait) and cast != wait
  end
end
