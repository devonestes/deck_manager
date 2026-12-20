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
    stuck = Keyword.get(opts, :stuck, [])

    for stage <- [:identify, :draft, :build, :play], into: %{} do
      {stage,
       fn env, o ->
         :ets.insert(ctx.log, {System.unique_integer([:monotonic]), stage, env, o})
         :atomics.add(ctx.clock, 1, cost)
         if stage in failing, do: raise("#{stage} broke")
         turns = :ets.select_count(ctx.log, [{{:_, stage, :_, :_}, [], [true]}])
         %{gen: turns * 2, champion: if(stage in stuck, do: 0, else: turns), report: nil}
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
        stages: stages(ctx, Keyword.take(opts, [:cost, :failing, :stuck]))
      ] ++ Keyword.put_new(Keyword.drop(opts, [:cost, :failing, :stuck]), :fixed_budgets, true)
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

  defp hours(ctx, stage), do: for({^stage, o} <- calls(ctx), do: o[:hours])

  defp ramp(ctx, opts),
    do:
      run(ctx, opts ++ [fixed_budgets: false] ++ if(opts[:hours], do: [], else: [hours: 1000.0]))

  test "default ramp: bases are a quarter of the fixed budgets, growing x1.5 to a 4x cap", ctx do
    ramp(ctx, cycles: 8, cost: 1)
    close = fn a, b -> Enum.zip(a, b) |> Enum.all?(fn {x, y} -> abs(x - y) < 1.0e-9 end) end
    # every stage promotes every turn, so it keeps its first budget
    assert close.(hours(ctx, :identify), List.duplicate(0.125, 8))
    assert close.(hours(ctx, :play), List.duplicate(0.5, 8))
  end

  test "a stage that stalls two turns gets x1.5 within the cap; a promotion keeps the budget",
       ctx do
    ramp(ctx, cycles: 7, cost: 1, stuck: [:draft], ramp_growth: 1.0, ramp_cap: 1.2)
    h = hours(ctx, :draft)
    # base 0.25; turns 1-2 ramp, then x1.5 each stalled turn, capped at 1.2 x 1.0
    assert Enum.take(h, 2) == [0.25, 0.25]
    assert_in_delta Enum.at(h, 2), 0.375, 1.0e-9
    assert_in_delta Enum.at(h, 3), 0.5625, 1.0e-9
    assert List.last(h) == 1.2
    summary = File.read!(Path.join(ctx.dir, "summary.txt"))
    assert summary =~ "cycle 3: draft stage"
    assert summary =~ ": boost)"
    assert summary =~ ": ramp)"
  end

  test "the ramp grows with the cycle for a stage that has not promoted yet but is not stalled",
       ctx do
    ramp(ctx, cycles: 3, cost: 1, stuck: [:build])
    h = hours(ctx, :build)
    # base 0.125; turn 2 has one idle turn only: ramp x1.5; turn 3 has two: boost on the ramp
    assert_in_delta Enum.at(h, 1), 0.1875, 1.0e-9
    assert_in_delta Enum.at(h, 2), 0.28125 * 1.5, 1.0e-9
  end

  test "the early cycles play less self-play volume, never below the floor", ctx do
    ramp(ctx, cycles: 3, cost: 1)
    pods = for {:draft, o} <- calls(ctx), do: o[:pods]
    games = for {:play, o} <- calls(ctx), do: o[:games]
    assert pods == [12, 18, 24]
    assert games == [1500, 2250, 3000]
  end

  test "explicit pods and games are left alone, and fixed budgets keep today's volume", ctx do
    ramp(ctx, cycles: 1, cost: 1, loop: [pods: 7], play: [games: 40])
    [{:draft, d}] = Enum.filter(calls(ctx), &(elem(&1, 0) == :draft))
    assert d[:pods] == 7
    [{:play, p}] = Enum.filter(calls(ctx), &(elem(&1, 0) == :play))
    assert p[:games] == 40
  end

  test "fixed budgets are today's: no scaling, the *_hours options verbatim", ctx do
    run(ctx, cycles: 2, hours: 100.0, cost: 1)
    assert hours(ctx, :identify) == [0.5, 0.5]
    assert hours(ctx, :play) == [2.0, 2.0]
    [{:draft, d} | _] = calls(ctx) |> Enum.filter(&(elem(&1, 0) == :draft))
    assert d[:pods] == 24
    assert File.read!(Path.join(ctx.dir, "summary.txt")) =~ ": fixed)"
  end

  test "resume keeps the schedule state", ctx do
    # three turns of cycle 1 then stop at the deadline; build is stuck
    ramp(ctx, hours: 3.5 / 3600, cost: 1, stuck: [:identify])
    saved = File.read!(Path.join(ctx.dir, "cycle.etf")) |> :erlang.binary_to_term()
    assert saved.sched[:identify].idle == 1
    assert saved.sched[:draft].promoted

    :atomics.put(ctx.clock, 1, 0)
    ramp(ctx, hours: 1000.0, cycles: 3, cost: 1, stuck: [:identify])
    h = hours(ctx, :identify)
    # (stuck test stub counts calls across both runs: idle carried over from the first run)
    assert length(h) == 3
    assert_in_delta Enum.at(h, 2), 0.125 * 2.25 * 1.5, 1.0e-9
  end

  test "the mix task maps its options to a cycle or a single stage" do
    o = Mix.Tasks.Doppelgang.Train.cycle_opts(cycle: true, hours: 3.0, play_pairs: 4, pods: 2)
    assert o[:loop] == [pods: 2]
    assert o[:play][:batch] == 4 and o[:play][:cap] == 4

    o = Mix.Tasks.Doppelgang.Train.cycle_opts(stage: "build", hours: 2.0)
    assert o[:stages_to_run] == [:build] and o[:build_hours] == 2.0 and o[:cycles] == 1
    assert o[:fixed_budgets]

    o = Mix.Tasks.Doppelgang.Train.cycle_opts(cycle: true, fixed_budgets: true, ramp_growth: 2.0)
    assert o[:fixed_budgets] and o[:ramp_growth] == 2.0

    o = Mix.Tasks.Doppelgang.Train.cycle_opts(stage: "identify", hours: 0.5)
    assert o[:stages_to_run] == [:identify] and o[:identify_hours] == 0.5
  end
end
