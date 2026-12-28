defmodule DoppelgangTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Decision, State}

  @forests List.duplicate("Forest", 60)

  defp new(seed \\ 1), do: Doppelgang.new([@forests, @forests], seed: seed)

  # Takes `choose.(decision, state)` until `stop?.(state)` or the game ends.
  defp drive(state, choose, stop? \\ fn _ -> false end) do
    decision = Doppelgang.decision(state)

    if decision == nil or stop?.(state) do
      state
    else
      action = choose.(decision, state)
      {:ok, state} = Doppelgang.act(state, action)
      drive(state, choose, stop?)
    end
  end

  # Plays, keeps seven, never plays a land, discards the first card when it must.
  defp passive(%Decision{kind: :play_or_draw}, _), do: :play
  defp passive(%Decision{kind: :mulligan}, _), do: :keep
  defp passive(%Decision{kind: :priority}, _), do: :pass
  defp passive(%Decision{options: [first | _]}, _), do: first

  defp at(turn, step), do: fn s -> s.turn == turn and s.step == step and s.priority != nil end

  defp started(seed \\ 1),
    do: drive(new(seed), &passive/2, &(&1.turn == 1 and &1.priority != nil))

  defp count(s, p, zone), do: s |> State.player(p) |> Map.fetch!(zone) |> length()

  test "a random player first chooses to play or draw" do
    s = new()
    assert %Decision{kind: :play_or_draw, options: [:play, :draw]} = Doppelgang.decision(s)
    assert count(s, 0, :library) == 60 and count(s, 1, :library) == 60
  end

  test "`first:` settles who begins and leaves the shuffle as it was" do
    deck = List.duplicate("Forest", 20) ++ List.duplicate("Grizzly Bears", 20)

    for seed <- 1..6, first <- [0, 1] do
      s = Doppelgang.new([deck, deck], seed: seed, first: first)
      assert %Decision{kind: :mulligan, player: ^first} = Doppelgang.decision(s)
      assert hd(s.order) == first

      %{pending: {:play_or_draw, p}} = tossed = Doppelgang.new([deck, deck], seed: seed)
      {:ok, tossed} = Doppelgang.act(tossed, if(p == first, do: :play, else: :draw))

      for q <- [0, 1], do: assert(s.players[q].hand == tossed.players[q].hand)
    end
  end

  test "choosing to draw makes the other player start" do
    s = new()
    chooser = Doppelgang.decision(s).player
    {:ok, s} = Doppelgang.act(s, :draw)
    assert s.order == [1 - chooser, chooser]
  end

  test "after both keep, the starting player gets priority in their first upkeep" do
    s = started()
    first = hd(s.order)
    assert {s.turn, s.active, s.step, s.priority} == {1, first, :upkeep, first}
    assert count(s, 0, :hand) == 7 and count(s, 0, :library) == 53
  end

  test "the starting player skips their first draw; everyone draws after that" do
    s = started()
    [first, second] = s.order
    s = drive(s, &passive/2, at(1, :main1))
    assert count(s, first, :hand) == 7
    s = drive(s, &passive/2, at(2, :main1))
    assert count(s, second, :hand) == 8
    s = drive(s, &passive/2, at(3, :main1))
    assert count(s, first, :hand) == 8
  end

  test "priority goes round the table; a step ends when everyone passes in a row" do
    s = started()
    [first, second] = s.order
    {:ok, s} = Doppelgang.act(s, :pass)
    assert {s.step, s.priority} == {:upkeep, second}
    {:ok, s} = Doppelgang.act(s, :pass)
    # 103.8a: whoever plays first skips their first draw step.
    assert {s.step, s.priority} == {:main1, first}
  end

  test "the steps with priority, in order, skipping blockers and damage without attackers" do
    s = started()

    steps =
      Stream.unfold(s, fn s ->
        if s.turn == 1,
          do: {s.step, s |> Doppelgang.act(:pass) |> elem(1) |> Doppelgang.act(:pass) |> elem(1)}
      end)
      |> Enum.to_list()

    assert steps == [
             :upkeep,
             :main1,
             :beginning_of_combat,
             :declare_attackers,
             :end_of_combat,
             :main2,
             :end
           ]
  end

  test "lands: only the active player, only in a main phase, only once a turn" do
    s = started() |> drive(&passive/2, at(1, :main1))
    [first, second] = s.order
    %Decision{player: ^first, options: options} = Doppelgang.decision(s)
    lands = for {:play_land, id} <- options, do: id
    assert length(lands) == 7

    {:ok, s} = Doppelgang.act(s, {:play_land, hd(lands)})
    assert [%{card: %{name: "Forest"}, controller: ^first, tapped: false}] = s.battlefield
    assert s.priority == first
    refute Enum.any?(Doppelgang.decision(s).options, &match?({:play_land, _}, &1))

    # Opponent's priority in the same main phase: no land plays.
    {:ok, s} = Doppelgang.act(s, :pass)
    assert %Decision{player: ^second, options: [:pass]} = Doppelgang.decision(s)

    # Next turn's combat: no land plays for the active player either.
    s = drive(s, &passive/2, at(2, :beginning_of_combat))
    refute Enum.any?(Doppelgang.decision(s).options, &match?({:play_land, _}, &1))
  end

  test "tapping a Forest adds G; it untaps in its controller's untap step; mana empties between steps" do
    s = started() |> drive(&passive/2, at(1, :main1))

    {:ok, s} =
      Doppelgang.act(s, {:play_land, s |> State.hand(hd(s.order)) |> hd() |> Map.get(:id)})

    [forest] = s.battlefield
    assert {:activate, forest.id, 0} in Doppelgang.decision(s).options

    {:ok, s} = Doppelgang.act(s, {:activate, forest.id, 0})
    assert State.player(s, hd(s.order)).mana == %{G: 1}
    assert [%{tapped: true}] = s.battlefield
    refute Enum.any?(Doppelgang.decision(s).options, &match?({:activate, _, _}, &1))

    s = drive(s, &passive/2, &(&1.step != :main1))
    assert State.player(s, hd(s.order)).mana == %{}
    s = drive(s, &passive/2, at(3, :upkeep))
    assert [%{tapped: false}] = s.battlefield
  end

  test "activating a mana ability breaks a run of passes" do
    s = started() |> drive(&passive/2, at(1, :main1))
    [first, second] = s.order
    {:ok, s} = Doppelgang.act(s, {:play_land, s |> State.hand(first) |> hd() |> Map.get(:id)})
    {:ok, s} = Doppelgang.act(s, :pass)
    assert s.priority == second
    s = drive(s, &passive/2, at(3, :main1))
    [forest] = s.battlefield
    {:ok, s} = Doppelgang.act(s, :pass)
    {:ok, s} = Doppelgang.act(s, :pass)
    assert s.step == :beginning_of_combat
    {:ok, s} = Doppelgang.act(s, {:activate, forest.id, 0})
    {:ok, s} = Doppelgang.act(s, :pass)
    assert {s.step, s.priority} == {:beginning_of_combat, second}
  end

  test "options not on the list are refused" do
    s = started()

    assert {:error, {:illegal, {:play_land, _}}} =
             Doppelgang.act(s, {:play_land, hd(State.hand(s, hd(s.order))).id})

    assert {:error, {:illegal, :keep}} = Doppelgang.act(s, :keep)
  end

  test "the active player discards down to seven in cleanup, one card at a time" do
    s = drive(started(), &passive/2, &(&1.pending != nil))
    # The second player is first to eight cards: seven, plus the draw on turn 2.
    [_, second] = s.order
    assert {s.turn, s.step} == {2, :cleanup}
    assert %Decision{player: ^second, kind: :discard, options: options} = Doppelgang.decision(s)
    assert length(options) == 8
    {:ok, s} = Doppelgang.act(s, hd(options))
    assert count(s, second, :hand) == 7 and count(s, second, :graveyard) == 1
    assert s.turn == 3
  end

  test "London mulligan: draw seven again, then put one on the bottom per mulligan" do
    s = new()
    {:ok, s} = Doppelgang.act(s, :play)
    [first, second] = s.order
    {:ok, s} = Doppelgang.act(s, :mulligan)
    assert %Decision{player: ^second, kind: :mulligan} = Doppelgang.decision(s)
    {:ok, s} = Doppelgang.act(s, :keep)
    assert %Decision{player: ^first, kind: :mulligan} = Doppelgang.decision(s)
    assert count(s, first, :hand) == 7
    {:ok, s} = Doppelgang.act(s, :keep)

    assert %Decision{player: ^first, kind: :bottom, options: [{:bottom, id} | _]} =
             Doppelgang.decision(s)

    {:ok, s} = Doppelgang.act(s, {:bottom, id})
    assert count(s, first, :hand) == 6 and count(s, first, :library) == 54
    assert {s.turn, s.priority} == {1, first}
  end

  test "drawing from an empty library loses: without mulligans the second player decks first" do
    s = drive(new(), &passive/2)
    [_first, second] = s.order

    assert Doppelgang.result(s) == %{
             winner: hd(s.order),
             losers: %{second => :drew_from_empty_library},
             turn: 108
           }

    assert Doppelgang.decision(s) == nil
    assert Doppelgang.act(s, :pass) == {:error, :game_over}
  end

  test "players see their own hand but only the size of hidden zones" do
    s = started()
    [first, second] = s.order
    view = Doppelgang.view(s, second)
    assert view.hand == State.hand(s, second)
    assert view.players[first].hand == 7
    assert view.players[first].library == 53
    refute Map.has_key?(view, :library)
  end

  test "random games always finish, keep every card and play at most one land a turn" do
    for seed <- 1..30 do
      agents = [
        {Doppelgang.Agents.Random, seed: seed},
        {Doppelgang.Agents.Random, seed: seed + 100}
      ]

      %{result: result, state: s} = Doppelgang.Game.play([@forests, @forests], agents, seed: seed)
      assert %{winner: winner} = result
      assert winner in [0, 1]

      for p <- [0, 1] do
        on_battlefield = Enum.count(s.battlefield, &(&1.owner == p))

        assert on_battlefield + count(s, p, :library) + count(s, p, :hand) +
                 count(s, p, :graveyard) == 60
      end

      lands_per_turn =
        s
        |> Doppelgang.events()
        |> Enum.chunk_by(&match?({:turn, _, _}, &1))
        |> Enum.map(fn events -> Enum.count(events, &match?({:play_land, _, _, _}, &1)) end)

      assert Enum.max(lands_per_turn) <= 1
    end
  end

  test "the same seeds play the same game" do
    agents = [{Doppelgang.Agents.Random, seed: 5}, {Doppelgang.Agents.Random, seed: 6}]
    a = Doppelgang.Game.play([@forests, @forests], agents, seed: 9)
    b = Doppelgang.Game.play([@forests, @forests], agents, seed: 9)
    assert Doppelgang.events(a.state) == Doppelgang.events(b.state)
  end

  test "unknown cards are refused up front" do
    assert_raise ArgumentError, ~r/no rules for "Black Kraken"/, fn ->
      Doppelgang.new([["Black Kraken"], @forests])
    end
  end
end
