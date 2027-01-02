defmodule Doppelgang.Agents.TallyTest do
  # (One table for the whole VM.)
  use ExUnit.Case, async: false

  alias Doppelgang.Agents.{Rules, Tally}

  @deck List.duplicate("Mountain", 10) ++
          List.duplicate("Lightning Bolt", 6) ++
          List.duplicate("Grizzly Bears", 8) ++ List.duplicate("Forest", 8)

  test "counts who decided each choice, and nothing unless asked" do
    refute Tally.on?()
    on_exit(&Tally.stop/0)
    Tally.start()
    Doppelgang.Game.play([@deck, @deck], [{Rules, learn: true}, {Rules, learn: true}], seed: 4)
    counts = Tally.read()
    Tally.stop()
    of = fn kind, who -> Enum.find(counts, &(&1.kind == kind and &1.who == who)) end

    assert %{choices: n, weighed: w} = of.(:main, :looked)
    assert n > 5 and w >= 2 * n
    assert of.(:attack, :looked)
    # No kind of choice with more than one option is left to a fixed rule.
    assert for(%{who: :rule} = c <- counts, c.legal > c.choices, do: c.kind) --
             [:play_or_draw, :mulligan, :bottom] == []
  end
end
