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

  # Three whole games of search take about a minute on two schedulers.
  @tag timeout: 180_000
  @tag :slow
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

  # Every order of activating four of twenty abilities, with an opponent who can answer each, took
  # minutes for one decision.
  @tag :slow
  test "with many abilities to activate it still decides soon" do
    alias Doppelgang.{MadeUp, Scenario}
    {s, first, second} = Scenario.start([@deck, @deck])

    s =
      for p <- [first, second], c <- ?A..?L, reduce: s do
        s ->
          text = "Test #{<<c>>} {1}\nArtifact\n{0}: Test #{<<c>>} deals 0 damage to any target."
          s |> MadeUp.into(p, :battlefield, MadeUp.card(text)) |> elem(1)
      end

    s = Scenario.pass_until(s, Scenario.at(1, :main1))
    # Tokens, which no decklist accounts for.
    s = %{s | battlefield: for(o <- s.battlefield, do: %{o | token: true})}
    view = Doppelgang.view(s, first)
    agent = Exchange.init(first, deck: @deck, opponent_deck: @deck, seed: 1)
    options = for {:activate, _, _} = option <- Doppelgang.decision(s).options, do: option
    assert length(options) == 12
    {_, before} = Process.info(self(), :reductions)
    {scored, _} = Exchange.score(view, options, agent)
    {_, now} = Process.info(self(), :reductions)
    assert length(scored) == 12
    assert now - before < 2_000_000_000
  end

  @tag :slow
  test "can measure lines by playing them out instead of judging them" do
    view = views([2]) |> Enum.at(3)
    agent = Exchange.init(0, deck: @deck, opponent_deck: @deck, seed: 1, playouts: 4)
    {[{:pass, %{value: value}}], _} = Exchange.score(view, [:pass], agent)
    # Four playouts per hand, averaged over hands: a multiple of a quarter in each.
    assert value >= 0.0 and value <= 1.0
  end

  describe "attacks" do
    import Doppelgang.Scenario

    # Decklists that hold the creatures put on the battlefield, so card counting can
    # account for them, and no lands: these players never play one, so card counting
    # concludes they hold none.
    @lions List.duplicate("Savannah Lions", 58) ++ ["Grizzly Bears", "Giant Spider"]

    # Puts a card from the bottom of the player's library onto the battlefield, so every
    # card is where card counting expects it.
    defp from_library(s, p, name) do
      card = Enum.find(State.player(s, p).library, &(&1.card.name == name))
      s = State.update_player(s, p, &%{&1 | library: List.delete(&1.library, card)})
      creature = %{card | controller: p, summoning_sick: false}
      {card.id, Doppelgang.State.put_battlefield(s, s.battlefield ++ [creature])}
    end

    defp attack_values(s, attacker) do
      view = Doppelgang.view(s, s.active)
      agent = Exchange.init(s.active, deck: @lions, opponent_deck: @lions, seed: 1)
      {scored, _} = Exchange.score(view, [{:attack_set, []}, {:attack_set, [attacker]}], agent)
      Map.new(scored, fn {{:attack_set, set}, %{value: v}} -> {set, v} end)
    end

    test "an attack is judged by how the opponent would block it" do
      {s, first, second} = start([@lions, @lions])
      {bears, s} = from_library(s, first, "Grizzly Bears")
      {_spider, s} = from_library(s, second, "Giant Spider")
      values = attack_values(to_attacks(s), bears)
      assert values[[]] > values[[bears]]

      {s, first, _} = start([@lions, @lions])
      {bears, s} = from_library(s, first, "Grizzly Bears")
      values = attack_values(to_attacks(s), bears)
      assert values[[bears]] > values[[]]
    end

    @tag :slow
    # (Some minutes beside a training.)
    @tag timeout: 1_200_000
    test "declares the attack it chose one creature at a time, in whole games" do
      decks = [Doppelgang.Decks.starter("WG"), Doppelgang.Decks.starter("BR")]

      for seed <- 1..2 do
        agents = [{Exchange, [seed: seed]}, {Rules, []}]
        result = Doppelgang.Game.play(decks, agents, seed: seed)
        assert result.result.winner in [0, 1, nil]
        assert Enum.any?(result.state.events, &match?({:attack, 0, [_ | _]}, &1))
      end
    end
  end
end
