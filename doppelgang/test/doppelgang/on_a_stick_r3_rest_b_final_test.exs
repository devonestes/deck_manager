defmodule Doppelgang.OnAStickR3RestBFinalTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp tapped?(s, id), do: State.permanent(s, id).tapped

  describe "choosing how many as it resolves (Myr Battlesphere)" do
    test "taps the Myr chosen; +X/+0 and X damage to the defending player" do
      {s, first, second} = start()
      {sphere, s} = put(s, first, "Myr Battlesphere")
      {a, s} = put(s, first, "Myr Battlesphere")
      {b, s} = put(s, first, "Myr Battlesphere")
      s = to_attacks(s)
      s = s |> act!({:attack, sphere}) |> act!(:done)
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      s = act!(s, :yes)
      assert decision(s).kind == :choose_each
      # The attacking Battlesphere is tapped already.
      assert options(s) == [{:choose, a}, {:choose, b}, :done]
      s = s |> act!({:choose, a}) |> act!({:choose, b})
      assert tapped?(s, a) and tapped?(s, b)
      assert life(s, second) == 18
      assert Doppelgang.Characteristics.power(s, State.permanent(s, sphere)) == 6
    end
  end
end
