defmodule Doppelgang.DeckLoop do
  @moduledoc """
  What the per-deck loops of the draft, build and play stages (`Doppelgang.DeckDraftLoop`,
  `Doppelgang.DeckBuildLoop`, `Doppelgang.DeckPlayLoop`) have in common.

  ## Fair time

  The most drafted types that together make up `cover` (default 95%) of the drafted decks take
  turns (`plan/4`; `cover: 1.0` is every type; no other share or deck-count floor), the others keep
  entries that are copies of the shared nets and are listed in the report:
  `turns/4` of `Doppelgang.DeckNets` serves those that have waited longest first, and the time of
  a turn is split by `fair_weight/1`: equal, a little more for weak types. A turn needs `min_slice` seconds
  (default 240): about a minute of focused practice (`Doppelgang.Practice`), a network refit and
  a challenger match.

  ## No repeated work

  The seeds of practice pods, evaluation pods and challengers all come from the entry's
  persistent `attempt` number (`Doppelgang.DeckNets.next_attempt/1`), which outlives the cycles,
  so nothing is replayed; a network refit is not tried again on the data it has already seen
  (`fit_stamp/2`).
  """

  alias Doppelgang.{ArchetypeModel, DeckNets, Environment, Practice, StageLoop}

  @doc "The options every per-deck loop takes (`opts`), with the defaults they share."
  def config(opts) do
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
      workers: Keyword.get(opts, :workers, Doppelgang.Workers.default()),
      say: Keyword.get(opts, :say, &IO.puts/1),
      min_slice: Keyword.get(opts, :min_slice, 240),
      practice_share: Keyword.get(opts, :practice_share, 0.3),
      practice_pods: Keyword.get(opts, :practice_pods, 24),
      focus: Keyword.get(opts, :focus, 3),
      labels: Keyword.get(opts, :labels, 3),
      data_cap: Keyword.get(opts, :data_cap, 60),
      card_names: Keyword.get(opts, :card_names),
      types: Keyword.get(opts, :types),
      cover: Keyword.get(opts, :cover, 0.95),
      test_promote: Keyword.get(opts, :test_promote, false)
    }
  end

  @doc "The archetype set the identify stage found (its champion's, else the saved one), or nil."
  def identify_model(cfg) do
    files = [
      cfg.champions[:identify] && Path.join(cfg.champions[:identify], "model.etf"),
      ArchetypeModel.path(cfg.set)
    ]

    case Enum.find(files, &(&1 && File.exists?(&1))) do
      nil -> nil
      file -> ArchetypeModel.load(file)
    end
  end

  @doc "The names of the environment's cards."
  def card_names(cfg),
    do:
      cfg.card_names ||
        cfg.env |> Environment.source() |> Environment.cards() |> Enum.map(& &1.name)

  @new_decks 4
  @new_turns 3

  @doc """
  `{covered, uncovered}`: the types that take turns, `[{{index, id}, weight}]` (`fair_weight/2`),
  and the others, `[{index, id}]`. Covered are the most drafted types (by share of the format's
  decks) that together make up `cover` of the drafted decks (`cover: 1.0`: every type); an
  uncovered type keeps a valid entry that is a copy of the shared nets, which the router uses like
  any other, and has no turn for now. A type with at least 4 real decks behind it (`opts[:decks]`,
  `%{index => count}`) and fewer than 3 turns in this stage (`opts[:turns]`, `fn id -> count`) also
  takes turns, covered or not. Only types with an id count; `only` (for tests) limits them
  to archetype indices.
  """
  def plan(model, index, only \\ nil, cover \\ 1.0, opts \\ []) do
    behind = Keyword.get(opts, :decks, %{})
    turns = Keyword.get(opts, :turns, fn _ -> 0 end)

    types =
      for {a, i} <- Enum.with_index(model.archetypes),
          index.ids[i] != nil,
          only == nil or i in only do
        {{i, index.ids[i]}, Map.get(a, :share) || 1.0 / model.k, Map.get(a, :strength)}
      end

    total = max(types |> Enum.map(&elem(&1, 1)) |> Enum.sum(), 1.0e-9)
    sorted = Enum.sort_by(types, fn {_, share, _} -> -share end)

    {covered, _} =
      Enum.reduce(sorted, {[], 0.0}, fn {{i, id} = key, share, strength}, {acc, before} ->
        # A type found only now is given its first @new_turns turns however rare, if real decks
        # are behind it: different but weak is fine, it can only improve with games.
        fresh = Map.get(behind, i, 0) >= @new_decks and turns.(id) < @new_turns

        if before < cover - 1.0e-9 or cover >= 1.0 or fresh,
          do: {acc ++ [{key, fair_weight(strength)}], before + share / total},
          else: {acc, before}
      end)

    covered_keys = Enum.map(covered, &elem(&1, 0))

    {Enum.sort_by(covered, fn {_, w} -> -w end),
     for({key, _, _} <- sorted, key not in covered_keys, do: key)}
  end

  @doc """
  The options of `plan/5` for a stage: `decks:` how many real decks are behind each type index
  (the practice data's routed seats, the identify set's count if the archetype carries one, and
  `extra`, such as the test bed's) and `turns:` how many turns an id has had in this stage.
  """
  def behind(cfg, model, index, base, extra \\ %{}) do
    decks =
      for {a, i} <- Enum.with_index(model.archetypes), id = index.ids[i], id != nil, into: %{} do
        s = Practice.load(cfg.cycle_dir, id).stats
        known = if is_integer(Map.get(a, :decks)), do: a.decks, else: 0
        {i, s.focus_hits + s.normal_hits + known + Map.get(extra, i, 0)}
      end

    [decks: decks, turns: fn id -> DeckNets.meta(base, id)[:turns] || 0 end]
  end

  @doc "The weight of a covered type for splitting time: 1 for all, up to 0.5 more for a weak one (strength, a win rate less 50%, below 0)."
  def fair_weight(strength), do: 1.0 + min(max(-(strength || 0.0) * 4.0, 0.0), 0.5)

  @doc """
  Runs the turn of every type: `run.({i, id}, label, stop)` returns its result map. Returns
  `%{archetypes: [result], skipped: nil}` with the types that had no turn this time listed (they
  wait for a later cycle, first in line then) as results with `waiting: true`.
  """
  def run_turn(cfg, what, model, index, base, weights, uncovered, waiting_result, run) do
    now = cfg.clock.()
    seconds = max(cfg.until - now, 0)

    {slices, waiting} =
      DeckNets.turns(weights, seconds, cfg.min_slice, fn {_i, id} ->
        cfg.cycle - (DeckNets.meta(base, id)[:last_cycle] || 0)
      end)

    cfg.say.(
      "per-deck #{what}: #{length(weights)} types (of #{model.k}), #{round(seconds)} s, " <>
        "#{length(slices)} get a turn of about #{if slices == [], do: 0, else: round(seconds / length(slices))} s, #{length(waiting)} wait"
    )

    {results, _} =
      Enum.map_reduce(slices, now, fn {{_i, id} = key, secs}, start ->
        stop = start + secs
        label = index.labels[id]

        result =
          if secs < cfg.min_slice or cfg.clock.() >= min(stop, cfg.until) do
            cfg.say.("  #{label}: #{round(secs)} s is too little or already used up")
            waiting_result.(key, label)
          else
            run.(key, label, min(stop, cfg.until))
          end

        {result, stop}
      end)

    waited =
      for {_i, id} = key <- waiting do
        cfg.say.("  #{index.labels[id]}: no turn this cycle, first in line for the next")
        Map.put(waiting_result.(key, index.labels[id]), :waiting, true)
      end

    left =
      for {_i, id} = key <- uncovered do
        Map.merge(waiting_result.(key, index.labels[id]), %{waiting: true, uncovered: true})
      end

    if left != [],
      do:
        cfg.say.(
          "  not covered (the least drafted, #{Float.round((1 - cfg.cover) * 100, 1)}% of decks): " <>
            Enum.map_join(uncovered, ", ", fn {_i, id} -> index.labels[id] end)
        )

    DeckNets.invalidate(base)
    %{archetypes: results ++ waited ++ left, skipped: nil}
  end

  @doc "Every entry saved so far (other types keep their nets in the pods)."
  def existing(base, index),
    do: for(id <- Map.values(index.ids), e = DeckNets.entry(base, id), into: %{}, do: {id, e})

  @doc """
  The entry of type `id`: a copy of the shared champion's `params` for a new one, else as it was:
  the shared champion only gets a type started, from then on its nets are its own. `fresh` are
  the networks a fresh entry starts with besides (copies of the shared ones).
  """
  def ensure(base, id, label, params, shared_hash, fresh \\ %{}) do
    existing = DeckNets.entry(base, id)

    made = fn ->
      entry =
        Map.merge(
          %{
            params: params,
            value: nil,
            meta:
              Map.merge(DeckNets.carried(existing), %{
                gen: 0,
                promotions: [],
                parent: nil,
                base: shared_hash,
                label: label
              })
          },
          fresh
        )

      DeckNets.put_entry(base, id, entry)
      entry
    end

    cond do
      existing == nil ->
        made.()

      true ->
        meta = Map.merge(%{gen: 0, promotions: []}, Map.put(existing.meta, :label, label))
        entry = %{existing | meta: meta}
        DeckNets.put_entry(base, id, entry)
        entry
    end
  end

  @doc """
  What of an entry is its own: `[:params, :value, :pick, :student, :deck_value, :card_value,
  :hand_value]`, the params and the play value network once they have been promoted, the others
  as soon as they are there (copies of the shared ones to begin with, `Doppelgang.DeckSet`).
  """
  def own(entry) do
    whats = for p <- Map.get(entry.meta, :promotions, []), is_binary(p[:what]), do: p.what
    starts = fn prefix -> Enum.any?(whats, &String.starts_with?(&1, prefix)) end

    for {key, present} <- [
          params: starts.("param"),
          value: starts.("refitted value"),
          pick: entry[:pick] != nil,
          student: entry[:student] != nil,
          deck_value: entry[:deck_value] != nil,
          card_value: entry[:card_value] != nil,
          hand_value: entry[:hand_value] != nil
        ],
        present,
        do: key
  end

  ## Practice

  @doc """
  Focused practice for type `id`, until `until`: counts an attempt (so the seeds are new), plays
  `pe`'s pods (`Doppelgang.Practice.pod/3`) and keeps them with what the type had.
  Returns `%{entry:, data:, tried:, gained:, reachable: bool}`; `reachable` is false when
  `min_tried` focused pods (this turn's) reached the type with no pool, ever.
  """
  def practice(cfg, ctx, pe, id, entry, base, until, min_tried \\ 6) do
    entry = Map.update!(entry, :meta, &DeckNets.next_attempt/1)
    DeckNets.update_meta(base, id, fn _ -> entry.meta end)

    seed =
      3_000_000 + :erlang.phash2({:practice, pe.stage, id, entry.meta.attempt}, 1_000_000) * 100

    got =
      Practice.generate(ctx, Map.merge(%{focus: cfg.focus, labels: cfg.labels}, pe),
        seed: seed,
        workers: cfg.workers,
        max: cfg.practice_pods,
        until: until,
        clock: cfg.clock
      )

    data = Practice.add(cfg.cycle_dir, id, got.pods, cfg.data_cap)

    %{
      entry: entry,
      data: data,
      tried: got.tried,
      gained: length(got.pods),
      reachable:
        not (got.tried >= min_tried and data.stats.focus_hits == 0 and data.stats.normal_hits == 0)
    }
  end

  @doc "The deck value network that judges type `id`: its own from the build champion's per-deck nets, else `shared`."
  def value_for(champions, id, shared) do
    with dir when dir != nil <- champions[:build],
         %{deck_value: v} when v != nil <- DeckNets.entry(DeckNets.dir(dir), id) do
      v
    else
      _ -> shared
    end
  end

  @doc "A fit's stamp: the pods it would learn from and the network it starts from; a fit with the stamp of the last one is not repeated."
  def fit_stamp(data, stage, start),
    do:
      :erlang.phash2(
        {stage, Enum.map(Enum.filter(data.pods, &(&1.stage == stage)), & &1.pod),
         start && :erlang.phash2(start)}
      )

  ## Matches

  @doc """
  Batches of `batch` pods (`versus.(pairs, seed)`, a `StageLoop.result`) until the 95% interval
  excludes 50% (99% at interim looks) or the cap; a first batch that played nothing ends it.
  """
  def sequential(cfg, versus, seed) do
    batches = max(div(cfg.cap, cfg.batch), 1)

    Enum.reduce_while(1..batches, [], fn k, acc ->
      b = versus.(cfg.batch, seed + 1000 * k)
      acc = acc ++ [b]
      pooled = StageLoop.pool_batches(acc)
      wide = (pooled.high - pooled.low) / 2 * 2.576 / 1.96
      decided = pooled.mean - wide > 0.5 or pooled.mean + wide < 0.5
      none = k == 1 and b.pairs == 0
      if decided or none or k == batches, do: {:halt, pooled}, else: {:cont, acc}
    end)
  end

  @doc "Pools the per-pod `{score, tally}` results of a match into a `StageLoop.result` (nothing played: 50% with no interval)."
  def result([]), do: %{mean: 0.5, low: 0.0, high: 1.0, pairs: 0, tally: %{}}

  def result(results) do
    StageLoop.result(
      Enum.map(results, &elem(&1, 0)),
      Enum.reduce(
        Enum.map(results, &elem(&1, 1)),
        %{},
        &Map.merge(&2, &1, fn _, x, y -> x + y end)
      )
    )
  end

  @doc "`meta` with a promotion noted: one generation more."
  def promoted(meta, what, result) do
    %{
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
  end
end
