defmodule Doppelgang.OrnithoptersManaTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp ready do
    {s, first, second} = start()
    s = s |> pass_until(at(1, :main1)) |> State.update_player(first, &%{&1 | lands_played: 0})
    {s, first, second}
  end

  defp pool(s, p), do: State.player(s, p).mana
  defp activations(s, id), do: for({:activate, ^id, _, _} = a <- options(s), do: a)

  test "a painland pays life for its mana" do
    {s, first, _} = ready()
    {land, s} = put(s, first, "Horizon Canopy")
    before = life(s, first)

    [i] =
      for {:activate, ^land, i} <- options(s),
          Enum.at(State.permanent(s, land).card.abilities, i).add == %{G: 1},
          do: i

    s = act!(s, {:activate, land, i})
    assert pool(s, first) == %{G: 1}
    assert life(s, first) == before - 1
  end

  test "Ancient Tomb adds two and deals 2 damage to you" do
    {s, first, _} = ready()
    {land, s} = put(s, first, "Ancient Tomb")
    before = life(s, first)
    s = act!(s, {:activate, land, 0})
    assert pool(s, first) == %{C: 2}
    assert life(s, first) == before - 2
  end

  test "Ashnod's Altar sacrifices the creature you choose" do
    {s, first, _} = ready()
    {altar, s} = put(s, first, "Ashnod's Altar")
    {bears, s} = put(s, first, "Grizzly Bears")
    {elf, s} = put(s, first, "Llanowar Elves")

    assert [{:activate, ^altar, _, [^bears]}, {:activate, ^altar, _, [^elf]}] =
             Enum.sort_by(activations(s, altar), &elem(&1, 3))

    s = act!(s, {:activate, altar, 0, [bears]})
    assert pool(s, first) == %{C: 2}
    refute on_battlefield?(s, bears)
    assert on_battlefield?(s, elf)
  end

  test "Springleaf Drum taps an untapped creature, summoning sick or not" do
    {s, first, _} = ready()
    {drum, s} = put(s, first, "Springleaf Drum")
    {bears, s} = put(s, first, "Grizzly Bears")
    refute Enum.any?(options(s), &match?({:activate, ^drum, _}, &1))
    [{:activate, ^drum, i, [^bears]} | _] = activations(s, drum)
    s = act!(s, {:activate, drum, i, [bears]})
    assert State.permanent(s, bears).tapped
    assert State.permanent(s, drum).tapped
    assert Enum.sum(Map.values(pool(s, first))) == 1
  end

  test "Krark-Clan Ironworks may sacrifice itself" do
    {s, first, _} = ready()
    {ironworks, s} = put(s, first, "Krark-Clan Ironworks")
    s = act!(s, {:activate, ironworks, 0, [ironworks]})
    assert pool(s, first) == %{C: 2}
    refute on_battlefield?(s, ironworks)
  end

  test "sacrifice mana abilities aren't offered with nothing to sacrifice" do
    {s, first, _} = ready()
    {altar, s} = put(s, first, "Ashnod's Altar")
    assert activations(s, altar) == []
    _ = first
  end
end
