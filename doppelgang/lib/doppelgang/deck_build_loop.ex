defmodule Doppelgang.DeckBuildLoop do
  @moduledoc """
  The per-deck part of the build stage. For every deck type (archetype) of the identify champion:
  its own builder params, its own student network (`Doppelgang.BuildStudent`) and its own deck
  value network (`Doppelgang.DeckModel`), used for the pools that lean clearly into the type
  (`Doppelgang.Builder.specialise/2`; by then the deck is known, `Doppelgang.DeckNets.route/2`).

  A type takes its turn (`Doppelgang.DeckLoop`: every type, longest waiting first, equal time, a
  little more for rare and weak types) in this order: focused practice (`Doppelgang.Practice`:
  some seats of drafted pods steered into the type, the others drafting normally) adds pools, the
  teacher's card examples and the type's games to its data, kept across the cycles; a challenger
  with the student and the deck value network fine-tuned on that data (`Doppelgang.DeckFit`, from
  the type's own networks or the shared ones, held-out by pod); then challengers with one or two
  params changed (`StageLoop.mutate_changed/4`) until the slice is spent.

  A challenger and the type's current builder (every other type keeping its own nets, the rest the
  shared ones) build the same drafted pools, with two seats of each pod steered into the type and
  the others drafting normally, and only the pools of the type count (`versus/7`): as in
  `Doppelgang.BuildLoop.versus/6` the challenger's deck from pool i plays the champion's from pool
  j and the champion's from i the challenger's from j, each going first, but j is any pool of the
  pod, so the decks are judged against the whole field, not mirrors. The play champion plays the
  games. Batches of pods until the 95% interval excludes 50% (99% at interim looks) or the cap;
  promoted only if significantly ahead, ahead again on fresh pods, and not significantly behind
  the shared builder alone.

  Nothing here knows an environment: the types come from the identify champion.
  """

  alias Doppelgang.{
    BuildLoop,
    Builder,
    DeckFit,
    DeckLoop,
    DeckNets,
    DeckSet,
    Pod,
    Practice,
    StageLoop
  }

  alias Doppelgang.TrainEnv

  @doc """
  Options: `env`, `dir` (the build stage's folder), `until` (seconds on `clock`), `workers`,
  `say`, `champions` (`%{stage => folder}`), `cycle`, `cycle_dir`, and sizes `batch` (pods, 12),
  `cap` (48), `confirm_pairs` (24), `min_slice` (seconds, 240),
  `practice_share` (of a turn, 0.3), `practice_pods` (a turn's most, 24), `focus` (practice seats
  steered, 3). Returns `%{archetypes: [%{id, label, attempts, promotions, gen, own, practice, waiting?}], skipped: why | nil}`.
  """
  def run(opts) do
    cfg = config(opts)
    champion = Path.join(cfg.dir, "champion")
    model = DeckLoop.identify_model(cfg)

    cond do
      not File.exists?(Path.join(champion, "params.etf")) -> skipped("no build champion yet")
      model == nil -> skipped("no archetype set")
      true -> train(cfg, champion, model)
    end
  end

  defp skipped(why), do: %{archetypes: [], skipped: why}

  defp config(opts) do
    Map.merge(DeckLoop.config(opts), %{
      batch: Keyword.get(opts, :batch, 12),
      cap: Keyword.get(opts, :cap, 48),
      confirm_pairs: Keyword.get(opts, :confirm_pairs, 24)
    })
  end

  defp train(cfg, champion, model) do
    ctx = TrainEnv.new(cfg.env, champions: cfg.champions)
    index = DeckNets.sync(cfg.cycle_dir, champion, model, DeckLoop.card_names(cfg), cfg.cycle)
    base = DeckNets.dir(champion)
    DeckSet.complete(cfg.env, :build, champion)
    shared = Builder.load(champion, [], decks: false)
    shared_hash = :erlang.phash2(shared.params)

    {weights, uncovered} =
      DeckLoop.plan(model, index, cfg.types, cfg.cover, DeckLoop.behind(cfg, model, index, base))

    entries =
      for id <-
            Enum.map(weights, fn {{_i, id}, _} -> id end) ++ Enum.map(uncovered, &elem(&1, 1)),
          into: %{} do
        {id,
         DeckLoop.ensure(base, id, index.labels[id], shared.params, shared_hash, %{
           student: shared.student,
           deck_value: shared.value
         })}
      end

    others = Map.merge(DeckLoop.existing(base, index), entries)

    env = %{
      ctx: ctx,
      shared: shared,
      index: index,
      base: base,
      drafters: BuildLoop.pods_drafters(ctx)
    }

    DeckLoop.run_turn(
      cfg,
      "build",
      model,
      index,
      base,
      weights,
      uncovered,
      fn {_i, id}, label ->
        e = entries[id]

        %{
          id: id,
          label: label,
          attempts: 0,
          promotions: 0,
          gen: e.meta.gen,
          own: DeckLoop.own(e),
          practice: nil
        }
      end,
      fn {i, id}, label, stop -> archetype(cfg, env, others, i, id, label, stop) end
    )
  end

  ## One archetype

  defp archetype(cfg, env, others, i, id, label, stop) do
    entry = Map.update!(others[id], :meta, &DeckNets.turn(&1, cfg.cycle))
    DeckNets.update_meta(env.base, id, fn _ -> entry.meta end)
    champion = Path.dirname(env.base)
    env = Map.put(env, :context, DeckNets.context(champion, id, cfg.champions))
    start = cfg.clock.()
    cfg.say.("  #{label}: generation #{entry.meta.gen}, until +#{round(stop - start)} s")
    state = %{entries: Map.put(others, id, entry), attempts: 0, promotions: 0}

    pe = %{
      index: env.index,
      i: i,
      drafter: env.drafters[0],
      builder: builder(env, state.entries),
      stage: :build,
      value: entry.deck_value || env.shared.value
    }

    p =
      DeckLoop.practice(
        cfg,
        env.ctx,
        pe,
        id,
        entry,
        env.base,
        start + (stop - start) * cfg.practice_share
      )

    state = %{state | entries: Map.put(state.entries, id, p.entry)}
    cfg.say.("    practice: +#{p.gained} pods of #{p.tried}; #{Practice.describe(p.data)}")

    state =
      if p.reachable do
        state |> network(cfg, env, i, id, stop, p.data) |> attempts(cfg, env, i, id, stop)
      else
        cfg.say.("    #{id}: no focused draft reached this type, moving on")
        state
      end

    entry = state.entries[id]
    line = Practice.describe(p.data)
    DeckNets.update_meta(env.base, id, fn meta -> Map.put(meta, :practice, line) end)

    %{
      id: id,
      label: label,
      attempts: state.attempts,
      promotions: state.promotions,
      gen: entry.meta.gen,
      own: DeckLoop.own(entry),
      practice: Practice.describe(p.data),
      pods: length(p.data.pods)
    }
  end

  # A challenger with the student, the deck value network and the card values fine-tuned on the
  # type's data.
  defp network(state, cfg, env, i, id, stop, data) do
    entry = state.entries[id]
    start_s = entry.student || env.shared.student
    start_v = entry.deck_value || env.shared.value
    start_c = entry[:card_value]
    stamp = DeckLoop.fit_stamp(data, :build, {start_s, start_v, start_c})

    cond do
      cfg.clock.() >= stop ->
        state

      entry.meta[:net_fit] == stamp ->
        cfg.say.("    #{id}: own networks: no new data since the last fit, skipped")

        state

      true ->
        seed = 90_000_000 + :erlang.phash2({:nets, id, entry.meta.attempt}, 100_000)
        {tr, he} = Practice.student_rows(data)

        student =
          DeckFit.student(start_s, tr, he,
            seed: seed,
            pools: Practice.pools(data),
            place: to_string(cfg.env),
            ratings: entry[:ratings]
          )

        value = DeckFit.deck_value(start_v, Practice.games(data), seed: seed)
        {pods, held} = Practice.split(data, :build)
        cards = card_value(cfg, start_c, pods, held)
        entry = %{entry | meta: Map.put(entry.meta, :net_fit, stamp)}
        DeckNets.update_meta(env.base, id, fn _ -> entry.meta end)
        state = %{state | entries: Map.put(state.entries, id, entry)}

        {cand, parts} =
          Enum.reduce([student: student, deck_value: value, card_value: cards], {entry, []}, fn
            {key, {:ok, net, info}}, {e, parts} ->
              {own(e, key, net),
               parts ++
                 [
                   "#{key} held-out loss #{r(info.before)} -> #{r(info.after)} (#{info.train} train)"
                 ]}

            {key, {:skip, why}}, {e, parts} ->
              cfg.say.("    #{id}: #{key} not refitted: #{why}")
              {e, parts}
          end)

        if parts == [] do
          state
        else
          what = "own networks: " <> Enum.join(parts, "; ")
          cfg.say.("    #{id}: #{what}")
          challenge(cfg, env, i, id, state, entry, cand, what, seed)
        end
    end
  end

  defp card_value(_cfg, nil, _pods, _held), do: {:skip, "no card values"}

  defp card_value(cfg, start, pods, held),
    do: DeckFit.card_value(start, DeckSet.cards(cfg.env, []), pods, held)

  # An entry's ratings are what its card values say.
  defp own(entry, :card_value, model),
    do: Map.merge(entry, %{card_value: model, ratings: DeckNets.ratings(model)})

  defp own(entry, key, net), do: Map.put(entry, key, net)

  defp attempts(state, cfg, env, i, id, stop) do
    if cfg.clock.() >= stop do
      state
    else
      case attempt(cfg, env, i, id, state) do
        nil ->
          cfg.say.("    #{id}: every change found was tried against these same nets, moving on")
          state

        state ->
          attempts(state, cfg, env, i, id, stop)
      end
    end
  end

  defp attempt(cfg, env, i, id, state) do
    entry = Map.update!(state.entries[id], :meta, &DeckNets.next_attempt/1)

    seed =
      90_000 + :erlang.phash2({:attempt, id, entry.meta.gen, entry.meta.attempt}, 100_000) * 10

    knobs = BuildLoop.knobs(%{builder: env.shared})
    propose = &StageLoop.mutate_changed(entry.params, knobs, &1, changes: 2, scale: 0.25)

    case DeckNets.challenger(entry, env.context, seed, propose) do
      nil ->
        nil

      {params, meta} ->
        entry = %{entry | meta: meta}
        what = "params #{inspect(params -- entry.params)}"
        challenge(cfg, env, i, id, state, entry, %{entry | params: params}, what, seed)
    end
  end

  defp challenge(cfg, env, i, id, state, entry, cand_entry, what, seed) do
    state = %{state | attempts: state.attempts + 1, entries: Map.put(state.entries, id, entry)}
    cand = builder(env, Map.put(state.entries, id, cand_entry))
    ref = builder(env, state.entries)
    result = sequential(cfg, env, cand, ref, i, seed)
    cfg.say.("    #{id}: challenger (#{what}) vs champion: #{StageLoop.describe(result)}")

    keep? =
      cfg.test_promote or
        (result.low > 0.5 and confirmed?(cfg, env, cand, ref, i, seed))

    if keep? do
      meta = DeckLoop.promoted(entry.meta, what, result)
      new = %{cand_entry | meta: Map.delete(meta, :tried)}
      DeckNets.put_entry(env.base, id, new)
      cfg.say.("    #{id}: PROMOTED #{what} -> generation #{meta.gen}")
      %{state | entries: Map.put(state.entries, id, new), promotions: state.promotions + 1}
    else
      cfg.say.("    #{id}: not promoted (#{what})")
      DeckNets.update_meta(env.base, id, fn _ -> entry.meta end)
      state
    end
  end

  # The shared builder with the per-deck nets of `entries` (in memory).
  defp builder(env, entries) do
    Builder.with_deck_nets(env.shared, %{
      table: env.index.table,
      ids: env.index.ids,
      labels: env.index.labels,
      entries: entries
    })
  end

  defp sequential(cfg, env, cand, ref, i, seed),
    do: DeckLoop.sequential(cfg, &versus(cfg, env, cand, ref, i, &1, &2), seed)

  defp confirmed?(cfg, env, cand, ref, i, seed) do
    r = versus(cfg, env, cand, ref, i, cfg.confirm_pairs, seed + 500_000)
    cfg.say.("      confirmation on fresh pods: #{StageLoop.describe(r)}")
    r.mean > 0.5
  end

  @doc """
  `cand` against `ref` (builders) on `pairs` drafted pods, two seats of each steered into
  archetype `i` (`Doppelgang.Practice.focus_seats/2`) and the others drafting normally; only the
  pools of archetype `i` count (a pool belongs to the archetype when its top share is at least
  `DeckNets.min_share/0`). Each such pool's decks, built by `cand` and by `ref`, play the decks
  `ref` and `cand` build from two other pools of the pod (`BuildLoop.unit/6`); a pair where both
  builders made the same decks is not played and is left out. A pod without a played pair is left
  out.
  """
  def versus(cfg, env, cand, ref, i, pairs, seed) do
    results =
      StageLoop.pmap(1..pairs, cfg.workers, nil, %{stage: :deck_build, seed: seed}, fn k ->
        pod_seed = seed * 1000 + k
        steered = Practice.focus_seats(pod_seed, 2)

        drafters =
          Map.new(env.drafters, fn {seat, d} ->
            {seat, if(seat in steered, do: Practice.focus_drafter(d, env.index, i), else: d)}
          end)

        drafts = Pod.draft(env.ctx, pod_seed, drafters)
        c = BuildLoop.builds(env.ctx, cand, drafts)
        r = BuildLoop.builds(env.ctx, ref, drafts)

        mine =
          for %{seat: seat, picks: picks} <- drafts,
              {^i, share} <- [DeckNets.top(env.index, Enum.map(picks, & &1.name))],
              share >= DeckNets.min_share(),
              do: seat

        units =
          for s <- mine,
              o <- Enum.uniq([1 + rem(pod_seed, 7), 1 + rem(pod_seed + 3, 7)]),
              j = rem(s + o, 8),
              not same?(c, r, s, j),
              do: BuildLoop.unit(env.ctx, c, r, s, j, pod_seed * 100 + s * 8 + j)

        if units == [],
          do: nil,
          else:
            {Enum.sum(Enum.map(units, &elem(&1, 0))) / length(units),
             Enum.reduce(
               Enum.map(units, &elem(&1, 1)),
               %{},
               &Map.merge(&2, &1, fn _, x, y -> x + y end)
             )}
      end)
      |> Enum.reject(&is_nil/1)

    DeckLoop.result(results)
  end

  defp same?(c, r, i, j),
    do: Enum.sort(c[i]) == Enum.sort(r[i]) and Enum.sort(c[j]) == Enum.sort(r[j])

  defp r(x), do: Float.round(x * 1.0, 4)
end
