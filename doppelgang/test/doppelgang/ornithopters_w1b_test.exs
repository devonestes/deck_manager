defmodule Doppelgang.OrnithoptersW1bTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp ready do
    {s, first, second} = start()
    s = s |> pass_until(at(1, :main1)) |> State.update_player(first, &%{&1 | lands_played: 1})
    {s, first, second}
  end

  test "Gate to Phyrexia destroys an artifact only in your upkeep, once a turn" do
    {s, first, second} = start()
    {gate, s} = put(s, first, "Gate to Phyrexia")
    {bears1, s} = put(s, first, "Grizzly Bears")
    {bears2, s} = put(s, first, "Grizzly Bears")
    {ring, s} = put(s, second, "Colossus Hammer")
    {ring2, s} = put(s, second, "Colossus Hammer")
    assert s.step == :upkeep
    s = act!(s, {:activate, gate, 0})
    s = s |> act!({:target, {:permanent, ring}}) |> act!({:sacrifice, bears1}) |> resolve()
    refute on_battlefield?(s, ring)
    assert on_battlefield?(s, ring2)
    assert Enum.all?(options(s), &(not match?({:activate, _, 0}, &1)))
    assert bears2 in Enum.map(s.battlefield, & &1.id)
  end

  test "Gate to Phyrexia can't be activated in main phase" do
    {s, first, _} = ready()
    {_gate, s} = put(s, first, "Gate to Phyrexia")
    {_b, s} = put(s, first, "Grizzly Bears")
    {_r, s} = put(s, first, "Colossus Hammer")
    assert Enum.all?(options(s), &(not match?({:activate, _, _}, &1)))
  end

  test "Drannith Ruins puts counters only on a non-Human creature that entered this turn" do
    {s, first, _} = ready()
    {ruins, s} = put(s, first, "Drannith Ruins")
    s = lands(s, first, "Plains", 2)
    {fresh, s} = put(s, first, "Grizzly Bears", entered: s.turn)
    {_old, s} = put(s, first, "Grizzly Bears")
    {_human, s} = put(s, first, "Accorder Paladin", entered: s.turn)
    s = act!(s, {:activate, ruins, 1})
    assert [{:target, {:permanent, ^fresh}}] = options(s)
    s = s |> act!({:target, {:permanent, fresh}}) |> pay() |> resolve()
    assert State.permanent(s, fresh).counters[:p1p1] == 2
  end
end
