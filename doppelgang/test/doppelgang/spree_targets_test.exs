defmodule Doppelgang.SpreeTargetsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  test "every mode of a spree spell can target the one creature there is, and the agent casts it" do
    {s, first, second} = start()
    {bears, s} = put(s, second, "Grizzly Bears")
    s = lands(s, first, "Forest", 5)
    {trash, s} = give(s, first, "Trash the Town")
    s = s |> pass_until(at(1, :main1)) |> act!({:cast, trash})
    assert {:modes, [0, 1, 2]} in decision(s).options
    s = act!(s, {:modes, [0, 1, 2]})

    # Each mode's "target creature" is its own target: the same creature stays a choice.
    for _mode <- 0..2, reduce: s do
      s ->
        assert %{kind: :target, options: options} = decision(s)
        assert {:target, {:permanent, bears}} in options
        act!(s, {:target, {:permanent, bears}})
    end
    |> pay()
    |> resolve()
    |> then(fn s ->
      assert State.permanent(s, bears).counters[:plus_one] == 2 or
               State.permanent(s, bears).counters |> Map.values() |> Enum.sum() == 2
    end)
  end
end
