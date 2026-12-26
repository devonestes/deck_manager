defmodule Doppelgang.WalkerInputsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State
  alias Doppelgang.Value.Position

  @keys ~w(loyalty loyalty_most walkers_unused walkers_at_their_last loyalty_under_attack)

  defp inputs(s, p, who) do
    all = Map.new(Enum.zip(Position.names(), Position.features(s, p)))
    Enum.map(@keys, &all["#{who} #{&1}"])
  end

  defp walker(s, p, name, loyalty) do
    {id, s} = put(s, p, name)

    {id,
     State.put_battlefield(
       s,
       Enum.map(
         s.battlefield,
         &if(&1.id == id, do: %{&1 | counters: %{loyalty: loyalty}}, else: &1)
       )
     )}
  end

  test "a side without planeswalkers has none of it" do
    {s, first, _} = start()
    assert inputs(s, first, "my") == [0.0, 0.0, 0.0, 0.0, 0.0]
    assert inputs(s, first, "their") == [0.0, 0.0, 0.0, 0.0, 0.0]
  end

  test "the loyalty in play, who can still use it this turn, and what could attack it" do
    {s, first, second} = start()
    s = pass_until(s, at(1, :main1))
    # Liliana, Dreadhorde General: +1, -4, -9. Ajani, Caller of the Pride: +1, -3, -8.
    {liliana, s} = walker(s, first, "Liliana, Dreadhorde General", 6)
    {_ajani, s} = walker(s, first, "Ajani, Caller of the Pride", 8)
    {_bears, s} = put(s, second, "Grizzly Bears")

    # 14 loyalty, 8 on the one with most; both can act; only Ajani can pay its last ability; 2 power faces them.
    assert inputs(s, first, "my") == [14.0, 8.0, 2.0, 1.0, 2.0]
    assert inputs(s, second, "their") == [14.0, 8.0, 2.0, 1.0, 2.0]
    assert inputs(s, second, "my") == [0.0, 0.0, 0.0, 0.0, 0.0]

    # 606.3: one loyalty ability each turn for each.
    option = Enum.find(options(s), &match?({:activate, ^liliana, 0}, &1))
    s = s |> act!(option) |> resolve()
    assert inputs(s, first, "my") == [15.0, 8.0, 1.0, 1.0, 2.0]

    # In the opponent's turn none can act.
    s = pass_until(s, at(2, :main1))
    assert [15.0, 8.0, +0.0, 1.0, 2.0] = inputs(s, first, "my")
  end

  test "more power than there is loyalty threatens no more than all of it" do
    {s, first, second} = start()
    {_, s} = walker(s, first, "Ajani, Caller of the Pride", 3)
    s = Enum.reduce(1..3, s, fn _, s -> elem(put(s, second, "Grizzly Bears"), 1) end)
    assert [3.0, 3.0, _, +0.0, 3.0] = inputs(s, first, "my")
  end
end
