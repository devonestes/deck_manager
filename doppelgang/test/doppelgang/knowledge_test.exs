defmodule Doppelgang.KnowledgeTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Knowledge, State}

  @deck List.duplicate("Island", 12) ++
          List.duplicate("Mountain", 10) ++
          List.duplicate("Counterspell", 19) ++ List.duplicate("Lightning Bolt", 19)

  defp counter?(card), do: card.name == "Counterspell"

  defp act!(s, action) do
    {:ok, s} = Doppelgang.act(s, action)
    s
  end

  # Both players have kept seven; returns the state and the two players.
  defp kept do
    s = Doppelgang.new([@deck, @deck], seed: 1) |> act!(:play) |> act!(:keep) |> act!(:keep)
    {s, s.order}
  end

  # Test setup only: moves `count` cards named `name` of player `p` into their graveyard.
  defp to_graveyard(s, p, name, count) do
    Enum.reduce(1..count, s, fn _, s ->
      player = State.player(s, p)
      card = Enum.find(player.library ++ player.hand, &(&1.card.name == name))
      zone = if card in player.hand, do: :hand, else: :library
      {_, s} = State.move(s, p, zone, card.id, :graveyard)
      s
    end)
  end

  test "hypergeometric: an opening seven holds a Counterspell 94% of the time" do
    assert_in_delta 1 - Knowledge.hypergeometric(60, 19, 7, 0), 0.9418, 0.0001

    assert_in_delta Enum.sum(for k <- 0..7, do: Knowledge.hypergeometric(60, 19, 7, k)),
                    1.0,
                    1.0e-12

    assert Knowledge.hypergeometric(60, 19, 7, 8) == 0.0
  end

  test "before anything is seen, the hidden cards are the whole decklist" do
    {s, [me, them]} = kept()
    view = Doppelgang.view(s, me)
    assert Knowledge.unseen(view, them, @deck) == Enum.frequencies(@deck)
    assert_in_delta Knowledge.chance_in_hand(view, them, @deck, &counter?/1), 0.9418, 0.0001

    assert_in_delta Knowledge.expected_in_hand(view, them, @deck, &counter?/1),
                    7 * 19 / 60,
                    1.0e-9
  end

  test "cards seen in the graveyard come out of the count" do
    {s, [me, them]} = kept()
    s = to_graveyard(s, them, "Counterspell", 5)
    view = Doppelgang.view(s, me)
    assert Knowledge.unseen(view, them, @deck)["Counterspell"] == 14
    # Seven cards in hand from 55 hidden, 14 of them Counterspells.
    assert_in_delta Knowledge.chance_in_hand(view, them, @deck, &counter?/1),
                    1 - Knowledge.hypergeometric(55, 14, 7, 0),
                    1.0e-12
  end

  test "with every Counterspell seen, the chance is zero" do
    {s, [me, them]} = kept()
    s = to_graveyard(s, them, "Counterspell", 19)
    assert Knowledge.chance_in_hand(Doppelgang.view(s, me), them, @deck, &counter?/1) == 0.0
  end

  test "at least two, and when every hidden card matches" do
    {s, [me, them]} = kept()
    view = Doppelgang.view(s, me)
    two = Knowledge.chance_in_hand(view, them, @deck, &counter?/1, 2)
    assert two > 0.0 and two < Knowledge.chance_in_hand(view, them, @deck, &counter?/1)

    counters = List.duplicate("Counterspell", 60)
    s = Doppelgang.new([counters, counters], seed: 1) |> act!(:play) |> act!(:keep) |> act!(:keep)
    [me, them] = s.order
    assert Knowledge.chance_in_hand(Doppelgang.view(s, me), them, counters, &counter?/1, 7) == 1.0
  end

  describe "a revealed hand" do
    alias Doppelgang.Decks

    # The UB player Duresses the UR player, who holds `hand`; then the UR player casts `cast`.
    defp revealed(hand, cast \\ []) do
      events =
        Enum.reverse([{:reveal, 1, hand}] ++ for(name <- cast, do: {:cast, 1, name, 99}))

      players = %{
        0 => %{hand: 7, library: 46, graveyard: [], exile: []},
        1 => %{hand: length(hand) - length(cast), library: 40, graveyard: [], exile: []}
      }

      %{player: 0, order: [0, 1], events: events, players: players, battlefield: [], stack: []}
    end

    test "is known until its cards leave" do
      view = revealed(["Counterspell", "Island", "Lightning Bolt"], ["Lightning Bolt"])
      assert Enum.sort(Knowledge.known_in_hand(view, 1)) == ["Counterspell", "Island"]
    end

    test "makes a card it showed certain, and one it didn't show unlikely" do
      deck = Decks.starter("UR")
      counter? = &(Doppelgang.Card.role(&1) == :counter)
      shown = revealed(["Counterspell", "Island", "Island"])
      assert Knowledge.chance_in_hand(shown, 1, deck, counter?) == 1.0

      not_shown = revealed(["Lightning Bolt", "Island", "Island"])
      assert Knowledge.chance_in_hand(not_shown, 1, deck, counter?) == 0.0
    end

    test "fixes how many lands they hold" do
      view = revealed(["Counterspell", "Island", "Mountain"])
      assert Knowledge.lands_in_hand(view, 1, Decks.starter("UR")) == %{2 => 1.0}
    end
  end
end
