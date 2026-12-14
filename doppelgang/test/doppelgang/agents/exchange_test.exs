defmodule Doppelgang.Agents.ExchangeTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.{Exchange, Rules}
  alias Doppelgang.{Knowledge, State}

  @deck List.duplicate("Island", 12) ++
          List.duplicate("Mountain", 10) ++
          List.duplicate("Counterspell", 19) ++ List.duplicate("Lightning Bolt", 19)

  # Views of player 0 partway through games between rule-based agents.
  defp views(seeds) do
    for seed <- seeds, {s, i} <- Enum.with_index(states(seed)), rem(i, 25) == 0 do
      Doppelgang.view(s, 0)
    end
  end

  defp states(seed) do
    s = Doppelgang.new([@deck, @deck], seed: seed)

    Stream.unfold(s, fn s ->
      case Doppelgang.decision(s) do
        nil ->
          nil

        d ->
          view = Doppelgang.view(s, d.player)
          {action, _} = Rules.choose(view, d, Rules.init(d.player, opponent_deck: @deck))
          {:ok, next} = Doppelgang.act(s, action)
          {s, next}
      end
    end)
  end

  test "the opponent's possible hands are real hands, with probabilities that add up" do
    for view <- views(1..4) do
      worlds = Exchange.worlds(view, 1, @deck)
      assert_in_delta Enum.sum(for {p, _} <- worlds, do: p), 1.0, 1.0e-9
      unseen = Knowledge.unseen(view, 1, @deck)

      for {_, hand} <- worlds do
        assert length(hand) == view.players[1].hand

        assert Enum.all?(Enum.frequencies(hand), fn {name, n} -> n <= Map.get(unseen, name, 0) end)
      end
    end
  end

  test "plays whole games against the rule-based agent, always choosing a legal option" do
    for seed <- 1..3 do
      result =
        Doppelgang.Game.play([@deck, @deck], [{Exchange, [seed: seed]}, {Rules, []}], seed: seed)

      assert result.result.winner in [0, 1]
      assert State.player(result.state, 0).life <= 20
    end
  end

  test "rates each option with a chance of winning" do
    view = views([2]) |> Enum.at(3)
    agent = Exchange.init(0, deck: @deck, opponent_deck: @deck, seed: 1)
    {scored, _} = Exchange.score(view, [:pass], agent)
    [{:pass, %{value: value, worlds: worlds}}] = scored
    assert value >= 0.0 and value <= 1.0
    assert worlds != []
  end

  test "can measure lines by playing them out instead of judging them" do
    view = views([2]) |> Enum.at(3)
    agent = Exchange.init(0, deck: @deck, opponent_deck: @deck, seed: 1, playouts: 4)
    {[{:pass, %{value: value}}], _} = Exchange.score(view, [:pass], agent)
    # Four playouts per hand, averaged over hands: a multiple of a quarter in each.
    assert value >= 0.0 and value <= 1.0
  end
end
