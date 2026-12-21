defmodule Mix.Tasks.Doppelgang.Direction do
  @shortdoc "Trains and measures the where-am-I-going draft model"
  @moduledoc """
  Data from 17lands.com, CC BY 4.0.

      mix doppelgang.direction benchmark
      mix doppelgang.direction train [--epochs 6] [--seed 1] [--out path]

  `benchmark` measures how fast top drafters commit: by pick, the share of their picks so far
  that are in the colours of their final deck, and how well their pool so far names the colour
  pair.

  `train` fits `Doppelgang.Direction` to the same 90% of drafts as the pick network, and on the
  held-out drafts prints top-1 accuracy of the colour pair and archetype by pick for the full
  network and a pool-only one, with calibration.
  """

  use Mix.Task

  alias Doppelgang.{ArchetypeModel, ArchetypePick, Direction}
  alias Doppelgang.Direction.Data
  alias Doppelgang.PickModel.Data, as: PickData

  @picks [1, 3, 5, 7, 9, 12, 14, 16, 20, 24, 28, 35, 42]

  @impl true
  def run(args) do
    {opts, [command | _], _} =
      OptionParser.parse(args,
        strict: [
          epochs: :integer,
          seed: :integer,
          out: :string,
          dir: :string,
          rate: :float,
          decay: :float,
          variants: :string
        ]
      )

    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    Doppelgang.MemoryWatchdog.ensure_started()

    case command do
      "train" -> train(opts)
      "benchmark" -> benchmark(opts)
      other -> Mix.raise("unknown command #{inspect(other)}; benchmark or train")
    end
  end

  defp info(text), do: Mix.shell().info(text)

  defp setup(opts) do
    dir = Keyword.get(opts, :dir, "data/17lands")
    data = PickData.load(dir)
    arch = ArchetypeModel.load("fdn")
    labels = ArchetypePick.Data.labels(arch, dir)
    pairs = Data.final_pairs(dir)
    n = length(data.cards)
    {train, test} = PickData.split(data.drafts)
    {data, arch, labels, pairs, n, train, test}
  end

  ## Benchmark

  defp benchmark(opts) do
    {data, _arch, labels, pairs, n, train, test} = setup(opts)
    drafts = train ++ test
    t = Data.tensors(drafts, data.map, n, labels, pairs)
    flags = data.cards |> Data.card_flags() |> Enum.map(&Nx.tensor(&1, type: :f32))
    flags = Nx.stack(flags ++ [Nx.broadcast(0.0, {5})])
    pair_flags = pair_flags()

    chosen = Nx.take(flags, t.chosen)
    final = Nx.take(pair_flags, Nx.max(t.pair, 0))
    valid = Nx.greater_equal(t.pair, 0) |> Nx.new_axis(1)
    # A pick is on colour when none of its colours is outside the final pair; colourless picks
    # (and lands, unmapped cards) don't count either way.
    outside = Nx.sum(Nx.multiply(chosen, Nx.subtract(1, Nx.new_axis(final, 1))), axes: [2])
    coloured = Nx.greater(Nx.sum(chosen, axes: [2]), 0) |> Nx.multiply(valid)
    on = Nx.equal(outside, 0) |> Nx.multiply(coloured)

    cum_on = Nx.cumulative_sum(on, axis: 1)
    cum_col = Nx.cumulative_sum(coloured, axis: 1)

    share = fn at -> Nx.sum(cum_on[[.., at - 1]]) |> Nx.divide(Nx.sum(cum_col[[.., at - 1]])) end
    single = fn at -> Nx.sum(on[[.., at - 1]]) |> Nx.divide(Nx.sum(coloured[[.., at - 1]])) end
    f = &(&1 |> Nx.to_number() |> Float.round(3))

    info("top drafters with a two-colour final deck: #{Nx.to_number(Nx.sum(valid))}")
    info("share of picks so far in final colours, by pick:")
    info(Enum.map_join(@picks, "  ", &"#{&1}: #{f.(share.(&1))}"))
    info("share of that pick in final colours:")
    info(Enum.map_join(@picks, "  ", &"#{&1}: #{f.(single.(&1))}"))

    # The first nine picks of each round are the ones that choose; the rest is what is left.
    keep = Nx.remainder(Nx.iota({42}), 14) |> Nx.less(9)
    main_on = Nx.sum(Nx.multiply(on, keep)) |> Nx.divide(Nx.sum(Nx.multiply(coloured, keep)))
    info("choosing picks (first nine of a round) in final colours: #{f.(main_on)}")

    by_round =
      for r <- 0..2 do
        k = Nx.logical_and(keep, Nx.equal(Nx.quotient(Nx.iota({42}), 14), r))
        Nx.sum(Nx.multiply(on, k)) |> Nx.divide(Nx.sum(Nx.multiply(coloured, k))) |> f.()
      end

    info("  by pack: #{inspect(by_round)}")

    # Settled: from this pick on, at least 90% of the choosing picks are in final colours.
    kept = Nx.multiply(coloured, keep)
    on_k = Nx.multiply(on, keep)

    suffix = fn x ->
      x |> Nx.reverse(axes: [1]) |> Nx.cumulative_sum(axis: 1) |> Nx.reverse(axes: [1])
    end

    ok = Nx.greater_equal(suffix.(on_k), Nx.multiply(0.9, suffix.(kept)))
    settled = Nx.argmax(ok, axis: 1)

    ratio = fn p ->
      Nx.less_equal(settled, p - 1) |> Nx.multiply(valid |> Nx.squeeze(axes: [1]))
    end

    total = Nx.sum(valid)

    info("share of drafters settled (90% of their choosing picks from then on in final colours):")

    info(
      Enum.map_join(
        [1, 4, 6, 8, 9, 12, 16, 20, 24, 28],
        "  ",
        &"by #{&1}: #{f.(Nx.divide(Nx.sum(ratio.(&1)), total))}"
      )
    )

    info("pool-only guess of the colour pair, top-1 by pick (cards inside a pair count 1):")
    pool_only(chosen, pair_flags, t.pair)
  end

  defp pool_only(chosen, pair_flags, pair) do
    # score of a pair at a pick: cards so far wholly inside it, plus a little for any overlap
    inside = fn pf ->
      Nx.sum(Nx.multiply(chosen, Nx.subtract(1, pf)), axes: [2])
      |> Nx.equal(0)
      |> Nx.multiply(Nx.greater(Nx.sum(chosen, axes: [2]), 0))
    end

    any = fn pf -> Nx.greater(Nx.sum(Nx.multiply(chosen, pf), axes: [2]), 0) end

    per_pair =
      for i <- 0..9 do
        pf = pair_flags[i] |> Nx.reshape({1, 1, 5})

        score =
          Nx.add(
            Nx.cumulative_sum(inside.(pf), axis: 1),
            Nx.multiply(0.01, Nx.cumulative_sum(any.(pf), axis: 1))
          )

        score
      end

    best = per_pair |> Nx.stack(axis: 2) |> Nx.argmax(axis: 2)

    hit =
      Nx.equal(best, Nx.new_axis(pair, 1))
      |> Nx.multiply(Nx.new_axis(Nx.greater_equal(pair, 0), 1))

    total = Nx.sum(Nx.greater_equal(pair, 0))

    info(
      Enum.map_join(@picks, "  ", fn p ->
        "#{p}: #{Float.round(Nx.to_number(Nx.sum(hit[[.., p - 1]]) |> Nx.divide(total)), 3)}"
      end)
    )
  end

  defp pair_flags do
    for p <- Data.pairs() do
      for c <- ["W", "U", "B", "R", "G"], do: if(String.contains?(p, c), do: 1.0, else: 0.0)
    end
    |> Nx.tensor(type: :f32)
  end

  ## Training

  defp train(opts) do
    {data, arch, labels, pairs, n, train, test} = setup(opts)
    tr = Data.tensors(train, data.map, n, labels, pairs)
    te = Data.tensors(test, data.map, n, labels, pairs)
    info("drafts: train #{Nx.axis_size(tr.arch, 0)}, test #{Nx.axis_size(te.arch, 0)}")

    value = card_values(train, data, n)
    tables = Direction.tables(data.cards, arch, value)
    true = tables.names == Enum.map(data.cards, & &1.name)
    g = arch.k + 5

    base = Direction.model(tables, nil, nil, nil, arch.k)
    {pm, taken} = raw_all(base, tr)
    stats = Direction.stats_of(pm, taken, 14, 8)
    base = %{base | stats: stats, norm: {Nx.tensor(0.0), Nx.tensor(1.0)}}
    x = sample_rows(base, tr)
    mean = Nx.mean(x.x, axes: [0])
    std = Nx.max(Nx.standard_deviation(x.x, axes: [0]), 1.0e-3)
    norm = {mean, std}
    xs = x.x |> Nx.subtract(mean) |> Nx.divide(std)
    info("training rows: #{Nx.axis_size(xs, 0)} x #{Nx.axis_size(xs, 1)}")

    pool_cols = Direction.pool_columns(g)

    colour_idx = fn r ->
      Enum.to_list((pool_cols + r * g + arch.k)..(pool_cols + r * g + g - 1))
    end

    colour = Enum.to_list(0..(pool_cols - 1)) ++ Enum.flat_map(0..3, colour_idx)

    variants = %{
      "pool" => pool_cols,
      "all" => :all,
      "colour" => colour
    }

    models =
      for v <- Keyword.get(opts, :variants, "pool,colour,all") |> String.split(",") do
        {v, fit(base, norm, xs, x, arch.k, variants[v], opts)}
      end

    report(te, models, arch)
    full = models |> List.last() |> elem(1)

    out = opts[:out] || "priv/pick_models/fdn_direction.etf"
    Direction.save(full, out)
    info("saved #{out}")
  end

  defp fit(base, norm, xs, x, k, columns, opts) do
    cols = select(xs, columns)

    params =
      Direction.train(cols, x.arch, x.pair, k,
        epochs: Keyword.get(opts, :epochs, 6),
        seed: Keyword.get(opts, :seed, 1),
        rate: Keyword.get(opts, :rate, 0.002),
        decay: Keyword.get(opts, :decay, 1.0e-5),
        log: fn {epoch, loss, _} ->
          info(
            "  #{inspect(columns) |> String.slice(0, 12)} epoch #{epoch}: loss #{Float.round(loss, 4)}"
          )
        end
      )

    %{base | norm: norm, params: params, columns: columns}
  end

  defp select(xs, :all), do: xs
  defp select(xs, n) when is_integer(n), do: Nx.slice_along_axis(xs, 0, n, axis: 1)
  defp select(xs, list), do: Nx.take(xs, Nx.tensor(list, type: :s32), axis: 1)

  # Each card's value: 1 less its mean position in the pack when taken over 14 (smoothed).
  defp card_values(drafts, data, n) do
    {sum, count} =
      for d <- drafts, {_, pick, _, c} <- d.picks, i = data.map[c], reduce: {%{}, %{}} do
        {s, k} -> {Map.update(s, i, pick, &(&1 + pick)), Map.update(k, i, 1, &(&1 + 1))}
      end

    for i <- 0..(n - 1), into: %{} do
      ata = (Map.get(sum, i, 0) + 5 * 5.0) / (Map.get(count, i, 0) + 5)
      {Enum.at(data.cards, i).name, max(1.0 - ata / 13, 0.05)}
    end
  end

  @chunk 400

  defp chunks(t, fun) do
    total = Nx.axis_size(t.arch, 0)

    for from <- 0..(total - 1)//@chunk do
      len = min(@chunk, total - from)
      s = fn x -> Nx.slice_along_axis(x, from, len, axis: 0) end
      fun.(from, s.(t.pack), s.(t.chosen), s.(t.arch), s.(t.pair))
    end
  end

  defp raw_all(model, t) do
    parts =
      chunks(t, fn _, pack, chosen, _, _ ->
        {pm, taken, _, _} = Direction.raw(pack, chosen, model.tables.m0, model.tables.m)
        {pm, taken}
      end)

    {parts |> Enum.map(&elem(&1, 0)) |> Nx.concatenate(),
     parts |> Enum.map(&elem(&1, 1)) |> Nx.concatenate()}
  end

  # A deterministic ~35% of the (draft, pick) rows, with their labels.
  defp sample_rows(model, t) do
    parts =
      chunks(t, fn from, pack, chosen, arch, pair ->
        x = Direction.features(model, pack, chosen)
        {d, picks, f} = Nx.shape(x)

        rows =
          for di <- 0..(d - 1),
              p <- 0..(picks - 1),
              rem((from + di) * 7 + p * 13, 20) < 7,
              do: di * picks + p

        idx = Nx.tensor(rows, type: :s32)
        da = Nx.tensor(for(r <- rows, do: div(r, picks)), type: :s32)
        {Nx.take(Nx.reshape(x, {d * picks, f}), idx), Nx.take(arch, da), Nx.take(pair, da)}
      end)

    %{
      x: parts |> Enum.map(&elem(&1, 0)) |> Nx.concatenate(),
      arch: parts |> Enum.map(&elem(&1, 1)) |> Nx.concatenate(),
      pair: parts |> Enum.map(&elem(&1, 2)) |> Nx.concatenate()
    }
  end

  ## Evaluation

  defp report(te, models, arch) do
    pair_of = arch |> ArchetypeModel.archetypes() |> Enum.map(&Data.pair_index(&1.pair))
    pair_map = Nx.tensor(pair_of, type: :s32)

    for {name, model} <- models do
      parts =
        chunks(te, fn _, pack, chosen, a, p ->
          x = Direction.features(model, pack, chosen)
          {d, picks, f} = Nx.shape(x)
          {pa, pc} = Direction.probabilities(model, Nx.reshape(x, {d * picks, f}))
          {Nx.reshape(pa, {d, picks, arch.k}), Nx.reshape(pc, {d, picks, 10}), a, p}
        end)

      pa = parts |> Enum.map(&elem(&1, 0)) |> Nx.concatenate()
      pc = parts |> Enum.map(&elem(&1, 1)) |> Nx.concatenate()
      a = parts |> Enum.map(&elem(&1, 2)) |> Nx.concatenate()
      p = parts |> Enum.map(&elem(&1, 3)) |> Nx.concatenate()
      valid = Nx.greater_equal(p, 0)

      # colour pair from the archetype head: sum its probability by the archetype's pair
      onehot = Nx.equal(Nx.new_axis(pair_map, 1), Nx.iota({1, 10})) |> Nx.as_type(:f32)
      pc_arch = Nx.dot(pa, [2], onehot, [0])

      line = fn label, probs, truth, mask ->
        top = Nx.argmax(probs, axis: 2)
        conf = Nx.reduce_max(probs, axes: [2])
        hit = Nx.equal(top, Nx.new_axis(truth, 1)) |> Nx.multiply(Nx.new_axis(mask, 1))
        total = Nx.sum(mask)

        accs =
          Enum.map(@picks, fn at ->
            "#{at}: #{Float.round(Nx.to_number(Nx.sum(hit[[.., at - 1]]) |> Nx.divide(total)) * 100, 1)}"
          end)

        info("#{name} #{label}: " <> Enum.join(accs, "  "))
        {hit, conf, mask}
      end

      one = Nx.broadcast(1, Nx.shape(a))
      line.("colour pair (pair head)", pc, p, valid)
      line.("colour pair (from archetype head)", pc_arch, p, valid)
      {ha, ca, ma} = line.("archetype", pa, a, one)
      {hp, cp, mp} = line.("colour pair", pc, p, valid)
      calibration(name <> " archetype", ha, ca, ma)
      calibration(name <> " colour pair", hp, cp, mp)
    end
  end

  # Confidence bins at picks 9 and 16: mean confidence against accuracy.
  defp calibration(label, hit, conf, mask) do
    for at <- [9, 16] do
      h = Nx.to_flat_list(hit[[.., at - 1]])
      c = Nx.to_flat_list(conf[[.., at - 1]])
      m = Nx.to_flat_list(mask)
      rows = for {x, y, z} <- Enum.zip([h, c, m]), z > 0, do: {y, x}
      total = length(rows)

      bins =
        rows
        |> Enum.group_by(fn {c, _} -> min(trunc(c * 5), 4) end)
        |> Enum.sort()
        |> Enum.map(fn {b, rs} ->
          n = length(rs)
          conf = Enum.sum(Enum.map(rs, &elem(&1, 0))) / n
          acc = Enum.sum(Enum.map(rs, &elem(&1, 1))) / n
          {b, n, conf, acc}
        end)

      ece = Enum.sum(for {_, n, c, a} <- bins, do: n * abs(c - a)) / total

      info(
        "#{label} calibration at pick #{at} (ECE #{Float.round(ece, 3)}): " <>
          Enum.map_join(bins, "  ", fn {_, n, c, a} ->
            "conf #{Float.round(c, 2)} acc #{Float.round(a, 2)} (#{n})"
          end)
      )
    end
  end
end
