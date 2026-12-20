defmodule Doppelgang.GameGuardTest do
  use ExUnit.Case, async: false

  alias Doppelgang.{CrashLog, Game, GameGuard, Match}
  alias Doppelgang.Agents.Random

  defmodule Runaway do
    @behaviour Doppelgang.Agent

    @impl true
    def init(_player, _opts), do: []

    @impl true
    def choose(_view, %Doppelgang.Decision{options: [first | _]}, state),
      do: {first, [List.duplicate(0, 200_000) | state]}
  end

  defp deck, do: List.duplicate("Forest", 40)

  defp game(agent, seed),
    do: Game.play([deck(), deck()], [{agent, []}, {Random, seed: seed}], seed: seed).result

  test "a runaway game is stopped and the batch carries on" do
    results =
      for {agent, seed} <- [{Random, 1}, {Runaway, 2}, {Random, 3}] do
        GameGuard.run(fn -> game(agent, seed) end, heap_mb: 64, timeout: 60_000)
      end

    assert [{:ok, _}, :memory, {:ok, _}] = results
  end

  test "a game over the wall-clock limit is stopped" do
    assert :timeout = GameGuard.run(fn -> Process.sleep(:infinity) end, timeout: 100)
  end

  test "a raising game is reported, not propagated" do
    assert {:exit, _} = GameGuard.run(fn -> raise "boom" end)
  end

  test "a match logs a runaway game as a crash and goes on" do
    dir = Path.join(System.tmp_dir!(), "game_guard_test_#{System.unique_integer([:positive])}")
    Application.put_env(:doppelgang, :crash_dir, dir)
    Application.put_env(:doppelgang, :game_heap_mb, 64)

    try do
      summary =
        Match.run({Runaway, []}, {Random, []}, decks: [deck(), deck()], games: 2, workers: 1)

      assert summary.games == 2
      assert CrashLog.counts().crash == 2
      [file | _] = File.ls!(dir)
      assert String.starts_with?(file, "memory")
      assert %{seed: _, deck_a: _, agents: _} = CrashLog.load(Path.join(dir, file))
    after
      Application.delete_env(:doppelgang, :crash_dir)
      Application.delete_env(:doppelgang, :game_heap_mb)
      File.rm_rf!(dir)
    end
  end

  test "memory stays flat over many sequential games" do
    run = fn from, to ->
      for seed <- from..to, do: {:ok, _} = GameGuard.run(fn -> game(Random, seed) end)
      :erlang.garbage_collect()
      :erlang.memory(:total)
    end

    run.(1, 10)
    before = run.(11, 30)
    after_ = run.(31, 70)
    assert after_ < before * 1.25 + 20_000_000
  end
end
