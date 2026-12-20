defmodule Doppelgang.TrainCycleTest do
  use ExUnit.Case, async: true

  alias Doppelgang.TrainCycle

  setup do
    dir = Path.join(System.tmp_dir!(), "cycle_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    log = :ets.new(:log, [:public, :ordered_set])
    clock = :atomics.new(1, [])
    %{dir: dir, log: log, clock: clock}
  end

  # Stub stages: each call is logged with its options, advances a fake clock by `cost` seconds,
  # and promotes a champion every turn.
  defp stages(ctx, opts) do
    cost = Keyword.get(opts, :cost, 60)
    failing = Keyword.get(opts, :failing, [])

    for stage <- [:identify, :draft, :build, :play], into: %{} do
      {stage,
       fn env, o ->
         :ets.insert(ctx.log, {System.unique_integer([:monotonic]), stage, env, o})
         :atomics.add(ctx.clock, 1, cost)
         if stage in failing, do: raise("#{stage} broke")
         turns = :ets.select_count(ctx.log, [{{:_, stage, :_, :_}, [], [true]}])
         %{gen: turns * 2, champion: turns, report: nil}
       end}
    end
  end

  defp run(ctx, opts) do
    TrainCycle.run(
      :on_a_stick,
      [
        dir: ctx.dir,
        say: fn _ -> :ok end,
        testbed: fn _, _, _ -> :ok end,
        clock: fn -> :atomics.get(ctx.clock, 1) end,
        stages: stages(ctx, Keyword.take(opts, [:cost, :failing]))
      ] ++ Keyword.drop(opts, [:cost, :failing])
    )
  end

  defp calls(ctx), do: for({_, stage, _, o} <- :ets.tab2list(ctx.log), do: {stage, o})

  test "stages run in cycles with identification first: identify, draft, build, play, identify",
       ctx do
    state = run(ctx, cycles: 2, hours: 10.0)

    assert Enum.map(calls(ctx), &elem(&1, 0)) ==
             [:identify, :draft, :build, :play, :identify, :draft, :build, :play]

    assert state.cycle == 3
  end

  test "each stage gets the other stages' champion folders and its own budget", ctx do
    run(ctx,
      cycles: 1,
      hours: 10.0,
      identify_hours: 0.1,
      draft_hours: 0.25,
      build_hours: 0.5,
      play_hours: 1.5
    )

    [{:identify, i}, {:draft, d}, {:build, b}, {:play, p}] = calls(ctx)
    assert {i[:hours], d[:hours], b[:hours], p[:hours]} == {0.1, 0.25, 0.5, 1.5}
    assert i[:champions] == d[:champions]
    assert i[:champions].identify == Path.join([ctx.dir, "identify", "champion"])
    assert i[:dir] == Path.join(ctx.dir, "identify")
    assert d[:champions] == b[:champions]
    assert d[:champions].build == Path.join([ctx.dir, "build", "champion"])
    assert p[:champions].draft == Path.join([ctx.dir, "draft", "champion"])
    assert p[:dir] == Path.join(ctx.dir, "play")
  end

  test "a stopped run resumes at the next stage", ctx do
    # The clock passes the deadline during the second turn.
    ctx2 = ctx
    run(ctx2, hours: 2 / 60, cost: 60)
    assert Enum.map(calls(ctx2), &elem(&1, 0)) == [:identify, :draft]
    saved = File.read!(Path.join(ctx.dir, "cycle.etf")) |> :erlang.binary_to_term()
    assert saved.next == :build and saved.cycle == 1

    :atomics.put(ctx.clock, 1, 0)
    run(ctx2, hours: 2 / 60, cycles: 1)
    assert Enum.map(calls(ctx2), &elem(&1, 0)) == [:identify, :draft, :build, :play]
  end

  test "stops at the deadline and a turn never gets more than what is left", ctx do
    run(ctx,
      hours: 0.5,
      cost: 600,
      identify_hours: 1.0,
      draft_hours: 1.0,
      build_hours: 1.0,
      play_hours: 1.0
    )

    hours = for {_, o} <- calls(ctx), do: o[:hours]
    assert hd(hours) == 0.5
    # 600 s of a 1800 s run: after three turns of 600 s nothing is left.
    assert length(hours) == 3
    assert Enum.at(hours, 1) < 0.5
  end

  test "a stage that raises is recorded and the cycle goes on", ctx do
    state = run(ctx, cycles: 1, hours: 10.0, failing: [:build])
    assert Enum.map(calls(ctx), &elem(&1, 0)) == [:identify, :draft, :build, :play]
    assert state.cycle == 2
    summary = File.read!(Path.join(ctx.dir, "summary.txt"))
    assert summary =~ "build: FAILED (build broke)"
    assert summary =~ "play: 2 generations" or summary =~ "play: 2 generations, 1 promotions"
    assert File.ls!(Path.join(ctx.dir, "crashes")) |> Enum.any?(&String.starts_with?(&1, "crash"))
  end

  test "stops rather than spin when every stage fails", ctx do
    state = run(ctx, hours: 10.0, failing: [:identify, :draft, :build, :play])
    assert state.stalled
    assert length(calls(ctx)) == 4
  end

  test "the summary has a block a turn with generations and promotions", ctx do
    run(ctx, cycles: 2, hours: 10.0)
    summary = File.read!(Path.join(ctx.dir, "summary.txt"))
    assert summary =~ "cycle 1 identify: 2 generations, 1 promotions"
    assert summary =~ "cycle 1 draft: 2 generations, 1 promotions"
    assert summary =~ "cycle 2 play: 2 generations, 1 promotions"
  end

  test "the play champion changing drops a stage's pooled games", ctx do
    pool = Path.join([ctx.dir, "draft", "pool"])
    champ = Path.join([ctx.dir, "play", "champion"])
    File.mkdir_p!(pool)
    File.mkdir_p!(champ)
    File.write!(Path.join(champ, "params.etf"), "a")
    File.write!(Path.join(pool, "gen_1.etf"), "x")
    run(ctx, hours: 10.0, stages_to_run: [:draft], cycles: 1)
    assert File.exists?(Path.join(pool, "gen_1.etf"))
    File.write!(Path.join(champ, "params.etf"), "b")
    run(ctx, hours: 10.0, stages_to_run: [:draft], cycles: 2)
    refute File.exists?(Path.join(pool, "gen_1.etf"))
  end

  test "the build champion takes the draft champion's value network", ctx do
    for s <- ["draft", "build"], do: File.mkdir_p!(Path.join([ctx.dir, s, "champion"]))
    File.write!(Path.join([ctx.dir, "draft", "champion", "value.etf"]), "new")
    File.write!(Path.join([ctx.dir, "build", "champion", "value.etf"]), "old")
    run(ctx, hours: 10.0, stages_to_run: [:build], cycles: 1)
    assert File.read!(Path.join([ctx.dir, "build", "champion", "value.etf"])) == "new"
  end

  test "the mix task maps its options to a cycle or a single stage" do
    o = Mix.Tasks.Doppelgang.Train.cycle_opts(cycle: true, hours: 3.0, play_pairs: 4, pods: 2)
    assert o[:loop] == [pods: 2]
    assert o[:play][:batch] == 4 and o[:play][:cap] == 4

    o = Mix.Tasks.Doppelgang.Train.cycle_opts(stage: "build", hours: 2.0)
    assert o[:stages_to_run] == [:build] and o[:build_hours] == 2.0 and o[:cycles] == 1

    o = Mix.Tasks.Doppelgang.Train.cycle_opts(stage: "identify", hours: 0.5)
    assert o[:stages_to_run] == [:identify] and o[:identify_hours] == 0.5
  end
end
