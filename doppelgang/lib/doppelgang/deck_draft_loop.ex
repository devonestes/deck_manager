defmodule Doppelgang.DeckDraftLoop do
  @moduledoc """
  The per-deck part of the draft stage: for each archetype of the identify champion with a
  share of the format's decks, drafter params (`Doppelgang.DeckNets`) specialised from the shared
  draft champion's and used once a seat's pool leans clearly into the archetype (the params blend
  in as the pool commits).

  An archetype starts (generation 0) as a copy of the shared champion's params, refreshed to
  the shared champion's newest while it has no promotion. In the time its share of the budget
  allows (`DeckNets.weight/2`), attempts repeat: the params with one or two options changed
  (`StageLoop.mutate/4`) are a challenger; the champion's per-deck drafter and the challenger
  (the same shared drafter and every other archetype's params) draft the same pods with the
  seats swapped, and only games with a deck of the archetype in them count (`versus/7`):
  the challenger's decks are built by the build champion and played by the play champion.
  Batches of pods until the 95% interval excludes 50% (99% at interim looks) or the cap; promoted
  only if significantly ahead, ahead again on fresh pods, and not significantly behind the
  shared drafter alone.

  Nothing here knows an environment: the archetypes come from the identify champion.
  """

  alias Doppelgang.{ArchetypeModel, DeckModel, DeckNets, DraftLoop, Drafter, Environment}
  alias Doppelgang.{Pod, StageLoop, Trophy, TrainEnv}

  @doc """
  Options: `env`, `dir` (the draft stage's folder), `until` (seconds on `clock`), `workers`,
  `say`, `champions` (`%{stage => folder}`), `cycle`, `cycle_dir`, `min_share` (an
  archetype needs this share of the format's decks, default half the even share), and sizes
  `batch` (pods, 12), `cap` (48), `confirm_pairs` (24), `league_pairs` (24), `min_slice`
  (seconds, 90). Returns `%{archetypes: [%{id, label, attempts, promotions, gen}], skipped: why | nil}`.
  """
  def run(opts) do
    cfg = config(opts)
    champion = Path.join(cfg.dir, "champion")
    model = identify_model(cfg)

    cond do
      not File.exists?(Path.join(champion, "params.etf")) -> skipped("no draft champion yet")
      model == nil -> skipped("no archetype set")
      true -> train(cfg, champion, model)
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
      min_share: Keyword.get(opts, :min_share),
      batch: Keyword.get(opts, :batch, 12),
      cap: Keyword.get(opts, :cap, 48),
      confirm_pairs: Keyword.get(opts, :confirm_pairs, 24),
      league_pairs: Keyword.get(opts, :league_pairs, 24),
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

  defp train(cfg, champion, model) do
    ctx = TrainEnv.new(cfg.env, champions: cfg.champions)

    names =
      cfg.card_names ||
        cfg.env |> Environment.source() |> Environment.cards() |> Enum.map(& &1.name)

    index = DeckNets.sync(cfg.cycle_dir, champion, model, names, cfg.cycle)
    base = DeckNets.dir(champion)
    shared = Drafter.load(champion, decks: false)
    shared_hash = :erlang.phash2(shared.params)
    floor = cfg.min_share || 0.5 / model.k

    weights =
      for {a, i} <- Enum.with_index(model.archetypes),
          share = Map.get(a, :share) || 1.0 / model.k,
          share >= floor,
          index.ids[i] != nil do
        {{i, index.ids[i]}, DeckNets.weight(share * 100, Map.get(a, :strength))}
      end
      |> Enum.sort_by(fn {_, w} -> -w end)

    now = cfg.clock.()

    {slices, waiting} =
      DeckNets.turns(weights, max(cfg.until - now, 0), cfg.min_slice, fn {_i, id} ->
        cfg.cycle - (DeckNets.meta(base, id)[:last_cycle] || 0)
      end)

    cfg.say.(
      "per-deck draft: #{length(weights)} archetypes with a share of at least #{Float.round(floor * 100, 1)}% " <>
        "(of #{model.k}), #{round(max(cfg.until - now, 0))} s"
    )

    # The drafters in the pods are the shared one plus the per-deck params, all in memory.
    entries =
      for {{_i, id}, _} <- weights, into: %{} do
        {id, ensure(base, id, index.labels[id], shared, shared_hash)}
      end

    others = Map.merge(existing(base, index), entries)
    env = %{ctx: ctx, shared: shared, index: index, base: base, builder: DraftLoop.builder(ctx)}
    env = Map.put(env, :value, champion_value(champion))

    {results, _} =
      Enum.map_reduce(slices, now, fn {{i, id}, seconds}, start ->
        stop = start + seconds
        label = index.labels[id]

        result =
          if seconds < cfg.min_slice or cfg.clock.() >= min(stop, cfg.until) do
            cfg.say.(
              "  #{label}: #{round(seconds)} s is too little or already used up, shared drafter"
            )

            %{id: id, label: label, attempts: 0, promotions: 0, gen: entries[id].meta.gen}
          else
            archetype(cfg, env, others, i, id, label, min(stop, cfg.until))
          end

        {result, stop}
      end)

    waiting =
      for {_i, id} <- waiting do
        cfg.say.("  #{index.labels[id]}: waits for a later cycle")
        %{id: id, label: index.labels[id], attempts: 0, promotions: 0, gen: entries[id].meta.gen}
      end

    DeckNets.invalidate(base)
    %{archetypes: results ++ waiting, skipped: nil}
  end

  defp champion_value(champion) do
    file = Path.join(champion, "value.etf")
    if File.exists?(file), do: DeckModel.load(file), else: DeckModel.load()
  end

  # Every entry saved so far (other archetypes keep their params in the pods).
  defp existing(base, index) do
    for id <- Map.values(index.ids), e = DeckNets.entry(base, id), into: %{}, do: {id, e}
  end

  defp ensure(base, id, label, shared, shared_hash) do
    existing = DeckNets.entry(base, id)

    fresh = fn ->
      entry = %{
        params: shared.params,
        value: nil,
        meta:
          Map.merge(DeckNets.carried(existing), %{
            gen: 0,
            promotions: [],
            parent: nil,
            base: shared_hash,
            label: label
          })
      }

      DeckNets.put_entry(base, id, entry)
      entry
    end

    cond do
      existing == nil ->
        fresh.()

      existing.meta[:gen] in [0, nil] and existing.meta[:base] != shared_hash and
          existing.meta[:parent] == nil ->
        fresh.()

      true ->
        meta = Map.merge(%{gen: 0, promotions: []}, Map.put(existing.meta, :label, label))
        entry = %{existing | meta: meta}
        DeckNets.put_entry(base, id, entry)
        entry
    end
  end

  ## One archetype

  defp archetype(cfg, env, others, i, id, label, stop) do
    entry = Map.update!(others[id], :meta, &DeckNets.turn(&1, cfg.cycle))
    DeckNets.update_meta(env.base, id, fn _ -> entry.meta end)
    others = Map.put(others, id, entry)
    champion = Path.dirname(env.base)
    env = Map.put(env, :context, DeckNets.context(champion, id, cfg.champions))

    cfg.say.("  #{label}: generation #{entry.meta.gen}, until +#{round(stop - cfg.clock.())} s")

    state = %{entries: others, attempts: 0, promotions: 0}
    state = attempts(cfg, env, i, id, stop, state)
    entry = state.entries[id]

    %{
      id: id,
      label: label,
      attempts: state.attempts,
      promotions: state.promotions,
      gen: entry.meta.gen
    }
  end

  defp attempts(cfg, env, i, id, stop, state) do
    if cfg.clock.() >= stop do
      state
    else
      case attempt(cfg, env, i, id, state) do
        nil ->
          cfg.say.("    #{id}: every change found was tried against these same nets, moving on")
          state

        state ->
          attempts(cfg, env, i, id, stop, state)
      end
    end
  end

  defp attempt(cfg, env, i, id, state) do
    entry = Map.update!(state.entries[id], :meta, &DeckNets.next_attempt/1)

    seed =
      80_000 + :erlang.phash2({:attempt, id, entry.meta.gen, entry.meta.attempt}, 100_000) * 10

    knobs = DraftLoop.knobs(%{drafter: env.shared})

    propose =
      &StageLoop.mutate_changed(entry.params, knobs, &1, changes: 2, scale: 0.25)

    case DeckNets.challenger(entry, env.context, seed, propose) do
      nil -> nil
      {params, meta} -> challenge(cfg, env, i, id, state, %{entry | meta: meta}, params, seed)
    end
  end

  defp challenge(cfg, env, i, id, state, entry, params, seed) do
    state = %{state | attempts: state.attempts + 1}
    cand_entries = Map.put(state.entries, id, %{entry | params: params})
    cand = drafter(env, cand_entries)
    ref = drafter(env, state.entries)
    result = sequential(cfg, env, cand, ref, i, seed)
    what = "params #{inspect(params -- entry.params)}"
    cfg.say.("    #{id}: challenger (#{what}) vs champion: #{StageLoop.describe(result)}")

    keep? =
      cfg.test_promote or
        (result.low > 0.5 and confirmed?(cfg, env, cand, ref, i, seed) and
           league_ok?(cfg, env, cand, i, seed))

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

      new = %{entry | params: params, meta: Map.delete(meta, :tried)}
      DeckNets.put_entry(env.base, id, new)
      cfg.say.("    #{id}: PROMOTED #{what} -> generation #{meta.gen}")
      %{state | entries: Map.put(state.entries, id, new), promotions: state.promotions + 1}
    else
      cfg.say.("    #{id}: not promoted (#{what})")
      DeckNets.update_meta(env.base, id, fn _ -> entry.meta end)
      %{state | entries: Map.put(state.entries, id, entry)}
    end
  end

  # The shared drafter with the per-deck params of `entries` (in memory).
  defp drafter(env, entries) do
    nets = %{
      table: env.index.table,
      ids: env.index.ids,
      labels: env.index.labels,
      entries: entries
    }

    Drafter.with_deck_nets(env.shared, nets)
  end

  defp sequential(cfg, env, cand, ref, i, seed) do
    batches = max(div(cfg.cap, cfg.batch), 1)

    Enum.reduce_while(1..batches, [], fn k, acc ->
      b = versus(cfg, env, cand, ref, i, cfg.batch, seed + 1000 * k)
      acc = acc ++ [b]
      pooled = StageLoop.pool_batches(acc)
      wide = (pooled.high - pooled.low) / 2 * 2.576 / 1.96
      decided = pooled.mean - wide > 0.5 or pooled.mean + wide < 0.5
      if decided or k == batches, do: {:halt, pooled}, else: {:cont, acc}
    end)
  end

  defp confirmed?(cfg, env, cand, ref, i, seed) do
    r = versus(cfg, env, cand, ref, i, cfg.confirm_pairs, seed + 500_000)
    cfg.say.("      confirmation on fresh pods: #{StageLoop.describe(r)}")
    r.mean > 0.5
  end

  # Not significantly behind the shared drafter alone.
  defp league_ok?(cfg, env, cand, i, seed) do
    alone = Drafter.with_deck_nets(env.shared, nil)
    r = versus(cfg, env, cand, alone, i, cfg.league_pairs, seed + 700_000)
    cfg.say.("      league: vs the shared drafter: #{StageLoop.describe(r)}")
    r.high >= 0.5
  end

  @doc """
  `cand` against `ref` (drafters) in `pairs` pods of the same packs, seats swapped; only the
  games with a deck of archetype `i` in them count (a deck belongs to the archetype when its top
  share is at least `DeckNets.min_share/0`). A pod without such a game is left out.
  """
  def versus(cfg, env, cand, ref, i, pairs, seed) do
    results =
      StageLoop.pmap(1..pairs, cfg.workers, nil, %{stage: :deck_draft, seed: seed}, fn k ->
        pod_seed = seed * 1000 + k
        rows = for swap <- [0, 1], do: pod(env, cand, ref, i, pod_seed, swap)
        results = List.flatten(rows)

        if results == [],
          do: nil,
          else:
            {Enum.sum(Enum.map(results, &Trophy.points/1)) / length(results),
             Enum.frequencies(results)}
      end)
      |> Enum.reject(&is_nil/1)

    if results == [] do
      %{mean: 0.5, low: 0.0, high: 1.0, pairs: 0, tally: %{}}
    else
      StageLoop.result(
        Enum.map(results, &elem(&1, 0)),
        Enum.reduce(
          Enum.map(results, &elem(&1, 1)),
          %{},
          &Map.merge(&2, &1, fn _, x, y -> x + y end)
        )
      )
    end
  end

  defp pod(env, cand, ref, i, seed, swap) do
    {c_seats, r_seats} =
      if swap == 0, do: {[0, 2, 4, 6], [1, 3, 5, 7]}, else: {[1, 3, 5, 7], [0, 2, 4, 6]}

    drafters = Map.merge(Map.new(c_seats, &{&1, cand}), Map.new(r_seats, &{&1, ref}))
    drafts = Pod.draft(env.ctx, seed, drafters)
    decks = Pod.decks(env.ctx, drafts, Map.new(0..7, &{&1, env.builder}))

    mine =
      for {seat, cards} <- decks,
          {^i, share} <- [DeckNets.top(env.index, cards)],
          share >= DeckNets.min_share(),
          do: seat

    for c <- c_seats, r <- r_seats, c in mine or r in mine do
      Pod.play(env.ctx, decks[c], decks[r], seed * 100 + c * 10 + r, rem(c + r + swap, 2))
    end
  end
end
