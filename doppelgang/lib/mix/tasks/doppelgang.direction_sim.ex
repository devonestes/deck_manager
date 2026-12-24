defmodule Mix.Tasks.Doppelgang.DirectionSim do
  @shortdoc "Tests the draft system's reading of signals in simulated pods"
  @moduledoc """
      mix doppelgang.direction_sim table [--drafts 300] [--workers 6]

  The table model: all eight seats are forced into random archetypes; a network on the features
  of `Doppelgang.Direction` (own pool, what is left in the packs, what the wheel shows was taken)
  learns the colour pair and archetype of the neighbour that feeds the seat in the current
  round, on 80% of the drafts, and is scored by pick on the rest against the same network
  given the seat's own pool only.

      mix doppelgang.direction_sim lane [--drafts 60] [--workers 6] [--variants plain,old,new]

  The open-lane test: seven seats are forced into archetypes of the three colour pairs that
  share no colour with one chosen pair (so that pair is open, 6 drafts for each of the ten
  pairs); the eighth seat drafts with the plain pick network (`plain`), the archetype system
  without the direction model (`old`) or with it (`new`). Prints how often its pool ends with
  the open pair as its best, by which pick that was settled for good, and the share of its picks
  in the open pair's colours by pack.
  """

  use Mix.Task

  alias Doppelgang.{ArchetypeModel, ArchetypePick, Direction, Draft, Environment, PickModel}
  alias Doppelgang.ArchetypePick.Selector
  alias Doppelgang.Direction.Data

  @colours ["W", "U", "B", "R", "G"]

  @impl true
  def run(args) do
    {opts, [command | _], _} =
      OptionParser.parse(args,
        strict: [
          drafts: :integer,
          workers: :integer,
          variants: :string,
          sharpen: :float,
          gamma: :float,
          commit: :integer,
          save: :string,
          cache: :string,
          mu: :float,
          model: :string,
          lanes: :boolean
        ]
      )

    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    Doppelgang.MemoryWatchdog.ensure_started()

    case command do
      "lane" -> lane(opts)
      "table" -> table(opts)
      other -> Mix.raise("unknown command #{inspect(other)}; lane or table")
    end
  end

  defp info(text), do: Mix.shell().info(text)

  defp systems(opts) do
    arch = ArchetypeModel.load("fdn")
    conditioned = ArchetypePick.load()
    selector = conditioned.info[:selector] || %{}
    old = Selector.system(conditioned, arch, selector)

    tuned = %{
      direction: Direction.load(opts[:model]),
      mu: Keyword.get(opts, :mu, 0.0),
      t_start: Keyword.get(opts, :sharpen, 1.0),
      t_end: Keyword.get(opts, :sharpen, 1.0),
      gamma: Keyword.get(opts, :gamma, 0.0),
      alpha: 1.0,
      beta: 0.0,
      floor: 0.0
    }

    %{
      arch: arch,
      old: old,
      new: Selector.system(conditioned, arch, Map.merge(selector, tuned)),
      plain: PickModel.load()
    }
  end

  defp seats_for(variant, systems, test, forced) do
    forced = Map.new(forced, fn {s, a} -> {s, Selector.with_opts(systems.old, force: a)} end)

    case variant do
      "plain" ->
        [seat_archetype_networks: forced, seat_networks: %{test => systems.plain}]

      "old" ->
        [seat_archetype_networks: Map.put(forced, test, systems.old)]

      "new" ->
        [seat_archetype_networks: Map.put(forced, test, systems.new)]

      {"oracle", id} ->
        [
          seat_archetype_networks:
            Map.put(forced, test, Selector.with_opts(systems.old, force: id))
        ]
    end
  end

  ## Open lane

  defp lane(opts) do
    drafts = Keyword.get(opts, :drafts, 60)
    workers = Keyword.get(opts, :workers, Doppelgang.Workers.default())
    variants = opts |> Keyword.get(:variants, "plain,old,new") |> String.split(",")
    systems = systems(opts)
    source = Environment.source(:fdn)
    values = Environment.values(:fdn, Environment.cards(source))
    pairs = Data.pairs()

    by_pair =
      systems.arch
      |> ArchetypeModel.archetypes()
      |> Enum.group_by(&Data.pair_index(&1.pair), & &1.id)

    jobs =
      for i <- 0..(drafts - 1) do
        open = rem(i, 10)
        test = rem(i * 3 + div(i, 10), 8)
        rng = :rand.seed_s(:exsss, {i, 17, 5})
        disjoint = for {p, j} <- Enum.with_index(pairs), disjoint?(p, Enum.at(pairs, open)), do: j

        {forced, _} =
          Enum.map_reduce(Enum.reject(0..7, &(&1 == test)), rng, fn s, rng ->
            pair = Enum.at(disjoint, rem(s, length(disjoint)))
            ids = Map.get(by_pair, pair, [])
            {r, rng} = :rand.uniform_s(length(ids), rng)
            {{s, Enum.at(ids, r - 1)}, rng}
          end)

        {i, open, test, forced}
      end

    results =
      for variant <- variants, into: %{} do
        started = System.monotonic_time(:second)

        rows =
          jobs
          |> Task.async_stream(
            fn {i, open, test, forced} ->
              variant = if variant == "oracle", do: {"oracle", hd(by_pair[open])}, else: variant

              result =
                source
                |> Draft.run(
                  [seed: 700_000 + i, values: values] ++ seats_for(variant, systems, test, forced)
                )
                |> Enum.find(&(&1.seat == test))

              {open, measure(result.picks, open)}
            end,
            max_concurrency: workers,
            timeout: :infinity
          )
          |> Enum.map(fn {:ok, r} -> r end)

        info(
          "#{variant}: #{length(rows)} drafts in #{System.monotonic_time(:second) - started} s"
        )

        {variant, rows}
      end

    for variant <- variants, do: report(variant, results[variant], drafts)
  end

  ## Table model

  defp table(opts) do
    drafts = Keyword.get(opts, :drafts, 300)
    workers = Keyword.get(opts, :workers, Doppelgang.Workers.default())
    systems = systems(opts)
    original = Direction.load(opts[:model])
    model = %{original | columns: :all}
    source = Environment.source(:fdn)
    values = Environment.values(:fdn, Environment.cards(source))

    arch_pairs =
      systems.arch |> ArchetypeModel.archetypes() |> Enum.map(&Data.pair_index(&1.pair))

    k = systems.arch.k
    n = Nx.axis_size(model.tables.m, 0) - 1
    idx = fn name -> Map.get(model.tables.index, name, n) end

    views =
      cached(opts[:cache], fn ->
        generate(drafts, workers, systems, source, values, arch_pairs, idx, n, opts[:lanes])
      end)

    info("seat views: #{length(views)}")
    {train, test} = Enum.split(views, round(length(views) * 0.8))

    tensors = fn vs ->
      pack = Nx.tensor(Enum.map(vs, &elem(&1, 0)), type: :s32)
      chosen = Nx.tensor(Enum.map(vs, &elem(&1, 1)), type: :s32)
      x = Direction.features(model, pack, chosen)
      {d, t, f} = Nx.shape(x)
      arch = vs |> Enum.flat_map(&elem(&1, 2)) |> Nx.tensor(type: :s32)
      open = vs |> Enum.flat_map(&elem(&1, 3)) |> Nx.tensor(type: :s32)
      {Nx.reshape(x, {d * t, f}), arch, open}
    end

    {xt, at, ot} = tensors.(train)
    {xe, ae, oe} = tensors.(test)
    pool = Direction.pool_columns(k + 5)
    cut = fn x, c -> if c == :all, do: x, else: Nx.slice_along_axis(x, 0, c, axis: 1) end
    pair_map = Nx.tensor(arch_pairs, type: :s32)
    onehot = pair_map |> Nx.new_axis(1) |> Nx.equal(Nx.iota({1, 10})) |> Nx.as_type(:f32)

    trained =
      for {name, cols} <- [{"own pool only", pool}, {"with signals", :all}] do
        params = Direction.train(cut.(xt, cols), at, ot, k, epochs: 6, decay: 1.0e-4)
        {la, lo} = Direction.forward(params, cut.(xe, cols))
        pa = Nx.exp(Nx.subtract(la, Nx.logsumexp(la, axes: [1], keep_axes: true)))
        neighbour_pair = Nx.dot(pa, onehot)
        truth_pair = Nx.take(pair_map, ae)
        table_line(name <> " colour pair of the feeding neighbour", neighbour_pair, truth_pair)
        table_line(name <> " archetype of the feeding neighbour", la, ae)
        table_line(name <> " least contested colour pair at the table", lo, oe)
        params
      end

    info("chance: colour pair 10%, archetype 5%")

    if opts[:save] do
      Direction.save(%{original | table: List.last(trained)}, opts[:save])
      info("saved #{opts[:save]}")
    end
  end

  defp cached(nil, fun), do: fun.()

  defp cached(path, fun) do
    if File.exists?(path) do
      path |> File.read!() |> :erlang.binary_to_term()
    else
      views = fun.()
      File.write!(path, :erlang.term_to_binary(views))
      views
    end
  end

  # Seat views of `drafts` pods whose seats are all forced into random archetypes: `{packs, picks,
  # per-pick archetype of the neighbour feeding the seat, per-pick least contested pair}`.
  defp generate(drafts, workers, systems, source, values, arch_pairs, idx, n, lanes) do
    k = systems.arch.k
    pair_sets = for p <- Data.pairs(), do: String.graphemes(p)

    1..drafts
    |> Task.async_stream(
      fn i ->
        rng = :rand.seed_s(:exsss, {i, 23, 7})

        by_pair =
          systems.arch
          |> ArchetypeModel.archetypes()
          |> Enum.group_by(&Data.pair_index(&1.pair), & &1.id)

        open = rem(i, 10)
        free = rem(i, 8)

        disjoint =
          for {p, j} <- Enum.with_index(Data.pairs()),
              disjoint?(p, Enum.at(Data.pairs(), open)),
              do: j

        {forced, _} =
          Enum.map_reduce(0..7, rng, fn s, rng ->
            if lanes && s != free do
              ids = Map.fetch!(by_pair, Enum.at(disjoint, rem(s, length(disjoint))))
              {r, rng} = :rand.uniform_s(length(ids), rng)
              {{s, Enum.at(ids, r - 1)}, rng}
            else
              {r, rng} = :rand.uniform_s(k, rng)
              {{s, r - 1}, rng}
            end
          end)

        forced = Map.new(forced)
        sel = Map.new(forced, fn {s, a} -> {s, Selector.with_opts(systems.old, force: a)} end)

        result =
          Draft.run(source, seed: 800_000 + i, values: values, seat_archetype_networks: sel)

        for r <- result do
          pack =
            Enum.map(r.packs, fn p ->
              p
              |> Enum.map(&idx.(&1.name))
              |> Enum.take(14)
              |> then(&(&1 ++ List.duplicate(n, 14 - length(&1))))
            end)

          chosen = Enum.map(r.picks, &idx.(&1.name))

          up =
            for t <- 0..41,
                do: if(rem(div(t, 14), 2) == 0, do: rem(r.seat + 7, 8), else: rem(r.seat + 1, 8))

          # the pair the other seven overlap least, ties broken by the draft and seat
          others =
            for {s, a} <- forced, s != r.seat, do: Enum.at(pair_sets, Enum.at(arch_pairs, a))

          contest =
            for {q, j} <- Enum.with_index(pair_sets) do
              {Enum.sum(for o <- others, do: length(q -- q -- o)), :erlang.phash2({i, r.seat, j}),
               j}
            end

          {_, _, open} = Enum.min(contest)
          {pack, chosen, Enum.map(up, &forced[&1]), List.duplicate(open, 42)}
        end
      end,
      max_concurrency: workers,
      timeout: :infinity
    )
    |> Enum.flat_map(fn {:ok, v} -> v end)
  end

  defp table_line(label, logits, truth) do
    hit = logits |> Nx.argmax(axis: 1) |> Nx.equal(truth)
    rows = Nx.axis_size(hit, 0)
    hit = Nx.reshape(hit, {div(rows, 42), 42})

    acc =
      Enum.map_join([3, 5, 8, 12, 14, 17, 20, 22, 26, 31, 36, 42], "  ", fn at ->
        "#{at}: #{Float.round(Nx.to_number(Nx.mean(hit[[.., at - 1]])) * 100, 1)}"
      end)

    info("#{label}: #{acc}")
  end

  defp disjoint?(a, b), do: not Enum.any?(String.graphemes(a), &String.contains?(b, &1))

  # Best pair of the pool after each pick, and the share of picks in the open pair's colours.
  defp measure(picks, open) do
    flags =
      Enum.map(picks, fn c ->
        for {f, i} <- Enum.with_index(PickModel.colour_flags(c)), f == 1.0, do: i
      end)

    pair_sets =
      for p <- Data.pairs(),
          do: for(c <- String.graphemes(p), do: Enum.find_index(@colours, &(&1 == c)))

    best =
      for t <- 1..length(flags) do
        pool = Enum.take(flags, t)

        scores =
          for q <- pair_sets do
            Enum.count(pool, &(&1 != [] and Enum.all?(&1, fn c -> c in q end))) +
              0.01 * Enum.count(pool, &Enum.any?(&1, fn c -> c in q end))
          end

        scores |> Enum.with_index() |> Enum.max_by(&elem(&1, 0)) |> elem(1)
      end

    # the pick from which the best pair is the open one for good
    lock =
      best
      |> Enum.with_index(1)
      |> Enum.reverse()
      |> Enum.take_while(fn {b, _} -> b == open end)
      |> List.last()
      |> case do
        nil -> nil
        {_, t} -> t
      end

    open_set = Enum.at(pair_sets, open)

    on =
      for f <- flags, f != [], do: Enum.all?(f, &(&1 in open_set))

    by_pack =
      for r <- 0..2 do
        rows =
          for {f, t} <- Enum.with_index(flags),
              div(t, 14) == r,
              f != [],
              do: Enum.all?(f, &(&1 in open_set))

        Enum.count(rows, & &1) / max(length(rows), 1)
      end

    _ = on
    %{lock: lock, ends: List.last(best) == open, by_pack: by_pack}
  end

  defp report(variant, rows, drafts) do
    ms = Enum.map(rows, &elem(&1, 1))
    ends = Enum.count(ms, & &1.ends)
    locks = for %{lock: l} <- ms, l != nil, do: l
    by = fn t -> Float.round(Enum.count(locks, &(&1 <= t)) / drafts, 2) end
    mean = if locks == [], do: 0, else: Float.round(Enum.sum(locks) / length(locks), 1)

    packs =
      for r <- 0..2, do: Float.round(Enum.sum(Enum.map(ms, &Enum.at(&1.by_pack, r))) / drafts, 2)

    p = ends / drafts
    se = :math.sqrt(p * (1 - p) / drafts)

    info(
      "#{variant}: ends in the open pair #{ends}/#{drafts} (#{Float.round(100 * p, 1)}% +- #{Float.round(196 * se, 1)}), " <>
        "settled by pick 9: #{by.(9)}, 16: #{by.(16)}, 24: #{by.(24)}, mean settle pick #{mean}, " <>
        "picks in open colours by pack #{inspect(packs)}"
    )
  end
end
