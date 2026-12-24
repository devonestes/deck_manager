defmodule Doppelgang.LaterInputsTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, CardStats, DeckModel, HandModel, PickTiming, Value}

  defp cards(names), do: Enum.map(names, &Card.get/1)
  defp input(names, row, name), do: Enum.at(row, Enum.find_index(names, &(to_string(&1) == name)))

  test "a strong card of another colour can be told from a poor one, and what a splash would take" do
    set =
      Map.merge(
        Map.new(
          ["Grizzly Bears", "Llanowar Elves", "Shock", "Divination", "Giant Growth"],
          &{&1, 1.0}
        ),
        %{"Lightning Bolt" => 4.0}
      )

    # The deck's own values take the same off every card it can't cast.
    values = %{set | "Lightning Bolt" => 1.0, "Shock" => -2.0}
    pool = cards(["Grizzly Bears", "Llanowar Elves", "Grizzly Bears", "Giant Growth"])
    pack = cards(["Lightning Bolt", "Shock", "Grizzly Bears"])
    names = PickTiming.names()
    seen = for k <- 15..12//-1, do: List.duplicate("Forest", k)
    about = %{set: set, best: %{"Lightning Bolt" => 3.0}, place: nil}
    rows = fn pool -> PickTiming.rows(pack, pool, values, seen, 15, about) end
    [bolt, shock, bears] = rows.(pool)
    assert length(bolt) == length(names) and Enum.all?(bolt, &is_float/1)

    assert input(names, bolt, "bomb_off_colour") == 1.0 and
             input(names, shock, "bomb_off_colour") == 0.0

    assert input(names, bolt, "set_worth") > input(names, bears, "set_worth")
    assert input(names, bolt, "off_pips") > 0 and input(names, bears, "off_pips") == 0.0
    assert input(names, bolt, "castable_by_10") > input(names, bolt, "castable_by_6")
    assert input(names, bears, "castable_by_6") == 1.0
  end

  test "drafts and games show how cards, lands, hands and plays did, more surely the more often" do
    shown = fn cards, lands, plays ->
      %{
        cards: Enum.map(cards, fn {n, what} -> {n, [:drawn | what]} end),
        lands: lands,
        hand: {3, 2, 1, 7, true},
        plays: plays
      }
    end

    good = %{
      won: 0,
      shown: %{
        0 => shown.([{"Lightning Bolt", [:used]}], 17, [{:answer, :early}]),
        1 => shown.([{"Shock", [:used]}], 14, [{:nothing, :early}])
      }
    }

    bad = %{
      won: 1,
      shown: %{
        0 => shown.([{"Divination", [:late, :held, :behind]}], 14, []),
        1 => shown.([{"Shock", [:used]}], 17, [{:answer, :early}])
      }
    }

    row = fn name, pick -> %{label: name, pick: pick} end

    seats =
      List.duplicate(%{rate: 0.7, rows: [row.("Lightning Bolt", 0), row.("Divination", 12)]}, 40)

    many =
      CardStats.numbers(
        CardStats.collect(%{}, [
          %{games: List.duplicate(good, 60) ++ List.duplicate(bad, 60), seats: seats}
        ])
      )

    assert many["Lightning Bolt"].drawn > 0 and many["Divination"].drawn < 0
    assert many["Lightning Bolt"].taken_at < 0 and many["Divination"].taken_at > 0
    assert many["Divination"].stuck > 0
    assert many[{:lands, 17}] > 0 and many[{:lands, 14}] < 0
    assert many[{:play, {:answer, :early}}] > 0

    once = CardStats.numbers(CardStats.collect(%{}, [%{games: [good], seats: []}]))
    assert abs(once["Lightning Bolt"].drawn) < many["Lightning Bolt"].drawn
    assert CardStats.numbers(%{}) == %{}

    # Kept for an environment, the networks read them.
    dir = Path.join(System.tmp_dir!(), "stats_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)

    CardStats.save(
      CardStats.collect(%{}, [%{games: List.duplicate(good, 60), seats: seats}]),
      "a place of tests",
      dir
    )

    assert CardStats.lands("a place of tests", 17) > CardStats.lands("a place of tests", 14)
    assert CardStats.lands("another place", 17) == 0.0
    deck = List.duplicate("Lightning Bolt", 23) ++ List.duplicate("Mountain", 17)
    at = &(&1 |> Enum.at(Enum.find_index(DeckModel.names(), fn n -> n == "won_with_17" end)))
    assert at.(DeckModel.features(deck, nil, [], "a place of tests")) > 0
    assert at.(DeckModel.features(deck)) == 0.0
  end

  test "every network gets as many numbers as it has names" do
    deck =
      List.duplicate("Lightning Bolt", 12) ++
        List.duplicate("Grizzly Bears", 11) ++
        List.duplicate("Mountain", 9) ++ List.duplicate("Forest", 8)

    row = DeckModel.features(deck, %{"Lightning Bolt" => 3.0})
    assert length(row) == length(DeckModel.names()) and Enum.all?(row, &is_float/1)

    assert input(DeckModel.names(), row, "bad_draw") > 0 and
             input(DeckModel.names(), row, "bad_draw") < 1

    hand =
      HandModel.features(
        HandModel.deck(deck, against: deck),
        ["Mountain", "Forest", "Lightning Bolt", "Grizzly Bears", "Mountain"],
        true
      )

    assert length(hand) == length(HandModel.names()) and Enum.all?(hand, &is_number/1)
    assert input(HandModel.names(), hand, "turns to the first play") == 0.2

    s = Doppelgang.new([deck, deck], seed: 4)
    row = Value.features(s, 0)
    assert length(row) == length(Value.names()) and Enum.all?(row, &is_float/1)
    assert Value.names() == Enum.uniq(Value.names())
  end
end
