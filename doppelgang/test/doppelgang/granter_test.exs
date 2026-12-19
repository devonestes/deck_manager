defmodule Doppelgang.GranterTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  # Fishing Pole on a Grizzly Bears: the Bears' granted ability costs "{1}, {T}, Tap Fishing
  # Pole" and puts a counter on the Pole, not on the Bears.
  defp equipped do
    {s, first, second} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    {pole, s} = put(s, first, "Fishing Pole", attached_to: bears)
    s = lands(s, first, "Island", 1)
    {pass_until(s, at(1, :main1)), first, second, bears, pole}
  end

  defp ability(s, id) do
    [index] = for {:activate, ^id, i} <- options(s), do: i
    index
  end

  test "an ability a permanent grants names that permanent: its cost and effect act on it" do
    {s, _first, _second, bears, pole} = equipped()
    s = s |> act!({:activate, bears, ability(s, bears)}) |> pay() |> resolve()

    assert State.permanent(s, pole).tapped
    assert State.permanent(s, pole).counters == %{bait: 1}
    assert State.permanent(s, bears).tapped
    assert State.permanent(s, bears).counters == %{}
  end

  test "it can't be activated while the permanent that granted it is tapped" do
    {s, _first, _second, bears, pole} = equipped()
    s = State.update_permanent(s, pole, &%{&1 | tapped: true})
    refute Enum.any?(options(s), &match?({:activate, ^bears, _}, &1))
  end
end
