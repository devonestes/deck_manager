defmodule Doppelgang.OrnithoptersW1bTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp ready do
    {s, first, second} = start()
    s = s |> pass_until(at(1, :main1)) |> State.update_player(first, &%{&1 | lands_played: 1})
    {s, first, second}
  end

  test "Gate to Phyrexia destroys an artifact only in your upkeep, once a turn" do
    {s, first, second} = start()
    {gate, s} = put(s, first, "Gate to Phyrexia")
    {bears1, s} = put(s, first, "Grizzly Bears")
    {bears2, s} = put(s, first, "Grizzly Bears")
    {ring, s} = put(s, second, "Colossus Hammer")
    {ring2, s} = put(s, second, "Colossus Hammer")
    assert s.step == :upkeep
    s = act!(s, {:activate, gate, 0})
    s = s |> act!({:target, {:permanent, ring}}) |> act!({:sacrifice, bears1}) |> resolve()
    refute on_battlefield?(s, ring)
    assert on_battlefield?(s, ring2)
    assert Enum.all?(options(s), &(not match?({:activate, _, 0}, &1)))
    assert bears2 in Enum.map(s.battlefield, & &1.id)
  end

  test "Gate to Phyrexia can't be activated in main phase" do
    {s, first, _} = ready()
    {_gate, s} = put(s, first, "Gate to Phyrexia")
    {_b, s} = put(s, first, "Grizzly Bears")
    {_r, s} = put(s, first, "Colossus Hammer")
    assert Enum.all?(options(s), &(not match?({:activate, _, _}, &1)))
  end

  test "Drannith Ruins puts counters only on a non-Human creature that entered this turn" do
    {s, first, _} = ready()
    {ruins, s} = put(s, first, "Drannith Ruins")
    s = lands(s, first, "Plains", 2)
    {fresh, s} = put(s, first, "Grizzly Bears", entered: s.turn)
    {_old, s} = put(s, first, "Grizzly Bears")
    {_human, s} = put(s, first, "Accorder Paladin", entered: s.turn)
    s = act!(s, {:activate, ruins, 1})
    assert [{:target, {:permanent, ^fresh}}] = options(s)
    s = s |> act!({:target, {:permanent, fresh}}) |> pay() |> resolve()
    assert State.permanent(s, fresh).counters[:p1p1] == 2
  end

  test "Ghost Quarter destroys a land and its controller may fetch a basic land" do
    {s, first, second} = ready()
    {quarter, s} = put(s, first, "Ghost Quarter")
    {plains, s} = put(s, second, "Plains")
    before = length(State.player(s, second).library)
    s = act!(s, {:activate, quarter, 1})
    s = s |> act!({:target, {:permanent, plains}}) |> resolve()
    refute on_battlefield?(s, plains)
    refute on_battlefield?(s, quarter)
    # They may search (or not).
    assert %{player: ^second, kind: :may} = decision(s)
    s = act!(s, :yes)
    assert %{player: ^second, kind: :search} = decision(s)
    s = act!(s, hd(options(s)))
    assert length(State.player(s, second).library) == before - 1
    assert Enum.count(s.battlefield, &(&1.controller == second and &1.card.name == "Plains")) == 1
  end

  test "Three Tree City adds mana of a colour equal to the creatures of the chosen type" do
    {s, first, _} = ready()
    {city, s} = put(s, first, "Three Tree City", chosen_type: :bear)
    {l1, s} = put(s, first, "Plains")
    {l2, s} = put(s, first, "Plains")
    {_, s} = put(s, first, "Grizzly Bears")
    {_, s} = put(s, first, "Grizzly Bears")
    {_, s} = put(s, first, "Llanowar Elves")
    s = s |> act!({:activate, l1, 0}) |> act!({:activate, l2, 0})
    abilities = State.permanent(s, city).card.abilities

    [i] =
      for {a, i} <- Enum.with_index(abilities),
          Map.get(a, :add) == %{G: 1},
          a.cost != [:tap],
          do: i

    s = act!(s, {:activate, city, i})
    assert State.player(s, first).mana == %{G: 2}
  end

  defp anduril_attack(lands) do
    {s, first, _} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    {_anduril, s} = put(s, first, "Andúril, Narsil Reforged", attached_to: bears)
    {elf, s} = put(s, first, "Llanowar Elves")
    s = lands(s, first, "Plains", lands)
    s = to_attacks(s)
    s = s |> act!({:attack, bears}) |> act!(:done) |> resolve()
    {s, first, bears, elf}
  end

  test "Andúril puts a +1/+1 counter on each creature you control when equipped creature attacks" do
    {s, _first, bears, elf} = anduril_attack(2)
    assert State.permanent(s, bears).counters[:p1p1] == 1
    assert State.permanent(s, elf).counters[:p1p1] == 1
  end

  test "Andúril puts two counters on each creature once you have the city's blessing" do
    {s, first, bears, elf} = anduril_attack(10)
    assert State.player(s, first).blessing
    assert State.permanent(s, bears).counters[:p1p1] == 2
    assert State.permanent(s, elf).counters[:p1p1] == 2
  end

  test "Chainsaw kills a creature as it enters, counts the death, and pumps by its rev counters" do
    {s, first, second} = ready()
    {victim, s} = put(s, second, "Grizzly Bears")
    {mine, s} = put(s, first, "Grizzly Bears")
    s = lands(s, first, "Mountain", 5)
    {saw, s} = give(s, first, "Chainsaw")
    s = s |> cast(saw) |> resolve()
    s = s |> act!({:target, {:permanent, victim}}) |> resolve()
    refute on_battlefield?(s, victim)
    saw_id = Enum.find(s.battlefield, &(&1.card.name == "Chainsaw")).id
    assert State.permanent(s, saw_id).counters[:rev] == 1
    s = equip!(s, saw_id, mine)
    assert Characteristics.power(s, State.permanent(s, mine)) == 3
  end

  defp equip!(s, equipment, creature) do
    s
    |> act!({:activate, equipment, 0})
    |> act!({:target, {:permanent, creature}})
    |> pay()
    |> resolve()
  end

  test "Grafted Wargear sacrifices the creature it's moved off of" do
    {s, first, _} = ready()
    {gear, s} = put(s, first, "Grafted Wargear")
    {bears, s} = put(s, first, "Grizzly Bears")
    {elf, s} = put(s, first, "Llanowar Elves")
    s = equip!(s, gear, bears)
    assert on_battlefield?(s, bears)
    s = equip!(s, gear, elf)
    refute on_battlefield?(s, bears)
    assert State.permanent(s, gear).attached_to == elf
    assert Characteristics.power(s, State.permanent(s, elf)) == 4
  end

  test "Adaptive Omnitool pumps by artifacts and takes an artifact from the top six on attack" do
    deck = List.duplicate("Plains", 9) ++ ["Colossus Hammer"] ++ List.duplicate("Plains", 50)
    {s, first, _} = start([deck, deck])
    {bears, s} = put(s, first, "Grizzly Bears")
    {_tool, s} = put(s, first, "Adaptive Omnitool", attached_to: bears)
    {_hammer, s} = put(s, first, "Colossus Hammer")
    assert Characteristics.power(s, State.permanent(s, bears)) == 4
    s = to_attacks(s)
    s = s |> act!({:attack, bears}) |> act!(:done) |> resolve()
    assert %{kind: :dig, options: [take: [], take: [_]]} = decision(s)
    s = act!(s, List.last(options(s)))
    s = if decision(s).kind == :order_bottom, do: act!(s, hd(options(s))), else: s
    hand = for o <- State.player(s, first).hand, do: o.card.name
    assert "Colossus Hammer" in hand
  end
end
