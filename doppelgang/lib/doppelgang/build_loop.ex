defmodule Doppelgang.BuildLoop do
  @moduledoc """
  The build stage of the self-improving loop (`Doppelgang.StageLoop`), the same for every
  environment. A champion is a builder (`Doppelgang.Builder`: the deckbuilder's settings
  `:spells`, `:min_creatures`, `:colour_cost`, how many `:polish` swaps by the value network to
  make, and a student network whose score, times `:net_weight`, is added to the card ratings)
  with the shared value network (`Doppelgang.DeckModel`) inside it.

  - Evaluation (`versus/6`): pools drafted by the draft champion; the challenger and the
    champion each build every pool; for two pools i and j, the challenger's deck from i plays
    the champion's from j and the champion's from i plays the challenger's from j, each with
    both players going first. A pair of pools where both builders made the same decks is
    exactly 50% and is not played. All games are played by the environment's play champion.
  - Self-play: pods whose seats build as the champion or a variant (or a league rival); every
    deck plays every other, which trains the value network.
  - Expert iteration: for some pools the teacher builds with a grid of settings (spell count,
    colour cost, minimum creatures) and keeps the deck the value network rates highest; the
    student, `Doppelgang.BuildStudent`, learns which cards of a pool that deck plays.
  - Variety: besides the settings above the population varies how many colours may be played
    (`:max_colours`), a curve bonus for cheap cards (`:curve`) and noise on the card ratings
    (`:card_noise`, fixed per pool so a builder is repeatable), at scales from 5% to 60%.
  - Population: the options above, ranked by the value network's chance for the variant's decks
    against the champion's from the same pools.
  """

  alias Doppelgang.{
    Builder,
    BuildStudent,
    DeckModel,
    Deckbuilder,
    Drafter,
    PlayStart,
    Pod,
    StageLoop,
    TrainEnv
  }

  @grid for s <- [22, 23, 24], c <- [0.5, 1.0, 2.0], m <- [11, 13, 15], do: {s, c, m}

  def name, do: :build

  def knobs(champ) do
    [
      {:spells, :int, 23, 20, 25},
      {:min_creatures, :int, 13, 8, 18},
      {:colour_cost, :float, 1.0, 0.0, 6.0},
      {:polish, :int, 3, 1, 6},
      {:max_colours, :int, 3, 1, 5},
      {:curve, :float, 0.5, 0.0, 3.0},
      {:card_noise, :float, 0.5, 0.0, 3.0}
    ] ++
      if(champ.builder.student, do: [{:net_weight, :float, 0.5, 0.05, 6.0}], else: []) ++
      if(Keyword.has_key?(champ.builder.params, :lean),
        do: [{:lean, :float, 0.5, 0.0, 4.0}],
        else: []
      )
  end

  # With an archetype set the builder also has `:lean`: how much the pool's own archetype pulls
  # its card choices (starts at 0).
  defp with_archetypes(%{archetypes: nil}, champ), do: champ

  defp with_archetypes(_ctx, champ),
    do: put_in(champ.builder.params, Keyword.merge([lean: 0.0], champ.builder.params))

  def params(champ), do: champ.builder.params

  def with_params(champ, params), do: put_in(champ.builder.params, params)

  def describe(%{builder: %{params: p, student: s}}),
    do: "#{inspect(p)}, #{if s, do: "student network", else: "no student network"}"

  def initial(ctx, cfg),
    do: with_archetypes(ctx, %{builder: Builder.new([], value: PlayStart.judge(cfg[:dir]))})

  # The builder the table already uses, where there is one (the archetype builder of a set with 17Lands data).
  def externals(ctx) do
    if ctx.base_builder == [],
      do: [],
      else: [{"table's archetype builder", %{builder: Builder.new([], base: ctx.base_builder)}}]
  end

  def save(champ, dir), do: Builder.save(champ.builder, dir)

  def load(ctx, dir),
    do: with_archetypes(ctx, %{builder: Builder.load(dir, [], decks: false)})

  # Whoever drafts the pools: the draft champion if there is one.
  defp drafter(ctx) do
    case TrainEnv.champion_dir(ctx, :draft) do
      nil -> Drafter.heuristic()
      dir -> Drafter.load(dir)
    end
  end

  @doc false
  def pods_drafters(ctx), do: Map.new(0..7, &{&1, drafter(ctx)})

  ## Self-play

  def generate(ctx, cfg, champ, rivals, g) do
    knobs = knobs(champ)
    rival_builders = for {_, %{builder: %{base: []} = b}} <- rivals, do: b
    drafters = pods_drafters(ctx)

    pods =
      StageLoop.pmap(1..cfg.pods, cfg.workers, nil, %{stage: :build, g: g}, fn i ->
        seed = g * 1000 + i
        builders = self_play_builders(cfg, champ, knobs, rival_builders, seed)
        drafts = Pod.draft(ctx, seed, drafters)
        decks = Pod.decks(ctx, drafts, builders)
        rows = Pod.round_robin(ctx, decks, seed)
        teacher = teacher(ctx, cfg, champ, drafts, decks, seed)
        %{games: for({a, b, w, r} <- rows, do: {a, b, w, r, seed}), teacher: teacher}
      end)
      |> Enum.reject(&is_nil/1)

    games = Enum.flat_map(pods, & &1.games)
    teacher = Enum.flat_map(pods, & &1.teacher)
    tally = games |> Enum.map(&elem(&1, 3)) |> Enum.frequencies()

    pools =
      pods
      |> Enum.map(&(&1.teacher |> Enum.map(fn t -> t.pool end) |> Enum.uniq() |> length()))
      |> Enum.sum()

    changed = teacher |> Enum.filter(& &1.moved) |> Enum.map(& &1.pool) |> Enum.uniq() |> length()

    examples = for t <- teacher, row <- t.rows, do: row

    %{
      games: for({a, b, w, _, s} <- games, do: {a, b, w, s}),
      examples: examples,
      pools: for(t <- teacher, do: t.cards),
      summary:
        "#{length(pods)} pods, #{length(games)} games #{inspect(tally)}, #{pools} pools searched by the teacher " <>
          "(#{changed} where it beat the champion's deck by the value network), #{length(examples)} card examples"
    }
  end

  defp self_play_builders(cfg, champ, knobs, rivals, seed) do
    Map.new(0..7, fn seat ->
      cond do
        seat < 2 ->
          {seat, champ.builder}

        rivals != [] and rem(seed + seat, 3) == 0 ->
          {seat, Enum.at(rivals, rem(seed + seat, length(rivals)))}

        true ->
          params =
            StageLoop.mutate(champ.builder.params, knobs, seed * 10 + seat,
              scale: min(0.15 * Map.get(cfg, :entropy, 1.0), 0.9)
            )

          {seat, %{champ.builder | params: params}}
      end
    end)
  end

  # The teacher: every setting of the grid builds the pool; the deck the value network rates
  # highest is the label for each card of the pool (played in it, or not).
  @doc false
  def teacher(ctx, cfg, champ, drafts, decks, seed) do
    value = champ.builder.value

    for %{seat: seat, picks: pool} <- Enum.take(drafts, cfg.labels) do
      base_names = decks[seat]
      base = DeckModel.strength(value, base_names)

      {best, best_s} =
        Enum.map(@grid, fn {s, c, m} ->
          names =
            pool
            |> Deckbuilder.build(ctx.values, spells: s, colour_cost: c, min_creatures: m)
            |> Deckbuilder.decklist()

          {names, DeckModel.strength(value, names)}
        end)
        |> Enum.max_by(&elem(&1, 1))

      {names, moved} = if best_s > base, do: {best, true}, else: {base_names, false}
      left = Enum.frequencies(names)

      {rows, _} =
        pool
        |> BuildStudent.rows(ctx.values)
        |> Enum.map_reduce(left, fn {card, x}, left ->
          n = Map.get(left, card.name, 0)
          {{{x, n > 0, seed}, card.name}, Map.put(left, card.name, max(n - 1, 0))}
        end)

      {asked, rows} =
        rows |> Enum.map(fn {{x, in?, seed}, name} -> {name, {x, in?, seed}} end) |> Enum.unzip()

      # (The cards themselves, for the part that reads them one by one.)
      cards = %{
        pool: Enum.map(pool, & &1.name),
        asked: asked,
        rows: Enum.map(rows, &elem(&1, 0)),
        in: Enum.map(rows, &elem(&1, 1)),
        seed: seed
      }

      %{pool: {seed, seat}, moved: moved, rows: rows, cards: cards}
    end
  end

  ## Training

  def train(ctx, cfg, champ, pooled, g) do
    {value, value_note} = Doppelgang.DraftLoop.train_value(champ.builder.value, pooled, cfg, g)
    examples = Enum.flat_map(pooled, & &1.examples)
    pools = Enum.flat_map(pooled, &Map.get(&1, :pools, []))
    {student, note} = train_student(champ.builder.student, examples, pools, {ctx, cfg}, g)
    weight = champ.builder.params[:net_weight]
    params = Keyword.put(champ.builder.params, :net_weight, if(weight > 0, do: weight, else: 0.5))
    builder = %{champ.builder | params: params, student: student, value: value}

    # Without a new student, or a new value network for the polishing swaps, it plays as the champion.
    plays_differently? =
      student != champ.builder.student or (value != champ.builder.value and params[:polish] > 0)

    {if(plays_differently?, do: [{"retrained student", %{builder: builder}}], else: []),
     "value network #{value_note}; student #{note}"}
  end

  # Without a student yet, or with one that reads single cards only: the cards teach it, not what we work out of them.
  defp train_student(old, _examples, pools, {ctx, _cfg}, g)
       when pools != [] and (old == nil or is_map_key(old, :raw)) do
    {held, train} = Enum.split_with(pools, &(rem(:erlang.phash2(&1.seed), 5) == 0))
    start = old || BuildStudent.raw()

    case Doppelgang.DeckFit.student(start, [], [],
           pools: {train, held},
           place: to_string(ctx.name),
           seed: g
         ) do
      {:ok, new, i} ->
        {new,
         "replaced: card by card, held-out log loss #{r4(i.before)} -> #{r4(i.after)} on #{length(train)} pools"}

      {:skip, _} ->
        {old, "kept (#{length(pools)} pools taught it nothing that holds)"}
    end
  end

  defp train_student(old, examples, _pools, {_ctx, cfg}, g) do
    {held, train} =
      Enum.split_with(examples, fn {_, _, seed} -> rem(:erlang.phash2(seed), 5) == 0 end)

    strip = fn rows -> for {x, y, _} <- rows, do: {x, y} end

    if length(train) < 200 or held == [] do
      {old, "kept (#{length(examples)} examples, too few)"}
    else
      new = BuildStudent.train(strip.(train), strip.(held), epochs: cfg.epochs * 3, seed: g)
      ln = BuildStudent.log_loss(new, strip.(held))
      base = Enum.count(held, &elem(&1, 1)) / length(held)
      flat = -(base * :math.log(base) + (1 - base) * :math.log(1 - base))
      lo = if old, do: BuildStudent.log_loss(old, strip.(held)), else: flat

      note =
        "held-out log loss #{Float.round(ln, 4)} (always-the-base-rate #{Float.round(flat, 4)}, " <>
          "#{if old, do: "previous #{Float.round(lo, 4)}", else: "no previous"}) on #{length(train)} examples"

      if ln < lo, do: {new, "replaced: " <> note}, else: {old, "kept: " <> note}
    end
  end

  defp r4(x), do: Float.round(x * 1.0, 4)

  ## Evaluation

  def versus(ctx, cfg, cand, ref, pairs, seed) do
    drafters = pods_drafters(ctx)
    pods = div(pairs + 3, 4)

    units =
      StageLoop.pmap(
        1..pods,
        cfg.workers,
        List.duplicate({0.5, %{crash: 1}}, 4),
        %{stage: :build, seed: seed},
        fn i ->
          pod_seed = seed * 1000 + i
          drafts = Pod.draft(ctx, pod_seed, drafters)
          {c, r} = {builds(ctx, cand.builder, drafts), builds(ctx, ref.builder, drafts)}

          for m <- 0..3 do
            unit(ctx, c, r, 2 * m, 2 * m + 1, pod_seed * 100 + m)
          end
        end
      )
      |> List.flatten()
      |> Enum.take(pairs)

    StageLoop.result(
      Enum.map(units, &elem(&1, 0)),
      Enum.reduce(Enum.map(units, &elem(&1, 1)), %{}, &Map.merge(&2, &1, fn _, x, y -> x + y end))
    )
  end

  @doc """
  The share of the seats of `pools` drafted pods at which `cand` builds exactly the deck `ref`
  builds. The population round uses it to drop variants that would only be evaluated as the champion.
  """
  def same_share(ctx, cfg, cand, ref, pools, seed) do
    drafters = pods_drafters(ctx)

    flags =
      StageLoop.pmap(1..pools, cfg.workers, [], %{stage: :build, seed: seed}, fn i ->
        drafts = Pod.draft(ctx, seed * 1000 + i, drafters)
        {c, r} = {builds(ctx, cand.builder, drafts), builds(ctx, ref.builder, drafts)}
        for seat <- 0..7, do: Enum.sort(c[seat]) == Enum.sort(r[seat])
      end)
      |> List.flatten()

    if flags == [], do: 0.0, else: Enum.count(flags, & &1) / length(flags)
  end

  @doc false
  def builds(ctx, builder, drafts),
    do: Pod.decks(ctx, drafts, Map.new(0..7, &{&1, builder}))

  @doc false
  def unit(ctx, c, r, i, j, seed) do
    same? = &(Enum.sort(&1) == Enum.sort(&2))

    if same?.(c[i], r[i]) and same?.(c[j], r[j]) do
      {0.5, %{same: 4}}
    else
      results = [
        Pod.play(ctx, c[i], r[j], seed * 10 + 1, 0),
        Pod.play(ctx, c[i], r[j], seed * 10 + 2, 1),
        flip(Pod.play(ctx, r[i], c[j], seed * 10 + 3, 0)),
        flip(Pod.play(ctx, r[i], c[j], seed * 10 + 4, 1))
      ]

      {Enum.sum(Enum.map(results, &Doppelgang.Trophy.points/1)) / 4, Enum.frequencies(results)}
    end
  end

  defp flip(:win), do: :loss
  defp flip(:loss), do: :win
  defp flip(other), do: other

  # The value network's chance for the variant's decks against the champion's, pool by pool.
  def proxy(ctx, cfg, cand, ref, pairs, seed) do
    drafters = pods_drafters(ctx)
    value = ref.builder.value

    scores =
      StageLoop.pmap(1..pairs, cfg.workers, [0.5], %{stage: :build, seed: seed}, fn i ->
        drafts = Pod.draft(ctx, seed * 1000 + i, drafters)
        {c, r} = {builds(ctx, cand.builder, drafts), builds(ctx, ref.builder, drafts)}

        for seat <- 0..7 do
          sc = DeckModel.strength(value, c[seat])
          sr = DeckModel.strength(value, r[seat])
          (DeckModel.chance(value, sc, sr, true) + DeckModel.chance(value, sc, sr, false)) / 2
        end
      end)
      |> List.flatten()

    Enum.sum(scores) / length(scores)
  end
end
