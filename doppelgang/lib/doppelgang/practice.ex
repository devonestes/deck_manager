defmodule Doppelgang.Practice do
  @moduledoc """
  Focused practice: drafting a deck type (an archetype of the identify champion) on purpose, so
  a rare type has data to learn from and games to be judged by.

  Some seats of a pod are steered into the archetype, the way the identify stage's probes are
  (`Doppelgang.ArchetypeLean` spec with `force:`, `focus_drafter/3`); the other seats draft as
  the table's drafter does, so the archetype's decks play against the whole field, not mirrors
  only. Nothing but the practice drafters carries the steering: the drafters of the table never
  have it.

  `generate/3` drafts, builds and plays such pods (`pod/3`) and keeps what the type's networks
  learn from, per stage:

    * `:draft`: the picks of the pools that reached the archetype (`clone` rows) and teacher
      labels (`Doppelgang.DraftLoop.teacher/9`: the draft replayed with the best other cards
      forced, the type's own deck value network judging the decks that follow);
    * `:build`: the teacher's card examples for the student (`Doppelgang.BuildLoop.teacher/6`)
      and the games of the archetype's decks, for its deck value network;
    * every stage: the archetype's decks (a test bed for its play net).

  A pool reaches an archetype when `Doppelgang.DeckNets.top/2` puts it there with a share of at
  least `Doppelgang.DeckNets.min_share/0`. Each pod's record counts the focused seats and the
  other seats that did, so the gain of focusing is measurable.

  The data of a type is kept across the cycles in `<cycle_dir>/decknets/data/<id>/practice.etf`,
  the newest `cap` pods of each stage; `split/2` divides pods into training and held-out by
  pod, never by row.
  """

  alias Doppelgang.{ArchetypeLean, BuildLoop, DeckNets, DraftLoop, Drafter, Pod, StageLoop}

  @lean 2.0

  @doc "The seats of a pod steered into the archetype in practice pods: `n` of the 8, by `seed`."
  def focus_seats(seed, n), do: for(k <- 0..(n - 1)//1, do: rem(seed + k * 3, 8)) |> Enum.uniq()

  @doc "The two seats steered in an evaluation pod: one even, one odd (each team gets one)."
  def eval_focus(seed), do: {2 * rem(seed, 4), 2 * rem(div(seed, 4), 4) + 1}

  @doc """
  `drafter` steered hard into archetype `i` of `index` (`Doppelgang.DeckNets.sync/5`): the lean
  the identify stage's probes use. A drafter that cannot lean is returned as it is.
  """
  def focus_drafter(%{kind: :heuristic} = drafter, index, i),
    do: Drafter.leaning(drafter, ArchetypeLean.spec(index.table, [lean: @lean], force: i))

  def focus_drafter(drafter, _index, _i), do: drafter

  ## Pods

  @doc """
  One practice pod of `seed` for archetype `pe.i`. `pe`: `index`, `i`, `drafter` and `builder`
  (as at the table, with their per-deck nets), `stage`, `value` (the deck value network that
  judges), `focus` (steered seats, 3) and `labels` (teacher positions, 3). Returns the pod's
  record: `hits` is how many pools reached the archetype (0: nothing was learned).
  """
  def pod(ctx, pe, seed) do
    seats = focus_seats(seed, Map.get(pe, :focus, 3))
    steered = focus_drafter(pe.drafter, pe.index, pe.i)
    drafters = Map.new(0..7, &{&1, if(&1 in seats, do: steered, else: pe.drafter)})
    drafts = Pod.draft(ctx, seed, drafters)
    decks = Pod.decks(ctx, drafts, Map.new(0..7, &{&1, pe.builder}))

    routed =
      for %{seat: seat, picks: picks} <- drafts,
          {i, share} <- [DeckNets.top(pe.index, Enum.map(picks, & &1.name))],
          i == pe.i and share >= DeckNets.min_share(),
          do: seat

    base = %{
      pod: seed,
      stage: pe.stage,
      focus: length(seats),
      hits: length(routed),
      hits_focus: Enum.count(routed, &(&1 in seats)),
      hits_normal: Enum.count(routed, &(&1 not in seats)),
      decks: for(s <- routed, do: decks[s]),
      clone: [],
      teacher: [],
      rows: [],
      games: []
    }

    if routed == [], do: base, else: extras(ctx, pe, base, seed, routed, drafters, drafts, decks)
  end

  defp extras(ctx, %{stage: :draft} = pe, base, seed, routed, drafters, drafts, decks) do
    champ = %{value: pe.value}
    cfg = %{labels: Map.get(pe, :labels, 3)}

    clone = for d <- drafts, d.seat in routed, row <- DraftLoop.pick_rows(ctx, d), do: row

    teacher =
      for seat <- Enum.take(routed, 2),
          row <-
            DraftLoop.teacher(ctx, cfg, champ, pe.builder, drafters, drafts, decks, seed, seat),
          do: row

    %{base | clone: clone, teacher: teacher}
  end

  defp extras(ctx, %{stage: :build} = pe, base, seed, routed, _drafters, drafts, decks) do
    mine = Enum.filter(drafts, &(&1.seat in routed))
    cfg = %{labels: Map.get(pe, :labels, 3)}

    teacher = BuildLoop.teacher(ctx, cfg, %{builder: %{value: pe.value}}, mine, decks, seed)
    rows = for t <- teacher, row <- t.rows, do: row

    games =
      for a <- routed, b <- 0..7, a != b, a < b or b not in routed do
        {lo, hi} = {min(a, b), max(a, b)}
        first = rem(lo + hi, 2)
        result = Pod.play(ctx, decks[lo], decks[hi], seed * 100 + lo * 10 + hi, first)
        # `result` is for the `lo` deck, which goes first when `first` is 0.
        {first_deck, second_deck, mine_result} =
          if first == 0, do: {lo, hi, result}, else: {hi, lo, flip(result)}

        {decks[first_deck], decks[second_deck], mine_result, seed}
      end
      |> Enum.flat_map(fn
        {a, b, :win, seed} -> [{a, b, true, seed}]
        {a, b, :loss, seed} -> [{a, b, false, seed}]
        _ -> []
      end)

    base
    |> Map.merge(%{rows: rows, games: games})
    |> Map.put(:cards, Enum.map(teacher, & &1.cards))
  end

  defp extras(_ctx, _pe, base, _seed, _routed, _drafters, _drafts, _decks), do: base

  defp flip(:win), do: :loss
  defp flip(:loss), do: :win
  defp flip(other), do: other

  @doc """
  Practice pods for archetype `pe.i` from seed `seed` on, `workers` at a time, until `until`
  (seconds on `clock`) or `max` pods. Returns `%{pods: [record], tried: n}`; a pod that raised is
  recorded (`Doppelgang.CrashLog`) and left out.
  """
  def generate(ctx, pe, opts) do
    seed = Keyword.fetch!(opts, :seed)
    workers = max(Keyword.get(opts, :workers, Doppelgang.Workers.default()), 1)
    max = Keyword.get(opts, :max, 12)
    until = Keyword.fetch!(opts, :until)
    clock = Keyword.get(opts, :clock, fn -> System.monotonic_time(:second) end)

    # All in one go, not batch by batch, so that no core waits for the slowest pod of a batch.
    done =
      StageLoop.pmap(1..max//1, workers, nil, %{stage: :practice, seed: seed}, fn j ->
        if clock.() >= until, do: :late, else: pod(ctx, pe, seed + j)
      end)

    tried = Enum.reject(done, &(&1 == :late))
    %{pods: Enum.reject(tried, &is_nil/1), tried: length(tried)}
  end

  ## Storage

  @doc "The file the practice data of archetype `id` is kept in."
  def file(cycle_dir, id), do: Path.join([cycle_dir, "decknets", "data", id, "practice.etf"])

  @empty_stats %{
    pods: 0,
    focus_seats: 0,
    focus_hits: 0,
    normal_seats: 0,
    normal_hits: 0,
    games: 0
  }

  @doc "`%{pods: [record], stats: %{...}}` kept for `id` (empty when there is nothing, or the file is unreadable)."
  def load(cycle_dir, id) do
    file = file(cycle_dir, id)

    with true <- File.exists?(file),
         %{pods: pods, stats: stats} <- file |> File.read!() |> :erlang.binary_to_term() do
      %{pods: pods, stats: Map.merge(@empty_stats, stats)}
    else
      _ -> %{pods: [], stats: @empty_stats}
    end
  rescue
    _ -> %{pods: [], stats: @empty_stats}
  end

  @doc """
  Adds `pods` to the data kept for `id`, the newest `cap` (default 60) of each stage, and the
  running counts of what focusing reached. Returns the data.
  """
  def add(cycle_dir, id, pods, cap \\ 60) do
    data = load(cycle_dir, id)

    stats =
      Enum.reduce(pods, data.stats, fn p, s ->
        %{
          s
          | pods: s.pods + 1,
            focus_seats: s.focus_seats + p.focus,
            focus_hits: s.focus_hits + p.hits_focus,
            normal_seats: s.normal_seats + 8 - p.focus,
            normal_hits: s.normal_hits + p.hits_normal,
            games: s.games + length(p.games)
        }
      end)

    kept =
      (data.pods ++ pods)
      |> Enum.group_by(& &1.stage)
      |> Enum.flat_map(fn {_stage, list} -> Enum.take(list, -cap) end)
      |> Enum.sort_by(& &1.pod)

    updated = %{pods: kept, stats: stats}
    file = file(cycle_dir, id)
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, :erlang.term_to_binary(updated, [:compressed]))
    updated
  end

  @doc "One line on what practice reached: focused seats against the others."
  def describe(%{stats: s}) do
    pct = fn hits, seats ->
      if seats == 0, do: "-", else: "#{Float.round(100 * hits / seats, 1)}%"
    end

    "#{s.pods} pods, pools of the type: #{s.focus_hits} of #{s.focus_seats} focused seats " <>
      "(#{pct.(s.focus_hits, s.focus_seats)}) against #{s.normal_hits} of #{s.normal_seats} " <>
      "others (#{pct.(s.normal_hits, s.normal_seats)}), #{s.games} games"
  end

  ## Reading

  @doc "Whether a pod's rows are held out of training: a fifth of the pods, chosen by the pod."
  def held?(pod), do: rem(:erlang.phash2(pod.pod), 5) == 0

  @doc "`{train, held}` pods of `data` of `stage`, divided by pod."
  def split(data, stage) do
    data.pods |> Enum.filter(&(&1.stage == stage)) |> Enum.split_with(&(not held?(&1)))
  end

  @doc "`{train rows, held rows}` of the draft pick network: own picks and teacher labels (4 times), by pod."
  def pick_rows(data) do
    {train, held} = split(data, :draft)

    rows = fn pods ->
      Enum.flat_map(pods, &(&1.clone ++ List.flatten(List.duplicate(&1.teacher, 4))))
    end

    {rows.(train), rows.(held)}
  end

  @doc "`{train rows, held rows}` of the build student (`{features, in_deck?, pod}`), by pod."
  def student_rows(data) do
    {train, held} = split(data, :build)
    {Enum.flat_map(train, & &1.rows), Enum.flat_map(held, & &1.rows)}
  end

  @doc "`{taught, held}` pools behind `student_rows/1` (`Doppelgang.DeckFit.student/4`), of the pods that kept them."
  def pools(data) do
    {train, held} = split(data, :build)
    of = fn pods -> Enum.flat_map(pods, &Map.get(&1, :cards, [])) end
    {of.(train), of.(held)}
  end

  @doc "The games `{first deck, second deck, first won?, pod}` of the build pods, for the deck value network."
  def games(data), do: for(p <- data.pods, p.stage == :build, g <- p.games, do: g)

  @doc "The decks of the archetype kept so far, newest first: `[%{id:, cards:}]`."
  def decks(data, limit \\ 60) do
    for(
      p <- Enum.reverse(data.pods),
      {d, n} <- Enum.with_index(p.decks),
      do: %{id: "practice-#{p.pod}-#{n}", cards: d}
    )
    |> Enum.take(limit)
  end
end
