defmodule DeckManager.SimTest do
  use ExUnit.Case, async: true

  alias DeckManager.Card
  alias DeckManager.Sim.{Deckbuilder, Draft, Forge, Stats}

  # Trimmed real output from `forge sim -t RoundRobin -p 2 -m 1 -q`.
  @output """
  Round 1 Pairings:
  red[0] BYE
  green[0] vs red2[0]
  Round 1 - red[0] BYE
  Round 1 - green[0] vs red2[0]
  Game Outcome: Match Duration 0m : 05s
  Game Outcome: Turn 8
  Game Outcome: green has lost because life total reached 0
  Game Outcome: red2 has won because all opponents have lost
  Match Result: green: 0 red2: 1
  Game Result: Game 1 ended in 6786 ms. red2 has won!
  Match Winner - red2!
  End Round - 1
  Round 2 Pairings:
  red[0] vs green[0]
  red2[3] BYE
  Round 2 - red[0] vs green[0]
  Game Outcome: Turn 6
  Game Result: Game 1 ended in 1853 ms. red has won!
  Match Winner - red!
  Round 2 - red2[3] BYE
  End Round - 2
  Round 3 - red[3] vs red2[3]
  Match Result: red: 0 red2: 0
  End Round - 3
  red		2 Wins(0 Byes)-0 Losses-0 Ties	=>	6 Points
  """

  test "parses each game's players, winner and length, ignoring byes" do
    assert Forge.parse(@output) == [
             %{a: "green", b: "red2", winner: "red2", turns: 8},
             %{a: "red", b: "green", winner: "red", turns: 6},
             %{a: "red", b: "red2", winner: nil, turns: nil}
           ]
  end

  test "a draw counts half a win to each side" do
    games = [
      %{"a" => "x", "b" => "y", "winner" => "x"},
      %{"a" => "x", "b" => "y", "winner" => nil}
    ]

    assert Stats.deck_results(%{"games" => games}) == %{"x" => {1.5, 2}, "y" => {0.5, 2}}
  end

  test "--until times: later today, tomorrow, or recently passed" do
    now = ~N[2026-12-11 21:00:00]

    in_hours = fn hh_mm ->
      DateTime.diff(Mix.Tasks.Mtg.Sim.deadline(hh_mm, now), DateTime.utc_now(), :minute) / 60
    end

    assert_in_delta in_hours.("23:00"), 2.0, 0.05
    assert_in_delta in_hours.("06:45"), 9.75, 0.05
    # 18:00 passed 3 hours ago: already over, not tomorrow
    assert_in_delta in_hours.("18:00"), -3.0, 0.05
  end

  test "games against decks from outside the draft are dropped" do
    record = %{
      "decks" => [%{"name" => "x"}, %{"name" => "y"}],
      "games" => [
        %{"a" => "x", "b" => "y", "winner" => "x"},
        %{"a" => "x", "b" => "stale", "winner" => "stale"}
      ]
    }

    assert DeckManager.Sim.own_games(record)["games"] == [
             %{"a" => "x", "b" => "y", "winner" => "x"}
           ]
  end

  defp card(name, colors, opts \\ []) do
    %Card{
      name: name,
      colors: colors,
      color_identity: Keyword.get(opts, :identity, colors),
      type_line: Keyword.get(opts, :type, "Creature — Bear"),
      mana_cost: Keyword.get(opts, :cost, Enum.map_join(colors, &"{#{&1}}")),
      cmc: 2
    }
  end

  test "builds a 40-card deck in the pool's strongest pair with on-color duals" do
    blue = for i <- 1..14, do: card("Blue #{i}", ["U"])
    black = for i <- 1..12, do: card("Black #{i}", ["B"])
    red = for i <- 1..5, do: card("Red #{i}", ["R"])
    dual = card("Dimir Land", [], identity: ["U", "B"], type: "Land")
    offdual = card("Boros Land", [], identity: ["R", "W"], type: "Land")
    pool = blue ++ black ++ red ++ [dual, offdual]
    values = Map.new(pool, &{&1.name, 1.0})

    deck = Deckbuilder.build(pool, values)

    assert deck.colors == ["U", "B"]
    assert Deckbuilder.size(deck) == 40
    assert length(deck.spells) == 23
    assert Enum.map(deck.lands, & &1.name) == ["Dimir Land"]
    assert Enum.all?(deck.spells, fn c -> Enum.all?(c.colors, &(&1 in ["U", "B"])) end)
    assert Map.values(deck.basics) |> Enum.sum() == 16
  end

  test "castability follows Karsten's source counts" do
    sources = %{"U" => 9, "B" => 3}
    assert Deckbuilder.castability(%{card("a", ["U"], cost: "{U}") | cmc: 1}, sources) == 1.0
    # A cheap splash card is hard to cast on time; a late one is easier.
    assert Deckbuilder.castability(%{card("b", ["B"], cost: "{B}") | cmc: 1}, sources) == 3 / 9
    assert Deckbuilder.castability(%{card("c", ["B"], cost: "{4}{B}") | cmc: 5}, sources) == 3 / 5
    # Double pips need three more sources; hybrid uses the better color.
    assert Deckbuilder.castability(%{card("d", ["U"], cost: "{U}{U}") | cmc: 2}, sources) ==
             9 / 11

    assert Deckbuilder.castability(%{card("e", ["U", "B"], cost: "{U/B}") | cmc: 1}, sources) ==
             1.0
  end

  test "basics go to the color whose cards they make castable" do
    spells = for i <- 1..10, do: card("U#{i}", ["U"], cost: "{1}{U}")
    splash = %{card("B", ["B"], cost: "{4}{B}") | cmc: 5}
    values = Map.new([splash | spells], &{&1.name, 1.0})
    basics = Deckbuilder.allocate_basics(14, [splash | spells], %{"U" => 2, "B" => 1}, values)
    assert basics == %{"U" => 10, "B" => 4}
  end

  test "splashes a third color when the pool has fixing and the cards are worth it" do
    blue = for i <- 1..12, do: card("Blue #{i}", ["U"])
    black = for i <- 1..10, do: card("Black #{i}", ["B"])
    bomb = card("Red bomb", ["R"], cost: "{3}{R}")
    fixing = for i <- 1..3, do: card("Grixis Land #{i}", [], identity: ~w(U B R), type: "Land")
    pool = blue ++ black ++ [bomb | fixing]
    values = pool |> Map.new(&{&1.name, 1.0}) |> Map.put("Red bomb", 5.0)

    deck = Deckbuilder.build(pool, values)
    assert deck.colors == ["U", "B", "R"]
    assert "Red bomb" in Enum.map(deck.spells, & &1.name)
    assert length(deck.lands) == 3
    assert Deckbuilder.size(deck) == 40

    # The same pool without fixing stays two colors unless the card is huge.
    deck = Deckbuilder.build(blue ++ black ++ [bomb], Map.put(values, "Red bomb", 2.0))
    assert deck.colors == ["U", "B"]
  end

  test "a draft deals every seat 45 picks with no card drafted twice" do
    cards = for i <- 1..400, do: card("Card #{i}", [Enum.at(~w(W U B R G), rem(i, 5))])
    values = Map.new(cards, &{&1.name, rem(:erlang.phash2(&1.name), 100) / 25})

    seats = Draft.run(cards, seed: 7, values: values)

    assert length(seats) == 8
    assert Enum.all?(seats, &(length(&1.picks) == 45))
    names = Enum.flat_map(seats, fn s -> Enum.map(s.picks, & &1.name) end)
    assert length(Enum.uniq(names)) == 360
    assert Draft.run(cards, seed: 7, values: values) == seats
  end

  test "committed bots stay in their colors" do
    pool = for i <- 1..12, do: card("Pool #{i}", if(rem(i, 2) == 0, do: ["U"], else: ["B"]))
    pack = [card("Great red card", ["R"]), card("Decent blue card", ["U"])]
    values = %{"Great red card" => 2.0, "Decent blue card" => 1.5}
    values = Map.merge(values, Map.new(pool, &{&1.name, 1.0}))

    assert Draft.pick(pack, pool, values).name == "Decent blue card"
    assert Draft.pick(pack, [], values).name == "Great red card"
  end
end
