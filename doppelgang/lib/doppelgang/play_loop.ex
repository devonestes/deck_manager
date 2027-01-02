defmodule Doppelgang.PlayLoop do
  @moduledoc """
  The champion/challenger loop on the trophy-deck test bed, resumable and unattended.

  The champion is the agent options (`params`) plus a value network. Each generation:

    1. self-play on the train trophy decks with the champion, exploring by perturbing one
       scored option at a time (`Doppelgang.Agents.Perturb`);
    2. a challenger value network trained on the positions of the last `pool` generations,
       the epoch chosen on held-out whole games;
    3. every `tune_every` generations also a population round (`population_round/5`): six
       parameter variants play the champion; the bottom third copies a top-third variant
       with one option changed by 15%; the best variant challenges the champion;
    4. each challenger plays the champion on the held-out trophy decks, mirror matched, in
       batches of `batch` pairs until its 95% interval excludes 50% (interim looks use 99%)
       or `cap` pairs; it is promoted only if significantly better.

  Everything lives in `dir` (default `data/play_loop`): `summary.txt` (appended after every
  step), `state.etf`, `champion/{value,params}.etf`, `champions/<n>/` (each promoted one),
  `pool/gen_<g>.etf`. `run/1` with the same `dir` resumes after the last finished generation.
  """

  alias Doppelgang.{Trophy, Value}
  alias Doppelgang.Agents.{Perturb, Tactics}

  # Options that change play with plan_casts and plan_mulligan off: the plan's weights
  # (plan_use, plan_decay, plan_keep_*) do not, so they are not varied.
  @numeric [
    :trade_up,
    :consider_margin,
    :attack_margin,
    :learn_margin,
    :student_weight,
    :block_at,
    :block_slack,
    :race_margin,
    :home_margin,
    :chump_reserve
  ]
  @flags [:engine_worth, :hand_value, :plan_casts]
  # What a numeric option that is 0 by default starts from when it is first varied.
  @start %{
    trade_up: 0.02,
    student_weight: 0.3,
    block_slack: 0.5,
    race_margin: 1,
    home_margin: 2,
    chump_reserve: 2
  }
  @population 6

  # The tactics that are off unless the population turns them on, and the numeric options
  # that only matter while one of the tactics listed for them is on.
  @tactic_flags Tactics.all() -- Tactics.fixes()
  @needs %{
    wipe_margin: [:wipe],
    swing: [:threaten, :alpha],
    danger: [:wipe],
    ramp_lands: [:ramp],
    fodder: [:sacrifice]
  }

  @doc "The agent options the population varies: `{:tactic, name}` switches a tactic."
  def knobs, do: @numeric ++ @flags ++ Enum.map(@tactic_flags, &{:tactic, &1}) ++ Map.keys(@needs)

  # The knobs that change play for `params`: a tactic's thresholds only while it is on.
  defp live_knobs(params) do
    on = tactics(params)

    Enum.filter(knobs(), fn
      k when is_map_key(@needs, k) -> Enum.any?(Map.fetch!(@needs, k), &(&1 in on))
      _ -> true
    end)
  end

  # The tactics a variant plays: the defaults as they are now, plus its `enable`, minus its `disable`.
  defp tactics(params) do
    case params |> Tactics.migrate() |> Tactics.effective() do
      :all -> Tactics.all()
      list -> list
    end
  end

  @doc "The tactics `params` play, as the summary shows them: the effective list and what differs from the defaults."
  def describe_tactics(params) do
    params = Tactics.migrate(params)
    on = tactics(params)

    "tactics #{Enum.join(on, ", ")}" <>
      case {params[:enable] || [], params[:disable] || []} do
        {[], []} -> ""
        {e, d} -> " (enable #{inspect(e)}, disable #{inspect(d)})"
      end
  end

  # What differs between `params` and `base`, as knobs.
  defp changed(params, base) do
    for {key, value} <- params,
        Keyword.get(base, key) != value,
        k <- knob_of(key, params, base) do
      k
    end
  end

  defp knob_of(key, params, base) when key in [:tactics, :extra_tactics, :enable, :disable] do
    {a, b} = {tactics(params), tactics(base)}
    for t <- (a -- b) ++ (b -- a), do: {:tactic, t}
  end

  defp knob_of(key, _params, _base), do: [key]

  @doc """
  `params` with one option (not one of `exclude`) changed: a number by 15% up or down (a whole
  number by at least 1), a flag flipped, a tactic switched on or off. `seed` makes the change
  repeatable. A tactic's thresholds are only changed while the tactic is on.
  """
  def mutate(params, seed, exclude \\ []) do
    rng = :rand.seed_s(:exsss, {seed, 11, 13})
    live = live_knobs(params) -- exclude
    {k, rng} = :rand.uniform_s(length(live), rng)
    key = Enum.at(live, k - 1)
    defaults = Doppelgang.Agents.Rules.init(0, [])

    cond do
      match?({:tactic, _}, key) ->
        {:tactic, t} = key
        params = Tactics.migrate(params)
        on = tactics(params)
        {enable, disable} = {Keyword.get(params, :enable, []), Keyword.get(params, :disable, [])}
        default? = t in Tactics.default()

        {enable, disable} =
          cond do
            t in on and default? -> {enable -- [t], Enum.uniq(disable ++ [t])}
            t in on -> {enable -- [t], disable}
            default? -> {enable, disable -- [t]}
            true -> {Enum.uniq(enable ++ [t]), disable}
          end

        params |> Keyword.put(:enable, enable) |> Keyword.put(:disable, disable)

      key in @flags ->
        Keyword.put(params, key, not Keyword.get(params, key, Map.fetch!(defaults, key)))

      true ->
        {u, _} = :rand.uniform_s(rng)
        now = Keyword.get(params, key, Map.fetch!(defaults, key))
        now = if now == 0, do: Map.get(@start, key, 0.02), else: now
        up? = u < 0.5

        new =
          if is_integer(now) do
            step = max(round(abs(now) * 0.15), 1)
            max(now + if(up?, do: step, else: -step), 0)
          else
            Float.round(now * if(up?, do: 1.15, else: 0.85), 4)
          end

        Keyword.put(params, key, new)
    end
  end

  @doc "Runs generations until `hours` have passed (no new generation after that) or `gens` are done."
  def run(opts) do
    cfg = config(opts)
    File.mkdir_p!(cfg.dir)
    echo = cfg.say
    file = path(cfg, ["summary.txt"])

    cfg = %{
      cfg
      | say: fn text ->
          echo.(text)
          File.write!(file, text <> "\n", [:append])
        end
    }

    File.mkdir_p!(Path.join(cfg.dir, "champion"))
    File.mkdir_p!(Path.join(cfg.dir, "pool"))
    decks = own_decks(cfg)
    Perturb.reset_stats()
    Doppelgang.Agents.Lessons.init_table()
    Application.put_env(:doppelgang, :crash_dir, path(cfg, ["crashes"]))
    state = load_state(cfg)
    deadline = System.monotonic_time(:second) + round(cfg.hours * 3600)
    loop(cfg, decks, state, deadline)
  end

  # Foundations keeps its original folder; every other environment gets its own inside it.
  defp default_dir("fdn"), do: "data/play_loop"
  defp default_dir(set), do: Path.join("data/play_loop", set)

  # The loop's test bed is kept in its own folder, so nothing outside can change it mid-run
  # or on a resume.
  defp own_decks(cfg) do
    file = path(cfg, ["decks.etf"])

    if File.exists?(file) do
      file |> File.read!() |> :erlang.binary_to_term()
    else
      decks = Trophy.decks(cfg.set, [workers: cfg.workers, say: cfg.say] ++ cfg.discovery)
      File.write!(file, :erlang.term_to_binary(decks))
      decks
    end
  end

  defp config(opts) do
    set = to_string(Keyword.get(opts, :env) || Keyword.get(opts, :set, "fdn"))

    %{
      dir: Keyword.get(opts, :dir, default_dir(set)),
      set: set,
      hours: Keyword.get(opts, :hours, 8.0),
      gens: Keyword.get(opts, :gens, 1000),
      games: Keyword.get(opts, :games, 3000),
      batch: Keyword.get(opts, :batch, 500),
      cap: Keyword.get(opts, :cap, 3000),
      pool: Keyword.get(opts, :pool, 3),
      epochs: Keyword.get(opts, :epochs, 40),
      workers: Keyword.get(opts, :workers, Doppelgang.Workers.default()),
      report_every: Keyword.get(opts, :report_every, 3),
      tune_every: Keyword.get(opts, :tune_every, 2),
      initial: Keyword.get(opts, :initial, learn: true, perturb: 0.15),
      confirm_pairs: Keyword.get(opts, :confirm_pairs, 1000),
      test_promote: Keyword.get(opts, :test_promote, false),
      teach_rate: Keyword.get(opts, :teach_rate, 0.03),
      pop_pairs: Keyword.get(opts, :pop_pairs, 300),
      league_pairs: Keyword.get(opts, :league_pairs, 500),
      report_pairs: Keyword.get(opts, :report_pairs, 500),
      initial_model: Keyword.get(opts, :initial_model, "priv/value_model.etf"),
      entity: Keyword.get(opts, :entity, false),
      entity_dir: Keyword.get(opts, :entity_dir),
      discovery: Keyword.take(opts, [:pods, :rounds]),
      say: Keyword.get(opts, :say, &IO.puts/1)
    }
  end

  defp path(cfg, parts), do: Path.join([cfg.dir | parts])

  defp say(cfg, text), do: cfg.say.(text)

  # Saved options record tactics as changes to the defaults (`Doppelgang.Agents.Tactics.migrate/1`).
  @doc false
  def migrate_state(state) do
    state = %{state | params: Tactics.migrate(state.params)}

    case Map.get(state, :pop) do
      nil -> state
      pop -> Map.put(state, :pop, Enum.map(pop, &%{&1 | params: Tactics.migrate(&1.params)}))
    end
  end

  defp load_state(cfg) do
    file = path(cfg, ["state.etf"])

    if File.exists?(file) do
      state = file |> File.read!() |> :erlang.binary_to_term() |> migrate_state()
      say(cfg, "\n== resumed after generation #{state.gen}")
      state
    else
      model = Value.load(cfg.initial_model)
      state = %{gen: 0, champion: 0, tune: 0, params: cfg.initial, history: [], reports: 0}
      save_champion(cfg, model, state)
      File.mkdir_p!(path(cfg, ["champions", "0"]))
      File.cp!(path(cfg, ["champion", "value.etf"]), path(cfg, ["champions", "0", "value.etf"]))
      File.cp!(path(cfg, ["champion", "params.etf"]), path(cfg, ["champions", "0", "params.etf"]))

      say(
        cfg,
        "play loop: #{cfg.games} self-play games a generation on train trophy decks; challengers " <>
          "on held-out decks, #{cfg.batch}-pair batches up to #{cfg.cap}; initial champion " <>
          "params #{inspect(cfg.initial)}, net #{cfg.initial_model}"
      )

      report(cfg, own_decks(cfg), state, model, 0)
      save_state(cfg, state)
      state
    end
  end

  defp save_state(cfg, state),
    do: File.write!(path(cfg, ["state.etf"]), :erlang.term_to_binary(state))

  defp save_champion(cfg, model, state) do
    Value.save(model, path(cfg, ["champion", "value.etf"]))

    # A champion taken over from another environment brings its opening-hand network: that is a file of its own.
    {hands, params} = Keyword.pop(state.params, :hand_model)
    if hands, do: Doppelgang.HandModel.save(hands, path(cfg, ["champion", "hand_value.etf"]))
    File.write!(path(cfg, ["champion", "params.etf"]), :erlang.term_to_binary(params))
  end

  defp champion_model(cfg), do: Value.load(path(cfg, ["champion", "value.etf"]))

  defp loop(cfg, decks, state, deadline) do
    if state.gen >= cfg.gens or System.monotonic_time(:second) > deadline do
      say(cfg, "\nstopped after generation #{state.gen}; champion #{state.champion}")
      state
    else
      state = generation(cfg, decks, state)
      save_state(cfg, state)
      loop(cfg, decks, state, deadline)
    end
  end

  defp agent(params, model), do: Tactics.migrate(params) ++ [consider_model: model]
  # Evaluation plays without exploration.
  defp played(params, model), do: agent(Keyword.delete(params, :perturb), model)

  defp generation(cfg, decks, state) do
    g = state.gen + 1
    crashes_before = Doppelgang.CrashLog.counts()

    say(
      cfg,
      "\n== generation #{g} (champion #{state.champion}, params #{inspect(state.params)}; " <>
        "#{describe_tactics(state.params)})"
    )

    champ = champion_model(cfg)
    common = [workers: cfg.workers, seed: 100 + g]
    Perturb.reset_stats()

    {micros, data} =
      :timer.tc(fn ->
        rivals = for {_, opp} <- league(cfg, state), do: opp

        Trophy.selfplay(
          decks,
          agent(state.params, champ) ++ [teach_rate: cfg.teach_rate],
          cfg.games,
          [league: rivals, league_share: 0.25, archetype: cfg.set] ++ common
        )
      end)

    p = Perturb.stats()

    say(
      cfg,
      "#{cfg.games} self-play games in #{round(micros / 1.0e6)} s: #{data.train.n} train, " <>
        "#{data.held.n} epoch-choice, #{data.test.n} test positions; perturbation changed the choice " <>
        "in #{pct(p.changed / max(p.decisions, 1))} of #{p.decisions} scored decisions (perturbed #{pct(p.perturbed / max(p.decisions, 1))})"
    )

    File.write!(path(cfg, ["pool", "gen_#{g}.etf"]), :erlang.term_to_binary(data, [:compressed]))
    old = path(cfg, ["pool", "gen_#{g - cfg.pool}.etf"])
    if File.exists?(old), do: File.rm!(old)

    # Expert iteration: the deeper search's labels from the last generations train the
    # students (`Doppelgang.Agents.Student`) that the challenger carries.
    rows = Doppelgang.Agents.Lessons.drain()

    File.write!(
      path(cfg, ["pool", "teacher_#{g}.etf"]),
      :erlang.term_to_binary(rows, [:compressed])
    )

    old_rows = path(cfg, ["pool", "teacher_#{g - cfg.pool}.etf"])
    if File.exists?(old_rows), do: File.rm!(old_rows)

    teacher =
      for k <- max(1, g - cfg.pool + 1)..g,
          File.exists?(path(cfg, ["pool", "teacher_#{k}.etf"])),
          row <-
            path(cfg, ["pool", "teacher_#{k}.etf"]) |> File.read!() |> :erlang.binary_to_term(),
          do: row

    # What the champion knows goes on: a loop's own games are few beside those it may have learned from.
    known = if s = champ[:student], do: Doppelgang.Agents.Student.widen(s), else: %{}
    labels = for {piece, x, says} <- teacher, do: {0, piece, x, says}
    student = Doppelgang.PlayFit.rankers(known, labels)

    say(
      cfg,
      "expert iteration: #{length(rows)} teacher labels this generation (#{length(teacher)} pooled), students for #{inspect(Map.keys(student))}"
    )

    # Positions carry the deck's archetype mixture after the features; packs from before
    # that are left out.
    f = length(Value.names())
    full = f + Doppelgang.Value.Archetype.size(cfg.set)

    pool =
      for k <- max(1, g - cfg.pool + 1)..g,
          File.exists?(path(cfg, ["pool", "gen_#{k}.etf"])),
          d = path(cfg, ["pool", "gen_#{k}.etf"]) |> File.read!() |> :erlang.binary_to_term(),
          Value.width(d.train) == full,
          do: d

    join = fn key -> Value.join(for d <- pool, do: d[key]) end
    plain = fn key -> Value.slice(join.(key), f) end

    # The same shape in every environment (`Value.widen/2`).
    hidden = Value.units()

    {train, held} = {join.(:train), join.(:held)}

    fit = fn opts ->
      train
      |> Value.train([model: :mlp, validation: held, epochs: cfg.epochs, seed: g] ++ opts)
      |> Map.put(:archetype, cfg.set)
    end

    # New from these games, and on from the champion: whichever says the held-out ones best.
    wide = Value.widen(champ, cfg.set)
    on? = wide[:kind] == :mlp and train.n > 0 and Doppelgang.Net.width(wide) == Value.width(train)
    keys = [:mean, :sd, :clip, :w1, :b1, :w2, :b2, :names]
    on = if on?, do: [fit.(start: Map.take(wide, keys), rate: 0.0003)], else: []

    cand =
      [fit.(hidden: hidden) | on] |> Enum.min_by(&Value.evaluate(&1, held).log_loss)

    # A model is judged on the inputs it takes.
    loss = fn m ->
      Value.evaluate(m, if(Map.has_key?(m, :archetype), do: join.(:test), else: plain.(:test))).log_loss
    end

    {lnew, lchamp} = {loss.(cand), loss.(champ)}
    cand = if student == %{}, do: cand, else: Map.put(cand, :student, student)

    params =
      if student == %{},
        do: state.params,
        else: Keyword.put_new(state.params, :student_weight, 0.3)

    say(
      cfg,
      "held-out games (pooled #{length(pool)} generations, #{hidden} hidden units): log loss new net #{r(lnew)}, champion #{r(lchamp)}"
    )

    Value.save(cand, path(cfg, ["pool", "last_challenger.etf"]))

    challengers = [
      {"retrained net" <>
         if(student == %{}, do: "", else: " + students"), params, cand}
    ]

    {state, challengers} =
      if rem(g, cfg.tune_every) == 0 do
        {pop, best, dead} = population_round(cfg, decks, state, champ, g)
        state = state |> Map.put(:pop, pop) |> Map.put(:dead, dead)

        if best,
          do:
            {state,
             [
               {"population variant #{inspect(best.params -- state.params)}", best.params, champ}
               | challengers
             ]},
          else: {state, challengers}
      else
        {state, challengers}
      end

    # Once, in the first generation, each transferred champion challenges as well.
    {state, challengers} =
      if Map.get(state, :transferred, false) do
        {state, challengers}
      else
        also =
          for {name, opts} <- transferred(cfg) do
            {name,
             opts
             |> Keyword.delete(:consider_model)
             |> Keyword.put(:perturb, Keyword.get(cfg.initial, :perturb, 0.15)),
             Keyword.fetch!(opts, :consider_model)}
          end

        {Map.put(state, :transferred, true), challengers ++ also}
      end

    # With `entity: true`, the entity network `mix doppelgang.entity` last saved (see
    # `Doppelgang.Entity.Trainer`) challenges too, as the champion's rules agent with the
    # network deciding; it is promoted only by beating the champion like any other.
    {state, challengers, served} = entity_challenger(cfg, state, challengers, champ)

    state =
      try do
        Enum.reduce(Enum.reverse(challengers), %{state | gen: g}, fn {what, params, model}, st ->
          challenge(cfg, decks, st, what, params, model, g)
        end)
      after
        if served, do: Doppelgang.Entity.Server.stop(served)
      end

    now = Doppelgang.CrashLog.counts()

    say(
      cfg,
      "crashes saved in #{path(cfg, ["crashes"])} this generation: #{now.crash - crashes_before.crash} crashes, #{now.timeout - crashes_before.timeout} timeouts (total #{now.crash} / #{now.timeout})"
    )

    if rem(g, cfg.report_every) == 0 do
      report(cfg, decks, state, champion_model(cfg), g)
    end

    state
  end

  # The saved entity network as one more challenger (a new one only; each is tried once).
  defp entity_challenger(%{entity: true} = cfg, state, challengers, champ) do
    file = Path.join(cfg.entity_dir || Path.join("data/entity", cfg.set), "latest.etf")

    with true <- File.exists?(file),
         net = Doppelgang.Entity.Trainer.load(file),
         true <- Map.get(state, :entity_seen) != net.id do
      served = Doppelgang.Entity.Server.start(net, batch: cfg.workers)
      params = Keyword.put(state.params, :entity, served)
      state = Map.put(state, :entity_seen, net.id)
      {state, challengers ++ [{"entity network", params, champ}], served}
    else
      _ -> {state, challengers, nil}
    end
  end

  defp entity_challenger(_cfg, state, challengers, _champ), do: {state, challengers, nil}

  # A saved agent carries its entity network without the process serving it.
  defp unserved(params) do
    case Keyword.get(params, :entity) do
      nil -> params
      net -> Keyword.put(params, :entity, Doppelgang.Entity.Net.strip(net))
    end
  end

  # Every variant plays the champion (`pop_pairs` pairs); the bottom third is replaced by
  # changed copies of the top third. Returns the population and the best variant if it is
  # ahead of the champion.
  defp population_round(cfg, decks, state, champ, g) do
    dead = Map.get(state, :dead, [])

    pop =
      case Map.get(state, :pop) do
        nil ->
          [%{params: state.params, score: nil}] ++
            for i <- 1..(@population - 1),
                do: %{params: mutate(state.params, 1000 * g + i, dead), score: nil}

        pop ->
          pop
      end

    ref = played(state.params, champ)

    scored =
      for {v, k} <- Enum.with_index(pop) do
        r =
          Trophy.mirror(decks, played(v.params, champ), ref, cfg.pop_pairs,
            workers: cfg.workers,
            seed: 5000 + 10 * g + k
          )

        say(cfg, "  population #{k} #{inspect(v.params -- state.params)}: #{Trophy.describe(r)}")

        # Identical games (a zero-width interval): the option changes nothing; it is no longer varied.
        dead? = v.params != state.params and r.high - r.low < 1.0e-9
        Map.merge(v, %{score: r.mean, dead: dead?})
      end

    dead =
      Enum.uniq(
        dead ++
          for(v <- scored, v.dead, key <- changed(v.params, state.params), do: key)
      )

    if dead != Map.get(state, :dead, []),
      do: say(cfg, "  dead options (no effect on play), no longer varied: #{inspect(dead)}")

    ranked = Enum.sort_by(scored, &{&1.dead, -&1.score})
    live = Enum.reject(ranked, & &1.dead)
    n = max(div(length(ranked), 3), length(ranked) - length(live))
    n = min(n, length(ranked) - 1)

    newcomers =
      for i <- 0..(n - 1)//1,
          t = Enum.at(live, rem(i, max(length(live), 1))) || hd(ranked),
          do: %{params: mutate(t.params, 2000 * g + i, dead), score: nil, dead: false}

    best = List.first(live)
    survivors = Enum.take(ranked, length(ranked) - n)
    {survivors ++ newcomers, if(best && best.score > 0.5, do: best), dead}
  end

  # A challenger against the current champion; promoted if significantly better.
  defp challenge(cfg, decks, state, what, params, model, g) do
    champ = champion_model(cfg)
    cand = played(params, model)
    ref = played(state.params, champ)
    result = sequential(cfg, decks, cand, ref, 1000 * g + 17 * state.champion)
    say(cfg, "challenger (#{what}) vs champion: #{Trophy.describe(result)}")

    keep? =
      (result.low > 0.5 or cfg.test_promote) and confirmed?(cfg, decks, cand, ref, g, state) and
        league_ok?(cfg, decks, state, cand, g)

    if keep? do
      n = state.champion + 1
      st = %{state | champion: n, params: unserved(params)}
      save_champion(cfg, model, st)
      File.mkdir_p!(path(cfg, ["champions", "#{n}"]))

      File.cp!(
        path(cfg, ["champion", "value.etf"]),
        path(cfg, ["champions", "#{n}", "value.etf"])
      )

      File.cp!(
        path(cfg, ["champion", "params.etf"]),
        path(cfg, ["champions", "#{n}", "params.etf"])
      )

      say(
        cfg,
        "generation #{g}: PROMOTED #{what} -> champion #{n} (#{describe_tactics(params)})"
      )

      %{st | history: [{g, what, result.mean, true} | st.history]}
    else
      say(cfg, "generation #{g}: not promoted (#{what})")
      %{state | history: [{g, what, result.mean, false} | state.history]}
    end
  end

  # The league: today's agent and every earlier champion. A challenger that beat the
  # champion must not be significantly below 50% against any of them.
  defp league(cfg, state) do
    today = {"today's agent", [consider_model: Value.load("priv/value_model.etf")]}

    past =
      for n <- 0..(state.champion - 1)//1,
          File.exists?(path(cfg, ["champions", "#{n}", "value.etf"])) do
        dir = path(cfg, ["champions", "#{n}"])
        params = dir |> Path.join("params.etf") |> File.read!() |> :erlang.binary_to_term()
        {"champion #{n}", agent(params, Value.load(Path.join(dir, "value.etf")))}
      end

    [today | past] ++ transferred(cfg)
  end

  # The best agents other environments' loops found (`Doppelgang.Champion`), general
  # players that the loop's own champions have to hold their own against.
  defp transferred(cfg) do
    for other <- Doppelgang.Environment.all(),
        Atom.to_string(other) != cfg.set,
        Doppelgang.Champion.exists?(other) do
      {"transferred #{other} champion", Doppelgang.Champion.opts(other, nil, decks: false)}
    end
  end

  # A fresh sample of held-out deck pairs and fresh seeds, not the games that decided it: the
  # challenger must come out ahead again before it is promoted.
  defp confirmed?(cfg, decks, cand, ref, g, state) do
    r =
      Trophy.mirror(decks, cand, ref, cfg.confirm_pairs,
        workers: cfg.workers,
        seed: 90_000 + 10 * g + state.champion
      )

    say(cfg, "  confirmation on fresh held-out deck pairs: #{Trophy.describe(r)}")
    r.mean > 0.5
  end

  # Exploration noise makes agents differ, unless it is off.
  defp same_agent?(a, b), do: quiet(a) == quiet(b)

  defp quiet(opts),
    do:
      if(Keyword.get(opts, :perturb, 0.0) in [0, 0.0],
        do: Keyword.delete(opts, :perturb),
        else: opts
      )

  defp league_ok?(cfg, decks, state, cand, g) do
    for {{name, opp}, k} <- Enum.with_index(league(cfg, state), 1), reduce: true do
      ok ->
        opp = Keyword.delete(opp, :perturb)

        if same_agent?(cand, opp) do
          # The same agent on both sides scores exactly 50%, whoever plays first: no games needed.
          say(cfg, "  league: vs #{name}: the same agent, skipped")
          ok
        else
          r =
            Trophy.mirror(decks, cand, opp, cfg.league_pairs,
              workers: cfg.workers,
              seed: 7000 + 10 * g + k
            )

          say(cfg, "  league: vs #{name}: #{Trophy.describe(r)}")
          ok and r.high >= 0.5
        end
    end
  end

  @doc false
  # Batches of `batch` pairs until the interval excludes 50% (99% at interim looks, 95% at
  # `cap` pairs).
  def sequential(cfg, decks, cand, ref, seed) do
    batches = max(div(cfg.cap, cfg.batch), 1)

    Enum.reduce_while(1..batches, [], fn k, acc ->
      b = Trophy.mirror(decks, cand, ref, cfg.batch, workers: cfg.workers, seed: seed + k)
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

  # Gap, champion against today's agent, flagged positions.
  defp report(cfg, decks, state, model, g) do
    say(cfg, "\n-- report at generation #{g} (champion #{state.champion})")
    agent = played(state.params, model)
    gap = Trophy.gap(decks, agent, cfg.report_pairs, workers: cfg.workers, seed: 900 + g)
    say(cfg, "skill gap (trophy vs 0-2-win decks, champion both sides): #{Trophy.describe(gap)}")
    today = [consider_model: Value.load("priv/value_model.etf")]
    vs = Trophy.mirror(decks, agent, today, cfg.report_pairs, workers: cfg.workers, seed: 950 + g)
    say(cfg, "champion vs today's agent: #{Trophy.describe(vs)}")

    for {name, opts} <- transferred(cfg), not same_agent?(agent, opts) do
      vs =
        Trophy.mirror(decks, agent, Keyword.delete(opts, :perturb), cfg.report_pairs,
          workers: cfg.workers,
          seed: 970 + g
        )

      say(cfg, "champion vs #{name}: #{Trophy.describe(vs)}")
    end

    Doppelgang.PlayLoop.Flags.report(cfg, agent)
  end

  defp pct(x), do: "#{Float.round(100 * x, 1)}%"
  defp r(x), do: Float.round(x, 4)
end
