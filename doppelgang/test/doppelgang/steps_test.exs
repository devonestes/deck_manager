defmodule Doppelgang.StepsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Steps, Value}
  alias Doppelgang.Agents.{Learn, Student}
  alias Doppelgang.Value.Position

  defp seen(s, p) do
    d = decision(s)
    Learn.asking(Doppelgang.view(s, p), d.kind, d.context)
  end

  defp inputs(s, p, option),
    do: Map.new(Enum.zip(Student.names(), Student.features(seen(s, p), option, false)))

  # A Spacecraft that is a creature at 7 charge counters, and who could be tapped for it.
  defp station(charge, creatures) do
    {s, me, _} = start()
    s = pass_until(s, at(3, :main1))
    {ship, s} = put(s, me, "Pinnacle Kill-Ship", counters: %{charge: charge})

    {ids, s} =
      Enum.map_reduce(creatures, s, fn name, s -> put(s, me, name, summoning_sick: true) end)

    [use] = for {:activate, ^ship, _} = o <- options(s), do: o
    {s, me, use, ids}
  end

  test "a card's steps are the numbers its abilities ask for, whatever the mechanic" do
    steps = &Steps.of_card(Card.get(&1))
    assert steps.("Pinnacle Kill-Ship") == [charge: [7]]
    assert steps.("The Kami War") == [lore: [1, 2, 3]]
    assert steps.("Anthropological Mission") == [quest: [3]]
    assert steps.("Kaito Shizuki") == [loyalty: [2, 7]]
    assert steps.("Grizzly Bears") == []
  end

  test "whom to tap for a Spacecraft: no power, just enough and too much are told apart" do
    {s, me, use, [wall, four, six]} =
      station(3, ["Wall of Omens", "Rumbling Baloth", "Colossal Dreadmaw"])

    # Before anybody is tapped: the most one creature could give.
    now = inputs(s, me, use)
    assert_in_delta now["asking_has"], 3 / 6, 1.0e-6
    assert_in_delta now["asking_misses"], 4 / 6, 1.0e-6
    assert_in_delta now["moves_it_by"], 1.0, 1.0e-6

    s = act!(s, use)
    assert decision(s).kind == :tap_cost
    [none, enough, more] = for id <- [wall, four, six], do: inputs(s, me, {:tap, id})

    what = ~w(moves_it_by moved_still_misses moved_reaches_it moved_past_the_last moved_steps)
    told = fn x -> Enum.map(what, &Float.round(x[&1] * 1.0, 3)) end
    assert told.(none) == [0.0, 0.667, 0.0, 0.0, 0.0]
    assert told.(enough) == [0.667, 0.0, 1.0, 0.0, 0.333]
    assert told.(more) == [1.0, 0.0, 1.0, 0.333, 0.333]
    for x <- [none, enough, more], do: assert_in_delta(x["asking_misses"], 4 / 6, 1.0e-6)
  end

  test "the next level, and counters an option puts on the permanent it names" do
    {s, me, _} = start()
    s = s |> pass_until(at(3, :main1)) |> lands(me, "Plains", 4)
    {class, s} = put(s, me, "Cleric Class")
    [level] = for {:activate, ^class, _} = o <- options(s), do: o
    up = inputs(s, me, level)
    assert up["moved_reaches_it"] == 1.0
    assert_in_delta up["asking_steps_ahead"], 2 / 3, 1.0e-6

    {knight, s} = put(s, me, "Skyknight Squire", counters: %{p1p1: 2})
    knight = Enum.find(s.battlefield, &(&1.id == knight))
    assert %{have: 2, missing: 1, ahead: 1, behind: 0, last: 3} = Steps.stand(knight)
  end

  test "the position network reads how far a side's permanents are" do
    read = fn s, p ->
      all = Map.new(Enum.zip(Position.names(), Position.features(s, p)))

      for who <- ["my", "their"],
          key <- ~w(reached ahead missing),
          do: all["#{who} steps #{key}"]
    end

    {s, me, _, _} = station(3, ["Grizzly Bears"])
    assert read.(s, me) == [0.0, 1.0, 4.0, 0.0, 0.0, 0.0]
    assert read.(s, 1 - me) == [0.0, 0.0, 0.0, 0.0, 1.0, 4.0]
    {s, me, _, _} = station(7, ["Grizzly Bears"])
    assert read.(s, me) == [1.0, 0.0, 0.0, 0.0, 0.0, 0.0]
    assert length(Value.features(s, me)) == length(Value.names())
  end

  test "positions saved before there were steps have none" do
    before = Enum.drop(Value.names(), -10)
    row = Enum.map(1..length(before), &(&1 * 1.0))
    # (Shares of deck types stand behind the inputs.)
    pack = Value.pack([{row ++ [0.25, 0.75], true}, {row ++ [0.5, 0.5], false}])
    filled = Value.filled(pack, before)
    assert Value.width(filled) == length(Value.names()) + 2
    numbers = for <<x::float-32-native <- filled.x>>, do: x

    assert Enum.take(numbers, Value.width(filled)) ==
             row ++ List.duplicate(0.0, 10) ++ [0.25, 0.75]

    half = Value.filled(Value.halved(pack), before)
    assert half.x == Value.halved(filled).x
    assert Value.filled(pack, ["something else" | before]) == nil
    assert Value.filled(pack, Value.names()) == pack
  end
end
