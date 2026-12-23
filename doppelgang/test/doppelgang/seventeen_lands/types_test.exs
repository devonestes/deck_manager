defmodule Doppelgang.SeventeenLands.TypesTest do
  use ExUnit.Case, async: true

  alias Doppelgang.SeventeenLands.{Compare, Types}

  @names [
    "Burst Lightning",
    "Courageous Goblin",
    "Goblin Boarders",
    "Think Twice",
    "Refute",
    "Fleeting Distraction",
    "Mountain"
  ]

  # 120 UR decks: aggro ones play cards 0-2, spell ones cards 3-5; the first of each kind wins most.
  defp data do
    decks =
      for i <- 1..120 do
        aggro = rem(i, 2) == 0

        cards =
          if aggro, do: [{0, 2}, {1, 3}, {2, 2}, {6, 8}], else: [{3, 2}, {4, 3}, {5, 2}, {6, 8}]

        gih = if aggro, do: [{0, 10, 7}, {1, 10, 6}], else: [{3, 10, 4}, {4, 10, 5}]

        %{
          draft_id: "d#{i}",
          build: 0,
          colours: "UR",
          splash: if(i <= 12, do: "G", else: ""),
          games: 10,
          wins: if(aggro, do: 7, else: 4),
          rank: "gold",
          win_rate: 0.62,
          n_games: 100.0,
          cards: cards,
          gih: gih
        }
      end

    %{names: @names, decks: decks}
  end

  test "analyse splits a colour pair's decks into types and builds their card tables" do
    result = Types.analyse(data())
    assert result.decks == 120
    assert result.pairs["UR"].types == 2
    assert result.pairs["UR"].splash == 0.1

    assert [aggro, spells] = result.types
    assert aggro.decks == 60 and spells.decks == 60

    types = Map.new(result.types, fn t -> {hd(t.signature), t} end)
    red = Enum.find(result.types, &("Courageous Goblin" in &1.signature))
    blue = Enum.find(result.types, &("Think Twice" in &1.signature))
    assert map_size(types) == 2

    card = Enum.find(red.cards, &(&1.name == "Courageous Goblin"))
    assert card.incl == 1.0
    assert card.copies == 3.0
    assert card.gih_wr == 0.6
    assert card.gih_games == 600
    assert red.win_rate == 0.7
    assert blue.win_rate == 0.4
    assert Enum.find(blue.cards, &(&1.name == "Courageous Goblin")) == nil
  end

  test "assign picks the type whose cards a deck is closest to" do
    result = Types.analyse(data())
    red = Enum.find(result.types, &("Courageous Goblin" in &1.signature))
    blue = Enum.find(result.types, &("Think Twice" in &1.signature))

    assert Types.assign(result.types, "UR", %{"Burst Lightning" => 2, "Goblin Boarders" => 1}) ==
             red.id

    assert Types.assign(result.types, "UR", %{"Refute" => 3}) == blue.id
    assert Types.assign(result.types, "WB", %{"Refute" => 3}) == nil
  end

  @tag :slow
  test "as-picked rates come from the draft's picks by drafters of the type" do
    drafts = %{
      names: @names,
      drafts: [
        %{draft_id: "d2", picks: [{0, 0, [0, 3], 1}, {1, 3, [1], 1}]},
        %{draft_id: "d4", picks: [{0, 4, [1], 1}]}
      ]
    }

    result = Types.analyse(data(), drafts)
    red = Enum.find(result.types, &("Courageous Goblin" in &1.signature))
    card = Enum.find(red.cards, &(&1.name == "Courageous Goblin"))
    # overall picks 1, 18 and 5
    assert card.picked_n == 3
    assert card.picked == 8.0
  end

  test "a small pair keeps a single type" do
    small = Enum.take(data().decks, 50)
    result = Types.analyse(%{names: @names, decks: small})
    assert result.pairs["UR"].types == 1
  end

  test "spearman ranks with ties" do
    assert Compare.spearman([{1, 10}, {2, 20}, {3, 30}]) == 1.0
    assert Compare.spearman([{1, 30}, {2, 20}, {3, 10}]) == -1.0
    assert Compare.spearman([{1, 1}, {1, 2}, {1, 3}]) == nil
    assert Compare.spearman([{1, 1}]) == nil
  end
end
