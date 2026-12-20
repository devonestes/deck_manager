defmodule Doppelgang.OrnithoptersW1cTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp ready do
    {s, first, second} = start()
    s = s |> pass_until(at(1, :main1)) |> State.update_player(first, &%{&1 | lands_played: 1})
    {s, first, second}
  end

  test "Harmonized Crescendo draws for each permanent of the chosen type" do
    {s, first, _} = ready()
    {_a, s} = put(s, first, "Grizzly Bears")
    {_b, s} = put(s, first, "Grizzly Bears")
    {_c, s} = put(s, first, "Llanowar Elves")
    s = lands(s, first, "Island", 6)
    {spell, s} = give(s, first, "Harmonized Crescendo")
    hand = length(State.hand(s, first))
    s = s |> cast(spell) |> resolve()
    assert Enum.any?(options(s), &match?({:choose, :bear}, &1))
    s = act!(s, {:choose, :bear})
    s = resolve(s)
    assert length(State.hand(s, first)) == hand - 1 + 2
  end

  test "Orcrist makes a Treasure for each creature of the type chosen when its bearer hits a player" do
    {s, first, second} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    {_b2, s} = put(s, first, "Grizzly Bears")
    {_elf, s} = put(s, first, "Llanowar Elves")
    {_orcrist, s} = put(s, first, "Orcrist, Goblin-cleaver", attached_to: bears)
    s = to_attacks(s)
    life = life(s, second)
    s = attack(s, [bears]) |> pass_until(&(&1.pending != nil or &1.step == :main2))
    assert life(s, second) == life - 4
    s = act!(s, {:choose, :bear}) |> resolve()
    treasures = Enum.count(s.battlefield, &(&1.card.name == "Treasure" and &1.controller == first))
    assert treasures == 2
  end
end
