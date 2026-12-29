defmodule Doppelgang.CrashLogTest do
  use ExUnit.Case, async: false

  alias Doppelgang.{CrashLog, GameGuard, Trophy}

  defp in_dir(fun) do
    dir = Path.join(System.tmp_dir!(), "crash_log_test_#{System.unique_integer([:positive])}")
    Application.put_env(:doppelgang, :crash_dir, dir)

    try do
      fun.(dir)
    after
      Application.delete_env(:doppelgang, :crash_dir)
      File.rm_rf!(dir)
    end
  end

  test "a game that was stopped says why, and where it was" do
    in_dir(fn _ ->
      said = fn fun, opts ->
        CrashLog.load(CrashLog.stopped(GameGuard.run(fun, opts), %{seed: 4}))
      end

      late = said.(fn -> Process.sleep(:infinity) end, timeout: 50)
      assert %{kind: :timeout, seed: 4} = late
      assert late.exception =~ "out of time" and late.exception =~ "sleep"

      # (Nothing is left of the one before.)
      big = said.(fn -> Enum.to_list(1..10_000_000) end, heap_mb: 8)
      assert big.kind == :memory and big.exception =~ "memory limit"
      refute big.exception =~ "sleep"

      raised = said.(fn -> raise "boom" end, [])
      assert raised.kind == :crash and raised.exception =~ "boom"
      assert raised.exception =~ "crash_log_test.exs"

      thrown = said.(fn -> exit({:odd, [:no, :stack]}) end, [])
      assert thrown.kind == :crash and thrown.exception =~ "odd"
    end)
  end

  test "a game to learn from that needs too much memory is kept as that" do
    Application.put_env(:doppelgang, :game_heap_mb, 1)

    in_dir(fn dir ->
      deck = List.duplicate("Forest", 40)
      assert Trophy.record([deck, deck], [[], []], 1, "fdn") == nil
      assert ["memory" <> _ = file] = File.ls!(dir)
      saved = CrashLog.load(Path.join(dir, file))
      assert %{where: :record, set: "fdn", seed: 1, deck_a: ^deck} = saved
      assert saved.exception =~ "memory limit"
    end)
  after
    Application.delete_env(:doppelgang, :game_heap_mb)
  end

  test "a case is saved with what reproduces it, and counted" do
    dir = Path.join(System.tmp_dir!(), "crash_log_test_#{System.unique_integer([:positive])}")
    Application.put_env(:doppelgang, :crash_dir, dir)

    try do
      assert CrashLog.counts() == %{crash: 0, timeout: 0}

      context = %{
        deck_a: ["Island"],
        deck_b: ["Forest"],
        opts_a: [],
        opts_b: [],
        seed: 3,
        first: 0
      }

      {e, st} =
        try do
          raise "boom"
        rescue
          e -> {e, __STACKTRACE__}
        end

      path = CrashLog.record(:crash, e, st, context)
      CrashLog.record(:timeout, nil, [], context)
      assert CrashLog.counts() == %{crash: 1, timeout: 1}
      saved = CrashLog.load(path)
      assert saved.seed == 3 and saved.kind == :crash and saved.exception =~ "boom"
    after
      Application.delete_env(:doppelgang, :crash_dir)
      File.rm_rf!(dir)
    end

    assert CrashLog.record(:crash, nil, [], %{}) == nil
  end
end
