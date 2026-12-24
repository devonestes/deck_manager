defmodule Mix.Tasks.Doppelgang.Trophy do
  @shortdoc "Test bed of human-built trophy decks for the agent's play, and exploration generations"

  @moduledoc """
  Measures and improves play on decks known to be good (`Doppelgang.Trophy`), all with
  `nice -n 10` advised (`nice -n 10 mix doppelgang.trophy ...`).

      mix doppelgang.trophy decks
      mix doppelgang.trophy eval --candidate PATH [--reference PATH] --pairs 1000
      mix doppelgang.trophy gap [--model PATH] --pairs 1000
      mix doppelgang.trophy stats [--model PATH] --games 600
      mix doppelgang.trophy generations --gens 4 --games 3000 --pairs 1000

    * `decks`: the trophy and 0-2-win decks of `--set` (default `fdn`), train and eval.
    * `eval`: the candidate value network against the reference (default
      `priv/value_model.etf`) on pairs of eval trophy decks, each pair twice with decks and
      seats swapped: mean points per pair with a 95% interval, crashes and timeouts counted.
    * `gap`: the same agent on both sides (`--model`, default the saved model), trophy decks
      against 0-2-win decks; the trophy decks' score.
    * `stats`: top players' play against the agent's (attack share, instants held up, mana
      spent...), see `Doppelgang.Replay.Stats`; needs `mix doppelgang.replay human fdn`.
    * `generations`: self-play on the train decks with the agent's scores perturbed by
      `--perturb` (default 0.15, see `Doppelgang.Agents.Perturb`), a value network trained
      on the positions (the `mix doppelgang.value --model mlp` way, epoch chosen on whole
      games held out), played against the best so far, kept if the lower end of the 95%
      interval is above 50% (when the point estimate is above 50% but the interval isn't, as
      many more pairs are played and pooled); the next generation plays with the best. A
      control generation with random casts, passes and attacks at `--random` (default 0.15)
      uses the same decks and budget. Then the skill gap and the play statistics of the
      reference and the best. Written to `--dir` (default `data/trophy`) as `summary.txt`.
      `--skip-control` leaves the control out. A run that stopped is continued with
      `--resume G --best PATH --replay P1,P2,...`: generations 1 to G-1 are done, `PATH` is
      the best net after them and `Pk` the net generation k's positions were played with
      (`default` for the saved one); their positions are played again (the same games) to
      pool with the new generations'.

  `--workers` (default 6) games at once.
  """

  use Mix.Task

  alias Doppelgang.{Trophy, Value}
  alias Doppelgang.Replay.Stats

  @switches [
    set: :string,
    candidate: :string,
    reference: :string,
    model: :string,
    pairs: :integer,
    games: :integer,
    gens: :integer,
    perturb: :float,
    random: :float,
    workers: :integer,
    dir: :string,
    seed: :integer,
    skip_control: :boolean,
    resume: :integer,
    best: :string,
    replay: :string,
    epochs: :integer,
    plan: :boolean,
    plan_casts: :boolean,
    plan_decay: :float,
    plan_hold: :boolean,
    plan_mulligan: :boolean,
    keep_use: :float,
    keep_cast: :integer
  ]

  @default "priv/value_model.etf"

  @impl Mix.Task
  def run(args) do
    {opts, [step], _} = OptionParser.parse(args, strict: @switches)
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    Doppelgang.MemoryWatchdog.ensure_started()
    {:ok, _} = Application.ensure_all_started(:exla)
    decks = Trophy.decks(Keyword.get(opts, :set, "fdn"))

    common = [
      workers: Keyword.get(opts, :workers, Doppelgang.Workers.default()),
      seed: Keyword.get(opts, :seed, 1)
    ]

    case step do
      "decks" -> decks(decks)
      "eval" -> eval(decks, opts, common)
      "gap" -> gap(decks, opts, common)
      "stats" -> stats(decks, opts, common)
      "generations" -> generations(decks, opts, common)
    end
  end

  defp decks(d) do
    for kind <- [:trophy, :low],
        part <- [:train, :eval],
        do: info("#{kind} #{part}: #{length(d[kind][part])} decks")
  end

  defp eval(decks, opts, common) do
    ref = Value.load(opts[:reference] || @default)
    cand = if opts[:candidate], do: Value.load(opts[:candidate]), else: ref
    pairs = Keyword.get(opts, :pairs, 1000)
    candidate = [consider_model: cand] ++ plan_opts(opts)

    info(Trophy.describe(Trophy.mirror(decks, candidate, [consider_model: ref], pairs, common)))
  end

  # The hand planner's agent options from the command line (agent options `plan:` ...).
  defp plan_opts(opts) do
    for(
      {flag, key} <- [
        plan: :plan,
        plan_casts: :plan_casts,
        plan_decay: :plan_decay,
        plan_hold: :plan_hold,
        plan_mulligan: :plan_mulligan,
        keep_use: :plan_keep_use,
        keep_cast: :plan_keep_cast
      ],
      Keyword.has_key?(opts, flag),
      do: {key, opts[flag]}
    )
  end

  defp gap(decks, opts, common) do
    model = Value.load(opts[:model] || @default)

    info(
      Trophy.describe(
        Trophy.gap(decks, [consider_model: model], Keyword.get(opts, :pairs, 1000), common)
      )
    )
  end

  defp stats(decks, opts, common) do
    model = Value.load(opts[:model] || @default)
    human = "data/replay/fdn/human_stats.etf" |> File.read!() |> :erlang.binary_to_term()

    engine =
      Trophy.trace_stats(
        decks,
        [consider_model: model] ++ plan_opts(opts),
        Keyword.get(opts, :games, 600),
        common
      )

    info(stats_text([{"human", human}, {"engine", engine}]))
  end

  # Metrics side by side, and the engine tables' mean relative distance from the first.
  @shown [
    :attack_all,
    :attack_any,
    :holds_up,
    :instant_share_theirs,
    :castable_held,
    :stranded_held,
    :block_any
  ]

  defp stats_text([{_, human} | engines] = tables) do
    shown = @shown ++ for(k <- [4, 5, 6, 7], do: {:mana_use, k})

    head =
      "metric            " <>
        Enum.map_join(tables, "", fn {n, _} -> String.pad_leading(n, 10) end)

    rows =
      for m <- shown do
        cells =
          for {_, t} <- tables do
            v = Stats.rate(get_in(t, [:all, m]))
            String.pad_leading(if(v, do: Float.to_string(Float.round(v, 3)), else: "-"), 10)
          end

        String.pad_trailing(inspect(m), 18) <> Enum.join(cells)
      end

    dist =
      for {name, t} <- engines do
        d = for {_, _, _, rel, _} <- Stats.compare(human, t), do: abs(rel)

        "#{name}: mean relative difference from human #{Float.round(Enum.sum(d) / max(length(d), 1), 3)} over #{length(d)} metrics"
      end

    Enum.join([head | rows] ++ dist, "\n")
  end

  ## Generations

  defp generations(decks, opts, common) do
    dir = Keyword.get(opts, :dir, "data/trophy")
    File.mkdir_p!(dir)
    log = Path.join(dir, "summary.txt")
    if not Keyword.has_key?(opts, :resume), do: File.write!(log, "")
    say = fn text -> info(text) && File.write!(log, text <> "\n", [:append]) end
    gens = Keyword.get(opts, :gens, 4)
    games = Keyword.get(opts, :games, 3000)
    pairs = Keyword.get(opts, :pairs, 1000)
    perturb = Keyword.get(opts, :perturb, 0.15)
    random = Keyword.get(opts, :random, 0.15)
    epochs = Keyword.get(opts, :epochs, 40)
    seed = Keyword.get(opts, :seed, 1)

    base = Value.load(@default)

    ctx = %{
      decks: decks,
      common: common,
      pairs: pairs,
      games: games,
      epochs: epochs,
      say: say,
      dir: dir
    }

    say.(
      "trophy decks train/eval #{length(decks.trophy.train)}/#{length(decks.trophy.eval)}, " <>
        "0-2-win decks #{length(decks.low.train)}/#{length(decks.low.eval)}; " <>
        "#{games} self-play games and #{pairs} pairs per generation; perturb #{perturb}, random #{random}"
    )

    ref_gap = Trophy.gap(decks, [consider_model: base], pairs, common)

    say.(
      "reference gap (trophy decks vs 0-2-win decks, same agent): " <> Trophy.describe(ref_gap)
    )

    # Generation 1 (perturbed) and the control (random) both play with the reference.
    resume = Keyword.get(opts, :resume)
    seed_of = fn g -> if g == 1, do: seed, else: seed + g end

    {best, pool, kept} =
      if resume do
        policies =
          opts |> Keyword.fetch!(:replay) |> String.split(",") |> Enum.map(&policy(&1, base))

        say.(
          "\n== resumed at generation #{resume}: positions of generations 1 to #{resume - 1} played again"
        )

        pool =
          for {model, k} <- Enum.with_index(policies, 1) do
            agent = [perturb: perturb, consider_model: model]
            Trophy.selfplay(decks, agent, games, Keyword.merge(common, seed: seed_of.(k)))
          end

        {Value.load(Keyword.fetch!(opts, :best)), Enum.reverse(pool), [{:before, resume}]}
      else
        {best, kept1, pool} =
          generation(ctx, 1, base, base, [perturb: perturb, consider_model: base], 0.0, [], seed)

        if not Keyword.get(opts, :skip_control, false) do
          say.(
            "\n== control: random exploration #{random}, same decks and budget, from the reference"
          )

          generation(ctx, :control, base, base, [consider_model: base], random, [], seed)
        end

        {best, pool, [{1, kept1}]}
      end

    {best, _pool, log_kept} =
      Enum.reduce((resume || 2)..gens//1, {best, pool, kept}, fn g, {best, pool, kept} ->
        {new, k, pool} =
          generation(
            ctx,
            g,
            best,
            base,
            [perturb: perturb, consider_model: best],
            0.0,
            pool,
            seed_of.(g)
          )

        {new, pool, [{g, k} | kept]}
      end)

    final = Path.join("priv", "value_model_trophy.etf")
    Value.save(best, final)
    say.("\nkept generations: #{inspect(Enum.reverse(log_kept))}; best net saved to #{final}")

    say.(
      "skill gap, final: " <>
        Trophy.describe(Trophy.gap(decks, [consider_model: best], pairs, common))
    )

    human = "data/replay/fdn/human_stats.etf" |> File.read!() |> :erlang.binary_to_term()
    n = Keyword.get(opts, :games, 600) |> min(800) |> max(400)
    ref_stats = Trophy.trace_stats(decks, [consider_model: base], n, common)
    fin_stats = Trophy.trace_stats(decks, [consider_model: best], n, common)

    say.(
      "\nplay statistics (#{n} games each)\n" <>
        stats_text([{"human", human}, {"reference", ref_stats}, {"final", fin_stats}])
    )
  end

  defp policy("default", base), do: base
  defp policy(path, _base), do: Value.load(path)

  # One generation: positions from `player` (agent options) playing itself, a network trained
  # on them and the earlier generations' `pool`, then played against `best`. Returns the
  # best net after it, whether the candidate was kept, and the pool of positions.
  defp generation(ctx, g, best, base, agent, random, pool, seed) do
    %{say: say, decks: decks, common: common, games: games, pairs: pairs} = ctx
    say.("\n== generation #{g}")

    {micros, data} =
      :timer.tc(fn ->
        Trophy.selfplay(decks, agent, games, Keyword.merge(common, seed: seed, random: random))
      end)

    say.(
      "#{games} self-play games in #{round(micros / 1_000_000)} s: " <>
        "#{data.train.n} train, #{data.held.n} epoch-choice, #{data.test.n} test positions"
    )

    pool = [data | pool]
    join = fn key -> Value.join(for d <- pool, do: d[key]) end
    {train, held, test} = {join.(:train), join.(:held), join.(:test)}

    cand =
      Value.train(train,
        model: :mlp,
        validation: held,
        hidden: 16,
        epochs: ctx.epochs,
        decay: 0.001,
        seed: seed
      )

    el = fn m -> Value.evaluate(m, test) end

    say.(
      "held-out games (pooled): log loss candidate #{r(el.(cand).log_loss)}, current best #{r(el.(best).log_loss)}, " <>
        "reference #{r(el.(base).log_loss)}; picks the winner #{round(100 * el.(cand).accuracy)}% / #{round(100 * el.(best).accuracy)}%"
    )

    Value.save(cand, Path.join(ctx.dir, "gen_#{g}.etf"))
    cand_opts = [consider_model: cand]
    ref_opts = [consider_model: best]

    first =
      Trophy.mirror(decks, cand_opts, ref_opts, pairs, Keyword.put(common, :seed, 1000 + seed))

    say.("mirror vs best: " <> Trophy.describe(first))

    result =
      if first.mean > 0.5 and first.low <= 0.5 do
        more =
          Trophy.mirror(
            decks,
            cand_opts,
            ref_opts,
            pairs,
            Keyword.put(common, :seed, 2000 + seed)
          )

        say.("  second batch: " <> Trophy.describe(more))
        pooled = pooled(first, more)
        say.("  pooled: " <> Trophy.describe(pooled))
        pooled
      else
        first
      end

    keep? = result.low > 0.5
    say.("generation #{g}: #{if keep?, do: "KEPT", else: "not kept"}")
    {if(keep?, do: cand, else: best), keep?, pool}
  end

  # Two batches' results as one (equal pair counts): mean of means, interval from both.
  defp pooled(a, b) do
    ha = (a.high - a.low) / 2
    hb = (b.high - b.low) / 2
    mean = (a.mean + b.mean) / 2
    half = :math.sqrt(ha * ha + hb * hb) / 2

    %{
      mean: mean,
      low: mean - half,
      high: mean + half,
      pairs: a.pairs + b.pairs,
      tally: Map.merge(a.tally, b.tally, fn _, x, y -> x + y end)
    }
  end

  defp info(text), do: Mix.shell().info(text)
  defp r(x), do: Float.round(x, 4)
end
