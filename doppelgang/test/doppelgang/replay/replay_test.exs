defmodule Doppelgang.ReplayTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.Rules
  alias Doppelgang.Replay.{Imitation, Stats, Trace}
  alias Doppelgang.SeventeenLands.Replays

  @zero Map.new(Replays.fields(), &{&1, 0})

  defp segment(overrides), do: Map.merge(@zero, Map.new(overrides))

  # A game on the play: the user's turn 1, the opponent's, the user's turn 2 (two creatures
  # out, one attacking into one of the opponent's), the opponent's with an instant of ours.
  defp game do
    segments = [
      {:user, 1, segment(lands: 1, lands_played: 1, hand: 6, life: 20, life_oppo: 20)},
      {:oppo, 1, segment(creatures_oppo: 1, creatures: 1, life: 20, life_oppo: 20, hand_oppo: 6)},
      {:user, 2,
       segment(
         lands: 2,
         lands_played: 1,
         creatures_cast: 1,
         mana_user: 2,
         attacked: 1,
         creatures: 2,
         creatures_oppo: 1,
         life: 20,
         life_oppo: 20,
         hand: 4,
         hand_instants: 1
       )},
      {:oppo, 2, segment(instants_cast: 1, is_cast: 1, mana_user: 1, life: 20, life_oppo: 17)}
    ]

    %{archetype: 3, won: true, segments: segments}
  end

  test "statistics are ratios of what happened to what could have" do
    stats = Stats.collect([game(), game()])
    # One of the two creatures out at the end of the opponent's first turn could attack: one did.
    assert Stats.rate(stats[3][:attack_all]) == 1.0
    assert Stats.rate(stats[:all][:attack_blocked]) == 1.0
    assert Stats.rate(stats[3][{:mana_use, 2}]) == 1.0
    assert Stats.rate(stats[:all][:instants_theirs]) == 0.5
    # Holding up mana is counted from the opponent's third turn on.
    assert stats[3][:holds_up] == nil
    assert elem(stats[:all][:attack_all], 1) == 2
  end

  test "comparing two tables lists the largest relative difference first" do
    a = %{all: %{x: {50, 100}, y: {50, 100}}}
    b = %{all: %{x: {50, 100}, y: {20, 100}}}
    assert [{:y, 0.5, 0.2, diff, 100}, {:x, 0.5, 0.5, same, 100}] = Stats.compare(a, b, :all, 10)
    assert_in_delta diff, -0.6, 1.0e-9
    assert same == 0
  end

  test "imitation rows pair the state before a decision with what was done" do
    rows = Imitation.rows([game()])

    # Turn 2's attack: 1 creature available (the opponent's turn 1 left one on each side), 1 attacked.
    assert [{features, 1.0}] = rows.attack
    assert length(features) == 30
    # The instant held through the opponent's turn 2 was cast.
    assert [{_, 1.0}] = rows.hold
    assert [{_, mana}] = rows.spend
    assert mana == 1.0
  end

  @tag :slow
  test "a model fitted to rows predicts the share it was fitted to" do
    rows =
      for i <- 1..400 do
        {Imitation.features(:attack, nil, %{
           k: 3,
           available: 2,
           creatures_oppo: 0,
           life: 20,
           life_oppo: 20,
           hand_oppo: 3,
           lands: 3,
           hand: 2 + rem(i, 2)
         }), 0.75}
      end

    model = Imitation.train(%{attack: rows, spend: rows, hold: rows}, set: nil, epochs: 30)

    ctx = %{
      k: 3,
      available: 2,
      creatures_oppo: 0,
      life: 20,
      life_oppo: 20,
      hand_oppo: 3,
      lands: 3,
      hand: 2
    }

    assert_in_delta Imitation.predict(model, :attack, nil, ctx), 0.75, 0.1
  end

  test "a traced game gives each turn's counts from the user's side" do
    deck = Doppelgang.Decks.starter("WG")

    game =
      Trace.play([deck, deck], [{Rules, [play_or_draw: :play]}, {Rules, [play_or_draw: :draw]}],
        seed: 4,
        max_decisions: 20_000,
        user: 0
      )

    assert [{:user, 1, first}, {:oppo, 1, _} | _] = game.segments
    assert first.lands_played == 1
    assert first.lands == 1
    assert first.life == 20
    lands = for {:user, _, f} <- game.segments, do: f.lands_played
    assert Enum.sum(lands) >= 3

    assert Enum.all?(game.segments, fn {_, _, f} ->
             Map.keys(f) |> Enum.sort() == Enum.sort(Replays.fields())
           end)
  end
end
