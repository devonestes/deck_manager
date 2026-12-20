defmodule Doppelgang.CardGapTest do
  use ExUnit.Case, async: true

  alias Doppelgang.CardGap

  test "a human tally counts games in hand and not seen per card, leaving out basic lands" do
    names = ["Plains", "Shock", "Grizzly Bears"]

    decks = [
      %{games: 10, wins: 6, cards: [{0, 17}, {1, 1}, {2, 2}], gih: [{1, 4, 3}, {2, 5, 4}]},
      %{games: 5, wins: 2, cards: [{1, 1}], gih: [{1, 2, 1}]}
    ]

    tally = CardGap.human_tally(decks, names)
    assert Map.keys(tally) |> Enum.sort() == ["Grizzly Bears", "Shock"]
    assert tally["Shock"] == %{gih_n: 6, gih_w: 4, nih_n: 9, nih_w: 4}
    assert tally["Grizzly Bears"] == %{gih_n: 5, gih_w: 4, nih_n: 5, nih_w: 2}
  end

  test "an engine tally counts a card once a game for the player whose deck it is in" do
    games = [
      %{
        decks: [["Shock", "Shock", "Plains"], ["Grizzly Bears"]],
        seen: [["Shock"], []],
        winner: 0
      },
      %{decks: [["Shock", "Plains"], ["Shock"]], seen: [[], ["Shock"]], winner: 0},
      %{decks: [["Shock"], ["Grizzly Bears"]], seen: [["Shock"], ["Grizzly Bears"]], winner: nil}
    ]

    tally = CardGap.engine_tally(games)
    refute Map.has_key?(tally, "Plains")
    assert tally["Shock"] == %{gih_n: 3, gih_w: 1, nih_n: 1, nih_w: 1}
    assert tally["Grizzly Bears"] == %{gih_n: 1, gih_w: 0, nih_n: 1, nih_w: 0}
  end

  test "lift is the win rate in hand less the win rate not seen, with a standard error" do
    s = CardGap.stats(%{gih_n: 100, gih_w: 60, nih_n: 100, nih_w: 50})
    assert_in_delta s.lift, 0.10, 1.0e-9
    assert_in_delta s.se, :math.sqrt(0.6 * 0.4 / 100 + 0.25 / 100), 1.0e-9
    assert CardGap.stats(%{gih_n: 3, gih_w: 1, nih_n: 0, nih_w: 0}).lift == nil
  end

  test "gaps are engine lift less human lift, the biggest shortfall first, and need enough games" do
    human = %{
      "Shock" => %{gih_n: 1000, gih_w: 600, nih_n: 1000, nih_w: 500},
      "Grizzly Bears" => %{gih_n: 1000, gih_w: 520, nih_n: 1000, nih_w: 500},
      "Rare" => %{gih_n: 1000, gih_w: 520, nih_n: 1000, nih_w: 500}
    }

    engine = %{
      "Shock" => %{gih_n: 300, gih_w: 150, nih_n: 300, nih_w: 150},
      "Grizzly Bears" => %{gih_n: 300, gih_w: 180, nih_n: 300, nih_w: 150},
      "Rare" => %{gih_n: 10, gih_w: 5, nih_n: 300, nih_w: 150}
    }

    gaps = CardGap.gaps(human, engine, 200)
    assert Enum.map(gaps, & &1.card) == ["Shock", "Grizzly Bears"]
    [shock, bears] = gaps
    assert_in_delta shock.gap, -0.10, 1.0e-9
    assert_in_delta bears.gap, 0.10 - 0.02, 1.0e-9
    assert shock.ci > 0

    assert_in_delta CardGap.mean_gap(gaps), (-0.10 + 0.08) / 2, 1.0e-9

    kinds = CardGap.by_kind(gaps)
    assert_in_delta kinds["does:burn"].gap, -0.10, 1.0e-9
    assert kinds["creature"].cards == 1
  end

  test "kinds describe a card by what it is and does" do
    assert "instant" in CardGap.kinds("Shock")
    assert "does:burn" in CardGap.kinds("Shock")
    assert "mv:1" in CardGap.kinds("Shock")
    assert "creature" in CardGap.kinds("Grizzly Bears")
    assert "mv:2" in CardGap.kinds("Grizzly Bears")
    assert "land" in CardGap.kinds("Forest")
    refute Enum.any?(CardGap.kinds("Forest"), &String.starts_with?(&1, "mv:"))
  end

  test "the cards a player has seen are those of the deck no longer in its library" do
    deck = ["Forest", "Forest", "Grizzly Bears", "Shock"]
    state = Doppelgang.new([deck, deck], seed: 1)
    assert CardGap.seen(state, 0, deck) == []

    state =
      Enum.reduce(1..2, state, fn _, s -> Doppelgang.State.draw(s, 0) end)

    drawn = state.players[0].hand |> Enum.map(& &1.card.name) |> Enum.sort()
    assert CardGap.seen(state, 0, deck) |> Enum.sort() == Enum.uniq(drawn)
    assert CardGap.seen(state, 1, deck) == []
  end

  test "player tiers follow the win-rate bucket and need 50 games" do
    d = fn rate, games -> %{win_rate: rate, n_games: games} end
    assert CardGap.tier(d.(0.65, 100)) == :top
    assert CardGap.tier(d.(0.6, 50)) == :top
    assert CardGap.tier(d.(0.6, 40)) == nil
    assert CardGap.tier(d.(0.5, 100)) == :average
    assert CardGap.tier(d.(0.55, 100)) == :average
    assert CardGap.tier(d.(0.56, 100)) == nil
    assert CardGap.tier(d.(0.45, 100)) == :bad
    assert CardGap.tier(d.(0.46, 100)) == nil
    assert CardGap.tier(d.(nil, nil)) == nil
  end

  test "tier tallies split decks by tier and tier_compare finds the closest tier" do
    mk = fn rate, wins, gih_w ->
      %{
        win_rate: rate,
        n_games: 100,
        games: 100,
        wins: wins,
        cards: [{0, 1}],
        gih: [{0, 50, gih_w}]
      }
    end

    decks = [mk.(0.65, 65, 40), mk.(0.52, 52, 30), mk.(0.40, 40, 20), mk.(0.58, 58, 30)]
    {tallies, sizes} = CardGap.tier_tallies(decks, ["Shock"])
    assert sizes.top == %{decks: 1, games: 100}
    assert sizes.bad.decks == 1
    assert tallies.top["Shock"] == %{gih_n: 50, gih_w: 40, nih_n: 50, nih_w: 25}

    engine = %{"Shock" => %{gih_n: 200, gih_w: 100, nih_n: 200, nih_w: 100}}
    {per_tier, [row]} = CardGap.tier_compare(tallies, engine, 100)
    assert row.lift == 0.0
    assert row.closest == :bad
    assert per_tier.top.cards == 1
  end
end
