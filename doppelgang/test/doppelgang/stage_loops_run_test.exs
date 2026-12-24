# The draft and build loops end to end on a few pods, each in a module of its own so that they run
# side by side.
for {name, stage, loop} <- [
      {Doppelgang.DraftLoopRunTest, :draft, Doppelgang.DraftLoop},
      {Doppelgang.BuildLoopRunTest, :build, Doppelgang.BuildLoop}
    ] do
  defmodule name do
    use ExUnit.Case, async: true

    alias Doppelgang.StageLoop

    @moduletag :slow
    @moduletag timeout: 1_800_000
    @stage stage
    @loop loop
    @opts [
      gens: 1,
      pods: 2,
      labels: 2,
      batch: 1,
      cap: 1,
      confirm_pairs: 1,
      league_pairs: 1,
      pop_pairs: 1,
      report_every: 1,
      report_pairs: 1,
      tune_every: 1,
      epochs: 1,
      workers: 2,
      publish: false,
      test_promote: true,
      hours: 1.0
    ]

    test "a generation runs, writes its summary and resumes" do
      dir =
        Path.join(
          System.tmp_dir!(),
          "loop_#{@stage}_#{System.unique_integer([:positive])}"
        )

      module = @loop
      lines = :ets.new(:lines, [:public, :bag])
      say = fn text -> :ets.insert(lines, {:line, text}) end
      run = fn -> StageLoop.run(module, [env: :on_a_stick, dir: dir, say: say] ++ @opts) end

      state = run.()
      assert state.gen == 1
      summary = File.read!(Path.join(dir, "summary.txt"))
      assert summary =~ "generation 1"
      assert summary =~ "self-play"
      assert summary =~ "champion vs today's bot"
      assert File.exists?(Path.join([dir, "champions", "0", "params.etf"]))
      refute summary =~ "failed:"
      assert summary =~ "scale 15%"
      assert summary =~ "exploration: entropy x"
      {lo, hi} = state.explore.range
      assert lo >= 0.02 and hi <= 0.9 and lo < hi

      # The same directory resumes after generation 1.
      again =
        StageLoop.run(
          module,
          [env: :on_a_stick, dir: dir, say: say, gens: 1] ++ Keyword.delete(@opts, :gens)
        )

      assert again.gen == 1
      assert again.explore.mult == state.explore.mult
      assert File.read!(Path.join(dir, "summary.txt")) =~ "resumed after generation 1 entropy x"
      File.rm_rf!(dir)
    end
  end
end
