defmodule Doppelgang.DraftLoop do
  @moduledoc """
  The draft stage of the self-improving loop (`Doppelgang.StageLoop`), the same for every
  environment (a set's boosters or a cube's packs). A champion is a drafter
  (`Doppelgang.Drafter`: the ratings-and-commitment bot's options and, once the loop has
  trained one, a pick network that adds its score) and the shared value network
  (`Doppelgang.DeckModel`, judging decks).

  - Evaluation (`versus/6`): 8-seat pods, the challenger in half the seats and the champion in
    the other half, the same packs drafted again with the seats swapped; every deck is built by
    the champion builder (`Doppelgang.Builder`) and played by the environment's play champion;
    a pair's score is the challenger decks' points against the champion decks.
  - Self-play: pods whose seats draft as the champion, a variant of it or a league rival. All
    decks play each other, which trains the value network.
  - Expert iteration: for a few pick positions of the champion seat, the draft is replayed with
    each of the best few cards forced at that pick (same packs, same random draws), the deck
    that results is built and judged by the value network, and the card whose draft ends in the
    best deck is the label. The student, the pick network, learns these labels and the
    champion's own picks (so it begins as the bot it will blend with).
  - Population: the options `:commitment`, `:signals`, `:overlap`, `:signal_fade`, `:noise` and, with a network,
    `:net_weight`; variants are ranked by the value network's chance for their decks against the
    champion's in the same pods.
  """

  alias Doppelgang.{
    Builder,
    CardNet,
    DeckFit,
    DeckModel,
    Drafter,
    PickModel,
    PlayStart,
    Pod,
    StageLoop,
    TrainEnv
  }

  @pick_dim 24
  @pick_hidden 32

  def name, do: :draft

  def knobs(champ) do
    [
      {:commitment, :float, 2.0, 0.2, 6.0},
      {:signals, :float, 0.4, 0.0, 3.0},
      {:overlap, :float, 0.3, 0.0, 3.0},
      {:signal_fade, :float, 22.0, 6.0, 45.0},
      {:lane_shift, :float, 0.5, 0.0, 4.0},
      {:noise, :float, 0.25, 0.02, 1.5}
    ] ++
      if(champ.drafter.net, do: [{:net_weight, :float, 0.5, 0.05, 8.0}], else: []) ++
      if(Keyword.has_key?(champ.drafter.params, :lean),
        do: [
          {:lean, :float, 0.25, 0.0, 4.0},
          {:strength, :float, 0.5, 0.0, 4.0},
          {:strength_fade, :float, 20.0, 5.0, 40.0}
        ],
        else: []
      )
  end

  # With an archetype set (the identification stage's champion) the drafter also has the
  # options that lean it by the set (`:lean`) and by its archetypes' strengths (`:strength`,
  # fading over `:strength_fade` picks); both start at their priors (`Drafter.lean_priors/0`) and the population finds their weight.
  defp with_archetypes(%{archetypes: nil}, champ), do: champ

  defp with_archetypes(_ctx, champ) do
    params =
      Keyword.merge(Drafter.lean_priors(), champ.drafter.params)

    put_in(champ.drafter.params, params)
  end

  def params(champ), do: champ.drafter.params

  def with_params(champ, params), do: put_in(champ.drafter.params, params)

  def describe(%{drafter: %{params: p, net: net}}),
    do: "#{inspect(p)}, #{if net, do: "pick network", else: "no pick network"}"

  def initial(ctx, cfg),
    do: with_archetypes(ctx, %{drafter: Drafter.heuristic(), value: PlayStart.judge(cfg[:dir])})

  def externals(ctx) do
    for {name, drafter} <- TrainEnv.external_drafters(ctx),
        do: {name, %{drafter: drafter, value: nil}}
  end

  def save(champ, dir) do
    Drafter.save(champ.drafter, dir)
    File.mkdir_p!(dir)
    DeckModel.save(champ.value, Path.join(dir, "value.etf"))
  end

  def load(ctx, dir) do
    value = Path.join(dir, "value.etf")

    with_archetypes(ctx, %{
      drafter: Drafter.load(dir, decks: false),
      value: if(File.exists?(value), do: DeckModel.load(value))
    })
  end

  # The builder decks are built with: the build loop's champion if there is one.
  @doc false
  def builder(ctx) do
    case TrainEnv.champion_dir(ctx, :build) do
      nil -> Builder.new([], base: ctx.base_builder)
      dir -> Builder.load(dir)
    end
  end

  ## Self-play

  def generate(ctx, cfg, champ, rivals, g) do
    builder = builder(ctx)
    knobs = knobs(champ)
    # The table's own drafters (outside rivals) only play in the league checks: they are slow.
    rival_drafters = for {_, %{drafter: %{kind: :heuristic} = d}} <- rivals, do: d

    pods =
      StageLoop.pmap(1..cfg.pods, cfg.workers, nil, %{stage: :draft, g: g}, fn i ->
        seed = g * 1000 + i
        drafters = self_play_drafters(champ, knobs, rival_drafters, seed)
        pod(ctx, cfg, champ, builder, drafters, seed)
      end)
      |> Enum.reject(&is_nil/1)

    games = Enum.flat_map(pods, & &1.games)
    teacher = Enum.flat_map(pods, & &1.teacher)
    clone = Enum.flat_map(pods, & &1.clone)
    tally = games |> Enum.map(&elem(&1, 3)) |> Enum.frequencies()
    moved = Enum.count(teacher, & &1.moved)

    %{
      pods: pods,
      games: for({a, b, w, _, s} <- games, do: {a, b, w, s}),
      clone: clone,
      teacher: teacher,
      summary:
        "#{length(pods)} pods, #{length(games)} games #{inspect(tally)}, #{length(clone)} own picks, " <>
          "#{length(teacher)} teacher labels (#{moved} differ from the champion's pick)"
    }
  end

  # Seats 0 and 1 draft as the champion; the rest as a variant of it or, now and then, a rival.
  defp self_play_drafters(champ, knobs, rivals, seed) do
    Map.new(0..7, fn seat ->
      cond do
        seat < 2 ->
          {seat, champ.drafter}

        rivals != [] and rem(seed + seat, 3) == 0 ->
          {seat, Enum.at(rivals, rem(seed + seat, length(rivals)))}

        true ->
          params = StageLoop.mutate(champ.drafter.params, knobs, seed * 10 + seat)
          {seat, %{champ.drafter | params: params}}
      end
    end)
  end

  defp pod(ctx, cfg, champ, builder, drafters, seed) do
    drafts = Pod.draft(ctx, seed, drafters)
    decks = Pod.decks(ctx, drafts, Map.new(0..7, &{&1, builder}))
    rows = Pod.round_robin(ctx, decks, seed)
    games = for {a, b, won?, result} <- rows, do: {a, b, won?, result, seed}

    clone =
      for %{seat: seat} = d <- drafts, seat < 2, row <- pick_rows(ctx, d), do: row

    %{
      games: games,
      clone: clone,
      teacher: teacher(ctx, cfg, champ, builder, drafters, drafts, decks, seed)
    }
  end

  # The champion's picks as rows: the pack, the picks before, where in the draft, the card.
  @doc false
  def pick_rows(ctx, %{picks: picks, packs: packs}) do
    names = Enum.map(picks, & &1.name)

    for {{pack, chosen}, i} <- Enum.with_index(Enum.zip(packs, picks)) do
      %{
        pack: Enum.map(pack, & &1.name),
        pool: Enum.take(names, i),
        packno: min(div(i, ctx.pack_size), 2),
        pick: rem(i, ctx.pack_size),
        label: chosen.name,
        teacher: false,
        moved: false
      }
    end
  end

  @doc """
  `rows` (`pick_rows/2`), each with the packs its seat looked at before (`seen:`, oldest first), for the networks' parts that read them; nil
  for a row whose draft isn't there from its first pick on.
  """
  def with_seen(rows) do
    {rows, _} =
      Enum.map_reduce(rows, [], fn row, before ->
        before = if row.pool == [], do: [], else: before
        whole? = length(before) == length(row.pool)
        seen = if whole?, do: Enum.reverse(before)
        {Map.put(row, :seen, seen), if(whole?, do: [row.pack | before], else: [])}
      end)

    rows
  end

  # Labels for a few picks of seat 0 (or `seat`): the draft replayed with each of the best few
  # cards of the pack forced at that pick; the card whose deck the value network likes most.
  @doc false
  def teacher(ctx, cfg, champ, builder, drafters, drafts, decks, seed, seat \\ 0) do
    seat0 = Enum.find(drafts, &(&1.seat == seat))
    rng = :rand.seed_s(:exsss, {seed, 5, 7})
    total = length(seat0.picks)
    {positions, _} = positions(cfg.labels, 2, total - 1, rng)
    base = DeckModel.strength(champ.value, decks[seat])
    rows = pick_rows(ctx, seat0)

    for k <- positions do
      row = Enum.at(rows, k)
      pack = Enum.at(seat0.packs, k)

      candidates =
        pack
        |> Enum.uniq_by(& &1.name)
        |> Enum.sort_by(&(-Map.get(ctx.values, &1.name, 0.0)))
        |> Enum.take(3)
        |> Enum.map(& &1.name)
        |> Kernel.++([row.label])
        |> Enum.uniq()

      scored =
        for name <- candidates do
          if name == row.label do
            {name, base}
          else
            again = Pod.draft(ctx, seed, drafters, %{seat => %{k => name}})
            deck = Builder.build(builder, Enum.find(again, &(&1.seat == seat)).picks, ctx.values)
            {name, DeckModel.strength(champ.value, deck)}
          end
        end

      {best, _} = Enum.max_by(scored, &elem(&1, 1))
      %{row | label: best, teacher: true, moved: best != row.label}
    end
  end

  defp positions(n, lo, hi, rng) do
    Enum.map_reduce(1..n, rng, fn _, rng ->
      {x, rng} = :rand.uniform_s(hi - lo + 1, rng)
      {lo + x - 1, rng}
    end)
    |> then(fn {l, r} -> {Enum.uniq(l), r} end)
  end

  ## Training

  def train(ctx, cfg, champ, pooled, g) do
    {value, value_note} = train_value(champ.value, pooled, cfg, g)
    # The deck value network judges decks only; a refit that predicts held-out games better is
    # the champion's from now on, without a match.
    if value != champ.value,
      do: DeckModel.save(value, Path.join([cfg.dir, "champion", "value.etf"]))

    {net, net_note} = train_student(ctx, champ, pooled, cfg, g)

    weight = champ.drafter.params[:net_weight]
    params = Keyword.put(champ.drafter.params, :net_weight, if(weight > 0, do: weight, else: 0.5))
    drafter = %{champ.drafter | params: params, net: net}

    # Without a (new) network it drafts as the champion.
    {if(net != champ.drafter.net,
       do: [{"retrained pick network", %{drafter: drafter, value: value}}],
       else: []
     ), "value network #{value_note}; pick network #{net_note}"}
  end

  @doc false
  def train_value(old, pooled, cfg, g) do
    {new, note, _} = train_value_report(old, pooled, cfg, g)
    {new, note}
  end

  @doc false
  # The value network refitted on the pooled games; kept only if it predicts the held-out pods'
  # games better than the one it replaces. `{model, note, {old loss, new loss} | nil}`. Options:
  # `start: true` carries on from `old` (at a low rate) instead of fitting afresh, and
  # `min_train`/`min_held` are the fewest games to try with.
  def train_value_report(old, pooled, cfg, g, opts \\ []) do
    games = Enum.flat_map(pooled, & &1.games)
    held? = fn {_, _, _, seed} -> rem(:erlang.phash2(seed), 5) == 0 end
    {held, train} = Enum.split_with(games, held?)

    if length(train) < Keyword.get(opts, :min_train, 50) or
         length(held) < Keyword.get(opts, :min_held, 1) do
      {old, "kept (#{length(games)} games, too few)", nil}
    else
      decks = (train ++ held) |> Enum.flat_map(fn {a, b, _, _} -> [a, b] end) |> Enum.uniq()
      index = decks |> Enum.with_index() |> Map.new()
      feats = Enum.map(decks, &DeckModel.features(&1, old[:ratings], [], old[:environment]))
      x = Nx.tensor(feats, type: :f32)
      rows = fn gs -> for {a, b, w, _} <- gs, do: {index[a], index[b], w} end

      new =
        DeckModel.fit(
          x,
          rows.(train),
          rows.(held),
          [hidden: DeckModel.units(), epochs: cfg.epochs * 3, seed: g] ++
            if(Keyword.get(opts, :start, false), do: [start: old, rate: 0.0007], else: [])
        )

      new = new |> DeckModel.with_ratings(old[:ratings], old[:environment]) |> CardNet.carry(old)
      fm = feats |> Enum.with_index() |> Map.new(fn {f, i} -> {i, f} end)
      loss = fn m -> DeckModel.evaluate(m, fm, rows.(held)).log_loss end
      {lo, ln} = {loss.(old), loss.(new)}

      note =
        "held-out log loss old #{Float.round(lo, 4)}, refitted #{Float.round(ln, 4)} (#{length(train)} train games)"

      if ln < lo,
        do: {new, "replaced: " <> note, {lo, ln}},
        else: {old, "kept: " <> note, {lo, ln}}
    end
  end

  # Without a pick network yet, or with one that reads single cards only: the cards and what was seen of them teach it, not what
  # we work out of them.
  defp train_student(ctx, champ, pooled, cfg, g) do
    old = champ.drafter.net

    if old == nil or CardNet.raw?(old),
      do: train_cards(ctx, old, Enum.flat_map(pooled, & &1.clone), g),
      else: train_plain(ctx, champ, pooled, cfg, g)
  end

  defp train_cards(ctx, old, rows, g) do
    {held, train} =
      rows |> with_seen() |> Enum.split_with(&(rem(:erlang.phash2({&1.pack, &1.pool}), 10) == 0))

    case DeckFit.pick(ctx.cards, old || raw_net(ctx.cards), train, held,
           seed: g,
           place: to_string(ctx.name)
         ) do
      {:ok, net, i} ->
        {net,
         "card by card, held-out loss #{Float.round(i.before, 3)} -> #{Float.round(i.after, 3)} on #{length(train)} picks"}

      {:skip, _} ->
        {old, "kept (#{length(rows)} rows taught it nothing that holds)"}
    end
  end

  # (It has the plain part's weights, as every pick network, and doesn't read them.)
  defp raw_net(cards) do
    cards = Enum.uniq_by(cards, & &1.name)
    keys = PickModel.feature_keys(cards)
    table = PickModel.table(cards, keys, %{})

    params =
      PickModel.init(length(cards), length(hd(table.rows)), dim: @pick_dim, hidden: @pick_hidden)

    params |> PickModel.model(table, keys, false) |> Map.put(:raw, true)
  end

  defp train_plain(ctx, champ, pooled, cfg, g) do
    rows = Enum.flat_map(pooled, & &1.clone) ++ Enum.flat_map(pooled, &repeat(&1.teacher, 4))

    if length(rows) < 200 do
      {champ.drafter.net, "kept (#{length(rows)} rows, too few)"}
    else
      cards = Enum.uniq_by(ctx.cards, & &1.name)
      keys = PickModel.feature_keys(cards)
      table = PickModel.table(cards, keys, %{})
      index = cards |> Enum.with_index() |> Map.new(fn {c, i} -> {c.name, i} end)
      {held, train} = Enum.split_with(rows, &(rem(:erlang.phash2({&1.pack, &1.pool}), 10) == 0))

      model =
        PickModel.model(
          PickModel.init(length(cards), length(hd(table.rows)),
            dim: @pick_dim,
            hidden: @pick_hidden
          ),
          table,
          keys,
          false
        )

      tables = PickModel.tables(model)
      start = champ.drafter.net && champ.drafter.net.params

      params =
        PickModel.train(tensors(train, index), tables, cfg.epochs,
          params: start,
          dim: @pick_dim,
          hidden: @pick_hidden,
          batch: 512,
          seed: g
        )

      net = PickModel.model(params, table, keys, false)
      held_data = tensors(held, index)
      acc = fn p -> accuracy(p, tables, held_data) end

      {net,
       "trained on #{length(train)} rows (#{Enum.count(train, & &1.teacher)} teacher), held-out agreement " <>
         "#{pct(acc.(params))} of #{length(held)} (loss #{Float.round(PickModel.loss(params, tables, held_data), 3)})"}
    end
  end

  defp repeat(list, n), do: List.duplicate(list, n) |> List.flatten()

  @doc false
  def accuracy(params, tables, data) do
    guesses = PickModel.predict(params, tables, data)
    labels = Nx.to_flat_list(data.label)
    Enum.count(Enum.zip(guesses, labels), fn {a, b} -> a == b end) / max(length(labels), 1)
  end

  defp pct(x), do: "#{Float.round(100 * x, 1)}%"

  # Examples as `PickModel.train/4` takes them: one pool row each (its picks, padded).
  @doc false
  def tensors(rows, index) do
    {max_pack, max_pool} = PickModel.sizes()
    n = map_size(index)

    pad = fn list, size ->
      Enum.take(list, size) ++ List.duplicate(n, max(size - length(list), 0))
    end

    ids = fn names -> Enum.map(names, &Map.get(index, &1, n)) end
    rows = Enum.filter(rows, &(&1.label in &1.pack))

    t = fn list -> Nx.tensor(list, type: :s32) end

    %{
      pack: t.(Enum.map(rows, &pad.(ids.(&1.pack), max_pack))),
      pool: t.(Enum.map(rows, &pad.(ids.(&1.pool), max_pool))),
      draft: t.(Enum.to_list(0..(length(rows) - 1)//1)),
      k: t.(Enum.map(rows, &min(length(&1.pool), max_pool))),
      packno: t.(Enum.map(rows, & &1.packno)),
      pick: t.(Enum.map(rows, & &1.pick)),
      label: t.(Enum.map(rows, fn r -> Enum.find_index(r.pack, &(&1 == r.label)) end))
    }
  end

  ## Evaluation

  def versus(ctx, cfg, cand, ref, pairs, seed) do
    builder = builder(ctx)

    results =
      StageLoop.pmap(
        1..pairs,
        cfg.workers,
        {0.5, %{crash: 2}},
        %{stage: :draft, seed: seed},
        fn i ->
          pod_seed = seed * 1000 + i
          {a, ta} = eval_pod(ctx, builder, cand.drafter, ref.drafter, pod_seed, 0)
          {b, tb} = eval_pod(ctx, builder, cand.drafter, ref.drafter, pod_seed, 1)
          {(a + b) / 2, Map.merge(ta, tb, fn _, x, y -> x + y end)}
        end
      )

    StageLoop.result(
      Enum.map(results, &elem(&1, 0)),
      Enum.reduce(
        Enum.map(results, &elem(&1, 1)),
        %{},
        &Map.merge(&2, &1, fn _, x, y -> x + y end)
      )
    )
  end

  # One pod: the candidate in the even seats when `swap` is 0, else the odd ones. Each candidate
  # deck plays each reference deck once; the candidate's points share and the result tally.
  @doc false
  def eval_pod(ctx, builder, cand, ref, seed, swap) do
    {cand_seats, ref_seats} = seats(swap)
    drafters = Map.merge(Map.new(cand_seats, &{&1, cand}), Map.new(ref_seats, &{&1, ref}))
    drafts = Pod.draft(ctx, seed, drafters)
    decks = Pod.decks(ctx, drafts, Map.new(0..7, &{&1, builder}))

    results =
      for c <- cand_seats, r <- ref_seats do
        Pod.play(ctx, decks[c], decks[r], seed * 100 + c * 10 + r, rem(c + r + swap, 2))
      end

    {Enum.sum(Enum.map(results, &Doppelgang.Trophy.points/1)) / length(results),
     Enum.frequencies(results)}
  end

  defp seats(0), do: {[0, 2, 4, 6], [1, 3, 5, 7]}
  defp seats(1), do: {[1, 3, 5, 7], [0, 2, 4, 6]}

  # How likely the value network thinks the variant's decks beat the champion's, in the same
  # pods, seats swapped. No games.
  def proxy(ctx, cfg, cand, ref, pairs, seed) do
    builder = builder(ctx)

    scores =
      StageLoop.pmap(1..pairs, cfg.workers, 0.5, %{stage: :draft, seed: seed}, fn i ->
        pod_seed = seed * 1000 + i

        for swap <- [0, 1] do
          {c_seats, r_seats} = seats(swap)

          drafters =
            Map.merge(Map.new(c_seats, &{&1, cand.drafter}), Map.new(r_seats, &{&1, ref.drafter}))

          decks =
            ctx
            |> Pod.draft(pod_seed, drafters)
            |> then(&Pod.decks(ctx, &1, Map.new(0..7, fn s -> {s, builder} end)))

          s = fn seat -> DeckModel.strength(ref.value, decks[seat]) end

          for c <- c_seats, r <- r_seats do
            (DeckModel.chance(ref.value, s.(c), s.(r), true) +
               DeckModel.chance(ref.value, s.(c), s.(r), false)) / 2
          end
        end
        |> List.flatten()
        |> then(&(Enum.sum(&1) / length(&1)))
      end)

    Enum.sum(scores) / length(scores)
  end
end
