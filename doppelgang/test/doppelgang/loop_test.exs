defmodule Doppelgang.LoopTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Loop, State}

  defp state do
    s = Doppelgang.new([List.duplicate("Forest", 40), List.duplicate("Forest", 40)], seed: 1)
    %Doppelgang.Decision{player: p} = Doppelgang.decision(s)
    {s, p}
  end

  defp repeat(s, p, entries, times) do
    for _ <- 1..times,
        entry <- entries,
        reduce: s,
        do: (acc -> Loop.record(acc, p, {:priority, entry, 7, 1}))
  end

  test "three repeats of a sequence with an action are offered as a shortcut" do
    {s, p} = state()
    s = repeat(s, p, [:play, :draw], 2)
    assert s.loop_offer == nil
    s = repeat(s, p, [:play, :draw], 1)

    assert %{player: ^p, block: [{^p, {:priority, :play, 7, 1}}, {^p, {:priority, :draw, 7, 1}}]} =
             s.loop_offer

    assert %Doppelgang.Decision{kind: :loop, player: ^p, options: [{:loop, 0} | _]} =
             Doppelgang.decision(s)
  end

  test "paying mana over and over is not a loop: it does not start at priority" do
    {s, p} = state()

    s =
      for _ <- 1..6, reduce: s do
        acc -> Loop.record(acc, p, {:pay, {:pay, :U}, 6, 1})
      end

    assert s.loop_offer == nil
  end

  test "casting from hand over and over is not a loop: the hand shrinks" do
    {s, p} = state()

    s =
      for hand <- 7..1//-1, reduce: s do
        acc -> Loop.record(acc, p, {:priority, :play, hand, 1})
      end

    assert s.loop_offer == nil
  end

  test "activating over and over is not a loop: each one taps something" do
    {s, p} = state()

    s =
      for tapped <- 1..6, reduce: s do
        acc -> Loop.record(acc, p, {:priority, :play, 7, tapped})
      end

    assert s.loop_offer == nil
  end

  test "passing alone is not a loop that can be shortcut" do
    {s, p} = state()
    assert repeat(s, p, [:pass], 10).loop_offer == nil
  end

  test "a different action in the run breaks the repeat" do
    {s, p} = state()
    s = repeat(s, p, [:play, :draw], 2)
    s = Loop.record(s, p, {:priority, :mulligan, 7, 1})
    assert repeat(s, p, [:play, :draw], 1).loop_offer == nil
  end

  test "the shortcut replays the sequence as many times as asked and then forgets it" do
    {s, p} = state()
    s = repeat(s, p, [:play], 3)
    parent = self()
    s = Loop.shortcut(s, 5, fn st, a -> send(parent, {:step, a}) && st end)
    steps = for _ <- 1..5, do: assert_receive({:step, :play})
    assert length(steps) == 5
    refute_receive {:step, _}
    assert s.loop_offer == nil
    assert s.loop_log.trail == []
  end

  test "zero iterations plays nothing" do
    {s, p} = state()
    s = repeat(s, p, [:play], 3)
    parent = self()
    s = Loop.shortcut(s, 0, fn st, a -> send(parent, {:step, a}) && st end)
    refute_receive {:step, _}
    assert s.loop_offer == nil
  end

  test "an option the sequence did not make stops the replay" do
    {s, p} = state()
    s = repeat(s, p, [:keep], 3)
    parent = self()
    Loop.shortcut(s, 5, fn st, a -> send(parent, {:step, a}) && st end)
    refute_receive {:step, _}
  end

  test "declining the shortcut over and over ends the game as a draw" do
    {s, p} = state()

    s =
      Enum.reduce(1..30, s, fn _, acc ->
        acc = repeat(acc, p, [:play], 3)

        case Doppelgang.act(acc, {:loop, 0}) do
          {:ok, next} -> next
          {:error, :game_over} -> acc
          {:error, _} -> acc
        end
      end)

    assert %{loop: true, winner: nil} = s.result
  end

  test "signatures name objects, not ids" do
    s = %State{battlefield: []}
    assert Loop.signature(s, {:activate, 99, 0}) == {:activate, 99, 0}
  end
end
