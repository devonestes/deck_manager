defmodule Doppelgang.NextSharedRevealsTest do
  # Cards revealed from the top of a library until one of a kind, the top card revealed for
  # what it is, and a search whose card goes somewhere else on a condition.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  defp library(s, p), do: for(o <- State.player(s, p).library, do: o.card.name)

  defp stack_top(s, p, names),
    do: Enum.reduce(Enum.reverse(names), s, fn name, s -> s |> on_top(p, name) |> elem(1) end)

  test "The Regalia attacking: the first land onto the battlefield tapped, the rest below" do
    {s, a, _} = table()
    {regalia, s} = put(s, a, "The Regalia")
    {bears, s} = put(s, a, "Grizzly Bears")
    s = pass_until(s, at(3, :main1))
    s = stack_top(s, a, ["Divination", "Lightning Bolt", "Forest"])
    size = length(library(s, a))
    s = s |> act!({:activate, regalia, 0}) |> act!({:tap, bears}) |> finish()
    s = pass_until(s, &(decision(&1).kind == :attack))
    s = s |> act!({:attack, regalia}) |> act!(:done) |> finish()
    assert [forest] = mine(s, a, "Forest")
    assert forest.tapped
    assert length(library(s, a)) == size - 1
    assert Enum.sort(Enum.take(library(s, a), -2)) == ["Divination", "Lightning Bolt"]
  end

  test "Nissa: mana for each land, and the second time an Elf or Elemental card" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Nissa, Resurgent Animist")
    s = stack_top(s, a, ["Divination", "Llanowar Elves", "Grizzly Bears"])
    s = State.update_player(s, a, &%{&1 | lands_played: -1})
    {first, s} = give(s, a, "Forest")
    {second, s} = give(s, a, "Forest")
    s = s |> act!({:play_land, first}) |> finish()
    refute "Llanowar Elves" in hand(s, a)
    assert State.player(s, a).mana |> Map.values() |> Enum.sum() == 1
    s = s |> act!({:play_land, second}) |> finish()
    assert "Llanowar Elves" in hand(s, a)
    assert hd(library(s, a)) == "Grizzly Bears"
    assert List.last(library(s, a)) == "Divination"
  end

  test "Thrasios: a land onto the battlefield tapped, or else a card drawn" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 8)
    {thrasios, s} = put(s, a, "Thrasios, Triton Hero")
    keep = fn d -> Enum.find(d.options, hd(d.options), &match?({:scry, [_], []}, &1)) end

    land = s |> stack_top(a, ["Forest"]) |> activate(thrasios, 0) |> finish(keep)
    assert [forest] = mine(land, a, "Forest")
    assert forest.tapped
    refute "Forest" in hand(land, a)

    spell = s |> stack_top(a, ["Divination"]) |> activate(thrasios, 0) |> finish(keep)
    assert "Divination" in hand(spell, a)
  end

  test "From Father to Son: a Vehicle card into the hand; cast with flashback, onto the battlefield" do
    {s, a, _} = table()
    s = lands(s, a, "Plains", 7)
    {_, s} = on_top(s, a, "The Regalia")
    {spell, s} = give(s, a, "From Father to Son")
    found = fn d -> Enum.find(d.options, hd(d.options), &match?({:search, _}, &1)) end
    hand = s |> cast(spell) |> finish(found)
    assert "The Regalia" in hand(hand, a)

    {again, s} = in_graveyard(s, a, "From Father to Son")
    back = s |> act!({:flashback, again}) |> pay() |> finish(found)
    assert [_] = mine(back, a, "The Regalia")
    refute "The Regalia" in hand(back, a)
  end
end
