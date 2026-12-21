defmodule Doppelgang.DeckPlayLoop do
  @moduledoc """
  The per-deck part of the play stage (a net is judged against the whole field, `field_match/6`): for each archetype of the identify champion with enough
  decks on the play stage's test bed, a play net (`Doppelgang.DeckNets`: params and a value
  network) specialised from the shared play champion and trained on the games of that
  archetype's decks alone.

  Each archetype starts (generation 0) as a copy of the shared champion, refreshed to the
  shared champion's newest while it has no promotion of its own. Then, in the time the
  archetype's share of the budget allows (`DeckNets.weight/2`: more decks and stronger decks
  first), attempts repeat:

    * a challenger with the champion's value network refitted from the champion's own
      self-play on the archetype's decks (kept as a challenger only if it predicts held-out
      positions better);
    * a challenger with the best of a few mutated parameter sets (`PlayLoop.mutate/3`), chosen by
      a short match against the champion;
    * each challenger and the archetype's champion pilot the same decks of the archetype
      against the same decks drawn from the whole test bed (every archetype, the opponent
      always piloted by the shared champion, `field_match/6`), seats swapped, in batches until its 95% interval excludes 50% (99% at
      interim looks) or the cap; it is promoted only if significantly ahead, ahead again on
      fresh games, and not significantly behind the shared champion.

  An archetype with fewer than `min_decks` decks has no net of its own: its decks are played by
  the shared champion. Deadline: no attempt starts or goes on past `until`.
  """

  alias Doppelgang.{ArchetypeModel, DeckNets, Environment, PlayLoop, Trophy, Value}
  alias Doppelgang.Agents.Tactics

  @doc """
  Options: `env`, `dir` (the play stage's folder: `champion/`, `decks.etf`), `until` (seconds on
  `clock`), `workers`, `say`, `champions` (`%{stage => folder}`, for the identify champion),
  `cycle`, `cycle_dir` (where the identity registry is kept; default the parent of `dir`),
  and the sizes `min_decks`, `variants`, `screen_pairs`, `batch`, `cap`, `confirm_pairs`,
  `league_pairs`, `value_games`, `epochs`, `min_slice` (seconds). Returns
  `%{archetypes: [%{id, label, decks, attempts, promotions, gen}], skipped: reason | nil}`.
  """
  def run(opts) do
    cfg = config(opts)
    champion = Path.join(cfg.dir, "champion")
    bed = read(Path.join(cfg.dir, "decks.etf"))
    model = identify_model(cfg)

    cond do
      not File.exists?(Path.join(champion, "params.etf")) -> skipped("no play champion yet")
      model == nil -> skipped("no archetype set")
      bed == nil -> skipped("no test bed")
      true -> train(cfg, champion, model, bed)
    end
  end

  defp skipped(why), do: %{archetypes: [], skipped: why}

  defp config(opts) do
    dir = Keyword.fetch!(opts, :dir)

    %{
      env: Keyword.fetch!(opts, :env),
      set: to_string(Keyword.fetch!(opts, :env)),
      dir: dir,
      cycle_dir: Keyword.get(opts, :cycle_dir, Path.dirname(dir)),
      cycle: Keyword.get(opts, :cycle, 1),
      champions: Keyword.get(opts, :champions, %{}),
      clock: Keyword.get(opts, :clock, fn -> System.monotonic_time(:second) end),
      until: Keyword.fetch!(opts, :until),
      workers: Keyword.get(opts, :workers, 4),
      say: Keyword.get(opts, :say, &IO.puts/1),
      min_decks: Keyword.get(opts, :min_decks, 4),
      variants: Keyword.get(opts, :variants, 3),
      screen_pairs: Keyword.get(opts, :screen_pairs, 40),
      batch: Keyword.get(opts, :batch, 60),
      cap: Keyword.get(opts, :cap, 240),
      confirm_pairs: Keyword.get(opts, :confirm_pairs, 120),
      league_pairs: Keyword.get(opts, :league_pairs, 100),
      value_games: Keyword.get(opts, :value_games, 40),
      epochs: Keyword.get(opts, :epochs, 12),
      min_slice: Keyword.get(opts, :min_slice, 90),
      card_names: Keyword.get(opts, :card_names),
      test_promote: Keyword.get(opts, :test_promote, false)
    }
  end

  defp identify_model(cfg) do
    files = [
      cfg.champions[:identify] && Path.join(cfg.champions[:identify], "model.etf"),
      ArchetypeModel.path(cfg.set)
    ]

    case Enum.find(files, &(&1 && File.exists?(&1))) do
      nil -> nil
      file -> ArchetypeModel.load(file)
    end
  end

  defp train(cfg, champion, model, bed) do
    names =
      cfg.card_names ||
        cfg.env |> Environment.source() |> Environment.cards() |> Enum.map(& &1.name)

    index = DeckNets.sync(cfg.cycle_dir, champion, model, names, cfg.cycle)
    base = DeckNets.dir(champion)
    shared = shared(champion)

    groups =
      for(
        key <- [:trophy, :low],
        side <- [:train, :eval],
        d <- get_in(bed, [Access.key(key, %{}), Access.key(side, [])]),
        do: d
      )
      |> Enum.group_by(fn d ->
        {i, share} = DeckNets.top(index, d.cards)
        if share >= DeckNets.min_share(), do: i
      end)
      |> Map.delete(nil)
      |> Enum.filter(fn {i, decks} -> length(decks) >= cfg.min_decks and index.ids[i] != nil end)

    weights =
      for {i, decks} <- groups,
          do:
            {{i, decks},
             DeckNets.weight(length(decks), model.archetypes |> Enum.at(i) |> Map.get(:strength))}

    weights = Enum.sort_by(weights, fn {_, w} -> -w end)
    now = cfg.clock.()

    {slices, waiting} =
      DeckNets.turns(weights, max(cfg.until - now, 0), cfg.min_slice, fn {i, _} ->
        cfg.cycle - (DeckNets.meta(base, index.ids[i])[:last_cycle] || 0)
      end)

    cfg.say.(
      "per-deck play: #{length(groups)} archetypes with at least #{cfg.min_decks} test-bed decks " <>
        "(of #{model.k}), #{round(max(cfg.until - now, 0))} s"
    )

    field =
      for key <- [:trophy, :low],
          side <- [:train, :eval],
          d <- get_in(bed, [Access.key(key, %{}), Access.key(side, [])]),
          do: d

    cfg = Map.put(cfg, :field, field)

    {results, _} =
      Enum.map_reduce(slices, now, fn {{i, decks}, seconds}, start ->
        stop = start + seconds
        id = index.ids[i]
        label = index.labels[id]

        result =
          if seconds < cfg.min_slice or cfg.clock.() >= min(stop, cfg.until) do
            cfg.say.(
              "  #{label}: #{round(seconds)} s is too little or already used up, shared net"
            )

            %{id: id, label: label, decks: length(decks), attempts: 0, promotions: 0, gen: nil}
          else
            archetype(cfg, base, shared, id, label, decks, min(stop, cfg.until))
          end

        {result, stop}
      end)

    waiting =
      for {i, decks} <- waiting do
        label = index.labels[index.ids[i]]
        cfg.say.("  #{label}: waits for a later cycle")

        %{
          id: index.ids[i],
          label: label,
          decks: length(decks),
          attempts: 0,
          promotions: 0,
          gen: nil
        }
      end

    DeckNets.invalidate(base)
    %{archetypes: results ++ waiting, skipped: nil}
  end

  defp shared(champion) do
    params = champion |> Path.join("params.etf") |> read()
    value_file = Path.join(champion, "value.etf")

    %{
      params: params,
      value: Value.load(value_file),
      hash: :erlang.phash2({params, File.read!(value_file)})
    }
  end

  ## One archetype

  defp archetype(cfg, base, shared, id, label, decks, stop) do
    entry =
      base
      |> ensure(id, label, decks, shared)
      |> Map.update!(:meta, &DeckNets.turn(&1, cfg.cycle))

    DeckNets.update_meta(base, id, fn _ -> entry.meta end)
    context = DeckNets.context(Path.dirname(base), id, cfg.champions)
    cfg = Map.put(cfg, :context, context)

    cfg.say.(
      "  #{label}: #{length(decks)} decks, generation #{entry.meta.gen}, until +#{round(stop - cfg.clock.())} s"
    )

    state = %{entry: entry, attempts: 0, promotions: 0}
    state = attempts(cfg, base, shared, id, decks, stop, state)

    %{
      id: id,
      label: label,
      decks: length(decks),
      attempts: state.attempts,
      promotions: state.promotions,
      gen: state.entry.meta.gen
    }
  end

  defp attempts(cfg, base, shared, id, decks, stop, state) do
    if cfg.clock.() >= stop do
      state
    else
      state = attempt(cfg, base, shared, id, decks, stop, %{state | attempts: state.attempts + 1})
      attempts(cfg, base, shared, id, decks, stop, state)
    end
  end

  # The archetype's entry: a copy of the shared champion for a new one (or of its parent, if
  # the identity sync started one), refreshed to the shared champion while it has no promotion.
  defp ensure(base, id, label, decks, shared) do
    existing = DeckNets.entry(base, id)

    fresh = fn parent_meta ->
      meta =
        %{gen: 0, promotions: [], parent: nil}
        |> Map.merge(DeckNets.carried(existing))
        |> Map.merge(parent_meta)

      entry = %{
        params: shared.params,
        value: shared.value,
        meta: Map.merge(meta, %{base: shared.hash, label: label, decks: length(decks)})
      }

      DeckNets.put_entry(base, id, entry)
      entry
    end

    cond do
      existing == nil ->
        fresh.(%{})

      existing.meta[:gen] in [0, nil] and existing.meta[:base] != shared.hash and
          existing.meta[:parent] == nil ->
        fresh.(%{})

      true ->
        meta = Map.merge(%{gen: 0, promotions: []}, existing.meta)
        meta = Map.merge(meta, %{label: label, decks: length(decks)})
        entry = %{existing | meta: meta, value: existing.value || shared.value}
        DeckNets.put_entry(base, id, entry)
        entry
    end
  end

  defp attempt(cfg, base, shared, id, decks, stop, state) do
    entry = Map.update!(state.entry, :meta, &DeckNets.next_attempt/1)
    state = %{state | entry: entry}
    DeckNets.update_meta(base, id, fn _ -> entry.meta end)

    seed =
      70_000_000 +
        :erlang.phash2({:attempt, id, entry.meta.gen, entry.meta.attempt}, 1_000_000) * 100

    bed = %{decks: decks, field: cfg.field, opp: played(shared.params, shared.value)}
    ref = played(entry.params, entry.value)
    open? = fn -> cfg.clock.() < stop end

    value_challenger =
      if open?.(), do: tune_value(cfg, bed, entry, seed, id) |> List.wrap(), else: []

    {param_challenger, meta} =
      if open?.(), do: tune_params(cfg, bed, entry, ref, seed), else: {[], entry.meta}

    state = %{state | entry: %{entry | meta: meta}}
    DeckNets.update_meta(base, id, fn _ -> meta end)

    Enum.reduce(value_challenger ++ param_challenger, state, fn {what, params, value}, st ->
      if open?.(),
        do: challenge(cfg, base, shared, id, bed, st, what, params, value, seed),
        else: st
    end)
  end

  defp played(params, value),
    do: Tactics.migrate(Keyword.delete(params, :perturb)) ++ [consider_model: value]

  # Batches of `batch` pairs until the interval excludes 50% (99% at interim looks) or `cap`.
  defp sequential(cfg, bed, cand, ref, seed) do
    batches = max(div(cfg.cap, cfg.batch), 1)

    Enum.reduce_while(1..batches, [], fn k, acc ->
      acc = acc ++ [field_match(cfg, bed, cand, ref, cfg.batch, seed + k)]
      pooled = PlayLoop.pool_batches(acc)
      wide = (pooled.high - pooled.low) / 2 * 2.576 / 1.96
      decided = pooled.mean - wide > 0.5 or pooled.mean + wide < 0.5
      if decided or k == batches, do: {:halt, pooled}, else: {:cont, acc}
    end)
  end

  @doc """
  `cand` against `ref` piloting the archetype's decks (`bed.decks`) against the whole field
  (`bed.field`, every archetype, as often as the test bed has them), the opponent always piloted
  by `bed.opp`. A pair is one archetype deck against one field deck, on the play and on the
  draw; `cand` and `ref` pilot the same deck against the same opponent with the same seeds, and
  the pair's score is `0.5 + (cand's points - ref's points) / 2`, so 50% is no difference.
  """
  def field_match(cfg, bed, cand, ref, pairs, seed) do
    rows =
      Doppelgang.StageLoop.pmap(
        1..pairs,
        cfg.workers,
        nil,
        %{stage: :deck_play, seed: seed},
        fn i ->
          rng = :rand.seed_s(:exsss, {seed, i, 53})
          {d, rng} = pick(bed.decks, rng)
          {o, _} = pick(bed.field, rng)
          game_seed = seed * 10_000 + i

          for first <- [0, 1] do
            {Trophy.play(d.cards, cand, o.cards, bed.opp, game_seed, first),
             Trophy.play(d.cards, ref, o.cards, bed.opp, game_seed, first)}
          end
        end
      )
      |> Enum.reject(&is_nil/1)

    scores =
      for pair <- rows do
        {c, r} =
          {Enum.sum(for {x, _} <- pair, do: Trophy.points(x)),
           Enum.sum(for {_, y} <- pair, do: Trophy.points(y))}

        0.5 + (c - r) / 4
      end

    tally = rows |> List.flatten() |> Enum.map(&elem(&1, 0)) |> Enum.frequencies()

    if scores == [],
      do: %{mean: 0.5, low: 0.0, high: 1.0, pairs: 0, tally: tally},
      else: Doppelgang.StageLoop.result(scores, tally)
  end

  defp pick(list, rng) do
    {k, rng} = :rand.uniform_s(length(list), rng)
    {Enum.at(list, k - 1), rng}
  end

  # The best of a few mutated parameter sets by a short match against the champion, if ahead.
  defp tune_params(cfg, bed, entry, ref, seed) do
    {variants, entry} =
      Enum.flat_map_reduce(1..cfg.variants, entry, fn k, entry ->
        propose = &PlayLoop.mutate(entry.params, &1)

        case DeckNets.challenger(entry, cfg.context, seed + k, propose) do
          nil -> {[], entry}
          {params, meta} -> {[{k, params}], %{entry | meta: meta}}
        end
      end)

    scored =
      for {k, params} <- variants do
        r =
          field_match(cfg, bed, played(params, entry.value), ref, cfg.screen_pairs, seed + 10 + k)

        {r.mean, params}
      end

    {best, params} = Enum.max_by(scored, &elem(&1, 0), fn -> {0.0, nil} end)

    if params != nil and (best > 0.5 or cfg.test_promote),
      do:
        {[{"parameter variant #{inspect(params -- entry.params)}", params, entry.value}],
         entry.meta},
      else: {[], entry.meta}
  end

  # The champion's value network carried on from its own self-play on the archetype's decks;
  # a challenger only if it predicts the held-out positions better.
  defp tune_value(cfg, bed, entry, seed, id) do
    agent = Tactics.migrate(entry.params) ++ [consider_model: entry.value]

    pool = %{trophy: %{train: bed.decks ++ bed.decks ++ bed.decks ++ bed.field, eval: []}}

    data =
      Trophy.selfplay(pool, agent, cfg.value_games,
        workers: cfg.workers,
        seed: seed + 50,
        archetype: cfg.set
      )

    conditioned? = Map.has_key?(entry.value, :archetype)
    f = length(Value.names())
    pick = fn pack -> if conditioned?, do: pack, else: Value.slice(pack, f) end

    {train, held, test} =
      {pick.(data.train) |> Value.restrict(entry.value),
       pick.(data.held) |> Value.restrict(entry.value), pick.(data.test)}

    if train.n < 100 or held.n == 0 or test.n == 0 do
      cfg.say.("    #{id}: value net kept (#{train.n} train positions, too few)")
      nil
    else
      new =
        Value.train(train,
          model: :mlp,
          start: entry.value,
          epochs: cfg.epochs,
          rate: 0.0005,
          validation: held
        )
        |> then(
          &Map.merge(&1, Map.take(entry.value, [:names, :picks, :columns, :archetype, :student]))
        )

      {before, after_} =
        {Value.evaluate(entry.value, test).log_loss, Value.evaluate(new, test).log_loss}

      cfg.say.(
        "    #{id}: value net refit on #{train.n} positions, held-out log loss #{r(before)} -> #{r(after_)}"
      )

      if after_ < before - 0.002, do: {"refitted value network", entry.params, new}
    end
  end

  defp challenge(cfg, base, shared, id, bed, state, what, params, value, seed) do
    entry = state.entry
    cand = played(params, value)
    ref = played(entry.params, entry.value)
    result = sequential(cfg, bed, cand, ref, seed + 100)
    cfg.say.("    #{id}: challenger (#{what}) vs champion: #{Trophy.describe(result)}")

    keep? =
      cfg.test_promote or
        (result.low > 0.5 and confirmed?(cfg, bed, cand, ref, seed) and
           league_ok?(cfg, bed, cand, shared, seed))

    if keep? do
      meta = entry.meta

      meta = %{
        meta
        | gen: meta.gen + 1,
          promotions:
            meta.promotions ++
              [
                %{
                  gen: meta.gen + 1,
                  what: what,
                  mean: result.mean,
                  low: result.low,
                  pairs: result.pairs
                }
              ]
      }

      new = %{params: params, value: value, meta: Map.delete(meta, :tried)}
      DeckNets.put_entry(base, id, new)
      cfg.say.("    #{id}: PROMOTED #{what} -> generation #{meta.gen}")
      %{state | entry: new, promotions: state.promotions + 1}
    else
      cfg.say.("    #{id}: not promoted (#{what})")
      state
    end
  end

  defp confirmed?(cfg, bed, cand, ref, seed) do
    r = field_match(cfg, bed, cand, ref, cfg.confirm_pairs, seed + 300)
    cfg.say.("      confirmation on fresh games: #{Trophy.describe(r)}")
    r.mean > 0.5
  end

  # Not significantly behind the shared champion.
  defp league_ok?(cfg, bed, cand, shared, seed) do
    opp = played(shared.params, shared.value)

    if quiet(cand) == quiet(opp) do
      true
    else
      r = field_match(cfg, bed, cand, opp, cfg.league_pairs, seed + 400)
      cfg.say.("      league: vs the shared champion: #{Trophy.describe(r)}")
      r.high >= 0.5
    end
  end

  defp quiet(opts), do: Keyword.delete(opts, :perturb)

  defp read(file) do
    if File.exists?(file), do: file |> File.read!() |> :erlang.binary_to_term()
  end

  defp r(x), do: Float.round(x * 1.0, 4)
end
