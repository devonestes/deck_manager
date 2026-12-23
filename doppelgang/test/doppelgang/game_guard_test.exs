defmodule Doppelgang.GameGuardTest do
  use ExUnit.Case, async: false

  alias Doppelgang.{CrashLog, Game, GameGuard, Match, MemoryWatchdog}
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

  @tag :slow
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

  describe "the VM watchdog" do
    setup do
      dir = Path.join(System.tmp_dir!(), "watchdog_test_#{System.unique_integer([:positive])}")
      Application.put_env(:doppelgang, :crash_dir, dir)
      Application.put_env(:doppelgang, :memory_limit_mb, MemoryWatchdog.used_mb() + 300)
      Application.put_env(:doppelgang, :watchdog_ms, 50)
      MemoryWatchdog.ensure_started()

      on_exit(fn ->
        Application.delete_env(:doppelgang, :crash_dir)
        Application.delete_env(:doppelgang, :memory_limit_mb)
        Application.delete_env(:doppelgang, :watchdog_ms)
        File.rm_rf!(dir)
      end)

      %{dir: dir}
    end

    defp run_stub(fun),
      do:
        GameGuard.run(fun,
          heap_mb: 100_000,
          timeout: 60_000,
          context: %{seed: 7, deck_a: ["Forest"], deck_b: ["Forest"], agents: []}
        )

    @tag :slow
    test "kills a game that grows refc binaries and logs it", %{dir: dir} do
      assert :memory =
               run_stub(fn ->
                 Enum.reduce(1..100_000, [], fn _, acc ->
                   [:binary.copy(<<0>>, 10_000_000) | acc]
                 end)
               end)

      assert CrashLog.counts().crash >= 1
      assert Enum.any?(File.ls!(dir), &String.starts_with?(&1, "memory"))
    end

    test "kills a game whose helper process grows" do
      assert :memory =
               run_stub(fn ->
                 spawn_link(fn ->
                   Enum.reduce(1..100_000, [], fn _, acc ->
                     [:binary.copy(<<0>>, 10_000_000) | acc]
                   end)
                 end)

                 Process.sleep(:infinity)
               end)
    end

    test "kills a game that fills an ETS table" do
      assert :memory =
               run_stub(fn ->
                 t = :ets.new(:fill, [:public])

                 for i <- 1..100_000_000 do
                   :ets.insert(t, {i, :binary.copy(<<1>>, 5_000_000)})
                 end
               end)
    end

    test "the batch carries on after a kill" do
      assert :memory =
               run_stub(fn ->
                 Enum.reduce(1..100_000, [], fn _, a -> [:binary.copy(<<0>>, 10_000_000) | a] end)
               end)

      assert {:ok, _} = GameGuard.run(fn -> game(Random, 1) end)
    end
  end

  # Runs in its own VM: the watchdog is one per VM and other tests' games use this one's.
  test "games that start at the same moment get one watchdog that has its table" do
    code = """
    alias Doppelgang.MemoryWatchdog, as: W
    for _ <- 1..150 do
      if p = Process.whereis(W) do
        r = Process.monitor(p)
        Process.exit(p, :kill)
        receive do: ({:DOWN, ^r, _, _, _} -> :ok)
      end
      go = System.monotonic_time() + 200_000
      1..24
      |> Enum.map(fn _ -> Task.async(fn ->
        Stream.repeatedly(fn -> System.monotonic_time() end) |> Enum.find(&(&1 >= go))
        W.register(self(), %{})
      end) end)
      |> Task.await_many(3000)
      true = :ets.info(:doppelgang_games, :owner) == Process.whereis(W)
    end
    IO.puts("one watchdog each time")
    """

    paths = Enum.flat_map(:code.get_path(), &["-pa", to_string(&1)])
    {out, status} = System.cmd("elixir", paths ++ ["-e", code], stderr_to_stdout: true)
    assert status == 0, out
    assert out =~ "one watchdog each time"
  end
end
