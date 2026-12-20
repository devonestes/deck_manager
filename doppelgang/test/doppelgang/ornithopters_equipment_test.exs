defmodule Doppelgang.OrnithoptersEquipmentTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, Combat, State}

  defp ready do
    {s, first, second} = start()
    s = s |> pass_until(at(1, :main1)) |> State.update_player(first, &%{&1 | lands_played: 1})
    {s, first, second}
  end

  defp equip!(s, equipment, creature, index \\ 0) do
    s
    |> act!({:activate, equipment, index})
    |> act!({:target, {:permanent, creature}})
    |> pay()
    |> resolve()
  end

  test "Colossus Hammer gives +10/+10 and takes flying away" do
    {s, first, _} = ready()
    s = lands(s, first, "Plains", 8)
    {hammer, s} = put(s, first, "Colossus Hammer")
    {bird, s} = put(s, first, "Serra Angel")
    s = equip!(s, hammer, bird)
    o = State.permanent(s, bird)
    assert Characteristics.power(s, o) == 14
    refute Characteristics.has?(s, o, :flying)
    assert Characteristics.has?(s, o, :vigilance)
  end

  test "Transmogrant's Crown has an equip ability for each of its costs" do
    {s, first, _} = ready()
    {crown, s} = put(s, first, "Transmogrant's Crown")
    {bears, s} = put(s, first, "Grizzly Bears")
    abilities = State.permanent(s, crown).card.abilities
    assert [{:mana, [2]}, {:mana, [:B]}] = Enum.flat_map(abilities, & &1.cost)
    s = lands(s, first, "Swamp", 1)
    refute {:activate, crown, 0} in options(s)
    s = equip!(s, crown, bears, 1)
    assert State.permanent(s, crown).attached_to == bears
  end

  test "Wrecking Ball Arm equips a legendary creature for {3}, any creature for {7}" do
    {s, first, _} = ready()
    s = lands(s, first, "Plains", 3)
    {arm, s} = put(s, first, "Wrecking Ball Arm")
    {bears, s} = put(s, first, "Grizzly Bears")
    {legend, s} = put(s, first, "Oroku Saki, Shredder Rising")
    decision = decision(s)
    assert {:activate, arm, 0} in decision.options
    s = s |> act!({:activate, arm, 0})
    targets = for {:target, {:permanent, id}} <- decision(s).options, do: id
    assert targets == [legend]
    _ = bears
    _ = first
  end

  test "Wrecking Ball Arm: base 7/7 and can't be blocked by power 2 or less" do
    {s, first, second} = ready()
    s = lands(s, first, "Plains", 7)
    {arm, s} = put(s, first, "Wrecking Ball Arm")
    {bears, s} = put(s, first, "Grizzly Bears")
    s = equip!(s, arm, bears, 1)
    o = State.permanent(s, bears)
    assert {Characteristics.power(s, o), Characteristics.toughness(s, o)} == {7, 7}
    {small, s} = put(s, second, "Savannah Lions")
    {big, s} = put(s, second, "Serra Angel")
    assert Combat.can_block?(s, State.permanent(s, big), State.permanent(s, bears))
    refute Combat.can_block?(s, State.permanent(s, small), State.permanent(s, bears))
  end
end
