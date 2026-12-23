defmodule Doppelgang.DeckDraftLoop do
  @moduledoc """
  The per-deck part of the draft stage. For every deck type (archetype) of the identify champion:
  its own drafter params and its own pick network (`Doppelgang.DeckNets` entry), which take over
  from the shared drafter as the draft heads for the type. Which type a seat is heading for is
  asked afresh at every pick by the draft router (`Doppelgang.DraftRouter`, fine-tuned here every
  turn on normal drafts; the mixture rule only where there is no router), the pick scores and
  the params blending as `(1 - sum p) * shared + sum p_i * type i's` (the router's chance of
  "unclear" and of types without nets stays with the shared drafter).

  A turn of the loop:

    1. the router is fine-tuned on fresh normal pods (it keeps the old router unless held-out
       pods improve) and measured (`Doppelgang.RouterWatch`: held-out loss, confidence and
       accuracy at picks 5, 10 and 20, how many types got a meaningful share of the decks);
    2. each type takes turns (`Doppelgang.DeckLoop`: every type, longest waiting first, equal
       time, a little more for rare and weak types): focused practice (`Doppelgang.Practice`: some
       seats steered into the type, the rest drafting normally) adds pools, own picks and teacher
       labels (the draft replayed with other cards forced, the deck judged by the type's own deck
       value network) to the type's data, kept across the cycles; then a challenger with the pick
       network fine-tuned on that data (`Doppelgang.DeckFit.pick/5`, from the type's own or the
       shared network, held-out by pod), then challengers with one or two params changed
       (`StageLoop.mutate_changed/4`) until the slice is spent;
    3. a challenger and the type's champion draft the same pods with the seats swapped, one seat of
       each side steered into the type (the same for both) and the other seats drafting normally;
       the challenger's decks are built by the build champion and played by the play champion, and
       only games with a deck of the type count (`versus/7`). Batches of pods until the 95%
       interval excludes 50% (99% at interim looks) or the cap; promoted only if significantly
       ahead, ahead again on fresh pods, and not significantly behind the shared drafter alone.

  Nothing here knows an environment: the types come from the identify champion.
  """

  alias Doppelgang.{DeckLoop, DeckModel, DeckFit, DeckNets, DraftLoop, DraftRouter, Drafter}
  alias Doppelgang.{Pod, Practice, RouterWatch, StageLoop, Trophy, TrainEnv}

  @doc """
  Options: `env`, `dir` (the draft stage's folder), `until` (seconds on `clock`), `workers`,
  `say`, `champions` (`%{stage => folder}`), `cycle`, `cycle_dir`, and sizes `batch` (pods, 12),
  `cap` (48), `confirm_pairs` (24), `league_pairs` (24), `min_slice` (seconds, 240),
  `practice_share` (of a turn, 0.3), `practice_pods` (a turn's most, 24), `router_share` (of the
  per-deck time, 0.15) and `router_pods` (pods a turn, 60), `focus` (practice seats steered, 3).
  Returns `%{archetypes: [%{id, label, attempts, promotions, gen, own, practice, waiting?}], skipped: why | nil, router: report | nil}`.
  """
  def run(opts) do
    cfg = config(opts)
    champion = Path.join(cfg.dir, "champion")
    model = DeckLoop.identify_model(cfg)

    cond do
      not File.exists?(Path.join(champion, "params.etf")) -> skipped("no draft champion yet")
      model == nil -> skipped("no archetype set")
      true -> train(cfg, champion, model)
    end
  end

  defp skipped(why), do: %{archetypes: [], skipped: why, router: nil}

  defp config(opts) do
    Map.merge(DeckLoop.config(opts), %{
      batch: Keyword.get(opts, :batch, 12),
      cap: Keyword.get(opts, :cap, 48),
      confirm_pairs: Keyword.get(opts, :confirm_pairs, 24),
      league_pairs: Keyword.get(opts, :league_pairs, 24),
      router_share: Keyword.get(opts, :router_share, 0.15),
      router_pods: Keyword.get(opts, :router_pods, 60)
    })
  end

  defp train(cfg, champion, model) do
    ctx = TrainEnv.new(cfg.env, champions: cfg.champions)
    index = DeckNets.sync(cfg.cycle_dir, champion, model, DeckLoop.card_names(cfg), cfg.cycle)
    base = DeckNets.dir(champion)
    shared = Drafter.load(champion, decks: false)
    shared_hash = :erlang.phash2(shared.params)

    {weights, uncovered} =
      DeckLoop.plan(model, index, cfg.types, cfg.cover, DeckLoop.behind(cfg, model, index, base))

    entries =
      for id <-
            Enum.map(weights, fn {{_i, id}, _} -> id end) ++ Enum.map(uncovered, &elem(&1, 1)),
          into: %{} do
        {id,
         DeckLoop.ensure(base, id, index.labels[id], shared.params, shared_hash, %{
           pick: shared.net
         })}
      end

    others = Map.merge(DeckLoop.existing(base, index), entries)

    env = %{
      ctx: ctx,
      shared: shared,
      index: index,
      base: base,
      builder: DraftLoop.builder(ctx),
      value: champion_value(champion),
      router: DeckNets.router(base) || DraftRouter.load(cfg.env)
    }

    now = cfg.clock.()
    env = router_phase(cfg, env, others, now + (cfg.until - now) * cfg.router_share)

    result =
      DeckLoop.run_turn(
        cfg,
        "draft",
        model,
        index,
        base,
        weights,
        uncovered,
        fn {_i, id}, label -> idle(id, label, entries[id]) end,
        fn {i, id}, label, stop -> archetype(cfg, env, others, i, id, label, stop) end
      )

    Map.put(result, :router, env.report)
  end

  defp idle(id, label, entry),
    do: %{
      id: id,
      label: label,
      attempts: 0,
      promotions: 0,
      gen: entry.meta.gen,
      own: DeckLoop.own(entry),
      practice: nil
    }

  defp champion_value(champion) do
    file = Path.join(champion, "value.etf")
    if File.exists?(file), do: DeckModel.load(file), else: DeckModel.load()
  end

  ## The router

  # Normal, unsteered pods (every seat drafting as the table's drafter does) give the router fresh
  # rows every turn: `DraftRouter.fine_tune/3` carries on from the environment's router (the one
  # saved with the draft champion, else `DraftRouter.load/1`'s: the base router) and keeps the
  # old one unless held-out pods improve. A router, once there is one, is used whatever the
  # mixture rule would do. The measurement of `Doppelgang.RouterWatch` is logged and kept for
  # progress.md, so a collapse onto a few decks shows.
  defp router_phase(cfg, env, entries, until) do
    index = env.index
    table = index.table
    counter = Path.join([cfg.cycle_dir, "decknets", "data", "router", "next.etf"])
    next = read_counter(counter)
    drafter = drafter(env, entries)
    base_seed = 5_000_000 + next
    cards_total = 3 * env.ctx.pack_size

    pods =
      Stream.iterate(0, &(&1 + cfg.workers))
      |> Enum.reduce_while([], fn n0, acc ->
        if n0 >= cfg.router_pods or cfg.clock.() >= until do
          {:halt, acc}
        else
          n = min(cfg.workers, cfg.router_pods - n0)

          got =
            StageLoop.pmap(
              1..n,
              cfg.workers,
              nil,
              %{stage: :router, seed: base_seed + n0},
              fn j ->
                seed = base_seed + n0 + j
                drafts = Pod.draft(env.ctx, seed, Map.new(0..7, &{&1, drafter}))
                decks = Pod.decks(env.ctx, drafts, Map.new(0..7, &{&1, env.builder}))

                for %{seat: seat, picks: picks, packs: packs} <- drafts do
                  %{
                    pod: seed,
                    packs: Enum.map(packs, fn pack -> Enum.map(pack, & &1.name) end),
                    picks: Enum.map(picks, & &1.name),
                    deck: decks[seat]
                  }
                end
              end
            )
            |> Enum.reject(&is_nil/1)

          {:cont, acc ++ got}
        end
      end)

    seats = List.flatten(pods)
    write_counter(counter, next + length(pods) + cfg.workers)
    start = env.router

    router =
      if seats == [] do
        cfg.say.("  router: no normal pods in the time, kept as it was")
        start
      else
        # A list of pods, oldest first: `fine_tune/3` holds out the last quarter, the pods
        # `RouterWatch` then measures on.
        rows_by_pod =
          for {_pod, ss} <- seats |> Enum.group_by(& &1.pod) |> Enum.sort(),
              do:
                Enum.flat_map(
                  ss,
                  &DraftRouter.rows(table, &1.packs, &1.picks, &1.deck, cards_total: cards_total)
                )

        {tuned, report} = DraftRouter.fine_tune(start, rows_by_pod, seed: next)
        if report, do: cfg.say.("  router fine-tune: #{inspect(report, limit: 12)}")
        if tuned, do: DeckNets.put_router(env.base, tuned)
        tuned
      end

    watch = RouterWatch.measure(router, table, seats, cards_total: cards_total)
    RouterWatch.record(cfg.cycle_dir, cfg.cycle, watch)
    cfg.say.("  " <> RouterWatch.describe(watch))
    Map.merge(env, %{router: router, report: watch})
  end

  defp read_counter(file) do
    if File.exists?(file), do: file |> File.read!() |> :erlang.binary_to_term(), else: 0
  rescue
    _ -> 0
  end

  defp write_counter(file, n) do
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, :erlang.term_to_binary(n))
  end

  ## One archetype

  defp nets(env, entries),
    do: %{
      table: DraftRouter.prepare(env.index.table),
      ids: env.index.ids,
      labels: env.index.labels,
      entries: entries,
      router: env.router
    }

  # The shared drafter with the per-deck nets of `entries` (in memory).
  defp drafter(env, entries), do: Drafter.with_deck_nets(env.shared, nets(env, entries))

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
      drafter: drafter(env, state.entries),
      builder: env.builder,
      stage: :draft,
      value: DeckLoop.value_for(cfg.champions, id, env.value)
    }

    p =
      DeckLoop.practice(
        cfg,
        env.ctx,
        pe,
        id,
        state.entries[id],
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

  # A challenger with the pick network fine-tuned on the type's data.
  defp network(state, cfg, env, i, id, stop, data) do
    entry = state.entries[id]
    start = entry.pick || env.shared.net
    stamp = DeckLoop.fit_stamp(data, :draft, start)

    cond do
      cfg.clock.() >= stop ->
        state

      entry.meta[:pick_fit] == stamp ->
        cfg.say.("    #{id}: pick network: no new data since the last fit, skipped")
        state

      true ->
        {train, held} = Practice.pick_rows(data)
        seed = 80_000_000 + :erlang.phash2({:pick, id, entry.meta.attempt}, 100_000)
        fit = DeckFit.pick(env.ctx.cards, start, train, held, seed: seed)
        entry = %{entry | meta: Map.put(entry.meta, :pick_fit, stamp)}
        DeckNets.update_meta(env.base, id, fn _ -> entry.meta end)
        state = %{state | entries: Map.put(state.entries, id, entry)}

        case fit do
          {:skip, why} ->
            cfg.say.("    #{id}: pick network not refitted: #{why}")
            state

          {:ok, net, info} ->
            what =
              "own pick network (held-out loss #{r(info.before)} -> #{r(info.after)}, " <>
                "#{info.train} train / #{info.held} held-out picks)"

            cfg.say.("    #{id}: #{what}")
            challenge(cfg, env, i, id, state, entry, %{entry | pick: net}, what, seed)
        end
    end
  end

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
      80_000 + :erlang.phash2({:attempt, id, entry.meta.gen, entry.meta.attempt}, 100_000) * 10

    knobs = DraftLoop.knobs(%{drafter: env.shared})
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
    cand = drafter(env, Map.put(state.entries, id, cand_entry))
    ref = drafter(env, state.entries)
    result = sequential(cfg, env, cand, ref, i, seed)
    cfg.say.("    #{id}: challenger (#{what}) vs champion: #{StageLoop.describe(result)}")

    keep? =
      cfg.test_promote or
        (result.low > 0.5 and confirmed?(cfg, env, cand, ref, i, seed) and
           league_ok?(cfg, env, cand, i, seed))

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

  defp sequential(cfg, env, cand, ref, i, seed),
    do: DeckLoop.sequential(cfg, &versus(cfg, env, cand, ref, i, &1, &2), seed)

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
  `cand` against `ref` (drafters) in `pairs` pods of the same packs, seats swapped, one seat of
  each side steered into archetype `i` (the same for both: `Doppelgang.Practice.eval_focus/1`),
  the other seats drafting normally; only the games with a deck of archetype `i` in them count (a
  deck belongs to the archetype when its top share is at least `DeckNets.min_share/0`). A pod
  without such a game is left out.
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

    DeckLoop.result(results)
  end

  defp pod(env, cand, ref, i, seed, swap) do
    {c_seats, r_seats} =
      if swap == 0, do: {[0, 2, 4, 6], [1, 3, 5, 7]}, else: {[1, 3, 5, 7], [0, 2, 4, 6]}

    {even, odd} = Practice.eval_focus(seed)
    steer = fn d -> Practice.focus_drafter(d, env.index, i) end

    drafters =
      Map.new(0..7, fn seat ->
        team = if seat in c_seats, do: cand, else: ref
        {seat, if(seat in [even, odd], do: steer.(team), else: team)}
      end)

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

  defp r(x), do: Float.round(x * 1.0, 4)
end
