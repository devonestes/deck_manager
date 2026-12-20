defmodule Doppelgang.StageLoop do
  @moduledoc """
  The champion/challenger loop of the play loop (`Doppelgang.PlayLoop`), for one stage of the
  draft-build-play pipeline in any environment. A stage module (`Doppelgang.DraftLoop`,
  `Doppelgang.BuildLoop`) says what a champion is, how it is played against another, what
  self-play data it makes and what is trained from it; this module keeps what is the same:

    1. self-play data with the champion and rivals from the league (`generate/5`);
    2. challengers retrained from the data of the last `pool` generations (a small student
       network trained from a slower teacher's labels, and the shared value network);
    3. every `tune_every` generations a population round: six variants of the stage's options;
       the bottom third copies a top-third variant with one live option changed by 15%; the best
       variant above the champion is a challenger;
    4. each challenger plays the champion on held-out seeds (`versus/6`), in batches of `batch`
       pairs until its 95% interval excludes 50% (interim looks use 99%) or `cap` pairs. It is
       promoted only if it also wins on fresh seeds (`confirm_pairs`) and is not significantly
       below 50% against any league member sampled: today's bot (generation 0), the best earlier
       champion, a rotating one and the outside rivals the table already has.

  Everything lives in `dir`: `summary.txt` (appended after every step), `state.etf`,
  `champion/`, `champions/<n>/` (every promoted one, kept as league members), `pool/`.
  Rerunning with the same `dir` resumes. Training seeds are below `1_000_000`; evaluation seeds
  above, rotating with the generation, so evaluation pods are never self-play pods.

  Stage callbacks: `name/0`, `knobs/1` (`[{key, :float | :int, start, lo, hi}]` for the options
  live in a champion), `params/1`, `with_params/2`, `initial/2`, `externals/1`, `generate/5`,
  `train/5`, `versus/6`, `proxy/6`, `save/2`, `load/2`, `describe/1`.
  """

  alias Doppelgang.{CrashLog, Trophy}

  @population 6

  @doc "Runs generations until `hours` have passed or `gens` are done."
  def run(stage, opts) do
    cfg = config(stage, opts)
    File.mkdir_p!(cfg.dir)
    echo = cfg.say
    file = Path.join(cfg.dir, "summary.txt")

    cfg = %{
      cfg
      | say: fn text ->
          echo.(text)
          File.write!(file, text <> "\n", [:append])
        end
    }

    File.mkdir_p!(Path.join(cfg.dir, "pool"))
    Application.put_env(:doppelgang, :crash_dir, Path.join(cfg.dir, "crashes"))
    ctx = Doppelgang.TrainEnv.new(cfg.env, champions: cfg.champions)
    state = load_state(stage, ctx, cfg)
    deadline = System.monotonic_time(:second) + round(cfg.hours * 3600)
    loop(stage, ctx, cfg, state, deadline)
  end

  defp config(stage, opts) do
    %{
      env: Keyword.fetch!(opts, :env),
      stage: stage.name(),
      dir: Keyword.fetch!(opts, :dir),
      hours: Keyword.get(opts, :hours, 8.0),
      gens: Keyword.get(opts, :gens, 1000),
      pods: Keyword.get(opts, :pods, 24),
      labels: Keyword.get(opts, :labels, 4),
      pool: Keyword.get(opts, :pool, 3),
      batch: Keyword.get(opts, :batch, 25),
      cap: Keyword.get(opts, :cap, 100),
      confirm_pairs: Keyword.get(opts, :confirm_pairs, 50),
      league_pairs: Keyword.get(opts, :league_pairs, 25),
      league_max: Keyword.get(opts, :league_max, 3),
      pop_pairs: Keyword.get(opts, :pop_pairs, 20),
      report_pairs: Keyword.get(opts, :report_pairs, 25),
      tune_every: Keyword.get(opts, :tune_every, 2),
      report_every: Keyword.get(opts, :report_every, 3),
      epochs: Keyword.get(opts, :epochs, 8),
      workers: Keyword.get(opts, :workers, 4),
      champions: Keyword.get(opts, :champions, %{}),
      publish: Keyword.get(opts, :publish, true),
      test_promote: Keyword.get(opts, :test_promote, false),
      say: Keyword.get(opts, :say, &IO.puts/1)
    }
  end

  defp path(cfg, parts), do: Path.join([cfg.dir | parts])
  defp say(cfg, text), do: cfg.say.(text)

  ## State

  defp load_state(stage, ctx, cfg) do
    file = path(cfg, ["state.etf"])

    if File.exists?(file) do
      state = file |> File.read!() |> :erlang.binary_to_term()
      say(cfg, "\n== resumed after generation #{state.gen}")
      state
    else
      champion = stage.initial(ctx, cfg)
      state = %{gen: 0, champion: 0, history: [], pop: nil, report: nil}
      stage.save(champion, path(cfg, ["champion"]))
      stage.save(champion, path(cfg, ["champions", "0"]))

      say(
        cfg,
        "#{cfg.stage} loop in #{cfg.env}: #{cfg.pods} self-play pods a generation (training seeds); " <>
          "challengers on held-out pods, #{cfg.batch}-pair batches up to #{cfg.cap}; " <>
          "workers #{cfg.workers}; champion 0 is today's bot: #{stage.describe(champion)}"
      )

      save_state(cfg, state)
      state
    end
  end

  defp save_state(cfg, state),
    do: File.write!(path(cfg, ["state.etf"]), :erlang.term_to_binary(state))

  defp loop(stage, ctx, cfg, state, deadline) do
    if state.gen >= cfg.gens or System.monotonic_time(:second) > deadline do
      state = final_report(stage, ctx, cfg, state)
      say(cfg, "\nstopped after generation #{state.gen}; champion #{state.champion}")
      state
    else
      state = guarded_generation(stage, ctx, cfg, state)
      save_state(cfg, state)
      loop(stage, ctx, cfg, state, deadline)
    end
  end

  # A generation that raises is recorded as a crash and skipped; the loop goes on.
  defp guarded_generation(stage, ctx, cfg, state) do
    generation(stage, ctx, cfg, state)
  rescue
    e ->
      CrashLog.record(:crash, e, __STACKTRACE__, %{
        stage: cfg.stage,
        env: cfg.env,
        gen: state.gen + 1
      })

      say(
        cfg,
        "generation #{state.gen + 1} failed: #{Exception.message(e)} (recorded in crashes/)"
      )

      %{state | gen: state.gen + 1}
  end

  ## A generation

  defp generation(stage, ctx, cfg, state) do
    g = state.gen + 1
    before = CrashLog.counts()
    champ = stage.load(ctx, path(cfg, ["champion"]))
    say(cfg, "\n== generation #{g} (champion #{state.champion}: #{stage.describe(champ)})")
    rivals = league(stage, ctx, cfg, state)

    {micros, data} = :timer.tc(fn -> stage.generate(ctx, cfg, champ, rivals, g) end)
    say(cfg, "self-play in #{round(micros / 1.0e6)} s: #{data.summary}")
    File.write!(path(cfg, ["pool", "gen_#{g}.etf"]), :erlang.term_to_binary(data, [:compressed]))
    old = path(cfg, ["pool", "gen_#{g - cfg.pool}.etf"])
    if File.exists?(old), do: File.rm!(old)

    pooled =
      for k <- max(1, g - cfg.pool + 1)..g,
          File.exists?(path(cfg, ["pool", "gen_#{k}.etf"])),
          do: path(cfg, ["pool", "gen_#{k}.etf"]) |> File.read!() |> :erlang.binary_to_term()

    {micros, {challengers, note}} =
      :timer.tc(fn -> stage.train(ctx, cfg, champ, pooled, g) end)

    say(cfg, "training in #{round(micros / 1.0e6)} s: #{note}")

    {state, challengers} =
      if rem(g, cfg.tune_every) == 0 do
        {pop, best} = population_round(stage, ctx, cfg, state, champ, g)
        state = %{state | pop: pop}

        if best,
          do:
            {state,
             [
               {"population variant #{inspect(stage.params(best) -- stage.params(champ))}", best}
               | challengers
             ]},
          else: {state, challengers}
      else
        {state, challengers}
      end

    state =
      Enum.reduce(challengers, %{state | gen: g}, fn {what, cand}, st ->
        challenge(stage, ctx, cfg, st, what, cand, g)
      end)

    now = CrashLog.counts()

    say(
      cfg,
      "crashes this generation: #{now.crash - before.crash} crashes, #{now.timeout - before.timeout} timeouts (total #{now.crash} / #{now.timeout})"
    )

    if rem(g, cfg.report_every) == 0, do: report(stage, ctx, cfg, state, g), else: state
  end

  ## Population

  # Every variant is judged against the champion by `proxy/6` (no games: the value network
  # on the decks); the bottom third is replaced by changed copies of the top third. Returns the
  # population and the best variant if it is ahead of the champion.
  defp population_round(stage, ctx, cfg, state, champ, g) do
    base = stage.params(champ)
    knobs = stage.knobs(champ)

    pop =
      case state.pop do
        nil ->
          [%{params: base, score: nil}] ++
            for(
              i <- 1..(@population - 1),
              do: %{params: mutate(base, knobs, 1000 * g + i), score: nil}
            )

        pop ->
          pop
      end

    scored =
      for {v, k} <- Enum.with_index(pop) do
        cand = stage.with_params(champ, v.params)
        score = stage.proxy(ctx, cfg, cand, champ, cfg.pop_pairs, 5000 + 10 * g + k)
        say(cfg, "  population #{k} #{inspect(v.params -- base)}: #{r(score)}")
        %{v | score: score}
      end

    ranked = Enum.sort_by(scored, &(-&1.score))
    n = max(div(length(ranked), 3), 1)

    newcomers =
      for i <- 0..(n - 1), t = Enum.at(ranked, rem(i, 3)) || hd(ranked) do
        %{params: mutate(t.params, knobs, 2000 * g + i), score: nil}
      end

    best = hd(ranked)

    {Enum.take(ranked, length(ranked) - n) ++ newcomers,
     if(best.score > 0.5 and best.params != base, do: stage.with_params(champ, best.params))}
  end

  @doc """
  `params` with one live option changed: a number by 15% up or down (a whole number by at least
  1), within the knob's limits. `knobs` as `stage.knobs/1` gives them; `seed` makes it repeatable.
  """
  def mutate(params, [], _seed), do: params

  def mutate(params, knobs, seed) do
    rng = :rand.seed_s(:exsss, {seed, 11, 13})
    {k, rng} = :rand.uniform_s(length(knobs), rng)
    {key, kind, start, lo, hi} = Enum.at(knobs, k - 1)
    {u, _} = :rand.uniform_s(rng)
    now = Keyword.fetch!(params, key)
    now = if now == 0, do: start, else: now
    up? = u < 0.5

    new =
      if kind == :int do
        step = max(round(abs(now) * 0.15), 1)
        now + if(up?, do: step, else: -step)
      else
        Float.round(now * if(up?, do: 1.15, else: 0.85), 4)
      end

    Keyword.put(params, key, new |> max(lo) |> min(hi))
  end

  ## Challenge

  defp challenge(stage, ctx, cfg, state, what, cand, g) do
    champ = stage.load(ctx, path(cfg, ["champion"]))
    result = sequential(stage, ctx, cfg, cand, champ, 1_000_000 + 1000 * g + 17 * state.champion)
    say(cfg, "challenger (#{what}) vs champion: #{describe(result)}")

    keep? =
      (result.low > 0.5 or cfg.test_promote) and
        confirmed?(stage, ctx, cfg, cand, champ, g, state) and
        league_ok?(stage, ctx, cfg, state, cand, g)

    if keep? do
      n = state.champion + 1
      stage.save(cand, path(cfg, ["champion"]))
      stage.save(cand, path(cfg, ["champions", "#{n}"]))
      publish(stage, cfg, cand)
      say(cfg, "generation #{g}: PROMOTED #{what} -> champion #{n}")
      %{state | champion: n, history: [{g, what, result.mean, true} | state.history]}
    else
      say(cfg, "generation #{g}: not promoted (#{what})")
      %{state | history: [{g, what, result.mean, false} | state.history]}
    end
  end

  defp publish(stage, cfg, champion) do
    if cfg.publish do
      dir = Doppelgang.TrainEnv.dir(cfg.env, cfg.stage)
      stage.save(champion, dir)
      say(cfg, "  saved for the table: #{dir}")
    end
  end

  # Batches of `batch` pairs until the interval excludes 50% (99% at interim looks, 95% at
  # `cap` pairs).
  @doc false
  def sequential(stage, ctx, cfg, cand, ref, seed) do
    batches = max(div(cfg.cap, cfg.batch), 1)

    Enum.reduce_while(1..batches, [], fn k, acc ->
      b = stage.versus(ctx, cfg, cand, ref, cfg.batch, seed + 100 * k)
      acc = acc ++ [b]
      pooled = pool_batches(acc)
      wide = (pooled.high - pooled.low) / 2 * 2.576 / 1.96
      decided = pooled.mean - wide > 0.5 or pooled.mean + wide < 0.5
      if decided or k == batches, do: {:halt, pooled}, else: {:cont, acc}
    end)
  end

  @doc "Equal-size batch results as one: mean of means, interval from all."
  def pool_batches(batches) do
    k = length(batches)
    mean = Enum.sum(Enum.map(batches, & &1.mean)) / k
    half = :math.sqrt(Enum.sum(for b <- batches, do: :math.pow((b.high - b.low) / 2, 2))) / k

    %{
      mean: mean,
      low: mean - half,
      high: mean + half,
      pairs: Enum.sum(Enum.map(batches, & &1.pairs)),
      tally: Enum.reduce(batches, %{}, &Map.merge(&2, &1.tally, fn _, x, y -> x + y end))
    }
  end

  # Fresh seeds, not the games that decided it: ahead again, or not promoted.
  defp confirmed?(stage, ctx, cfg, cand, champ, g, state) do
    r =
      stage.versus(ctx, cfg, cand, champ, cfg.confirm_pairs, 3_000_000 + 10 * g + state.champion)

    say(cfg, "  confirmation on fresh pods: #{describe(r)}")
    r.mean > 0.5
  end

  ## League

  # All earlier champions (champion 0 is today's bot) and the outside rivals.
  defp league(stage, ctx, cfg, state) do
    past =
      for n <- 0..(state.champion - 1)//1, File.exists?(path(cfg, ["champions", "#{n}"])) do
        {if(n == 0, do: "champion 0 (today's bot)", else: "champion #{n}"),
         stage.load(ctx, path(cfg, ["champions", "#{n}"]))}
      end

    past ++ stage.externals(ctx)
  end

  # What a challenger is checked against: today's bot, the latest earlier champion, one that
  # rotates with the generation (so no old champion is forgotten), and every outside rival.
  defp sampled(league, g, max) do
    {outside, past} =
      Enum.split_with(league, fn {name, _} -> not String.starts_with?(name, "champion") end)

    chosen =
      case past do
        [] ->
          []

        [first | rest] ->
          Enum.uniq([first, List.last(past), Enum.at(rest, rem(g, max(length(rest), 1)))])
      end

    (Enum.reject(chosen, &is_nil/1) |> Enum.take(max)) ++ outside
  end

  defp league_ok?(stage, ctx, cfg, state, cand, g) do
    for {{name, opp}, k} <-
          Enum.with_index(sampled(league(stage, ctx, cfg, state), g, cfg.league_max), 1),
        reduce: true do
      ok ->
        r = stage.versus(ctx, cfg, cand, opp, cfg.league_pairs, 4_000_000 + 100 * g + k)
        say(cfg, "  league: vs #{name}: #{describe(r)}")
        ok and r.high >= 0.5
    end
  end

  ## Report

  # The champion against today's bot, on this generation's evaluation seeds.
  defp report(stage, ctx, cfg, state, g) do
    champ = stage.load(ctx, path(cfg, ["champion"]))
    zero = stage.load(ctx, path(cfg, ["champions", "0"]))
    say(cfg, "\n-- report at generation #{g} (champion #{state.champion})")
    vs = stage.versus(ctx, cfg, champ, zero, cfg.report_pairs, 6_000_000 + g)
    say(cfg, "champion vs today's bot: #{describe(vs)}")
    Map.put(state, :report, %{gen: g, champion: state.champion, result: vs})
  end

  # A run ends with the champion's score against today's bot, unless this generation has one.
  defp final_report(stage, ctx, cfg, state) do
    stale? =
      state.gen > 0 and Map.get(state, :report) |> then(&(is_nil(&1) or &1.gen != state.gen))

    if stale? and state.champion > 0 do
      state = report(stage, ctx, cfg, state, state.gen)
      save_state(cfg, state)
      state
    else
      state
    end
  rescue
    e ->
      CrashLog.record(:crash, e, __STACKTRACE__, %{stage: cfg.stage, env: cfg.env, report: true})
      state
  end

  @doc """
  Runs `fun` for each of `items` with `workers` at once; one that raises is recorded
  (`Doppelgang.CrashLog`) and gives `default`.
  """
  def pmap(items, workers, default, context, fun) do
    items
    |> Task.async_stream(
      fn item ->
        try do
          fun.(item)
        rescue
          e ->
            CrashLog.record(:crash, e, __STACKTRACE__, Map.put(context, :item, item))
            default
        end
      end,
      max_concurrency: workers,
      timeout: :infinity
    )
    |> Enum.map(fn {:ok, r} -> r end)
  end

  @doc "A result map from pair scores (win 1, draw 0.5) and the tally of game results."
  def result(scores, tally) do
    {mean, half} = Trophy.interval(scores)
    %{mean: mean, low: mean - half, high: mean + half, pairs: length(scores), tally: tally}
  end

  @doc "A one-line description of a `versus/6` result: the score, its interval, pairs, games and the tally."
  def describe(r) do
    pct = fn x -> "#{Float.round(100 * x, 1)}%" end
    games = r.tally |> Map.drop([:same]) |> Map.values() |> Enum.sum()
    same = Map.get(r.tally, :same, 0)

    "#{pct.(r.mean)} [#{pct.(r.low)}, #{pct.(r.high)}] over #{r.pairs} pairs (#{games} games" <>
      if(same > 0, do: ", #{same} not played: both builders made the same decks", else: "") <>
      "), crashes #{Map.get(r.tally, :crash, 0)}, timeouts #{Map.get(r.tally, :timeout, 0)}"
  end

  defp r(x), do: Float.round(x * 1.0, 4)
end
