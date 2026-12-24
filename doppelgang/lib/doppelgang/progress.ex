defmodule Doppelgang.Progress do
  @moduledoc """
  Measures what a training run (`Doppelgang.TrainCycle`) has gained since its start, for any
  environment: at every level the loops work at, against a fixed starting point.

  ## Files, in `<dir>/progress/`

    * `baseline/<stage>/`: the generation-0 agent of every stage (a copy of the stage loop's
      `champions/0`; today's bot where a stage has none), frozen once and never overwritten on
      a resume (`baseline/meta.etf` says which stages are frozen and from what).
    * `snap/<cycle>/<stage>/`: the champions at the end of each cycle, so a skipped or
      interrupted evaluation can be run later (`mix doppelgang.progress`).
    * `cycle_<N>.etf`: the raw numbers of cycle `N`'s evaluation (cycle 0 is the baseline's).
    * `registry.etf`: the stable archetype identities (`Doppelgang.Progress.Identity`).
    * `decks.etf`: the fixed deck set drafted and built once by the baseline pipeline, which the
      play mirror uses every cycle.
    * `<dir>/progress.md`: the tables (`Doppelgang.Progress.Report`).

  ## What is measured, every cycle, on a fixed evaluation set

    1. *Overall*: the current pipeline (identify, draft, build and play champions) against the
       baseline pipeline in shared pods, half the seats each, seats swapped across pods.
    2. *Per stage*: the current champion of one stage with the baseline's other stages against
       the all-baseline pipeline (draft, build, play); for identify, whose set only matters
       through the drafts and builds that lean by it, the current pipeline against itself with
       the baseline's set. Also the current pipeline against itself with one stage's champion
       from the previous cycle (skipped for a stage that did not change).
    3. *Per archetype, play*: the current play agent against the baseline's piloting the same
       fixed decks (mirror, in both seats), grouped by archetype and by colour pair.
    4. *Per archetype, draft*: the draft-only pods' decks grouped by archetype and by colour
       pair (win% against the baseline's decks, and the share of seats ending there), against
       the baseline's own numbers.

  Archetypes are re-identified every cycle and can split or merge, so each cycle's are matched
  to stable identities by core card overlap; the colour pair is the label that never changes.

  ## Time

  The evaluation takes at most `fraction` (default 10%) of the time the cycle took, and never
  past the run's deadline; it is shared between the comparisons, each running pods of its fixed
  seeds until its slice is used up. With no time left it is skipped and noted.
  """

  alias Doppelgang.{CrashLog, TrainEnv}
  alias Doppelgang.Progress.{Eval, Identity, Pipeline, Report}

  @shares [
    overall: 0.22,
    draft: 0.14,
    play: 0.12,
    build: 0.08,
    identify: 0.05,
    prev_identify: 0.04,
    prev_draft: 0.04,
    prev_build: 0.04,
    prev_play: 0.04,
    mirror: 0.23,
    deck_draft: 0.08,
    deck_mirror: 0.08,
    deck_field: 0.08
  ]
  @min_slice 1

  ## Paths

  @doc "The folder of the progress files for a run in `dir`."
  def folder(dir), do: Path.join(dir, "progress")

  defp baseline_dir(dir, stage \\ nil),
    do: Path.join([folder(dir), "baseline"] ++ if(stage, do: [Atom.to_string(stage)], else: []))

  defp snap_dir(dir, cycle, stage),
    do: Path.join([folder(dir), "snap", "#{cycle}", Atom.to_string(stage)])

  defp cycle_file(dir, cycle), do: Path.join(folder(dir), "cycle_#{cycle}.etf")

  ## Baseline

  @doc """
  Freezes the baseline: each stage not yet frozen is copied from its loop's `champions/0` (the
  generation-0 agent). A stage whose loop has run without leaving one, or any stage when
  `final?`, is frozen as today's bot (nothing to copy). A frozen stage is never touched again.
  Returns the frozen map `%{stage => :gen0 | :default}`.
  """
  def freeze(dir, final? \\ false) do
    File.mkdir_p!(baseline_dir(dir))
    meta_file = Path.join(baseline_dir(dir), "meta.etf")
    meta = read(meta_file) || %{frozen: %{}}

    frozen =
      Enum.reduce(Pipeline.stages(), meta.frozen, fn stage, acc ->
        source = Path.join([dir, Atom.to_string(stage), "champions", "0"])
        ran? = File.exists?(Path.join([dir, Atom.to_string(stage), "state.etf"]))

        cond do
          Map.has_key?(acc, stage) ->
            acc

          Pipeline.dir_for(stage, source) ->
            File.cp_r!(source, baseline_dir(dir, stage))
            Map.put(acc, stage, :gen0)

          ran? or final? ->
            Map.put(acc, stage, :default)

          true ->
            acc
        end
      end)

    File.write!(meta_file, :erlang.term_to_binary(%{meta | frozen: frozen}))
    frozen
  end

  @doc "Whether the baseline has all four stages frozen."
  def frozen?(dir) do
    case read(Path.join(baseline_dir(dir), "meta.etf")) do
      %{frozen: f} -> map_size(f) == length(Pipeline.stages())
      _ -> false
    end
  end

  defp baseline_dirs(dir), do: Map.new(Pipeline.stages(), &{&1, baseline_dir(dir, &1)})

  ## Snapshots

  @doc "Copies the stages' current champions (`<dir>/<stage>/champion`) as cycle `cycle`'s snapshot."
  def snapshot(dir, cycle, champions \\ %{}) do
    for stage <- Pipeline.stages() do
      source = Path.join([dir, Atom.to_string(stage), "champion"])
      target = snap_dir(dir, cycle, stage)
      File.rm_rf!(target)
      File.mkdir_p!(Path.dirname(target))
      if Pipeline.dir_for(stage, source), do: File.cp_r!(source, target)
    end

    File.write!(
      Path.join([folder(dir), "snap", "#{cycle}", "meta.etf"]),
      :erlang.term_to_binary(%{champions: champions})
    )

    :ok
  end

  defp snapshot_dirs(dir, cycle), do: Map.new(Pipeline.stages(), &{&1, snap_dir(dir, cycle, &1)})

  defp snapshot_champions(dir, cycle) do
    case read(Path.join([folder(dir), "snap", "#{cycle}", "meta.etf"])) do
      %{champions: c} -> c
      _ -> %{}
    end
  end

  ## The end of a cycle

  @doc """
  Called when cycle `cycle` is done: freezes the baseline if it is not, snapshots the
  champions, evaluates (cycle 0, the baseline, first when it has not been evaluated) within the
  time allowed and writes `progress.md`. Never raises.

  Options: `workers`, `say`, `clock` (seconds), `deadline` (on `clock`), `snapshot` (default true; false evaluates the stored one), `cycle_secs` (what the
  cycle took), `fraction` (of that for the evaluation, default 0.1), `budget_s` (instead), and
  `eval:` options (`max_pods`, `mirror_rounds`, `deck_pods`).
  """
  def after_cycle(env, dir, cycle, champions, opts) do
    say = Keyword.get(opts, :say, &IO.puts/1)

    try do
      File.mkdir_p!(folder(dir))
      freeze(dir, true)
      if Keyword.get(opts, :snapshot, true), do: snapshot(dir, cycle, champions)
      clock = Keyword.get(opts, :clock, fn -> System.monotonic_time(:second) end)
      start = clock.()

      total =
        Keyword.get_lazy(opts, :budget_s, fn ->
          round(Keyword.get(opts, :fraction, 0.1) * Keyword.get(opts, :cycle_secs, 0))
        end)

      until = min(start + total, Keyword.get(opts, :deadline, start + total))
      baseline? = not File.exists?(cycle_file(dir, 0))
      base_until = if baseline?, do: start + round((until - start) * 0.25), else: start

      if baseline?,
        do:
          evaluate(
            env,
            dir,
            0,
            Keyword.merge(opts, clock: clock, until: base_until, budget_s: base_until - start)
          )

      evaluate(
        env,
        dir,
        cycle,
        Keyword.merge(opts, clock: clock, until: until, budget_s: until - clock.())
      )

      render(env, dir)
      say.("progress: cycle #{cycle} evaluated, #{Path.join(dir, "progress.md")} written")
      :ok
    rescue
      e ->
        CrashLog.record(:crash, e, __STACKTRACE__, %{stage: :progress, env: env, cycle: cycle})

        say.(
          "progress: cycle #{cycle} evaluation failed (#{Exception.message(e)}); recorded in crashes/"
        )

        :failed
    catch
      kind, reason ->
        CrashLog.record(:crash, nil, [], %{
          stage: :progress,
          env: env,
          cycle: cycle,
          caught: {kind, reason}
        })

        say.("progress: cycle #{cycle} evaluation failed (#{kind}); recorded in crashes/")
        :failed
    end
  end

  ## Evaluation

  @doc """
  Evaluates cycle `cycle` (0 is the baseline) of the run in `dir` and saves
  `progress/cycle_<N>.etf`. Options: `workers`, `clock`, `until` (on `clock`), `budget_s` (for the
  record), `eval:` (`max_pods`, `mirror_rounds`, `deck_pods`). With no time (`until` within
  a second) it writes a note instead and returns `:skipped`.
  """
  def evaluate(env, dir, cycle, opts) do
    clock = Keyword.get(opts, :clock, fn -> System.monotonic_time(:second) end)
    until = Keyword.fetch!(opts, :until)
    workers = Keyword.get(opts, :workers, Doppelgang.Workers.default())
    eval_opts = Keyword.get(opts, :eval, [])
    started = clock.()
    File.mkdir_p!(folder(dir))

    ctx = %{TrainEnv.new(env) | archetypes: nil}
    base = Pipeline.load(ctx, baseline_dirs(dir))
    cur = if cycle == 0, do: base, else: Pipeline.load(ctx, snapshot_dirs(dir, cycle))
    {labels, events, archetypes} = identity(dir, ctx, cycle, cur.model)

    deck_label = deck_label_fn(cur)

    classify = fn names ->
      %{
        label: Identity.classify(cur.model, labels, names),
        pair: Identity.colour_pair(names),
        deck: deck_label.(names)
      }
    end

    common = [
      workers: workers,
      clock: clock,
      classify: classify,
      max_pods: Keyword.get(eval_opts, :max_pods, 150)
    ]

    champions = if cycle == 0, do: %{}, else: snapshot_champions(dir, cycle)

    data = %{
      cycle: cycle,
      env: env,
      at: DateTime.utc_now() |> DateTime.to_iso8601(),
      champions: champions,
      budget_s: Keyword.get(opts, :budget_s, until - started),
      archetypes: archetypes,
      events: events,
      comparisons: %{},
      mirror: [],
      deck_mirror: [],
      deck_field: [],
      decks: deck_summary(dirs_for(dir, cycle)),
      router: Doppelgang.RouterWatch.history(dir),
      unchanged: [],
      notes: [],
      spent_s: 0
    }

    data =
      if until - started < @min_slice do
        %{
          data
          | notes: [
              "skipped: no evaluation time left (run `mix doppelgang.progress #{env} --eval #{cycle}`)"
            ]
        }
      else
        run_plan(ctx, dir, cycle, base, cur, data, common, until, eval_opts)
      end

    data = %{data | spent_s: clock.() - started}
    File.write!(cycle_file(dir, cycle), :erlang.term_to_binary(data, [:compressed]))
    if data.comparisons == %{} and data.mirror == [], do: :skipped, else: :ok
  end

  defp run_plan(ctx, dir, cycle, base, cur, data, common, until, eval_opts) do
    clock = Keyword.fetch!(common, :clock)
    rb = Pipeline.ready(ctx, base)
    rc = Pipeline.ready(ctx, cur)
    prev = if cycle >= 1, do: previous_pipeline(ctx, dir, cycle, base)
    stage_up = fn stage -> Pipeline.with_stage(base, stage, cur) end

    ablated = fn stage ->
      Pipeline.with_stage(cur, stage, prev || base)
    end

    changed = fn stage ->
      prev != nil and cur.source[stage] != nil and not same_stage?(dir, cycle, stage)
    end

    plan =
      if cycle == 0 do
        [{:baseline, 0.0, fn opts -> pods(ctx, rb, rb, opts) end}]
      else
        [
          {:overall, @shares[:overall], fn opts -> pods(ctx, rc, rb, opts) end},
          {:draft, @shares[:draft],
           fn opts -> pods(ctx, Pipeline.ready(ctx, stage_up.(:draft)), rb, opts) end},
          {:play, @shares[:play],
           fn opts -> pods(ctx, Pipeline.ready(ctx, stage_up.(:play)), rb, opts) end},
          {:build, @shares[:build],
           fn opts -> pods(ctx, Pipeline.ready(ctx, stage_up.(:build)), rb, opts) end},
          {:identify, @shares[:identify],
           fn opts ->
             pods(ctx, rc, Pipeline.ready(ctx, Pipeline.with_stage(cur, :identify, base)), opts)
           end}
        ] ++
          for stage <- Pipeline.stages(), changed.(stage) do
            {{:prev, stage}, @shares[:"prev_#{stage}"],
             fn opts -> pods(ctx, rc, Pipeline.ready(ctx, ablated.(stage)), opts) end}
          end
      end

    unchanged = if cycle >= 1, do: Enum.reject(Pipeline.stages(), changed), else: []
    deck_file = Path.join(folder(dir), "decks.etf")
    decks = fixed_decks(ctx, rb, deck_file, common, eval_opts)

    mirror_step =
      if cycle >= 1 and decks != [],
        do: [
          {:mirror, @shares[:mirror],
           fn opts ->
             {:mirror,
              Eval.mirror(
                ctx,
                decks,
                cur.play,
                base.play,
                opts ++ [rounds: Keyword.get(eval_opts, :mirror_rounds, 4)]
              )}
           end}
        ],
        else: []

    deck_steps =
      if cycle >= 1 and Pipeline.deck_nets?(cur) do
        alone = Pipeline.shared(cur)

        [
          {:deck_draft, @shares[:deck_draft],
           fn opts ->
             pods(ctx, rc, Pipeline.ready(ctx, alone), opts)
           end}
        ] ++
          if decks != [],
            do: [
              {:deck_mirror, @shares[:deck_mirror],
               fn opts ->
                 {:deck_mirror,
                  Eval.mirror(
                    ctx,
                    decks,
                    cur.play,
                    alone.play,
                    opts ++ [rounds: Keyword.get(eval_opts, :mirror_rounds, 4)]
                  )}
               end},
              {:deck_field, @shares[:deck_field],
               fn opts ->
                 {:deck_field,
                  Eval.field(
                    ctx,
                    decks,
                    cur.play,
                    alone.play,
                    opts ++ [rounds: Keyword.get(eval_opts, :mirror_rounds, 4)]
                  )}
               end}
            ],
            else: []
      else
        []
      end

    steps = plan ++ mirror_step ++ deck_steps
    # The baseline cycle has one comparison and all the time.
    weights =
      if cycle == 0, do: [{:baseline, 1.0}], else: Enum.map(steps, fn {k, s, _} -> {k, s} end)

    {data, _} =
      Enum.reduce(steps, {%{data | unchanged: unchanged}, weights}, fn {kind, _share, fun},
                                                                       {data, weights} ->
        now = clock.()
        left = until - now
        remaining = weights |> Enum.map(&elem(&1, 1)) |> Enum.sum()
        {^kind, share} = List.keyfind(weights, kind, 0)
        rest = List.keydelete(weights, kind, 0)

        if left < @min_slice do
          {%{data | notes: data.notes ++ ["no time for #{inspect(kind)}"]}, rest}
        else
          slice = max(round(left * share / max(remaining, 1.0e-9)), 1)
          opts = Keyword.put(common, :until, now + slice)

          case fun.(opts) do
            {:mirror, rows} ->
              {%{data | mirror: rows}, rest}

            {:deck_mirror, rows} ->
              {%{data | deck_mirror: rows}, rest}

            {:deck_field, rows} ->
              {%{data | deck_field: rows}, rest}

            pods ->
              comp = %{pods: pods, seconds: clock.() - now}
              {%{data | comparisons: Map.put(data.comparisons, kind, comp)}, rest}
          end
        end
      end)

    data
  end

  defp pods(ctx, a, b, opts), do: Eval.compare(ctx, a, b, opts)

  # A deck's per-deck net label (`Doppelgang.DeckNets`) under the pipeline's play or draft nets, or nil.
  defp deck_label_fn(pipeline) do
    nets = pipeline |> Pipeline.deck_nets() |> Map.values() |> Enum.reject(&is_nil/1)

    fn names ->
      Enum.find_value(nets, fn handle ->
        with {id, _share} <- Doppelgang.DeckNets.route(handle, names),
             do: Doppelgang.DeckNets.get(handle).labels[id]
      end)
    end
  end

  defp dirs_for(dir, 0), do: %{play: nil, draft: nil, build: nil, _dir: dir}

  defp dirs_for(dir, cycle),
    do: %{
      play: snap_dir(dir, cycle, :play),
      draft: snap_dir(dir, cycle, :draft),
      build: snap_dir(dir, cycle, :build)
    }

  # What the per-deck nets of the cycle's snapshot are: `%{play: [...], draft: [...], build: [...]}`.
  defp deck_summary(%{play: play, draft: draft, build: build}) do
    %{
      play: if(play, do: Doppelgang.DeckNets.summary(play), else: []),
      draft: if(draft, do: Doppelgang.DeckNets.summary(draft), else: []),
      build: if(build, do: Doppelgang.DeckNets.summary(build), else: [])
    }
  end

  # The pipeline of the previous cycle's snapshot (the baseline for cycle 1).
  defp previous_pipeline(ctx, dir, cycle, base) do
    if cycle <= 1 do
      base
    else
      case File.dir?(Path.join([folder(dir), "snap", "#{cycle - 1}"])) do
        true -> Pipeline.load(ctx, snapshot_dirs(dir, cycle - 1))
        false -> base
      end
    end
  end

  # Whether a stage's champion is the one of the previous cycle (cycle 1: the generation 0).
  defp same_stage?(dir, cycle, stage) do
    now = snapshot_champions(dir, cycle)[stage]
    before = if cycle <= 1, do: 0, else: snapshot_champions(dir, cycle - 1)[stage]
    now != nil and before != nil and now == before
  end

  defp fixed_decks(ctx, base, file, common, eval_opts) do
    case read(file) do
      nil ->
        decks =
          Eval.fixed_decks(ctx, base,
            workers: common[:workers],
            pods: Keyword.get(eval_opts, :deck_pods, 16)
          )

        File.write!(file, :erlang.term_to_binary(decks))
        decks

      decks ->
        decks
    end
  end

  ## Identity

  defp identity(dir, ctx, cycle, model) do
    cached = read(cycle_file(dir, cycle))

    cond do
      model == nil ->
        {%{}, [], []}

      cached != nil and Map.get(cached, :archetypes, []) != [] ->
        labels = cached.archetypes |> Enum.with_index() |> Map.new(fn {a, i} -> {i, a.label} end)
        {labels, cached.events, cached.archetypes}

      true ->
        reg_file = Path.join(folder(dir), "registry.etf")
        registry = read(reg_file) || Identity.new()
        cores = Identity.core_cards(model, Enum.map(ctx.cards, & &1.name))
        {registry2, labels, events} = Identity.match(registry, cores, cycle)

        if registry.last_cycle == nil or registry.last_cycle < cycle,
          do: File.write!(reg_file, :erlang.term_to_binary(registry2))

        archetypes =
          for {a, i} <- Enum.with_index(model.archetypes) do
            %{
              label: labels[i],
              name: Map.get(a, :name),
              pair: Map.get(a, :pair),
              uid: Map.get(a, :uid),
              strength: Map.get(a, :strength)
            }
          end

        {labels, events, archetypes}
    end
  end

  ## Report

  @doc "The loaded cycle maps of the run in `dir`, in order."
  def cycles(dir) do
    case File.ls(folder(dir)) do
      {:ok, files} ->
        for "cycle_" <> rest <- files, {n, ".etf"} <- [Integer.parse(rest)] do
          read(cycle_file(dir, n))
        end
        |> Enum.reject(&is_nil/1)
        |> Enum.sort_by(& &1.cycle)

      _ ->
        []
    end
  end

  @doc "Writes `<dir>/progress.md` from the cycle files and returns its text."
  def render(env, dir) do
    text = env |> Report.markdown(Report.build(cycles(dir)))
    File.write!(Path.join(dir, "progress.md"), text)
    text
  end

  defp read(file) do
    if File.exists?(file), do: file |> File.read!() |> :erlang.binary_to_term()
  end
end
