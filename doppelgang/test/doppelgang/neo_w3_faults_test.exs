defmodule Doppelgang.NeoW3FaultsTest do
  # Faults random play of the set's cards showed: costs of several parts, one of which would make
  # the mana for another, and power dealt to several targets.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  test "a source tapped for its own ability doesn't leave its mana to what else is tapped for it" do
    {s, a, _} = table()
    {terminal, s} = put(s, a, "Network Terminal")
    {stone, s} = put(s, a, "Mind Stone")
    # {1}, {T}, Tap another untapped artifact: with the Stone tapped, nothing makes the {1}.
    refute {:activate, terminal, 5} in options(s)

    {thopter, s} = put(s, a, "Ornithopter")
    s = act!(s, {:activate, terminal, 5})
    assert options(s) == [{:tap, thopter}]
    s = s |> act!({:tap, thopter}) |> pay()
    assert s.pending == nil
    assert Doppelgang.State.permanent(s, stone).tapped
  end

  test "mana only for abilities counts while another cost of one is chosen" do
    {s, a, _} = start()
    {motivator, s} = put(s, a, "Goblin Motivator")
    {_, s} = put(s, a, "Automated Artificer")
    s = s |> lands(a, "Swamp", 3) |> attack_with(motivator)
    {ninja, s} = give(s, a, "Dokuchi Shadow-Walker")
    assert {:activate_in_hand, ninja, 0} in options(s)
    s = act!(s, {:activate_in_hand, ninja, 0})
    assert options(s) == [{:return, motivator}]
    s = s |> act!({:return, motivator}) |> pay() |> resolve()
    assert length(mine(s, a, "Dokuchi Shadow-Walker")) == 1
  end

  defp attack_with(s, id) do
    s
    |> to_attacks()
    |> act!({:attack, id})
    |> act!(:done)
    |> pass_until(&(&1.step == :declare_blockers and &1.priority != nil))
  end

  test "Spinning Wheel Kick: a creature's power to each of X targets" do
    {s, a, b} = table()
    {card, s} = give(s, a, "Spinning Wheel Kick")
    {angel, s} = put(s, a, "Serra Angel")
    {bears, s} = put(s, b, "Grizzly Bears")
    {tez, s} = put(s, b, "Tezzeret, Betrayer of Flesh", counters: %{loyalty: 5})
    s = s |> rich(a) |> act!({:cast, card}) |> act!({:x, 2})
    s = Enum.reduce([angel, bears, tez], s, &act!(&2, {:target, {:permanent, &1}}))
    s = s |> pay() |> resolve()
    refute on_battlefield?(s, bears)
    assert counters(s, tez, :loyalty) == 1
    assert on_battlefield?(s, angel)
  end
end
