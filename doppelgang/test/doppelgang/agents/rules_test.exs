defmodule Doppelgang.Agents.RulesTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.{Random, Rules}
  alias Doppelgang.{Decision, Match, State}

  @deck List.duplicate("Island", 12) ++
          List.duplicate("Mountain", 10) ++
          List.duplicate("Counterspell", 19) ++ List.duplicate("Lightning Bolt", 19)

  defp act!(s, action) do
    {:ok, s} = Doppelgang.act(s, action)
    s
  end

  defp choose(s, opts \\ []) do
    decision = Doppelgang.decision(s)

    {action, _} =
      Rules.choose(
        Doppelgang.view(s, decision.player),
        decision,
        Rules.init(decision.player, opts)
      )

    assert action in decision.options
    action
  end

  defp name(s, p, id), do: Enum.find(State.hand(s, p), &(&1.id == id)).card.name

  # Unshuffled decks, so the opening hands are the top seven cards. Player 0
  # (with `hand_a`) goes first and both keep.
  defp game(hand_a, hand_b) do
    rest = List.duplicate("Island", 53)
    s = Doppelgang.new([hand_a ++ rest, hand_b ++ rest], seed: 1, shuffle: false)
    s = act!(s, if(Doppelgang.decision(s).player == 0, do: :play, else: :draw))
    assert s.order == [0, 1]
    s |> act!(:keep) |> act!(:keep) |> pass_until_main()
  end

  defp pass_until_main(%State{step: :main1} = s), do: s
  defp pass_until_main(s), do: s |> act!(:pass) |> pass_until_main()

  # Test setup only: lands straight onto the battlefield.
  defp put_lands(s, p, names) do
    Enum.reduce(names, s, fn name, s ->
      card = Enum.find(State.hand(s, p), &(&1.card.name == name))
      {_, s} = State.move(s, p, :hand, card.id, :battlefield)
      s
    end)
  end

  # Starting player's Bolt aimed at the other player, who then has priority.
  defp facing_bolt(defender_hand, life) do
    attacker_hand = [
      "Mountain",
      "Lightning Bolt",
      "Island",
      "Island",
      "Island",
      "Island",
      "Island"
    ]

    s = game(attacker_hand, defender_hand)
    [first, second] = s.order
    s = s |> put_lands(first, ["Mountain"]) |> put_lands(second, ["Island", "Island"])
    s = State.update_player(s, second, &%{&1 | life: life})
    bolt = Enum.find(State.hand(s, first), &(&1.card.name == "Lightning Bolt"))
    mountain = Enum.find(s.battlefield, &(&1.controller == first)).id
    s = s |> act!({:cast, bolt.id}) |> act!({:target, {:player, second}})
    s = s |> act!({:activate, mountain, 0}) |> act!({:pay, :R}) |> act!(:pass)
    assert s.priority == second
    {s, second}
  end

  describe "mulligans" do
    test "mulligans a hand with no lands" do
      bolts = List.duplicate("Lightning Bolt", 60)
      s = Doppelgang.new([bolts, bolts], seed: 1, shuffle: false) |> act!(:play)
      assert %Decision{kind: :mulligan} = Doppelgang.decision(s)
      assert choose(s) == :mulligan
    end

    test "keeps three lands" do
      deck = ["Island", "Island", "Mountain"] ++ List.duplicate("Lightning Bolt", 57)
      s = Doppelgang.new([deck, deck], seed: 1, shuffle: false) |> act!(:play)
      assert choose(s) == :keep
    end

    test "after a mulligan, puts back what it has most of" do
      deck = List.duplicate("Island", 59) ++ ["Lightning Bolt"]
      # The first player mulligans, the second keeps, then the first keeps and bottoms one.
      s =
        Doppelgang.new([deck, deck], seed: 1)
        |> act!(:play)
        |> act!(:mulligan)
        |> act!(:keep)
        |> act!(:keep)

      assert %Decision{kind: :bottom, player: p} = Doppelgang.decision(s)
      {:bottom, id} = choose(s)
      assert name(s, p, id) == "Island"
    end
  end

  describe "lands" do
    # The rules' own land choice (the hand planner, on by default, may instead play the
    # Mountain to hold up Bolt on turn 1).
    test "plays an Island when it holds Counterspells and lacks UU" do
      s =
        game(
          [
            "Island",
            "Mountain",
            "Counterspell",
            "Lightning Bolt",
            "Counterspell",
            "Island",
            "Mountain"
          ],
          @deck
        )

      {:play_land, id} = choose(s, plan: false)
      assert name(s, hd(s.order), id) == "Island"
    end

    test "plays a Mountain when it holds only Bolts" do
      s =
        game(
          [
            "Island",
            "Mountain",
            "Lightning Bolt",
            "Lightning Bolt",
            "Lightning Bolt",
            "Island",
            "Mountain"
          ],
          @deck
        )

      {:play_land, id} = choose(s)
      assert name(s, hd(s.order), id) == "Mountain"
    end
  end

  describe "Counterspell" do
    test "counters a Bolt that would leave it at 6 life or less" do
      hand = [
        "Island",
        "Island",
        "Counterspell",
        "Lightning Bolt",
        "Mountain",
        "Mountain",
        "Mountain"
      ]

      {s, second} = facing_bolt(hand, 9)
      {:cast, id} = choose(s)
      assert name(s, second, id) == "Counterspell"
    end

    test "lets a Bolt through at high life with a single Counterspell" do
      hand = [
        "Island",
        "Island",
        "Counterspell",
        "Lightning Bolt",
        "Mountain",
        "Mountain",
        "Mountain"
      ]

      {s, _second} = facing_bolt(hand, 20)
      assert choose(s) == :pass
    end

    test "counters every Bolt with two Counterspells in hand, aiming at the Bolt" do
      hand = [
        "Island",
        "Island",
        "Counterspell",
        "Counterspell",
        "Mountain",
        "Mountain",
        "Mountain"
      ]

      {s, _second} = facing_bolt(hand, 20)
      [bolt] = s.stack
      {:cast, _} = action = choose(s)
      s = act!(s, action)
      assert choose(s) == {:target, {:spell, bolt.id}}
      s = act!(s, {:target, {:spell, bolt.id}})
      # Pays with Islands, one at a time.
      assert {:activate, id, 0} = choose(s)
      assert State.permanent(s, id).card.name == "Island"
    end
  end

  describe "card counting" do
    # Player 0 has Mountain, Bolt and lands out on its first turn; the opponent has UU up.
    defp bolt_into_open_blue(opponent_deck, opts) do
      s =
        game(
          ["Mountain", "Lightning Bolt", "Island", "Island", "Island", "Island", "Island"],
          Enum.take(opponent_deck, 7)
        )

      s = s |> put_lands(0, ["Mountain"]) |> put_lands(1, ["Island", "Island"])
      opts = Keyword.put(opts, :opponent_deck, opponent_deck ++ List.duplicate("Island", 53))
      # It plays its land for the turn first.
      assert {:play_land, _} = land = choose(s, opts)
      choose(act!(s, land), opts)
    end

    @no_counters List.duplicate("Island", 7)

    test "Bolts into open blue mana when the opponent's deck has no counters" do
      assert {:cast, _} = bolt_into_open_blue(@no_counters, [])
    end

    test "without counting, it assumes the opponent could have one and waits" do
      assert bolt_into_open_blue(@no_counters, counting: false) == :pass
    end

    test "with likely counters, it waits" do
      assert bolt_into_open_blue(["Island", "Island"] ++ List.duplicate("Counterspell", 5), []) ==
               :pass
    end
  end

  test "the game hands each agent its deck and, with open decklists, the opponent's" do
    defmodule Spy do
      @behaviour Doppelgang.Agent
      def init(p, opts), do: send(self(), {:init, p, opts[:deck], opts[:opponent_deck]})
      def choose(_view, decision, state), do: {hd(decision.options), state}
    end

    a = List.duplicate("Mountain", 60)
    b = List.duplicate("Island", 60)
    Doppelgang.Game.play([a, b], [{Spy, []}, {Spy, []}], seed: 1)
    assert_received {:init, 0, ^a, ^b}
    assert_received {:init, 1, ^b, ^a}

    Doppelgang.Game.play([a, b], [{Spy, []}, {Spy, []}], seed: 1, open_decklists: false)
    assert_received {:init, 0, ^a, nil}
  end

  describe "against the random agent" do
    setup do
      result = Match.run({Rules, []}, {Random, []}, decks: [@deck, @deck], games: 100, workers: 2)
      %{result: result}
    end

    @tag :slow
    test "wins nearly every game", %{result: result} do
      assert result.wins >= 95
    end
  end

  test "never aims Bolts at itself and never taps mana except to pay" do
    for seed <- 1..20 do
      %{state: s} =
        Doppelgang.Game.play([@deck, @deck], [{Rules, []}, {Random, seed: seed}], seed: seed)

      events = Doppelgang.events(s)
      refute Enum.any?(events, &match?({:target, 0, _, {:player, 0}}, &1))

      Enum.reduce(events, false, fn
        {:cast, 0, _, _}, _ ->
          true

        {:cast_complete, 0, _}, _ ->
          false

        {:add_mana, 0, _, _}, casting? ->
          assert casting?, "tapped mana outside casting"
          casting?

        _, casting? ->
          casting?
      end)
    end
  end
end
