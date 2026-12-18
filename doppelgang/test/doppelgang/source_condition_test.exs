defmodule Doppelgang.SourceConditionTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  test "an intervening if about a source that's gone, with nothing known of it, doesn't hold (603.4)" do
    {s, first, _} = start()
    {kraken, s} = put(s, first, "Reservoir Kraken")
    s = pass_until(s, &(&1.step == :beginning_of_combat and &1.stack != []))

    # Gone without a trace: off the battlefield and out of what's known of it.
    s = %{s | battlefield: Enum.reject(s.battlefield, &(&1.id == kraken)), last_known: %{}}
    s = resolve(s)

    assert s.stack == []
    refute Enum.any?(s.battlefield, &(&1.card.name == "Fish"))
    assert State.player(s, first).life == 20
  end
end
