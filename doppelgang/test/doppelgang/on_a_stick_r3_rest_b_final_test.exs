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

  describe "an opponent's optional action (Reservoir Kraken)" do
    defp kraken_combat do
      {s, first, second} = start()
      {kraken, s} = put(s, first, "Reservoir Kraken")
      {bear, s} = put(s, second, "Grizzly Bears")
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      # The first combat of the game, on the Kraken's controller's turn.
      assert s.step == :beginning_of_combat and s.active == first
      {s, first, second, kraken, bear}
    end

    test "at each combat, the opponent may tap a creature: the Kraken taps, its controller gets a Fish" do
      {s, first, second, kraken, bear} = kraken_combat()
      assert %{kind: :may, player: ^second} = decision(s)
      s = act!(s, :yes)
      assert %{kind: :choose_each, player: ^second} = decision(s)
      s = act!(s, {:choose, bear})
      assert tapped?(s, bear) and tapped?(s, kraken)
      assert [%{controller: ^first}] = Enum.filter(s.battlefield, &(&1.card.name == "Fish"))
    end

    test "declining leaves it untapped" do
      {s, _first, _second, kraken, _bear} = kraken_combat()
      s = act!(s, :no)
      refute tapped?(s, kraken)
    end
  end
end
