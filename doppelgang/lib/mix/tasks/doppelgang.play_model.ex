defmodule Mix.Tasks.Doppelgang.PlayModel do
  @shortdoc "Builds a format's per-archetype play model from self-play"

  @moduledoc """
  Builds `priv/play_models/<set>.etf` (`Doppelgang.PlayModel`) in steps, each reading and
  writing files in `--dir` (default `data/play_models/<set>`):

      mix doppelgang.play_model pools fdn --per 80
      mix doppelgang.play_model data fdn --games 6000
      mix doppelgang.play_model value fdn
      mix doppelgang.play_model tune fdn --iterations 10
      mix doppelgang.play_model assemble fdn
      mix doppelgang.play_model eval fdn --pairs 60

    * `pools`: the top players' decks of the set (`data/17lands/<set>_decks.etf`, diamond and
      mythic, 5+ wins, 40 cards the engine can play), each given its dominant archetype
      (`ArchetypeModel.pool_mixture/2`, at least 0.6), `--per` of them per archetype: the
      first 5/8 to train on, the rest to evaluate on.
    * `data`: `--games` games between random training decks of random archetypes, both sides
      the shared agent, recording what `Doppelgang.Value` records for training (the
      position's features every 4th finished exchange, both sides, and who won) with the
      side's archetype. Players cast or pass at random at an `--explore` share (default
      0.15) of priority decisions, as `mix doppelgang.value` does.
    * `value`: per archetype, carries the shared value network on from those positions of
      that archetype's decks (`Doppelgang.Value.MLP` `start:`), choosing the epoch on whole
      games held out; kept when it beats the shared network on them.
    * `scan`: each parameter alone at its two ends (`PlayModel.space/0`'s range), `--games`
      (default 200) games of the archetypes' decks against the default agent, against the
      same games with the defaults; shows which parameters change play at all.
    * `tune`: per archetype, hill-climbs the play-style parameters (one at a time in turn, now and then two)
      (`Doppelgang.PlayModel.space/0`): change one or two, play `--games` (default 64) games
      of the archetype's decks (with its value network) against the other archetypes' decks
      played the default way, once with the current parameters and once with the change, on
      the same decks and seeds; keep the change if it wins `--margin` (default 3) more. Archetypes already in
      `params.etf` are skipped, and it is written after each.
    * `assemble`: puts both together in the model file.
    * `eval`: on the held-out decks, `--pairs` pairs per archetype (a deck of it, one of a
      random archetype), each twice, the archetype's deck on the play and on the draw: the
      archetype's deck played by the play model's agent against the shared agent, and as a
      baseline both shared; and with only its value network and only its parameters.
      Win rates and the change from the baseline with 95% intervals, by archetype.
  """

  use Mix.Task

  alias Doppelgang.{ArchetypeModel, Card, Game, PlayModel, Value}
  alias Doppelgang.Agents.Rules
  alias Doppelgang.Value.MLP

  @switches [
    dir: :string,
    per: :integer,
    candidates: :integer,
    games: :integer,
    explore: :float,
    iterations: :integer,
    margin: :integer,
    pairs: :integer,
    workers: :integer,
    params: :boolean,
    epochs: :integer,
    seed: :integer
  ]

  @impl Mix.Task
  def run(args) do
    {opts, [step, set], _} = OptionParser.parse(args, strict: @switches)
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    Doppelgang.MemoryWatchdog.ensure_started()
    {:ok, _} = Application.ensure_all_started(:exla)
    dir = Keyword.get(opts, :dir, Path.join("data/play_models", set))
    File.mkdir_p!(dir)

    ctx = %{
      set: set,
      dir: dir,
      opts: opts,
      workers: Keyword.get(opts, :workers, Doppelgang.Workers.default())
    }

    case step do
      "pools" -> pools(ctx)
      "data" -> data(ctx)
      "value" -> value(ctx)
      "scan" -> scan(ctx)
      "tune" -> tune(ctx)
      "assemble" -> assemble(ctx)
      "eval" -> eval(ctx)
    end
  end

  ## Pools

  defp pools(%{set: set, dir: dir, opts: opts} = ctx) do
    per = Keyword.get(opts, :per, 80)
    n = Keyword.get(opts, :candidates, 9000)
    model = ArchetypeModel.load(set)
    blob = "data/17lands/#{set}_decks.etf" |> File.read!() |> :erlang.binary_to_term()
    names = blob.names |> Enum.with_index() |> Map.new(fn {name, i} -> {i, name} end)

    decks =
      blob.decks
      |> Enum.filter(&(&1.rank in ["diamond", "mythic"] and &1.build == 0 and &1.wins >= 5))
      |> Enum.shuffle()
      |> Enum.take(n)
      |> Enum.map(fn d -> Enum.flat_map(d.cards, fn {i, k} -> List.duplicate(names[i], k) end) end)
      |> Enum.filter(&(length(&1) == 40 and Enum.all?(&1, fn c -> Card.card?(c) end)))

    info("#{length(decks)} playable 40-card decks")

    by_archetype =
      decks
      |> Task.async_stream(
        fn deck ->
          {weight, id} =
            model |> ArchetypeModel.pool_mixture(deck) |> Enum.with_index() |> Enum.max()

          {id, weight, deck}
        end,
        max_concurrency: ctx.workers,
        timeout: :infinity
      )
      |> Enum.flat_map(fn {:ok, {id, weight, deck}} ->
        if weight >= 0.6, do: [{id, deck}], else: []
      end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    split = div(per * 5, 8)

    pools =
      Map.new(by_archetype, fn {id, decks} ->
        {train, eval} = decks |> Enum.take(per) |> Enum.split(split)
        {id, %{train: train, eval: eval}}
      end)

    for {id, p} <- Enum.sort(pools),
        do: info("archetype #{id}: #{length(p.train)} train, #{length(p.eval)} eval")

    write(dir, "pools.etf", pools)
  end

  ## Self-play positions

  defp data(%{dir: dir, opts: opts, workers: workers}) do
    pools = read(dir, "pools.etf")
    games = Keyword.get(opts, :games, 6000)
    explore = Keyword.get(opts, :explore, 0.15)
    seed0 = Keyword.get(opts, :seed, 1)
    base = Value.load()
    ids = pools |> Map.keys() |> Enum.sort()

    {micros, results} =
      :timer.tc(fn ->
        1..games
        |> Task.async_stream(
          fn i ->
            rng = :rand.seed_s(:exsss, {seed0, i, 3})
            {a, rng} = pick(ids, rng)
            {b, rng} = pick(ids, rng)
            {da, rng} = pick(pools[a].train, rng)
            {db, _} = pick(pools[b].train, rng)
            {i, [a, b], positions([da, db], seed0 * 1_000_000 + i, explore, base)}
          end,
          max_concurrency: workers,
          timeout: :infinity
        )
        |> Enum.map(fn {:ok, r} -> r end)
      end)

    rows =
      for {game, archetypes, packs} <- results,
          {pack, seat} <- Enum.with_index(packs),
          pack.n > 0,
          do: {Enum.at(archetypes, seat), game, pack}

    info(
      "#{games} games in #{round(micros / 1_000_000)} s: #{Enum.sum(for {_, _, p} <- rows, do: p.n)} positions"
    )

    write(dir, "rows.etf", rows)
  end

  # Each side's packed positions (nil-winner games and crashes give empty packs).
  defp positions(decks, seed, explore, base) do
    state = Doppelgang.new(decks, seed: seed)

    agents =
      Map.new(
        [0, 1],
        &{&1, Rules.init(&1, deck: Enum.at(decks, &1), opponent_deck: Enum.at(decks, 1 - &1))}
      )

    rng = :rand.seed_s(:exsss, {seed, 7, 11})
    {final, snapshots} = walk(state, agents, {4, explore}, 0, rng, [])

    case Doppelgang.result(final).winner do
      nil ->
        [Value.pack([]), Value.pack([])]

      winner ->
        for p <- [0, 1] do
          Value.pack(for {s, ^p} <- snapshots, do: {Value.inputs(base, s, p), p == winner})
        end
    end
  rescue
    e ->
      info("game #{seed} raised: #{e |> Exception.message() |> String.slice(0, 200)}")
      [Value.pack([]), Value.pack([])]
  end

  defp walk(state, agents, {every, explore} = how, n, rng, acc) do
    case Doppelgang.decision(state) do
      nil ->
        {state, acc}

      decision ->
        settled? = state.stack == [] and state.pending == nil and state.priority != nil
        n = if settled?, do: n + 1, else: n
        acc = if settled? and rem(n, every) == 0, do: [{state, 0}, {state, 1} | acc], else: acc
        view = Doppelgang.view(state, decision.player)
        {action, _} = Rules.choose(view, decision, agents[decision.player])
        {roll, rng} = :rand.uniform_s(rng)

        {action, rng} =
          case explorable(state, decision, action) do
            [_, _ | _] = options when roll < explore ->
              {i, rng} = :rand.uniform_s(length(options), rng)
              {Enum.at(options, i - 1), rng}

            _ ->
              {action, rng}
          end

        {:ok, state} = Doppelgang.act(state, action)
        walk(state, agents, how, n, rng, acc)
    end
  end

  # Casting and passing at priority, unless the rule-based choice is a land play or a
  # fetch land; attacking or not with each creature.
  defp explorable(state, %{kind: :priority, options: options}, action) do
    if land_action?(state, action), do: [], else: options
  end

  defp explorable(_state, %{kind: :attack, options: options}, _action), do: options
  defp explorable(_state, _decision, _action), do: []

  defp land_action?(_state, {kind, _}) when kind in [:play_land, :play_land_back], do: true

  defp land_action?(state, {:activate, id, _}) do
    case Enum.find(state.battlefield, &(&1.id == id)) do
      nil -> false
      o -> Card.land?(o.card)
    end
  end

  defp land_action?(_state, _action), do: false

  ## Value networks

  defp value(%{dir: dir, opts: opts}) do
    rows = read(dir, "rows.etf")
    base = Value.load()
    epochs = Keyword.get(opts, :epochs, 12)

    tuned =
      for {id, mine} <- Enum.group_by(rows, &elem(&1, 0)), into: %{} do
        {held, fit} = Enum.split_with(mine, fn {_, game, _} -> rem(game, 10) == 0 end)
        pack = fn rows -> Value.join(for {_, _, p} <- rows, do: p) end
        {fit, held} = {pack.(fit), pack.(held)}

        model =
          Value.train(fit,
            model: :mlp,
            start: base,
            epochs: epochs,
            rate: 0.0005,
            validation: held
          )
          |> then(&Map.merge(&1, Map.take(base, [:names, :picks, :columns])))

        before = loss(base, held)
        after_ = loss(model, held)
        keep? = after_ < before - 0.002

        info(
          "archetype #{id}: #{fit.n} train / #{held.n} held-out positions, log loss #{r(before)} -> #{r(after_)}#{if keep?, do: "", else: " (not kept)"}"
        )

        {id, %{value: if(keep?, do: model), n: fit.n, base_loss: before, tuned_loss: after_}}
      end

    write(dir, "values.etf", tuned)
  end

  defp loss(model, %{x: x, y: y, n: n}) do
    p = MLP.predict_all(model, Nx.from_binary(x, :f32) |> Nx.reshape({n, :auto}))
    y = Nx.from_binary(y, :f32)
    p = Nx.clip(p, 1.0e-6, 1 - 1.0e-6)

    Nx.negate(
      Nx.mean(
        Nx.add(
          Nx.multiply(y, Nx.log(p)),
          Nx.multiply(Nx.subtract(1, y), Nx.log(Nx.subtract(1, p)))
        )
      )
    )
    |> Nx.to_number()
  end

  ## Play-style parameters

  defp tune(%{dir: dir, opts: opts, workers: workers}) do
    pools = read(dir, "pools.etf")
    values = read(dir, "values.etf")
    iterations = Keyword.get(opts, :iterations, 10)
    games = Keyword.get(opts, :games, 64)
    margin = Keyword.get(opts, :margin, 3)
    done = if File.exists?(Path.join(dir, "params.etf")), do: read(dir, "params.etf"), else: %{}
    ids = pools |> Map.keys() |> Enum.sort() |> Enum.reject(&Map.has_key?(done, &1))

    results =
      Enum.reduce(ids, done, fn id, done ->
        value = values[id] && values[id].value
        value_opts = if value, do: [consider_model: value], else: []
        info("archetype #{id}")

        {params, log} =
          Enum.reduce(1..iterations, {Map.new(PlayModel.defaults()), []}, fn it, {best, log} ->
            rng = :rand.seed_s(:exsss, {id, it, 17})
            candidate = mutate(best, rng, it)
            seeds = for g <- 1..games, do: {id * 1_000_000 + it * 1000 + g, g}

            wins = fn params ->
              seeds
              |> Task.async_stream(
                fn {seed, g} ->
                  win(pools, id, Map.to_list(params) ++ value_opts, [], seed, rem(g, 2))
                end,
                max_concurrency: workers,
                timeout: :infinity
              )
              |> Enum.map(fn {:ok, w} -> w end)
              |> Enum.sum()
            end

            old = wins.(best)
            new = wins.(candidate)
            changed = for {k, v} <- candidate, best[k] != v, do: {k, v}
            keep? = new >= old + margin

            info(
              "  #{it}: #{inspect(changed)} #{new} vs #{old}#{if keep?, do: " kept", else: ""}"
            )

            {if(keep?, do: candidate, else: best), [{it, changed, new, old, keep?} | log]}
          end)

        done = Map.put(done, id, %{params: params, log: Enum.reverse(log)})
        write(dir, "params.etf", done)
        done
      end)

    write(dir, "params.etf", results)
  end

  defp scan(%{dir: dir, opts: opts, workers: workers}) do
    pools = read(dir, "pools.etf")
    games = Keyword.get(opts, :games, 200)
    ids = pools |> Map.keys() |> Enum.sort()

    run = fn options ->
      1..games
      |> Task.async_stream(
        fn g -> win(pools, Enum.at(ids, rem(g, length(ids))), options, [], g, rem(g, 2)) end,
        max_concurrency: workers,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, w} -> w end)
    end

    base = run.([])
    info("defaults: #{Enum.sum(base)} of #{games}")

    for {name, default, _step, min, max} <- PlayModel.space(),
        value <- [min, max],
        value != default do
      scores = run.([{name, value}])
      differ = Enum.count(Enum.zip(base, scores), fn {a, b} -> a != b end)

      info(
        "#{name} #{value}: #{Enum.sum(scores)} (#{differ} games differ, #{signed((Enum.sum(scores) - Enum.sum(base)) / games)})"
      )
    end
  end

  # How many points the archetype's deck (options `mine`) scores (a win 1, a draw 0.5)
  # against a random training deck of a random archetype played with options `theirs`; it
  # plays first in games where `seat` is 0.
  defp win(pools, id, mine, theirs, seed, seat) do
    rng = :rand.seed_s(:exsss, {seed, 5, 9})
    {mine_deck, rng} = pick(pools[id].train, rng)
    ids = pools |> Map.keys() |> Enum.sort()
    {other, rng} = pick(ids, rng)
    {theirs_deck, _} = pick(pools[other].train, rng)
    score(play(mine_deck, mine, theirs_deck, theirs, seed, seat))
  end

  defp pick(list, rng) do
    {i, rng} = :rand.uniform_s(length(list), rng)
    {Enum.at(list, i - 1), rng}
  end

  # Changes parameter number `it` (in turn), and now and then another, each by one to three
  # steps up or down.
  defp mutate(params, rng, it) do
    space = PlayModel.space()
    {extra, rng} = :rand.uniform_s(rng)
    {other, rng} = pick(space, rng)
    moved = [Enum.at(space, rem(it - 1, length(space)))] ++ if(extra < 0.3, do: [other], else: [])

    {params, _} =
      Enum.reduce(moved, {params, rng}, fn {name, _default, step, min, max}, {params, rng} ->
        {up?, rng} = :rand.uniform_s(2, rng)
        {times, rng} = :rand.uniform_s(3, rng)
        direction = if up? == 1, do: times, else: -times
        {Map.update!(params, name, &nudge(&1, direction, step, min, max)), rng}
      end)

    params
  end

  defp nudge(value, direction, step, min, max) do
    moved = (value + direction * step) |> max(min) |> min(max)
    if is_float(value), do: Float.round(moved * 1.0, 4), else: moved
  end

  ## Putting it together

  # Parameters are left at their defaults unless `--params` says to use the tuned ones.
  defp assemble(%{set: set, dir: dir, opts: opts}) do
    values = read(dir, "values.etf")
    params = if opts[:params], do: read(dir, "params.etf"), else: %{}

    archetypes =
      for {id, v} <- values, into: %{} do
        changed =
          for {k, x} <- get_in(params, [id, :params]) || [],
              x != Keyword.fetch!(PlayModel.defaults(), k),
              do: {k, x}

        {id, %{params: changed, value: v.value}}
      end

    path = set |> PlayModel.new(archetypes) |> PlayModel.save()
    info("saved #{path}")
  end

  ## Evaluation

  @arms [full: :both]

  defp eval(%{set: set, dir: dir, opts: opts, workers: workers}) do
    pools = read(dir, "pools.etf")
    pairs = Keyword.get(opts, :pairs, 60)
    model = PlayModel.load(set)
    ids = pools |> Map.keys() |> Enum.sort()

    jobs =
      for id <- ids, pair <- 1..pairs, first <- [0, 1] do
        rng = :rand.seed_s(:exsss, {id, pair, 23})
        {mine, rng} = pick(pools[id].eval, rng)
        {other, rng} = pick(ids, rng)
        {theirs, _} = pick(pools[other].eval, rng)
        {id, mine, theirs, id * 100_000 + pair * 10 + first, first}
      end

    info("#{length(jobs)} games per arm, #{length(@arms) + 1} arms")

    run_arm = fn arm_opts ->
      jobs
      |> Task.async_stream(
        fn {id, mine, theirs, seed, first} ->
          {id, play(mine, arm_opts.(mine), theirs, [], seed, first)}
        end,
        max_concurrency: workers,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, r} -> r end)
    end

    base = run_arm.(fn _ -> [] end)

    arms =
      for {arm, kind} <- @arms do
        {arm,
         run_arm.(fn deck ->
           case kind do
             :both -> [play_model: model]
             _ -> deck_arm(model, deck, kind)
           end
         end)}
      end

    report(ids, base, arms)
  end

  defp deck_arm(model, deck, kind) do
    options = PlayModel.options(model, deck)

    case kind do
      :value -> Keyword.take(options, [:consider_model])
      :params -> Keyword.delete(options, :consider_model)
    end
  end

  defp report(ids, base, arms) do
    crashes = fn rs -> Enum.count(rs, fn {_, r} -> r == :crash end) end

    info(
      "crashes: base #{crashes.(base)}, " <>
        Enum.map_join(arms, ", ", fn {a, rs} -> "#{a} #{crashes.(rs)}" end)
    )

    for {arm, results} <- arms do
      info("\n== #{arm}: win rate by archetype (baseline: both shared), change with 95% interval")
      pairs = Enum.zip(base, results)

      for id <- ids do
        line(Integer.to_string(id), for({{^id, b}, {_, r}} <- pairs, do: {score(r), score(b)}))
      end

      line("ALL", for({{_, b}, {_, r}} <- pairs, do: {score(r), score(b)}))
    end
  end

  defp line(label, rows) do
    n = length(rows)
    mean = fn f -> Enum.sum(Enum.map(rows, f)) / n end
    won = mean.(&elem(&1, 0))
    base = mean.(&elem(&1, 1))
    diffs = Enum.map(rows, fn {r, b} -> r - b end)
    d = Enum.sum(diffs) / n
    se = :math.sqrt(Enum.sum(Enum.map(diffs, &((&1 - d) * (&1 - d)))) / max(n - 1, 1) / n)

    info(
      "#{String.pad_leading(label, 4)} n=#{n} win #{pct(won)} base #{pct(base)} change #{signed(d)} +-#{pct(1.96 * se)}"
    )
  end

  ## Playing

  # The result of `a` (a deck, with options) against `b`, as `:win`, `:loss`, `:draw` or
  # `:crash`; `a` plays first in games where `first` is 0. The first seat plays when it
  # wins the coin toss and the second draws, so who goes first is not left to the toss.
  defp play(deck_a, opts_a, deck_b, opts_b, seed, first) do
    {decks, agents, me} =
      if first == 0,
        do: {[deck_a, deck_b], [{Rules, [play_or_draw: :play] ++ opts_a}, {Rules, opts_b}], 0},
        else: {[deck_b, deck_a], [{Rules, [play_or_draw: :play] ++ opts_b}, {Rules, opts_a}], 1}

    # A game that never ends (the engine loops inside a decision) is given up after a minute.
    task =
      Task.async(fn ->
        try do
          Game.play(decks, agents, seed: seed, max_decisions: 20_000).result
        rescue
          _ -> :crash
        end
      end)

    case Task.yield(task, 60_000) || Task.shutdown(task, :brutal_kill) do
      {:ok, %{winner: ^me}} -> :win
      {:ok, %{winner: nil}} -> :draw
      {:ok, %{winner: _}} -> :loss
      _ -> :crash
    end
  end

  defp score(:win), do: 1.0
  defp score(:draw), do: 0.5
  defp score(_), do: 0.0

  ## Files

  defp write(dir, name, term), do: File.write!(Path.join(dir, name), :erlang.term_to_binary(term))
  defp read(dir, name), do: dir |> Path.join(name) |> File.read!() |> :erlang.binary_to_term()

  defp info(text), do: Mix.shell().info(text)
  defp r(x), do: Float.round(x, 4)
  defp pct(x), do: "#{Float.round(100 * x, 1)}%"
  defp signed(x), do: "#{if x >= 0, do: "+", else: ""}#{Float.round(100 * x, 1)}%"
end
