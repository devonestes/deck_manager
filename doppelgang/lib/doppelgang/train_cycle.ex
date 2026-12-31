defmodule Doppelgang.TrainCycle do
  @moduledoc """
  Trains all four stages of an environment (any set or cube, no environment-specific code) in
  turns, so one command can run for hours and improve the identification of its decks, the
  draft, the build and the play together: identify, draft, build, play, then identify again
  (finding decks, and new ones, with what the last cycle learned), and so on. Drafting,
  building and playing are all tuned to a type of deck, so finding the decks comes first.

      Doppelgang.TrainCycle.run(:on_a_stick, hours: 8, identify_hours: 0.5, draft_hours: 1, build_hours: 0.5, play_hours: 2)

  Each stage is its own champion/challenger loop with its own folder under `dir` (default
  `data/train/<env>`): `identify/`, `draft/` and `build/` (`Doppelgang.StageLoop`), `play/`
  (the play loop).
  Every turn resumes its loop where it stopped, so the stages keep their league (generation 0
  and every earlier champion), pools and populations across cycles.

  ## Hand-off

  A stage reads the other stages' current champions when its turn starts (`champions:` of
  `Doppelgang.TrainEnv.new/2`). The identify stage's champion is the environment's archetype
  set, with each archetype's strength (`Doppelgang.IdentifyLoop`): the draft and build stages
  lean by it (`Doppelgang.ArchetypeLean`), and it reads the decks and results of the draft and
  build stages' pools and its own, so each cycle finds decks with what the last one learned.
  The draft stage builds decks with the build champion and plays
  them with the play champion; the build stage drafts pools with the draft champion; the play
  stage plays on a deck test bed made, for an environment without human decks, of decks drafted
  by the draft champion and built by the build champion (`refresh_testbed/3`, each cycle). The
  draft and build stages drop their pooled games when the play champion has changed since their
  last turn (the games were played by an agent that no longer exists) and the build champion
  takes the draft champion's deck value network, which the draft loop refits on held-out games.

  ## The first networks

  An environment without networks doesn't begin with nothing: how a game stands, what a play is worth in it, which hand to
  keep and what makes a deck strong are learned first from the games of the environments trained before it
  (`Doppelgang.PlayStart`). What its own cards are worth, which to pick, how to build and which deck to go for it learns itself.

  ## Per-deck networks

  The draft, build and play turns split their budget (`deck_share:`, default 0.6; `decks: false`
  turns it off): the shared drafter, builder and play champion first, then, per archetype of the
  identify champion, a drafter (`Doppelgang.DeckDraftLoop`), a builder (`Doppelgang.DeckBuildLoop`)
  and a play net (`Doppelgang.DeckPlayLoop`)
  specialised from the shared ones, saved in the stage champion's `decks/` folder
  (`Doppelgang.DeckNets`) and used by the agents whose deck or pool leans clearly into the
  archetype. `deck:` options go to both loops (sizes, `min_decks`, ...).

  Every type has every network as its own, whether it had a turn or not (`Doppelgang.DeckSet`):
  after each draft, build and play turn whatever a type lacks is filled in with a copy of the
  shared network, so after one cycle an environment that had nothing has the whole set.

  ## Budget schedule

  A new environment improves fast at first, and a big gain needs far fewer games to detect
  (games needed grow as 1/effect^2), so early turns are short, which gets the stages handing
  off to each other sooner, and later turns, hunting smaller gains, get longer. By default a
  stage's turn budget in cycle `c` is `base * growth^(c-1)` up to a cap: the bases are a quarter
  of the fixed defaults (0.125/0.25/0.125/0.5 hours), growth is 1.5 (`ramp_growth:`) and the cap
  is 4 times the fixed defaults (`ramp_cap:`, a multiple of them), so cycles 1 to 5 give identify
  0.125, 0.19, 0.28, 0.42, 0.63 hours, draft twice that, and so on. On top of the ramp each stage
  adapts: a stage that promoted in its last turn keeps its budget (gains are still coming fast);
  a stage with no promotion in its last 2 turns gets a x1.5 boost to look harder, within the cap.
  The self-play volume of a generation (`pods` for the stage loops, `games` for the play loop,
  unless set in `loop:`/`play:`) is half the default in cycle 1 and grows with the same growth
  to the default; the evaluation (batches until the interval excludes 50%, up to the cap, the
  fresh-sample confirmation, the league check) is never weakened. `fixed_budgets: true` keeps
  the fixed budgets (the `*_hours` options) and full volume. The summary shows each turn's budget
  and why (ramp, keep, boost, fixed), and the schedule state is in `cycle.etf`.

  ## Progress

  With all four stages (and no replaced stage functions unless `progress: true`), the run is
  measured against its own starting point (`Doppelgang.Progress`): the generation-0 agents are
  frozen in `dir/progress/baseline/` and every finished cycle is evaluated on a fixed set
  (overall, per stage, per archetype) within `progress_fraction` (default 10%) of the cycle's
  time and never past the deadline, into `dir/progress.md`. `progress: false` turns it off;
  `progress_budget_s:` sets the evaluation time directly and `progress_eval:` its size.

  ## State

  `cycle.etf` in `dir`: the cycle, the stage to run next and what each stage had reached, so a
  stopped run resumes at the stage it was in. `summary.txt` gets one block a turn: generations
  run, promotions and the champion's score against generation 0.

  The deadline is checked between turns and every loop stops at a generation boundary. A
  stage that raises is logged (`Doppelgang.CrashLog`, in `dir/crashes`) and the cycle goes on;
  when a whole cycle fails in all three, the run stops rather than spin.

  ## The play stage adapter

  `play_stage/2` is the only place that knows `Doppelgang.PlayLoop`. Today it calls
  `PlayLoop.run/1` with `env:`, `dir:`, `hours:`,
  `gens:` (absolute: the generations already done plus this turn's), `workers:`, `say:` and the
  size options, and then copies the champion to `priv/play_models/<env>_champion/` when
  publishing. It expects `PlayLoop.run/1` to return the loop state (`%{gen:, champion:}`) and
  the test bed in the loop's own `decks.etf`, which `refresh_testbed/3` writes before each play
  turn for an environment with no `data/17lands/<env>_decks.etf`.

  Stage functions can be replaced with `stages: %{draft: f, build: f, play: f}`, each
  `f.(env, opts)` returning `%{gen:, champion:, report: result | nil}`; `clock:` replaces the
  time source (seconds). Both are for tests.
  """

  alias Doppelgang.{CrashLog, DeckModel, DraftLoop, Drafter, BuildLoop, Builder, Pod}
  alias Doppelgang.{DeckBuildLoop, DeckDraftLoop, DeckNets, DeckPlayLoop, DeckSet}
  alias Doppelgang.{IdentifyLoop, PlayLoop, PlayStart, Progress, StageLoop, TrainEnv, TypeTable}

  @order [:identify, :draft, :build, :play]
  @fixed_hours %{identify: 0.5, draft: 1.0, build: 0.5, play: 2.0}
  @base_share 0.25
  @early_volume 0.5
  @boost 1.5
  @stall_turns 2

  @doc """
  Runs turns until `hours` (all stages together) have passed or `cycles` cycles are done.
  Options: `dir`, `hours` (default 8), `cycles`, `identify_hours`/`draft_hours`/`build_hours`/`play_hours`
  (a turn's budget with `fixed_budgets: true`, default 0.5/1.0/0.5/2.0; else the base of the
  ramp, default a quarter of those), `fixed_budgets`, `ramp_growth` (1.5), `ramp_cap` (4, times
  the fixed defaults), `identify_gens`/`draft_gens`/`build_gens`/`play_gens` (generations a
  turn, default unlimited: the hours decide), `stages_to_run` (default all, in order),
  `workers`, `publish` (default true), `say`, `loop:` options for the draft and build loops and
  `play:` options for the play loop. Returns the cycle state.
  """
  def run(env, opts \\ []) do
    cfg = config(env, opts)
    File.mkdir_p!(cfg.dir)
    Application.put_env(:doppelgang, :crash_dir, Path.join(cfg.dir, "crashes"))
    cfg = with_summary(cfg)
    if cfg.start, do: PlayStart.prepare(env, cfg.dir, workers: cfg.workers, say: cfg.say)
    state = load_state(cfg)
    deadline = cfg.clock.() + round(cfg.hours * 3600)
    state = loop(cfg, state, deadline)
    reindex(cfg)
    state
  end

  # While the stages run the index is the identify stage's; afterwards it says what types there are.
  defp reindex(cfg) do
    dirs = Map.new([:draft, :build, :play], &{&1, Path.join([cfg.dir, "#{&1}", "champion"])})

    if Enum.all?(dirs, fn {_, dir} -> DeckSet.ids(dir) != [] end) and not TypeTable.current?(dirs) do
      TypeTable.refresh(cfg.env, dirs)

      if cfg.publish do
        for stage <- [:draft, :build],
            do: publish_decks(dirs[stage], TrainEnv.dir(cfg.env, stage))

        publish_decks(dirs.play, Doppelgang.Champion.dir(cfg.env))
      end
    end
  end

  defp config(env, opts) do
    fixed = Keyword.get(opts, :fixed_budgets, false)
    growth = Keyword.get(opts, :ramp_growth, 1.5)
    ramp_cap = Keyword.get(opts, :ramp_cap, 4.0)

    budgets =
      Map.new(@fixed_hours, fn {stage, default} ->
        share = if fixed, do: 1.0, else: @base_share
        {stage, Keyword.get(opts, :"#{stage}_hours", default * share)}
      end)

    %{
      fixed: fixed,
      growth: growth,
      caps:
        Map.new(@fixed_hours, fn {stage, d} -> {stage, max(d * ramp_cap, budgets[stage])} end),
      env: env,
      dir: Keyword.get(opts, :dir, Path.join(["data", "train", Atom.to_string(env)])),
      hours: Keyword.get(opts, :hours, 8.0),
      cycles: Keyword.get(opts, :cycles),
      budgets: budgets,
      gens: %{
        identify: Keyword.get(opts, :identify_gens),
        draft: Keyword.get(opts, :draft_gens),
        build: Keyword.get(opts, :build_gens),
        play: Keyword.get(opts, :play_gens)
      },
      stages: Keyword.get(opts, :stages_to_run, @order),
      workers: Keyword.get(opts, :workers, Doppelgang.Workers.default()),
      publish: Keyword.get(opts, :publish, true),
      testbed_pods: Keyword.get(opts, :testbed_pods, 12),
      progress:
        Keyword.get_lazy(opts, :progress, fn ->
          not Keyword.has_key?(opts, :stages) and
            Keyword.get(opts, :stages_to_run, @order) == @order
        end),
      progress_fraction: Keyword.get(opts, :progress_fraction, 0.1),
      progress_budget_s: Keyword.get(opts, :progress_budget_s),
      progress_eval: Keyword.get(opts, :progress_eval, []),
      loop: Keyword.get(opts, :loop, []),
      play: Keyword.get(opts, :play, []),
      # (Not with other stage functions in their place: there is nothing to start.)
      start: Keyword.get(opts, :start, not Keyword.has_key?(opts, :stages)),
      deck_share:
        if(Keyword.get(opts, :decks, true), do: Keyword.get(opts, :deck_share, 0.6), else: 0.0),
      deck: Keyword.get(opts, :deck, []),
      testbed: Keyword.get(opts, :testbed, &refresh_testbed/3),
      fns: Map.merge(default_stages(), Keyword.get(opts, :stages, %{})),
      clock: Keyword.get(opts, :clock, fn -> System.monotonic_time(:second) end),
      say: Keyword.get(opts, :say, &IO.puts/1)
    }
  end

  defp default_stages do
    %{
      identify: &stage_loop(IdentifyLoop, &1, &2),
      draft: &draft_stage/2,
      build: &build_stage/2,
      play: &play_stage/2
    }
  end

  defp with_summary(cfg) do
    file = Path.join(cfg.dir, "summary.txt")
    echo = cfg.say

    %{
      cfg
      | say: fn text ->
          echo.(text)
          File.write!(file, text <> "\n", [:append])
        end
    }
  end

  ## State

  defp state_file(cfg), do: Path.join(cfg.dir, "cycle.etf")

  defp load_state(cfg) do
    file = state_file(cfg)

    if File.exists?(file) do
      state =
        file
        |> File.read!()
        |> :erlang.binary_to_term()
        |> Map.put_new(:sched, %{})
        |> Map.put_new(:cycle_secs, 0)

      cfg.say.("\n== resumed: cycle #{state.cycle}, next #{state.next}")
      state
    else
      state = %{
        cycle: 1,
        next: hd(cfg.stages),
        seen: %{},
        stamps: %{},
        failed: [],
        stalled: false,
        turns: 0,
        sched: %{},
        cycle_secs: 0
      }

      cfg.say.(
        "cycle driver for #{cfg.env}: stages #{Enum.join(cfg.stages, " -> ")}, " <>
          if(cfg.fixed,
            do: "fixed turn budgets ",
            else: "turn budgets ramping x#{cfg.growth} a cycle from "
          ) <>
          inspect(cfg.budgets) <> " hours, #{cfg.hours} hours in all, workers #{cfg.workers}"
      )

      save_state(cfg, state)
      state
    end
  end

  defp save_state(cfg, state),
    do: File.write!(state_file(cfg), :erlang.term_to_binary(state))

  ## Turns

  defp loop(cfg, state, deadline) do
    remaining = deadline - cfg.clock.()

    cond do
      remaining <= 0 ->
        cfg.say.("\nstopped at the deadline: cycle #{state.cycle}, next #{state.next}")
        state

      cfg.cycles && state.cycle > cfg.cycles ->
        cfg.say.("\nstopped after #{cfg.cycles} cycles")
        state

      state.stalled ->
        cfg.say.("\nstopped: every stage failed in cycle #{state.cycle - 1}, see crashes/")
        state

      true ->
        started = cfg.clock.()
        next = turn(cfg, state, remaining / 3600)
        next = measure(cfg, state, next, cfg.clock.() - started, deadline)
        save_state(cfg, next)
        loop(cfg, next, deadline)
    end
  end

  # Adds the turn's seconds to the cycle's; a finished cycle is evaluated against the baseline
  # (`Doppelgang.Progress`) within a tenth of what it took, and the next one starts at 0.
  defp measure(cfg, before, next, seconds, deadline) do
    secs = Map.get(before, :cycle_secs, 0) + seconds

    if cfg.progress do
      safely(fn -> Progress.freeze(cfg.dir) end)

      if next.cycle > before.cycle do
        opts =
          [
            workers: cfg.workers,
            say: cfg.say,
            clock: cfg.clock,
            deadline: deadline,
            cycle_secs: secs,
            fraction: cfg.progress_fraction,
            eval: cfg.progress_eval
          ] ++ if(cfg.progress_budget_s, do: [budget_s: cfg.progress_budget_s], else: [])

        champions = Map.new(next.seen, fn {stage, {_gen, champ}} -> {stage, champ} end)
        Progress.after_cycle(cfg.env, cfg.dir, before.cycle, champions, opts)
      end
    end

    Map.put(next, :cycle_secs, if(next.cycle > before.cycle, do: 0, else: secs))
  end

  defp safely(fun) do
    fun.()
  rescue
    _ -> :ok
  end

  defp turn(cfg, state, remaining_hours) do
    stage = state.next
    {budget, why} = budget(cfg, state, stage)
    hours = min(budget, remaining_hours)

    cfg.say.(
      "\n=== cycle #{state.cycle}: #{stage} stage (#{Float.round(hours * 60, 1)} min, " <>
        "budget #{Float.round(budget * 60, 1)} min: #{why})"
    )

    state = update_in(state.sched[stage], &Map.put(&1 || sched_new(), :hours, budget))
    {outcome, state} = guarded(cfg, state, stage, hours)
    cfg.say.(turn_line(state, stage, outcome))
    deck_lines(outcome) |> Enum.each(cfg.say)
    state = note_turn(state, stage, outcome)
    advance(cfg, state, stage, outcome)
  end

  ## Budget schedule

  defp sched_new, do: %{hours: nil, idle: 0, promoted: false}

  @doc false
  # A stage's turn budget in hours and why: `:fixed`, `:ramp` (base * growth^(cycle-1), capped),
  # `:keep` (it promoted last turn, so it keeps its budget) or `:boost` (no promotion in its last
  # 2 turns: x1.5 on what it had, capped).
  def budget(cfg, state, stage) do
    if cfg.fixed do
      {cfg.budgets[stage], :fixed}
    else
      cap = cfg.caps[stage]
      ramp = min(cfg.budgets[stage] * :math.pow(cfg.growth, state.cycle - 1), cap)

      case Map.get(state.sched, stage) do
        %{hours: prev, promoted: true} when is_number(prev) ->
          {prev, :keep}

        %{hours: prev, idle: idle} when is_number(prev) and idle >= @stall_turns ->
          {min(max(ramp, prev) * @boost, cap), :boost}

        %{hours: prev} when is_number(prev) ->
          {max(ramp, prev), :ramp}

        _ ->
          {ramp, :ramp}
      end
    end
  end

  # How many of a generation's games/pods to play: half in cycle 1, growing to all.
  @doc false
  def volume(cfg, state) do
    if cfg.fixed, do: 1.0, else: min(1.0, @early_volume * :math.pow(cfg.growth, state.cycle - 1))
  end

  defp scaled(opts, key, default, floor, scale) do
    if Keyword.has_key?(opts, key),
      do: opts,
      else: Keyword.put(opts, key, max(round(default * scale), floor))
  end

  defp note_turn(state, stage, outcome) do
    case outcome do
      {:ok, r} ->
        {_, champ0} = Map.get(state.seen, stage, {0, 0})
        promoted = r.champion > champ0

        update_in(state.sched[stage], fn s ->
          s = s || sched_new()
          %{s | promoted: promoted, idle: if(promoted, do: 0, else: s.idle + 1)}
        end)

      _ ->
        state
    end
  end

  # Runs the stage; whatever it raises or exits with is recorded and the cycle goes on.
  defp guarded(cfg, state, stage, hours) do
    prepare(cfg, state, stage)
    state = note_play_change(cfg, state, stage)
    opts = stage_opts(cfg, stage, hours, volume(cfg, state), state.cycle)
    {{:ok, cfg.fns[stage].(cfg.env, opts)}, state}
  rescue
    e ->
      Application.put_env(:doppelgang, :crash_dir, Path.join(cfg.dir, "crashes"))

      CrashLog.record(:crash, e, __STACKTRACE__, %{stage: stage, env: cfg.env, cycle: state.cycle})

      {{:failed, Exception.message(e)}, state}
  catch
    kind, reason ->
      Application.put_env(:doppelgang, :crash_dir, Path.join(cfg.dir, "crashes"))

      CrashLog.record(:crash, nil, [], %{
        stage: stage,
        env: cfg.env,
        cycle: state.cycle,
        caught: {kind, reason}
      })

      {{:failed, "#{kind}: #{inspect(reason)}"}, state}
  end

  defp stage_opts(cfg, stage, hours, scale, cycle) do
    extra =
      case stage do
        :play -> scaled(cfg.play, :games, 3000, 300, scale)
        :identify -> scaled(cfg.loop, :pods, 12, 4, scale)
        _ -> scaled(cfg.loop, :pods, 24, 6, scale)
      end

    deck =
      if stage in [:draft, :build, :play],
        do: [deck_share: cfg.deck_share, deck: cfg.deck, cycle: cycle, cycle_dir: cfg.dir],
        else: []

    extra ++
      deck ++
      [
        dir: Path.join(cfg.dir, Atom.to_string(stage)),
        hours: hours,
        gens: cfg.gens[stage],
        workers: cfg.workers,
        publish: cfg.publish,
        champions: champions(cfg),
        say: cfg.say
      ]
  end

  # The other stages' working champions, read when the stage's turn starts.
  defp champions(cfg) do
    Map.new(@order, &{&1, Path.join([cfg.dir, Atom.to_string(&1), "champion"])})
  end

  defp prepare(cfg, _state, :build), do: share_value(cfg)
  defp prepare(cfg, _state, :play), do: cfg.testbed.(cfg.env, cfg.dir, cfg)
  defp prepare(_cfg, _state, stage) when stage in [:identify, :draft], do: :ok

  defp advance(cfg, state, stage, outcome) do
    {gen, champion} =
      case outcome do
        {:ok, r} -> {r.gen, r.champion}
        _ -> Map.get(state.seen, stage, {0, 0})
      end

    failed = if match?({:failed, _}, outcome), do: [stage | state.failed], else: state.failed
    next_index = Enum.find_index(cfg.stages, &(&1 == stage)) + 1

    base = %{state | seen: Map.put(state.seen, stage, {gen, champion}), turns: state.turns + 1}

    if next_index >= length(cfg.stages),
      do: %{
        base
        | cycle: state.cycle + 1,
          next: hd(cfg.stages),
          failed: [],
          stalled: length(failed) >= length(cfg.stages)
      },
      else: %{base | next: Enum.at(cfg.stages, next_index), failed: failed}
  end

  defp turn_line(state, stage, {:ok, r}) do
    {gen0, champ0} = Map.get(state.seen, stage, {0, 0})
    gens = r.gen - gen0
    promoted = r.champion - champ0

    score =
      case r[:report] do
        %{result: res, gen: g} ->
          "; champion vs today's bot #{StageLoop.describe(res)} at generation #{g}"

        _ ->
          ""
      end

    "--- cycle #{state.cycle} #{stage}: #{gens} generations, #{promoted} promotions " <>
      "(champion #{r.champion})#{score}"
  end

  defp turn_line(state, stage, {:failed, why}),
    do: "--- cycle #{state.cycle} #{stage}: FAILED (#{why}); recorded in crashes/, moving on"

  # The per-deck types of a turn (`Doppelgang.DeckPlayLoop`, `Doppelgang.DeckDraftLoop`,
  # `Doppelgang.DeckBuildLoop`): for each, whether it uses its own networks or the shared ones, how
  # much practice data it has and its results; the types that got no turn.
  defp deck_lines({:ok, %{decks: %{archetypes: list} = d}}) do
    head =
      case d do
        %{skipped: why} when why != nil -> ["    per-deck: skipped (#{why})"]
        _ -> []
      end

    router =
      case d do
        %{router: %{} = r} ->
          [for(l <- String.split(Doppelgang.RouterWatch.describe(r), "\n"), do: "    " <> l)]

        _ ->
          []
      end

    {uncovered, list} = Enum.split_with(list, &Map.get(&1, :uncovered, false))
    {waiting, turned} = Enum.split_with(list, &Map.get(&1, :waiting, false))

    lines =
      for a <- turned do
        own = Map.get(a, :own, [])

        "    per-deck #{a.label}: #{a.attempts} attempts, #{a.promotions} promotions" <>
          if(a.gen, do: " (generation #{a.gen})", else: "") <>
          ", " <>
          if(own == [],
            do: "no networks of its own yet",
            else: "own #{Enum.join(own, ", ")}"
          ) <>
          if(Map.get(a, :practice), do: "; practice: #{a.practice}", else: "")
      end

    idle =
      if waiting == [],
        do: [],
        else: [
          "    per-deck types with no turn this cycle: #{Enum.map_join(waiting, ", ", & &1.label)}"
        ]

    left =
      if uncovered == [],
        do: [],
        else: [
          "    per-deck types not covered (least drafted, their own copies unchanged): " <>
            Enum.map_join(uncovered, ", ", & &1.label)
        ]

    head ++ List.flatten(router) ++ lines ++ idle ++ left
  end

  defp deck_lines(_), do: []

  ## Hand-off

  # The play champion's stamp; the pooled games of a stage whose last turn saw another are old.
  defp note_play_change(cfg, state, stage) when stage in [:identify, :draft, :build] do
    stamp = play_stamp(cfg)

    if state.stamps[stage] != stamp do
      pool = Path.join([cfg.dir, Atom.to_string(stage), "pool"])

      if state.stamps[stage] != nil and File.dir?(pool) do
        File.rm_rf!(pool)
        cfg.say.("play champion changed since the last #{stage} turn: pooled games dropped")
      end

      put_in(state.stamps[stage], stamp)
    else
      state
    end
  end

  defp note_play_change(_cfg, state, _stage), do: state

  defp play_stamp(cfg) do
    dir = Path.join([cfg.dir, "play", "champion"])

    for f <- ["params.etf", "value.etf"], File.exists?(Path.join(dir, f)), into: [] do
      :erlang.phash2(File.read!(Path.join(dir, f)))
    end
  end

  # One deck value network for draft and build: the build champion takes the draft champion's.
  defp share_value(cfg) do
    from = Path.join([cfg.dir, "draft", "champion", "value.etf"])
    to = Path.join([cfg.dir, "build", "champion", "value.etf"])

    if File.exists?(from) and File.dir?(Path.dirname(to)) and
         File.read!(from) != File.read!(to) do
      File.cp!(from, to)
    end

    :ok
  rescue
    _ -> :ok
  end

  @doc """
  Writes the play stage's test bed for `env`: the decks drafted by the draft champion and built
  by the build champion (the loops' current champions in `dir`, else today's bots) in a few pods,
  the strongest third by the deck value network as trophy decks and the weakest third as the
  low decks, in the play stage's own test bed (`<dir>/play/decks.etf`, which
  `Doppelgang.PlayLoop` reads at the start of each turn). Nothing is written for an environment that has
  human decks (`data/17lands/<env>_decks.etf`). Returns `:human`, or the number of decks.
  """
  def refresh_testbed(env, dir, cfg_or_opts \\ []) do
    base = Path.join("data", "17lands")
    name = Atom.to_string(env)

    if File.exists?(Path.join(base, "#{name}_decks.etf")) do
      :human
    else
      pods = Map.get(cfg_or_opts, :testbed_pods, 12)
      workers = Map.get(cfg_or_opts, :workers, Doppelgang.Workers.default())

      ctx =
        TrainEnv.new(env,
          champions:
            Map.new(
              [:identify, :draft, :build, :play],
              &{&1, Path.join([dir, "#{&1}", "champion"])}
            )
        )

      drafter =
        case TrainEnv.champion_dir(ctx, :draft) do
          nil -> Drafter.heuristic()
          d -> Drafter.load(d)
        end

      builder =
        case TrainEnv.champion_dir(ctx, :build) do
          nil -> Builder.new([], base: ctx.base_builder)
          d -> Builder.load(d)
        end

      value =
        case TrainEnv.champion_dir(ctx, :draft) do
          nil ->
            DeckModel.load()

          d ->
            if File.exists?(Path.join(d, "value.etf")),
              do: DeckModel.load(Path.join(d, "value.etf")),
              else: DeckModel.load()
        end

      decks =
        StageLoop.pmap(1..pods, workers, [], %{stage: :testbed}, fn i ->
          seed = 7_000_000 + i
          drafts = Pod.draft(ctx, seed, Map.new(0..7, &{&1, drafter}))
          built = Pod.decks(ctx, drafts, Map.new(0..7, &{&1, builder}))
          for {seat, cards} <- built, do: %{id: "#{name}-#{seed}-#{seat}", cards: cards}
        end)
        |> List.flatten()
        |> Enum.map(&Map.put(&1, :strength, DeckModel.strength(value, &1.cards)))
        |> Enum.sort_by(&(-&1.strength))

      third = max(div(length(decks), 3), 1)

      mark = fn list, wins, top ->
        for d <- list, do: %{id: d.id, cards: d.cards, wins: wins, games: 9, top: top}
      end

      bed = %{
        trophy: split(mark.(Enum.take(decks, third), 7, true)),
        low: split(mark.(Enum.take(decks, -third), 2, false))
      }

      play = Path.join(dir, "play")
      File.mkdir_p!(play)
      File.write!(Path.join(play, "decks.etf"), :erlang.term_to_binary(bed))
      length(decks)
    end
  end

  # As `Doppelgang.Trophy`'s split by id, but never leaving the held-out side empty.
  defp split(decks) do
    {eval, train} = Enum.split_with(decks, &(rem(:erlang.phash2({&1.id, :split}), 5) == 0))

    case {eval, train} do
      {[], [first | rest]} -> %{train: rest, eval: [first]}
      _ -> %{train: train, eval: eval}
    end
  end

  ## Stages

  @doc false
  # The draft and build loops (`Doppelgang.StageLoop`) for one turn: `gens` more generations.
  def stage_loop(module, env, opts) do
    {gens, opts} = Keyword.pop(opts, :gens)
    dir = Keyword.fetch!(opts, :dir)
    done = loop_gen(dir)
    opts = Keyword.put(opts, :env, env)
    opts = if gens, do: Keyword.put(opts, :gens, done + gens), else: opts
    state = StageLoop.run(module, opts)
    %{gen: state.gen, champion: state.champion, report: Map.get(state, :report)}
  end

  defp loop_gen(dir) do
    file = Path.join(dir, "state.etf")

    if File.exists?(file),
      do: file |> File.read!() |> :erlang.binary_to_term() |> Map.get(:gen, 0),
      else: 0
  end

  @doc """
  The draft stage: `Doppelgang.DraftLoop` for the shared drafter in `1 - deck_share` of the turn,
  then the per-deck drafters (`Doppelgang.DeckDraftLoop`) in the rest, published with it.
  """
  def draft_stage(env, opts), do: deck_stage(DraftLoop, DeckDraftLoop, :draft, env, opts)

  @doc """
  The build stage: `Doppelgang.BuildLoop` for the shared builder in `1 - deck_share` of the turn,
  then the per-deck builders (`Doppelgang.DeckBuildLoop`) in the rest, published with it.
  """
  def build_stage(env, opts), do: deck_stage(BuildLoop, DeckBuildLoop, :build, env, opts)

  defp deck_stage(loop, deck_loop, stage, env, opts) do
    {share, opts} = Keyword.pop(opts, :deck_share, 0.0)
    {deck, opts} = Keyword.pop(opts, :deck, [])
    {cycle, opts} = Keyword.pop(opts, :cycle, 1)
    {cycle_dir, opts} = Keyword.pop(opts, :cycle_dir)
    share = if deck_ready?(env, opts, share), do: share, else: 0.0
    started = System.monotonic_time(:second)
    hours = Keyword.fetch!(opts, :hours)
    result = stage_loop(loop, env, Keyword.put(opts, :hours, hours * (1 - share)))

    if share > 0 do
      dir = Keyword.fetch!(opts, :dir)

      decks =
        deck_loop.run(
          [
            env: env,
            dir: dir,
            until: deck_until(started, hours, share),
            workers: Keyword.get(opts, :workers, Doppelgang.Workers.default()),
            say: opts[:say] || (&IO.puts/1),
            champions: opts[:champions] || %{},
            cycle: cycle,
            cycle_dir: cycle_dir || Path.dirname(dir)
          ] ++ deck
        )

      complete_sets(env, stage, opts)

      if Keyword.get(opts, :publish, true),
        do: publish_decks(Path.join(dir, "champion"), TrainEnv.dir(env, stage))

      # The draft stage's types take over the card values the build stage has just learned.
      if stage == :build and Keyword.get(opts, :publish, true) and
           opts[:champions][:draft] != nil,
         do: publish_decks(opts[:champions][:draft], TrainEnv.dir(env, :draft))

      Map.put(result, :decks, decks)
    else
      result
    end
  end

  # The per-deck work ends with the turn, but a shared generation can run past the turn's
  # hours, so the per-deck work keeps at least its share of them.
  defp deck_until(started, hours, share) do
    max(
      started + round(hours * 3600),
      System.monotonic_time(:second) + round(hours * 3600 * share)
    )
  end

  # Per-deck nets need an archetype set from the identify stage.
  defp deck_ready?(env, opts, share) do
    share > 0 and
      Enum.any?(
        [
          opts[:champions] && opts[:champions][:identify] &&
            Path.join(opts[:champions][:identify], "model.etf"),
          Doppelgang.ArchetypeModel.path(to_string(env))
        ],
        &(&1 && File.exists?(&1))
      )
  end

  # Every type any stage knows has its networks in this one.
  defp complete_sets(env, stage, opts) do
    champions = opts[:champions] || %{}
    dir = Path.join(Keyword.fetch!(opts, :dir), "champion")

    if stage == :build,
      do:
        for(o <- [:draft, :play], to = champions[o], to != nil, do: DeckSet.share_cards(dir, to))

    ids =
      for s <- [:draft, :build, :play], d = champions[s], id <- DeckSet.ids(d), uniq: true, do: id

    added = DeckSet.complete(env, stage, dir, ids: ids)
    say = opts[:say] || (&IO.puts/1)

    if added != %{},
      do: say.("    #{stage}: #{map_size(added)} deck types got networks they did not have")
  end

  @doc """
  Copies a stage's champion folder, its shared files and its types' networks, to `target` (the
  table's, `Doppelgang.TrainEnv.dir/2` or `Doppelgang.Champion.dir/1`).
  """
  def publish_decks(champion, target) do
    from = DeckNets.dir(champion)

    if File.dir?(from) do
      File.mkdir_p!(target)

      # The stage's shared files too, promoted or not: without its settings the table finds no
      # champion there and the per-deck nets are never read.
      for file <- Path.wildcard(Path.join(champion, "*.etf")),
          do: File.cp!(file, Path.join(target, Path.basename(file)))

      File.rm_rf!(DeckNets.dir(target))
      File.cp_r!(from, DeckNets.dir(target))
      DeckNets.invalidate(DeckNets.dir(target))
    end
  end

  @doc """
  The play stage: `Doppelgang.PlayLoop` for `env` for one turn. This is the one function to
  change when the play loop takes an environment (see the moduledoc). `opts` are the stage
  options (`dir`, `hours`, `gens`, `workers`, `publish`, `say`) plus the `play:` options.
  """
  def play_stage(env, opts) do
    {gens, opts} = Keyword.pop(opts, :gens)
    {publish, opts} = Keyword.pop(opts, :publish)
    {share, opts} = Keyword.pop(opts, :deck_share, 0.0)
    {deck, opts} = Keyword.pop(opts, :deck, [])
    {cycle, opts} = Keyword.pop(opts, :cycle, 1)
    {cycle_dir, opts} = Keyword.pop(opts, :cycle_dir)
    champions = Keyword.get(opts, :champions, %{})
    opts = Keyword.drop(opts, [:champions])
    dir = Keyword.fetch!(opts, :dir)
    done = loop_gen(dir)
    opts = if gens, do: [{:gens, done + gens} | opts], else: opts
    share = if deck_ready?(env, [champions: champions], share), do: share, else: 0.0
    started = System.monotonic_time(:second)
    hours = Keyword.fetch!(opts, :hours)

    opts = PlayStart.play_options(Path.dirname(dir)) ++ opts
    state = PlayLoop.run([{:env, env} | Keyword.put(opts, :hours, hours * (1 - share))])

    if publish and File.exists?(Path.join([dir, "champion", "params.etf"])) do
      target = Doppelgang.Champion.dir(env)
      File.mkdir_p!(target)
      File.cp_r!(Path.join(dir, "champion"), target)
    end

    result = %{gen: state.gen, champion: state.champion, report: nil}

    if share > 0 do
      decks =
        DeckPlayLoop.run(
          [
            env: env,
            dir: dir,
            until: deck_until(started, hours, share),
            workers: Keyword.get(opts, :workers, Doppelgang.Workers.default()),
            say: opts[:say] || (&IO.puts/1),
            champions: champions,
            cycle: cycle,
            cycle_dir: cycle_dir || Path.dirname(dir)
          ] ++ deck
        )

      complete_sets(env, :play, Keyword.merge(opts, champions: champions))
      if publish, do: publish_decks(Path.join(dir, "champion"), Doppelgang.Champion.dir(env))
      Map.put(result, :decks, decks)
    else
      result
    end
  end
end
