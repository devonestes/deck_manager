defmodule Doppelgang.BattlesTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  @siege "Invasion of Gobakhan"

  defp defense(s, id), do: Map.get(State.permanent(s, id).counters, :defense, 0)

  defp siege_to_attack(defense \\ 4) do
    {s, first, second} = start()
    {siege, s} = put(s, first, @siege, counters: %{defense: defense}, protector: second)
    {bear, s} = put(s, first, "Grizzly Bears")
    {to_attacks(s), first, second, siege, bear}
  end

  test "a battle enters with its printed defense, protected by an opponent of its controller (310.4b, 310.8)" do
    {s, first, second} = start()
    {card, s} = give(s, first, @siege)
    s = s |> lands(first, "Plains", 2) |> pass_until(at(1, :main1))
    s = s |> cast(card) |> resolve()
    [siege] = for o <- s.battlefield, o.card.name == @siege, do: o
    assert siege.counters == %{defense: 3}
    assert siege.protector == second
    assert siege.controller == first
  end

  test "its controller's creatures may attack it; its protector's may not (508.1b)" do
    {s, _first, _second, siege, bear} = siege_to_attack()
    assert {:attack, bear} in options(s)
    assert {:attack, bear, siege} in options(s)

    {s, first, second} = start()
    {_siege, s} = put(s, second, @siege, counters: %{defense: 4}, protector: first)
    {bear, s} = put(s, first, "Grizzly Bears")
    s = to_attacks(s)
    assert {:attack, bear} in options(s)
    refute Enum.any?(options(s), &match?({:attack, ^bear, _}, &1))
  end

  test "an attacker's combat damage to a battle removes defense counters, not life (120.3h)" do
    {s, _first, second, siege, bear} = siege_to_attack()
    s = s |> act!({:attack, bear, siege}) |> act!(:done) |> finish_combat()
    assert defense(s, siege) == 2
    assert State.permanent(s, siege).damage == 0
    assert life(s, second) == 20
  end

  test "when its last defense counter is removed the Siege is exiled and cast transformed for free" do
    {s, first, _second, siege, bear} = siege_to_attack(2)
    s = s |> act!({:attack, bear, siege}) |> act!(:done)
    s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
    s = act!(s, :yes)
    s = resolve(s)
    refute on_battlefield?(s, siege)
    assert [array] = for(o <- s.battlefield, o.card.name == "Lightshield Array", do: o)
    assert array.controller == first
    assert array.card.types == [:enchantment]
    assert State.player(s, first).exile == []
  end

  test "its enters trigger exiles a nonland card from their hand, which they may play for {2} more" do
    {s, first, second} = start()
    {bear, s} = give(s, second, "Grizzly Bears")
    {card, s} = give(s, first, @siege)
    s = s |> lands(first, "Plains", 2) |> pass_until(at(1, :main1))
    s = s |> cast(card) |> resolve()
    s = s |> act!(hd(options(s))) |> resolve() |> act!(:yes)
    assert {:choose, bear} in options(s)
    s = s |> act!({:choose, bear}) |> resolve()
    [exiled] = State.player(s, second).exile
    assert exiled.card.name == "Grizzly Bears"
    assert exiled.may_cast == {:may_play, :exiled}
    assert exiled.pay == {:more, 2}
  end

  test "the exiled card costs {2} more to play (601.2f)" do
    {s, first, second} = start()
    {_bear, s} = give(s, second, "Grizzly Bears")
    {card, s} = give(s, first, @siege)
    s = s |> lands(first, "Plains", 2) |> pass_until(at(1, :main1))
    s = s |> cast(card) |> resolve()
    s = s |> act!(hd(options(s))) |> resolve() |> act!(:yes)
    s = s |> act!({:choose, hd(for {:choose, id} <- options(s), do: id)}) |> resolve()
    [exiled] = State.player(s, second).exile

    s = s |> lands(second, "Forest", 3) |> pass_until(at(2, :main1))
    refute {:cast_with, exiled.id, :may_play} in options(s)
    {_, s} = put(s, second, "Forest")
    assert {:cast_with, exiled.id, :may_play} in options(s)
  end
end
