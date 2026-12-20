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
  alias Doppelgang.{IdentifyLoop, PlayLoop, StageLoop, TrainEnv}

  @order [:identify, :draft, :build, :play]

  @doc """
  Runs turns until `hours` (all stages together) have passed or `cycles` cycles are done.
  Options: `dir`, `hours` (default 8), `cycles`, `identify_hours`/`draft_hours`/`build_hours`/`play_hours`
  (a turn's budget, default 0.5/1.0/0.5/2.0), `identify_gens`/`draft_gens`/`build_gens`/`play_gens` (generations a
  turn, default unlimited: the hours decide), `stages_to_run` (default all, in order),
  `workers`, `publish` (default true), `say`, `loop:` options for the draft and build loops and
  `play:` options for the play loop. Returns the cycle state.
  """
  def run(env, opts \\ []) do
    cfg = config(env, opts)
    File.mkdir_p!(cfg.dir)
    Application.put_env(:doppelgang, :crash_dir, Path.join(cfg.dir, "crashes"))
    cfg = with_summary(cfg)
    state = load_state(cfg)
    deadline = cfg.clock.() + round(cfg.hours * 3600)
    loop(cfg, state, deadline)
  end

  defp config(env, opts) do
    %{
      env: env,
      dir: Keyword.get(opts, :dir, Path.join(["data", "train", Atom.to_string(env)])),
      hours: Keyword.get(opts, :hours, 8.0),
      cycles: Keyword.get(opts, :cycles),
      budgets: %{
        identify: Keyword.get(opts, :identify_hours, 0.5),
        draft: Keyword.get(opts, :draft_hours, 1.0),
        build: Keyword.get(opts, :build_hours, 0.5),
        play: Keyword.get(opts, :play_hours, 2.0)
      },
      gens: %{
        identify: Keyword.get(opts, :identify_gens),
        draft: Keyword.get(opts, :draft_gens),
        build: Keyword.get(opts, :build_gens),
        play: Keyword.get(opts, :play_gens)
      },
      stages: Keyword.get(opts, :stages_to_run, @order),
      workers: Keyword.get(opts, :workers, 4),
      publish: Keyword.get(opts, :publish, true),
      testbed_pods: Keyword.get(opts, :testbed_pods, 12),
      loop: Keyword.get(opts, :loop, []),
      play: Keyword.get(opts, :play, []),
      testbed: Keyword.get(opts, :testbed, &refresh_testbed/3),
      fns: Map.merge(default_stages(), Keyword.get(opts, :stages, %{})),
      clock: Keyword.get(opts, :clock, fn -> System.monotonic_time(:second) end),
      say: Keyword.get(opts, :say, &IO.puts/1)
    }
  end

  defp default_stages do
    %{
      identify: &stage_loop(IdentifyLoop, &1, &2),
      draft: &stage_loop(DraftLoop, &1, &2),
      build: &stage_loop(BuildLoop, &1, &2),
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
      state = file |> File.read!() |> :erlang.binary_to_term()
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
        turns: 0
      }

      cfg.say.(
        "cycle driver for #{cfg.env}: stages #{Enum.join(cfg.stages, " -> ")}, turn budgets " <>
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
        state = turn(cfg, state, remaining / 3600)
        save_state(cfg, state)
        loop(cfg, state, deadline)
    end
  end

  defp turn(cfg, state, remaining_hours) do
    stage = state.next
    hours = min(cfg.budgets[stage], remaining_hours)
    cfg.say.("\n=== cycle #{state.cycle}: #{stage} stage (#{Float.round(hours * 60, 1)} min)")

    {outcome, state} = guarded(cfg, state, stage, hours)
    cfg.say.(turn_line(state, stage, outcome))
    advance(cfg, state, stage, outcome)
  end

  # Runs the stage; whatever it raises or exits with is recorded and the cycle goes on.
  defp guarded(cfg, state, stage, hours) do
    prepare(cfg, state, stage)
    state = note_play_change(cfg, state, stage)
    opts = stage_opts(cfg, stage, hours)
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

  defp stage_opts(cfg, stage, hours) do
    extra =
      case stage do
        :play -> cfg.play
        :identify -> Keyword.put_new(cfg.loop, :pods, 12)
        _ -> cfg.loop
      end

    extra ++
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
      workers = Map.get(cfg_or_opts, :workers, 2)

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
  The play stage: `Doppelgang.PlayLoop` for `env` for one turn. This is the one function to
  change when the play loop takes an environment (see the moduledoc). `opts` are the stage
  options (`dir`, `hours`, `gens`, `workers`, `publish`, `say`) plus the `play:` options.
  """
  def play_stage(env, opts) do
    {gens, opts} = Keyword.pop(opts, :gens)
    {publish, opts} = Keyword.pop(opts, :publish)
    opts = Keyword.drop(opts, [:champions])
    dir = Keyword.fetch!(opts, :dir)
    done = loop_gen(dir)
    opts = if gens, do: [{:gens, done + gens} | opts], else: opts

    state = PlayLoop.run([{:env, env} | opts])

    if publish and File.exists?(Path.join([dir, "champion", "params.etf"])) do
      target = Doppelgang.Champion.dir(env)
      File.mkdir_p!(target)
      File.cp_r!(Path.join(dir, "champion"), target)
    end

    %{gen: state.gen, champion: state.champion, report: nil}
  end
end
