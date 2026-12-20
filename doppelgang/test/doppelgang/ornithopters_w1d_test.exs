defmodule Doppelgang.OrnithoptersW1dTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp roll_of(s) do
    Enum.find_value(s.events, fn
      {:roll, _, 6, result} -> result
      _ -> nil
    end)
  end

  test "Strength-Testing Hammer pumps its creature by the die roll and draws if it has the most power" do
    {s, first, second} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    {_hammer, s} = put(s, first, "Strength-Testing Hammer", attached_to: bears)
    life = life(s, second)
    s = to_attacks(s)
    hand = length(State.hand(s, first))
    s = attack(s, [bears]) |> resolve()
    roll = roll_of(s)
    assert roll in 1..6
    assert Characteristics.power(s, State.permanent(s, bears)) == 2 + roll
    assert length(State.hand(s, first)) == hand + 1
    s = finish_combat(s)
    assert life(s, second) == life - (2 + roll)
  end

  test "Strength-Testing Hammer draws nothing when another creature has more power" do
    {s, first, second} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    {_big, s} = put(s, second, "Colossal Dreadmaw")
    {_hammer, s} = put(s, first, "Strength-Testing Hammer", attached_to: bears)
    s = to_attacks(s)
    hand = length(State.hand(s, first))
    s = attack(s, [bears]) |> resolve()
    roll = roll_of(s)
    drew = if 2 + roll >= 6, do: 1, else: 0
    assert length(State.hand(s, first)) == hand + drew
  end

  test "Coveted Jewel passes to the opponent whose creatures attack unblocked, and they draw three" do
    {s, first, second} = start()
    {_jewel, s} = put(s, first, "Coveted Jewel")
    {_blocker, s} = put(s, first, "Grizzly Bears")
    {attacker, s} = put(s, second, "Grizzly Bears")
    s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
    s = attack(s, [attacker])
    hand = length(State.hand(s, second))
    s = s |> block([]) |> resolve()
    assert length(State.hand(s, second)) == hand + 3
    jewel = Enum.find(s.battlefield, &(&1.card.name == "Coveted Jewel"))
    assert jewel.controller == second
    refute jewel.tapped
  end

  test "Coveted Jewel stays put when the attacker is blocked" do
    {s, first, second} = start()
    {_jewel, s} = put(s, first, "Coveted Jewel")
    {blocker, s} = put(s, first, "Grizzly Bears")
    {attacker, s} = put(s, second, "Grizzly Bears")
    s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
    s = attack(s, [attacker])
    s = s |> block([{blocker, attacker}]) |> resolve()
    jewel = Enum.find(s.battlefield, &(&1.card.name == "Coveted Jewel"))
    assert jewel.controller == first
  end
end
