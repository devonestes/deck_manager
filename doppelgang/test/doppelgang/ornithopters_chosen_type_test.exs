defmodule Doppelgang.OrnithoptersChosenTypeTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp ready do
    {s, first, second} = start()
    s = s |> pass_until(at(1, :main1)) |> State.update_player(first, &%{&1 | lands_played: 1})
    {s, first, second}
  end

  defp size(s, id) do
    o = State.permanent(s, id)
    {Characteristics.power(s, o), Characteristics.toughness(s, o)}
  end

  test "Door of Destinies counts spells of the chosen type and pumps that type" do
    {s, first, _} = ready()
    {door, s} = put(s, first, "Door of Destinies", chosen_type: :bear)
    {bears, s} = put(s, first, "Grizzly Bears")
    {elf, s} = put(s, first, "Llanowar Elves")
    s = lands(s, first, "Forest", 4)
    {spell, s} = give(s, first, "Grizzly Bears")
    s = s |> cast(spell) |> resolve()
    assert State.permanent(s, door).counters[:charge] == 1
    assert size(s, bears) == {3, 3}
    assert size(s, elf) == {1, 1}

    {elf_spell, s} = give(s, first, "Llanowar Elves")
    s = s |> cast(elf_spell) |> resolve()
    assert State.permanent(s, door).counters[:charge] == 1
  end

  test "Chronicle of Victory draws for spells of the chosen type and pumps that type" do
    {s, first, _} = ready()
    {_chronicle, s} = put(s, first, "Chronicle of Victory", chosen_type: :elf)
    {elf, s} = put(s, first, "Llanowar Elves")
    {bears, s} = put(s, first, "Grizzly Bears")
    assert size(s, elf) == {3, 3}
    assert size(s, bears) == {2, 2}
    assert Characteristics.has?(s, State.permanent(s, elf), :first_strike)
    s = lands(s, first, "Forest", 4)
    {spell, s} = give(s, first, "Llanowar Elves")
    hand = length(State.hand(s, first))
    s = s |> cast(spell) |> resolve()
    assert length(State.hand(s, first)) == hand
  end
end
