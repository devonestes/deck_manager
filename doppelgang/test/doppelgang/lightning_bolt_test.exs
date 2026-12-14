defmodule Doppelgang.LightningBoltTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Decision, State}

  # Unshuffled: the opening hand is the top seven cards.
  @hand [
    "Mountain",
    "Mountain",
    "Lightning Bolt",
    "Lightning Bolt",
    "Lightning Bolt",
    "Forest",
    "Forest"
  ]
  @deck @hand ++ List.duplicate("Mountain", 53)

  defp act!(s, action) do
    {:ok, s} = Doppelgang.act(s, action)
    s
  end

  defp options(s), do: Doppelgang.decision(s).options

  # Both keep; returns the state at the starting player's first upkeep.
  defp started do
    s = Doppelgang.new([@deck, @deck], seed: 1, shuffle: false)
    s |> act!(:play) |> act!(:keep) |> act!(:keep)
  end

  # Passes (or discards the first card, at hand size) until `stop?`.
  defp pass_until(s, stop?) do
    cond do
      stop?.(s) -> s
      Doppelgang.decision(s).kind == :discard -> pass_until(act!(s, hd(options(s))), stop?)
      true -> pass_until(act!(s, :pass), stop?)
    end
  end

  defp at(turn, step), do: &(&1.turn == turn and &1.step == step and &1.priority != nil)

  defp card(s, p, name),
    do: s |> State.hand(p) |> Enum.find(&(&1.card.name == name)) |> Map.fetch!(:id)

  defp play(s, name), do: act!(s, {:play_land, card(s, s.priority, name)})

  defp permanent(s, p, name),
    do: Enum.find(s.battlefield, &(&1.controller == p and &1.card.name == name)).id

  defp casts(s), do: for({:cast, id} <- options(s), do: id)

  # Starting player's turn 1 main phase with a Mountain in play.
  defp with_mountain do
    s = started() |> pass_until(at(1, :main1))
    play(s, "Mountain")
  end

  test "a Mountain taps for R" do
    s = with_mountain()
    [first, _] = s.order
    s = act!(s, {:activate, permanent(s, first, "Mountain"), 0})
    assert State.player(s, first).mana == %{R: 1}
  end

  test "Lightning Bolt can't be cast without a way to pay R" do
    s = started() |> pass_until(at(1, :main1))
    assert casts(s) == []
    s = play(s, "Forest")
    assert casts(s) == []
  end

  test "Lightning Bolt is an instant: castable with priority on the opponent's turn" do
    s = with_mountain()
    [first, second] = s.order
    s = pass_until(s, &(&1.turn == 2 and &1.step == :upkeep and &1.priority == first))
    assert s.active == second
    assert length(casts(s)) == 3
  end

  test "casting: choose a target, pay by tapping a Mountain, then the caster gets priority" do
    s = with_mountain()
    [first, second] = s.order
    bolt = card(s, first, "Lightning Bolt")
    mountain = permanent(s, first, "Mountain")

    s = act!(s, {:cast, bolt})
    assert [%{card: %{name: "Lightning Bolt"}}] = s.stack
    assert %Decision{player: ^first, kind: :target, options: targets} = Doppelgang.decision(s)
    assert Enum.sort(targets) == [{:target, {:player, 0}}, {:target, {:player, 1}}]

    s = act!(s, {:target, {:player, second}})
    assert %Decision{kind: :pay, options: [{:activate, ^mountain, 0}]} = Doppelgang.decision(s)

    s = act!(s, {:activate, mountain, 0})
    assert %Decision{kind: :pay, options: [{:pay, :R}]} = Doppelgang.decision(s)

    s = act!(s, {:pay, :R})
    assert %Decision{player: ^first, kind: :priority} = Doppelgang.decision(s)
    assert [%{targets: [{:player, ^second}]}] = s.stack
    assert State.player(s, first).mana == %{}
    assert length(State.hand(s, first)) == 5
  end

  test "mana already in the pool can pay" do
    s = with_mountain()
    [first, _] = s.order
    s = act!(s, {:activate, permanent(s, first, "Mountain"), 0})
    s = s |> act!({:cast, card(s, first, "Lightning Bolt")}) |> act!({:target, {:player, first}})
    assert options(s) == [{:pay, :R}]
  end

  test "when both players pass, the Bolt resolves: 3 damage, then the graveyard" do
    s = with_mountain()
    [first, second] = s.order
    s = cast_bolt(s, first, second)
    s = s |> act!(:pass) |> act!(:pass)

    assert State.player(s, second).life == 17
    assert s.stack == []
    assert [%{card: %{name: "Lightning Bolt"}}] = State.player(s, first).graveyard
    # 117.3b: the active player gets priority after resolution; the step doesn't end.
    assert {s.step, s.priority} == {:main1, first}
  end

  test "a step doesn't end while the stack has something on it" do
    s = with_mountain()
    [first, second] = s.order
    s = s |> cast_bolt(first, second) |> act!(:pass)
    assert {s.step, s.priority} == {:main1, second}
    s = act!(s, :pass)
    assert s.step == :main1
  end

  test "no land plays while a spell is on the stack" do
    s = with_mountain() |> pass_until(at(3, :main1))
    [first, second] = s.order
    assert Enum.any?(options(s), &match?({:play_land, _}, &1))
    s = cast_bolt(s, first, second)
    refute Enum.any?(options(s), &match?({:play_land, _}, &1))
  end

  test "the stack resolves last in, first out" do
    s = with_mountain()
    [first, second] = s.order
    # Turn 2: the second player plays a Mountain; turn 3, first player bolts, second responds.
    s = pass_until(s, at(2, :main1)) |> play("Mountain") |> pass_until(at(3, :upkeep))
    s = s |> cast_bolt(first, second) |> act!(:pass)
    s = s |> cast_bolt(second, first) |> act!(:pass) |> act!(:pass)

    assert State.player(s, first).life == 17
    assert State.player(s, second).life == 20
    assert [%{targets: [{:player, ^second}]}] = s.stack

    s = s |> act!(:pass) |> act!(:pass)
    assert State.player(s, second).life == 17

    resolved = for {:damage, _, {:player, p}, 3} <- Doppelgang.events(s), do: p
    assert resolved == [first, second]
  end

  test "spells on the stack are public" do
    s = with_mountain()
    [first, second] = s.order
    s = cast_bolt(s, first, second)
    assert [%{card: %{name: "Lightning Bolt"}}] = Doppelgang.view(s, second).stack
  end

  test "a player at 0 life loses" do
    s = with_mountain()
    [first, second] = s.order
    s = State.update_player(s, second, &%{&1 | life: 3})
    s = s |> cast_bolt(first, second) |> act!(:pass) |> act!(:pass)
    assert Doppelgang.result(s) == %{winner: first, losers: %{second => :life}, turn: 1}
    assert Doppelgang.decision(s) == nil
  end

  test "random games with Bolts finish and keep every card" do
    deck = List.duplicate("Mountain", 24) ++ List.duplicate("Lightning Bolt", 36)

    reasons =
      for seed <- 1..30 do
        agents = [
          {Doppelgang.Agents.Random, seed: seed},
          {Doppelgang.Agents.Random, seed: seed + 100}
        ]

        %{result: result, state: s} = Doppelgang.Game.play([deck, deck], agents, seed: seed)

        for p <- [0, 1] do
          player = State.player(s, p)
          elsewhere = Enum.count(s.battlefield ++ s.stack, &(&1.owner == p))

          assert elsewhere + length(player.library) + length(player.hand) +
                   length(player.graveyard) == 60
        end

        result.losers |> Map.values() |> hd()
      end

    assert :life in reasons
  end

  defp cast_bolt(s, caster, target) do
    mountain =
      Enum.find(
        s.battlefield,
        &(&1.controller == caster and &1.card.name == "Mountain" and not &1.tapped)
      ).id

    s
    |> act!({:cast, card(s, caster, "Lightning Bolt")})
    |> act!({:target, {:player, target}})
    |> act!({:activate, mountain, 0})
    |> act!({:pay, :R})
  end
end
