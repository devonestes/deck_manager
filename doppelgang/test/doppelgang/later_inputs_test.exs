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

  test "drafts and games show what a card is worth beyond its text, more the more often it was seen" do
    game = fn won, names ->
      %{
        won: won,
        drawn: %{0 => Enum.map(names, &{&1, false, won != 0}), 1 => [{"Shock", false, false}]}
      }
    end

    row = fn name, pick -> %{label: name, pick: pick} end

    games =
      List.duplicate(game.(0, ["Lightning Bolt"]), 60) ++
        List.duplicate(game.(1, ["Divination"]), 60)

    seats =
      List.duplicate(%{rate: 0.7, rows: [row.("Lightning Bolt", 0), row.("Divination", 12)]}, 40)

    counts = CardStats.collect(%{}, [%{games: games, seats: seats}])
    shown = CardStats.numbers(counts)
    assert shown["Lightning Bolt"].drawn > 0 and shown["Divination"].drawn < 0
    assert shown["Lightning Bolt"].taken_at < 0 and shown["Divination"].taken_at > 0
    # It was in hand whenever it lost.
    assert shown["Divination"].stuck > shown["Shock"].stuck
    once = CardStats.numbers(CardStats.collect(%{}, [%{games: [hd(games)], seats: []}]))
    assert abs(once["Lightning Bolt"].drawn) < shown["Lightning Bolt"].drawn
    assert CardStats.numbers(%{}) == %{}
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
