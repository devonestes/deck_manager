defmodule Doppelgang.CrashLogTest do
  use ExUnit.Case, async: false

  alias Doppelgang.CrashLog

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
