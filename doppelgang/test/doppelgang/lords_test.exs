defmodule Doppelgang.LordsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, Oracle, State}

  defp pt(s, id) do
    o = State.permanent(s, id)
    {Characteristics.power(s, o), Characteristics.toughness(s, o)}
  end

  defp statics(line) do
    {:ok, card, _} = Oracle.parse("Lord {1}\nCreature — Dwarf 1/1\n" <> line)
    card.statics
  end

  test "lords' subjects: other, by type, by subtype, tapped" do
    assert [%{affects: {:your_creatures, [:another, {:type, :artifact}]}, power: 1}] =
             statics("Other artifact creatures you control get +1/+0.")

    assert [%{affects: {:your_creatures, [:another, {:subtype, :dwarf}]}, power: 1}] =
             statics("Other Dwarves you control get +1/+0.")

    assert [%{affects: {:your_creatures, []}, keywords: [:trample]}] =
             statics("Creatures you control have trample.")

    assert [%{affects: {:your_creatures, [:another, :tapped]}, keywords: [:hexproof]}] =
             statics("Other tapped creatures you control have hexproof.")

    # An instant's "creatures you control get +2/+0 until end of turn" isn't a static.
    {:ok, card, _} =
      Oracle.parse("Rally {R}\nInstant\nCreatures you control get +2/+0 until end of turn.")

    assert Map.get(card, :statics, []) == []
  end

  test "Jetmir: +1/+0 and vigilance with three or more creatures, then more" do
    {s, first, second} = start()
    {jetmir, s} = put(s, first, "Jetmir, Nexus of Revels")
    {bears, s} = put(s, first, "Grizzly Bears")
    {theirs, s} = put(s, second, "Grizzly Bears")
    assert pt(s, bears) == {2, 2}
    refute Characteristics.has?(s, State.permanent(s, bears), :vigilance)

    {_elves, s} = put(s, first, "Llanowar Elves")
    assert pt(s, bears) == {3, 2}
    assert pt(s, jetmir) == {6, 4}
    assert Characteristics.has?(s, State.permanent(s, bears), :vigilance)
    refute Characteristics.has?(s, State.permanent(s, bears), :trample)
    assert pt(s, theirs) == {2, 2}

    s = Enum.reduce(1..3, s, fn _, s -> s |> put(first, "Llanowar Elves") |> elem(1) end)
    assert pt(s, bears) == {4, 2}
    assert Characteristics.has?(s, State.permanent(s, bears), :trample)
  end
end
