defmodule Doppelgang.LordsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Object, Oracle, State}

  defp bury(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    %{s | next_id: s.next_id + 1}
  end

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

    assert [%{affects: {:your_creatures, [:another, {:subtypes, [:dwarf]}]}, power: 1}] =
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

  test "delirium (Dragon's Rage Channeler): four card types in the graveyard" do
    {s, first, _second} = start()
    {channeler, s} = put(s, first, "Dragon's Rage Channeler")

    s =
      s |> bury(first, "Forest") |> bury(first, "Grizzly Bears") |> bury(first, "Lightning Bolt")

    # Two creatures are still one card type.
    s = bury(s, first, "Llanowar Elves")
    assert pt(s, channeler) == {1, 1}
    refute Characteristics.has?(s, State.permanent(s, channeler), :flying)

    s = bury(s, first, "Duress")
    assert pt(s, channeler) == {3, 3}
    o = State.permanent(s, channeler)
    assert Characteristics.has?(s, o, :flying)
    assert Characteristics.has?(s, o, :attacks_each_combat)
  end
end
