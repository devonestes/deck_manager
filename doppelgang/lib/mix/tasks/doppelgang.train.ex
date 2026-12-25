defmodule Mix.Tasks.Doppelgang.Train do
  @shortdoc "Self-improving identify, draft, build and play loops for an environment, in cycles (resumable)"

  @moduledoc """
  Trains an environment (a cube or a retail set, no environment-specific code): the identify,
  draft, build and play stages as champion/challenger loops (`Doppelgang.StageLoop`, the play loop),
  in turns (`Doppelgang.TrainCycle`).

      mix doppelgang.train vintage --bootstrap
      mix doppelgang.train on_a_stick --cycle --hours 10
      mix doppelgang.train fdn --stage build --hours 2 --workers 4
      mix doppelgang.train on_a_stick --stage identify --hours 0.5 --workers 2 --pods 8

  `--bootstrap` is how a cube or set without networks gets them: one whole cycle (below), which
  finds its deck types and gives each its own networks for drafting (picks, card values), building
  (deck value, card values) and playing (play value, opening hands), then says what every type has
  (`Doppelgang.DeckSet`, `mix doppelgang.decks <env>`) and fails if one lacks a network. A deck's
  networks begin as copies of the shared ones; `--cycle` goes on improving them from there.

  `--cycle` runs identify (the environment's decks and their strengths), then draft, build, play, then identify again and so on until `--hours` (all
  stages together, default 8) or `--cycles`. `--stage identify|draft|build|play` runs one stage for
  `--hours`. Rerunning resumes: the cycle in `data/train/<env>/cycle.etf`, each stage in its
  folder; `data/train/<env>/summary.txt` has a block a turn.

  Budgets: with `--cycle` a stage's turn budget ramps, `base * growth^(cycle-1)` up to a cap: the
  bases `--identify-hours` (0.125), `--draft-hours` (0.25), `--build-hours` (0.125), `--play-hours`
  (0.5), `--ramp-growth` (1.5), `--ramp-cap` (4, times 0.5/1.0/0.5/2.0 hours); a stage that promoted
  keeps its budget, one with no promotion in 2 turns gets x1.5; the first cycles also play half the
  self-play volume a generation. `--fixed-budgets` instead gives every turn `--identify-hours` (0.5),
  `--draft-hours` (1.0), `--build-hours` (0.5), `--play-hours` (2.0) at full volume (and is what
  `--stage` does);
  `--identify-gens`, `--draft-gens`, `--build-gens`, `--play-gens` generations a turn instead of (or as well as) time.
  Progress: every finished cycle is evaluated against the run's own baseline (the generation-0
  agents, frozen at the start) in at most `--progress-fraction` (0.1) of the cycle's time, per
  stage and per archetype, into `<dir>/progress.md` (`--no-progress` turns it off;
  `mix doppelgang.progress <env>` prints it and can run a skipped evaluation).
  Other options: `--dir` (root, default `data/train/<env>`), `--workers`, `--no-publish`
  (champions go to `priv/` for the table by default), `--testbed-pods` (pods making the play
  stage's decks), `--play-games` (self-play games a play generation), `--play-pairs` (pairs per
  play evaluation batch, cap, confirmation, league and report). For the draft and build loops:
  `--pods`, `--labels`, `--pool`, `--batch`, `--cap`, `--confirm-pairs`, `--league-pairs`,
  `--pop-pairs`, `--report-pairs`, `--tune-every`, `--report-every`, `--epochs`, `--test-promote`.
  """

  use Mix.Task

  @switches [
    cycle: :boolean,
    bootstrap: :boolean,
    stage: :string,
    dir: :string,
    hours: :float,
    cycles: :integer,
    identify_hours: :float,
    draft_hours: :float,
    build_hours: :float,
    play_hours: :float,
    fixed_budgets: :boolean,
    ramp_growth: :float,
    ramp_cap: :float,
    identify_gens: :integer,
    draft_gens: :integer,
    build_gens: :integer,
    play_gens: :integer,
    workers: :integer,
    testbed_pods: :integer,
    publish: :boolean,
    progress: :boolean,
    progress_fraction: :float,
    play_games: :integer,
    play_pairs: :integer,
    pods: :integer,
    labels: :integer,
    pool: :integer,
    batch: :integer,
    cap: :integer,
    confirm_pairs: :integer,
    league_pairs: :integer,
    pop_pairs: :integer,
    report_pairs: :integer,
    tune_every: :integer,
    report_every: :integer,
    epochs: :integer,
    test_promote: :boolean
  ]

  @stages %{"identify" => :identify, "draft" => :draft, "build" => :build, "play" => :play}
  @hours_keys %{
    identify: :identify_hours,
    draft: :draft_hours,
    build: :build_hours,
    play: :play_hours
  }

  @loop_keys [
    :pods,
    :labels,
    :pool,
    :batch,
    :cap,
    :confirm_pairs,
    :league_pairs,
    :pop_pairs,
    :report_pairs,
    :tune_every,
    :report_every,
    :epochs,
    :test_promote
  ]

  alias Doppelgang.{TrainCycle, TrainEnv}

  @impl Mix.Task
  def run(args), do: Doppelgang.Roomy.run(["doppelgang.train" | args], fn -> train(args) end)

  defp train(args) do
    {opts, rest, _} = OptionParser.parse(args, strict: @switches)
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    Doppelgang.MemoryWatchdog.ensure_started()
    {:ok, _} = Application.ensure_all_started(:exla)

    env =
      case rest do
        [name] ->
          Doppelgang.Environment.parse!(name)

        _ ->
          Mix.raise(
            "usage: mix doppelgang.train <environment> --cycle | --stage identify|draft|build|play"
          )
      end

    {bootstrap?, opts} = Keyword.pop(opts, :bootstrap, false)
    opts = if bootstrap?, do: Keyword.merge(opts, cycle: true, cycles: 1), else: opts
    TrainCycle.run(env, cycle_opts(opts))
    if bootstrap?, do: check(env, opts)
  end

  defp check(env, opts) do
    dir = Keyword.get(opts, :dir, Path.join(["data", "train", Atom.to_string(env)]))
    dirs = Map.new([:draft, :build, :play], &{&1, Path.join([dir, "#{&1}", "champion"])})
    %{added: added} = Doppelgang.DeckSet.pairs(env, dirs)

    if added != [] do
      Mix.shell().info("new decks, of colours none was found in: #{Enum.join(added, ", ")}")

      if Keyword.get(opts, :publish, true) do
        for stage <- [:draft, :build],
            do: TrainCycle.publish_decks(dirs[stage], TrainEnv.dir(env, stage))

        TrainCycle.publish_decks(dirs.play, Doppelgang.Champion.dir(env))
      end
    end

    {complete?, text} = Doppelgang.DeckSet.describe(env, dirs)
    Mix.shell().info(text)

    if not complete?,
      do: Mix.raise("some deck types of #{env} lack networks, see above and #{dir}/summary.txt")
  end

  @doc false
  def cycle_opts(opts) do
    {loop, opts} = Keyword.split(opts, @loop_keys)
    {play, opts} = Keyword.split(opts, [:play_games, :play_pairs])
    {stage, opts} = Keyword.pop(opts, :stage)
    {cycle?, opts} = Keyword.pop(opts, :cycle, false)

    base =
      opts
      |> Keyword.put(:loop, loop)
      |> Keyword.put(:play, play_loop_opts(play))

    case {stage, cycle?} do
      {nil, true} ->
        base

      {nil, false} ->
        Mix.raise("give --cycle, or --stage identify|draft|build|play")

      {s, false} when is_map_key(@stages, s) ->
        hours = Keyword.get(opts, :hours, 8.0)
        atom = Map.fetch!(@stages, s)
        key = Map.fetch!(@hours_keys, atom)

        base
        |> Keyword.put(:fixed_budgets, true)
        |> Keyword.put(:stages_to_run, [atom])
        |> Keyword.put(:cycles, 1)
        |> Keyword.put(key, hours)

      _ ->
        Mix.raise("--stage must be identify, draft, build or play, and not together with --cycle")
    end
  end

  defp play_loop_opts(play) do
    pairs = play[:play_pairs]

    List.flatten([
      if(play[:play_games], do: [games: play[:play_games]], else: []),
      if(pairs,
        do: [
          batch: pairs,
          cap: pairs,
          confirm_pairs: pairs,
          league_pairs: pairs,
          pop_pairs: pairs,
          report_pairs: pairs
        ],
        else: []
      )
    ])
  end
end
