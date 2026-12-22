defmodule Doppelgang.VintageAuditR7Test do
  @moduledoc "Regression tests for the faults `mix doppelgang.audit vintage` found."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario, except: [resolve: 1]
  import Doppelgang.VintageW3Case

  alias Doppelgang.{Combat, State}

  test "117.3c, 704.3: a mana ability's damage is the last of a life at once" do
    {s, first, second} = start()
    s = main(s)
    {tomb, s} = put(s, first, "Ancient Tomb")
    s = State.update_player(s, first, &%{&1 | life: 2})
    s = act!(s, {:activate, tomb, 0})
    assert %{winner: ^second} = s.result
  end

  test "117.5: what a mana ability's cost triggers goes on the stack at once" do
    {s, first, _} = start()
    s = main(s)
    {blood, s} = put(s, first, "Blood Aspirant")
    {petal, s} = put(s, first, "Lotus Petal")
    s = act!(s, {:activate, petal, 0})
    assert [%{ability: %{source: ^blood}}] = s.stack
    assert %{W: 1} = State.player(s, first).mana
  end

  test "205.1a: what's no longer a creature neither attacks nor blocks nor counts as one" do
    {s, first, second} = start()
    {bear, s} = put(s, first, "Grizzly Bears")
    {_, s} = put(s, second, "Swift Reconfiguration", attached_to: bear)
    assert State.creatures(s, first) == []
    s = to_attacks(put(s, first, "Savannah Lions") |> elem(1))
    refute {:attack, bear} in options(s)
    assert Combat.planeswalkers(s, second) == []
  end
end
