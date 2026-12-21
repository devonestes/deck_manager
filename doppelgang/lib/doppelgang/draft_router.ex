defmodule Doppelgang.DraftRouter do
  @moduledoc """
  Which deck type is a drafting seat heading for? A small network that every pick of a draft asks
  afresh, so control passes from the shared drafter to the networks of the types the draft is
  heading for as it becomes clear, and passes back or across when the lane dries up. Nothing is
  locked in.

  ## Transferable

  Every type is scored by the same small network (shared weights) from features describing that
  type relative to this seat (`features/5`), so the router has no per-type outputs and no type
  ids, set names or card names as inputs: it works for any number of types in any format,
  including one never seen, and can be pretrained on one format (human drafts) and fine-tuned on
  another. Per type: its share of the pool's mixture (`Doppelgang.DeckNets.mixture/2`), the log of
  it, its rank, its gap to the best other type, its prior, how much of its cards are in the pack in
  front of the seat compared with what the format would normally show, how open its colours looked
  (`Doppelgang.Draft.read/5`), how well the pool's colours match them, and where in the draft it
  is as fractions of the draft (packs are 14 or 15 cards). One more score, "unclear", comes from
  the draft position and the shape of the mixture (top share, gap, spread). A softmax over the
  types and "unclear" gives the chance of each type being the type of the deck finally built, or
  of none (no type reaches `Doppelgang.DeckNets.min_share/0`).

  ## Training data

  `seat_rows/4` makes the rows of one seat from any sequence of `{pack seen, card taken}` and the
  final deck, so human drafts can go through it as well as the bots' (`pod_rows/5`). Train on
  normal drafts only: a steered seat would teach the router that steering always works. `fit/4`
  takes `start:` weights, divides the pods into training and held-out by pod, keeps the epoch
  that is best on the held-out pods, and judges the result against the mixture rule (and a base
  router, if given) on them. The model records what it was trained on (`trained_on`).

  What is used, in order: the environment's own router, a base router (`priv/router_model.etf`),
  the mixture rule; each only if it beats the next on held-out drafts of the environment
  (`Doppelgang.DeckDraftLoop`).
  """

  import Nx.Defn

  alias Doppelgang.{Card, Cube, Draft, DeckNets, PickModel}

  @colours [:W, :U, :B, :R, :G]
  # Per type: share, log share, rank, gap, prior, flow ratio, flow share, openness, colour match,
  # and four draft-position fractions; for "unclear": the four position fractions, top share, gap,
  # spread (entropy), strongest flow ratio.
  @dt 13
  @du 8
  @ht 16
  @hu 8

  @doc "Feature widths: `{per type, for unclear}`."
  def widths, do: {@dt, @du}

  @doc "The path of the base router (pretrained on another format), if the project has one."
  def base_path, do: Path.join(:code.priv_dir(:doppelgang), "router_model.etf")

  @doc "The base router, or nil."
  def base do
    path = base_path()
    if File.exists?(path), do: path |> File.read!() |> :erlang.binary_to_term()
  end

  ## Input

  # Each type's colour weights (the colours of the cards it fits, by fit), for a table, worked out
  # once: `[[w per colour]]`.
  defp colour_weights(table) do
    key = {__MODULE__, :colours, :erlang.phash2({table.k, table.prior, map_size(table.fit)})}

    case :persistent_term.get(key, nil) do
      nil ->
        zero = List.duplicate(0.0, length(@colours))

        sums =
          Enum.reduce(table.fit, List.duplicate(zero, table.k), fn {name, fit}, acc ->
            flags = colour_flags(name)

            if flags == nil,
              do: acc,
              else:
                Enum.zip_with(acc, fit, fn row, f ->
                  Enum.zip_with(row, flags, &(&1 + f * &2))
                end)
          end)

        weights =
          for row <- sums do
            total = max(Enum.sum(row), 1.0e-9)
            Enum.map(row, &(&1 / total))
          end

        :persistent_term.put(key, weights)
        weights

      weights ->
        weights
    end
  end

  defp colour_flags(name) do
    if Card.card?(name) do
      card = Card.get(name)
      cs = card_colours(card)
      Enum.map(@colours, &if(&1 in cs, do: 1.0 / max(length(cs), 1), else: 0.0))
    end
  end

  defp card_colours(%Card{} = card), do: if(Cube.land?(card), do: [], else: Cube.colours(card))

  @doc """
  `{type features, unclear features}` for a seat holding `pool` (cards) with `pack` (cards) in
  front of it and `read` (`Draft.read/5`), under `table` (`Doppelgang.ArchetypeLean.table/2`):
  a list of `k` rows of the width `widths/0` and one row for "unclear".
  """
  def features(table, pool, pack, read, pack_size) do
    k = table.k
    names = Enum.map(pool, & &1.name)
    lifts = for n <- names, l = table.lift[n], do: l
    mix = Doppelgang.ArchetypeLean.mixture(table, lifts)
    fits = for c <- pack, f = table.fit[c.name], do: f

    flow =
      case fits do
        [] -> List.duplicate(0.0, k)
        _ -> fits |> Enum.zip_with(&Enum.sum/1) |> Enum.map(&(&1 / length(fits)))
      end

    flow_total = max(Enum.sum(flow), 1.0e-9)
    cw = colour_weights(table)
    open = Draft.openness(read)

    open_row =
      Enum.map(@colours, fn c -> (Map.get(open, c, 0.0) / 2.0) |> max(-2.0) |> min(2.0) end)

    taken = length(pool)
    ps = max(pack_size, 1)
    colours = Enum.flat_map(pool, &card_colours/1)
    total = max(length(colours), 1)
    pool_row = Enum.map(@colours, fn c -> Enum.count(colours, &(&1 == c)) / total end)

    pos = [
      min(taken / (3 * ps), 1.0),
      min(rem(taken, ps) / ps, 1.0),
      min(div(taken, ps), 2) / 2,
      min(taken / (3 * ps), 1.0)
    ]

    ranked = mix |> Enum.sort(:desc)
    [top | rest] = ranked
    second = List.first(rest) || 0.0
    order = mix |> Enum.with_index() |> Enum.sort_by(&(-elem(&1, 0))) |> Enum.map(&elem(&1, 1))
    rank = order |> Enum.with_index() |> Map.new()
    denom = max(k - 1, 1)

    types =
      for {{{share, prior}, f}, j} <- Enum.with_index(Enum.zip(Enum.zip(mix, table.prior), flow)) do
        others = if share >= top, do: second, else: top
        w = Enum.at(cw, j)
        ratio = min(f / (prior + 1.0e-3), 5.0) / 5.0

        [
          share,
          (:math.log(share + 1.0e-3) + 7.0) / 7.0,
          rank[j] / denom,
          share - others,
          prior * k,
          ratio,
          f / flow_total,
          dot(w, open_row),
          dot(w, pool_row)
        ] ++ pos
      end

    entropy =
      -Enum.sum(for p <- mix, p > 0, do: p * :math.log(p)) / max(:math.log(max(k, 2)), 1.0e-9)

    best_ratio =
      flow
      |> Enum.zip(table.prior)
      |> Enum.map(fn {f, p} -> min(f / (p + 1.0e-3), 5.0) / 5.0 end)
      |> Enum.max(fn -> 0.0 end)

    {types, pos ++ [top, top - second, entropy, best_ratio]}
  end

  defp dot(a, b), do: Enum.zip_reduce(a, b, 0.0, fn x, y, acc -> acc + x * y end)

  ## Prediction

  @doc """
  The router's chances for features (`features/5`): `{[probability of each type], probability of
  none}`; they sum to 1. Plain Elixir: it runs at every pick.
  """
  def predict(%{tw1: tw1, tb1: tb1, tw2: tw2, tb2: tb2} = m, {types, unclear}) do
    score = fn x ->
      h = Enum.zip_with(tw1, tb1, fn col, b -> max(dot(col, x) + b, 0.0) end)
      dot(tw2, h) + tb2
    end

    zt = Enum.map(types, score)

    hu = Enum.zip_with(m.uw1, m.ub1, fn col, b -> max(dot(col, unclear) + b, 0.0) end)
    zu = dot(m.uw2, hu) + m.ub2
    z = zt ++ [zu]
    top = Enum.max(z)
    es = Enum.map(z, &:math.exp(&1 - top))
    total = Enum.sum(es)
    ps = Enum.map(es, &(&1 / total))
    {Enum.take(ps, length(zt)), List.last(ps)}
  end

  ## Rows

  @doc """
  The rows of one seat from any sequence of `{pack seen, card taken}` (cards) and the seat's
  final deck (names): `[{type features, unclear features, label, picks made}]` with `label` the
  index of the type the deck belongs to under `table` (share at least `DeckNets.min_share/0`) or
  `table.k` for none. Options: `values` and `shares` (`Draft.shares/2`) replay how open the
  colours looked as the packs went by (else openness is 0), `pack_size` (15).
  """
  def seat_rows(table, sequence, deck, opts \\ []) do
    label = label(table, deck)
    pack_size = Keyword.get(opts, :pack_size, 15)
    values = Keyword.get(opts, :values)
    shares = Keyword.get(opts, :shares)

    {rows, _} =
      sequence
      |> Enum.with_index()
      |> Enum.map_reduce(%{}, fn {{pack, _card}, i}, read ->
        read =
          if values && shares, do: Draft.read(read, pack, values, shares, pack_size), else: read

        pool = sequence |> Enum.take(i) |> Enum.map(&elem(&1, 1)) |> Enum.reverse()
        {types, unclear} = features(table, pool, pack, read, pack_size)
        {{types, unclear, label, i}, read}
      end)

    rows
  end

  @doc "The type index of a deck (names) under `table`, or `table.k` for none."
  def label(table, deck) do
    {i, share} = DeckNets.top(%{table: table}, deck)
    if share >= DeckNets.min_share(), do: i, else: table.k
  end

  @doc """
  A record of rows for storing, `%{pod:, k:, n:, x: f32 binary, y:, t:}`, from `seat_rows/4`
  output (any number of seats' rows).
  """
  def record(pod, k, rows) do
    %{
      pod: pod,
      k: k,
      n: length(rows),
      x:
        for({types, unclear, _, _} <- rows, into: <<>>, do: pack(List.flatten(types) ++ unclear)),
      y: for({_, _, y, _} <- rows, do: y),
      t: for({_, _, _, t} <- rows, do: t)
    }
  end

  @doc """
  The record of one normal pod: every pick of every seat. `drafts` are `Doppelgang.Draft.run/2`'s
  seats, `decks` the decks `%{seat => names}` built from them, `ctx` the training context
  (`cards`, `values`, `pack_size`), `table` the archetype table of the index.
  """
  def pod_rows(ctx, table, seed, drafts, decks) do
    shares = Draft.shares(ctx.cards, ctx.values)

    rows =
      Enum.flat_map(drafts, fn %{seat: seat, picks: picks, packs: packs} ->
        seat_rows(table, Enum.zip(packs, picks), decks[seat],
          values: ctx.values,
          shares: shares,
          pack_size: ctx.pack_size
        )
      end)

    record(seed, table.k, rows)
  end

  defp pack(x), do: for(v <- x, into: <<>>, do: <<v::float-32-native>>)

  ## Fitting

  @doc """
  Fits a router on `pods` (`record/3` records of `k` types), the held-out pods (a fifth, chosen
  by the pod) choosing the epoch and judging it against the mixture rule and, with `base:`, a
  router pretrained elsewhere. `start` is a router (or any weights) to carry on from. Returns
  `{:ok, model, report}` or `{:skip, why}`. Options: `:epochs` (40), `:rate` (0.003, 0.001 from a
  start), `:seed`, `:base`, `:env` (noted in the model's `trained_on`).
  """
  def fit(pods, k, start, opts \\ []) do
    {held, train} = Enum.split_with(pods, &(rem(:erlang.phash2(&1.pod), 5) == 0))
    n_train = pods_rows(train)
    n_held = pods_rows(held)

    if n_train < 400 or n_held < 100 do
      {:skip, "#{n_train} training and #{n_held} held-out rows are too few"}
    else
      do_fit(train, held, k, start, opts)
    end
  end

  defp pods_rows(pods), do: pods |> Enum.map(& &1.n) |> Enum.sum()

  defp do_fit(train, held, k, start, opts) do
    {xt, xu, y} = tensors(train, k)
    {hxt, hxu, hy} = tensors(held, k)
    epochs = Keyword.get(opts, :epochs, 40)
    rate = Keyword.get(opts, :rate, if(start, do: 0.001, else: 0.003))
    prior = class_prior(train, k)
    params0 = if start, do: from_model(start), else: initial(prior, Keyword.get(opts, :seed, 1))
    zeros = Map.new(params0, fn {key, p} -> {key, Nx.broadcast(0.0, Nx.shape(p))} end)
    n = Nx.axis_size(xt, 0)
    batch = min(512, n)

    {best, _, _, _, _} =
      Enum.reduce_while(
        1..epochs,
        {{params0, held_loss(params0, hxt, hxu, hy)}, params0, zeros, zeros, {0, 0}},
        fn epoch, {best, p, m, v, {t0, bad}} ->
          {p, m, v, t} =
            n
            |> shuffled(epoch)
            |> Enum.chunk_every(batch, batch, :discard)
            |> Enum.reduce({p, m, v, t0}, fn idx, {p, m, v, t} ->
              i = Nx.tensor(idx, type: :s32)

              {p, m, v, _l} =
                step(
                  p,
                  m,
                  v,
                  Nx.take(xt, i),
                  Nx.take(xu, i),
                  Nx.take(y, i),
                  Nx.tensor(t + 1.0),
                  rate
                )

              {p, m, v, t + 1}
            end)

          l = held_loss(p, hxt, hxu, hy)

          cond do
            l < elem(best, 1) - 1.0e-4 -> {:cont, {{p, l}, p, m, v, {t, 0}}}
            bad + 1 >= 5 -> {:halt, {best, p, m, v, {t, bad + 1}}}
            true -> {:cont, {best, p, m, v, {t, bad + 1}}}
          end
        end
      )

    {params, _} = best

    trained_on = %{
      env: Keyword.get(opts, :env),
      rows: pods_rows(train),
      held_rows: pods_rows(held),
      pods: length(train) + length(held),
      k: k,
      from: if(start, do: Map.get(start, :trained_on, :earlier_router), else: :scratch)
    }

    model = params |> to_model() |> Map.put(:trained_on, trained_on)
    {:ok, model, report(model, held, hxt, hxu, hy, k, Keyword.get(opts, :base))}
  end

  defp tensors(pods, k) do
    n = pods_rows(pods)
    d = k * @dt + @du

    x =
      pods
      |> Enum.map(& &1.x)
      |> IO.iodata_to_binary()
      |> Nx.from_binary(:f32, backend: Nx.BinaryBackend)
      |> Nx.reshape({n, d})

    xt = x |> Nx.slice_along_axis(0, k * @dt, axis: 1) |> Nx.reshape({n, k, @dt})
    xu = Nx.slice_along_axis(x, k * @dt, @du, axis: 1)
    {xt, xu, Nx.tensor(Enum.flat_map(pods, & &1.y), type: :s32)}
  end

  defp class_prior(pods, k) do
    counts = pods |> Enum.flat_map(& &1.y) |> Enum.frequencies()
    total = max(Enum.sum(Map.values(counts)), 1)
    (Map.get(counts, k, 0) + 1.0) / (total + 2.0)
  end

  defp shuffled(n, epoch) do
    {keyed, _} =
      Enum.map_reduce(0..(n - 1), :rand.seed_s(:exsss, {epoch, 5, 7}), fn i, rng ->
        {r, rng} = :rand.uniform_s(rng)
        {{r, i}, rng}
      end)

    keyed |> Enum.sort() |> Enum.map(&elem(&1, 1))
  end

  defp initial(none_prior, seed) do
    rng = :rand.seed_s(:exsss, {seed, 29, 7})
    {tw1, rng} = normals(@dt * @ht, :math.sqrt(2 / @dt), rng)
    {tw2, rng} = normals(@ht, 0.3, rng)
    {uw1, rng} = normals(@du * @hu, :math.sqrt(2 / @du), rng)
    {uw2, _} = normals(@hu, 0.3, rng)

    %{
      tw1: tw1 |> Nx.tensor(type: :f32) |> Nx.reshape({@dt, @ht}),
      tb1: Nx.broadcast(Nx.tensor(0.0), {@ht}),
      tw2: Nx.tensor(tw2, type: :f32),
      tb2: Nx.tensor(0.0),
      uw1: uw1 |> Nx.tensor(type: :f32) |> Nx.reshape({@du, @hu}),
      ub1: Nx.broadcast(Nx.tensor(0.0), {@hu}),
      uw2: Nx.tensor(uw2, type: :f32),
      ub2: Nx.tensor(:math.log(none_prior / (1 - none_prior)), type: :f32)
    }
  end

  defp normals(n, sd, rng) do
    Enum.map_reduce(1..n, rng, fn _, rng ->
      {v, rng} = :rand.normal_s(rng)
      {v * sd, rng}
    end)
  end

  defp from_model(m) do
    %{
      tw1: m.tw1 |> Nx.tensor(type: :f32) |> Nx.transpose(),
      tb1: Nx.tensor(m.tb1, type: :f32),
      tw2: Nx.tensor(m.tw2, type: :f32),
      tb2: Nx.tensor(m.tb2, type: :f32),
      uw1: m.uw1 |> Nx.tensor(type: :f32) |> Nx.transpose(),
      ub1: Nx.tensor(m.ub1, type: :f32),
      uw2: Nx.tensor(m.uw2, type: :f32),
      ub2: Nx.tensor(m.ub2, type: :f32)
    }
  end

  defp to_model(p) do
    %{
      kind: :router,
      tw1: p.tw1 |> Nx.transpose() |> Nx.to_list(),
      tb1: Nx.to_flat_list(p.tb1),
      tw2: Nx.to_flat_list(p.tw2),
      tb2: Nx.to_number(p.tb2),
      uw1: p.uw1 |> Nx.transpose() |> Nx.to_list(),
      ub1: Nx.to_flat_list(p.ub1),
      uw2: Nx.to_flat_list(p.uw2),
      ub2: Nx.to_number(p.ub2)
    }
  end

  defn logits(p, xt, xu) do
    zt = Nx.dot(Nx.max(Nx.dot(xt, p.tw1) + p.tb1, 0.0), p.tw2) + p.tb2
    zu = Nx.dot(Nx.max(Nx.dot(xu, p.uw1) + p.ub1, 0.0), p.uw2) + p.ub2
    Nx.concatenate([zt, Nx.new_axis(zu, 1)], axis: 1)
  end

  defn nll(p, xt, xu, y) do
    z = logits(p, xt, xu)
    top = Nx.reduce_max(z, axes: [1], keep_axes: true)
    lse = Nx.log(Nx.sum(Nx.exp(z - top), axes: [1], keep_axes: true)) + top
    chosen = Nx.take_along_axis(z, Nx.new_axis(y, 1), axis: 1)
    Nx.mean(lse - chosen)
  end

  defn loss(p, xt, xu, y) do
    nll(p, xt, xu, y) + 1.0e-4 * (Nx.sum(p.tw1 * p.tw1) + Nx.sum(p.uw1 * p.uw1))
  end

  defn step(p, m, v, xt, xu, y, t, rate) do
    {l, grads} = value_and_grad(p, &loss(&1, xt, xu, y))
    {p, m, v} = PickModel.adam(p, grads, m, v, t, rate)
    {p, m, v, l}
  end

  defp held_loss(p, xt, xu, y), do: Nx.to_number(nll(p, xt, xu, y))

  ## Judging

  @picks [5, 10, 20, 30]

  # Held-out log loss and accuracy of the router, of the mixture rule (and of the base router) overall
  # and at some picks, and how often the router's top type is right when it says about so much.
  defp report(model, held, hxt, hxu, hy, k, base) do
    xt = hxt |> Nx.to_list()
    xu = hxu |> Nx.to_list()
    ys = Nx.to_flat_list(hy)
    ts = Enum.flat_map(held, & &1.t)
    eps = (Enum.count(ys, &(&1 == k)) / max(length(ys), 1)) |> max(0.02) |> min(0.5)
    min_share = DeckNets.min_share()

    rows =
      for {{types, unclear}, y, t} <- Enum.zip([Enum.zip(xt, xu), ys, ts]) do
        feats = {types, unclear}
        {ps, none} = predict(model, feats)
        probs = ps ++ [none]
        mix = Enum.map(types, &hd/1)
        top_mix = Enum.max(mix)
        rule = Enum.map(mix, &(&1 * (1 - eps))) ++ [eps]
        rule_guess = if top_mix >= min_share, do: Enum.find_index(mix, &(&1 == top_mix)), else: k
        guess = probs |> Enum.with_index() |> Enum.max() |> elem(1)

        base_loss =
          if base do
            {bp, bn} = predict(base, feats)
            -:math.log(max(Enum.at(bp ++ [bn], y), 1.0e-6))
          end

        %{
          t: t,
          router: -:math.log(max(Enum.at(probs, y), 1.0e-6)),
          rule: -:math.log(max(Enum.at(rule, y), 1.0e-6)),
          base: base_loss,
          router_ok: guess == y,
          rule_ok: rule_guess == y,
          top: Enum.max(ps),
          top_ok: ps |> Enum.with_index() |> Enum.max() |> elem(1) == y
        }
      end

    summary = fn rs ->
      n = max(length(rs), 1)

      %{
        n: length(rs),
        router_loss: Enum.sum(Enum.map(rs, & &1.router)) / n,
        rule_loss: Enum.sum(Enum.map(rs, & &1.rule)) / n,
        base_loss: if(base, do: Enum.sum(Enum.map(rs, & &1.base)) / n),
        router_acc: Enum.count(rs, & &1.router_ok) / n,
        rule_acc: Enum.count(rs, & &1.rule_ok) / n
      }
    end

    overall = summary.(rows)

    bins =
      for {lo, hi} <- [{0.0, 0.3}, {0.3, 0.5}, {0.5, 0.7}, {0.7, 0.9}, {0.9, 1.01}] do
        in_bin = Enum.filter(rows, &(&1.top >= lo and &1.top < hi))
        %{from: lo, to: min(hi, 1.0), n: length(in_bin), right: Enum.count(in_bin, & &1.top_ok)}
      end

    # What is used: the environment's own router if it beats the base router and the rule, else the
    # base router if it beats the rule, else the rule.
    reference = Enum.min([overall.rule_loss, overall.base_loss || :infinity])

    Map.merge(overall, %{
      better: overall.router_loss < reference,
      base_better: base != nil and overall.base_loss < overall.rule_loss,
      picks: Map.new(@picks, fn p -> {p, summary.(Enum.filter(rows, &(&1.t == p)))} end),
      calibration: bins,
      pods: length(held)
    })
  end

  @doc "A few lines describing a fit's `report`: held-out loss and accuracy, per pick, and calibration."
  def describe(r) do
    f = fn x -> Float.round(x * 1.0, 3) end
    pct = fn x -> "#{Float.round(100 * x, 1)}%" end

    base =
      if r.base_loss,
        do: ", base router #{f.(r.base_loss)}",
        else: ""

    verdict =
      cond do
        r.better -> "own router kept"
        r.base_better -> "base router kept"
        true -> "mixture rule kept"
      end

    head =
      "router vs mixture rule on #{r.n} held-out picks (#{r.pods} pods): log loss #{f.(r.router_loss)} vs " <>
        "#{f.(r.rule_loss)}#{base}, accuracy #{pct.(r.router_acc)} vs #{pct.(r.rule_acc)} -> #{verdict}"

    per =
      for {p, s} <- Enum.sort(r.picks), s.n > 0 do
        "  pick #{p}: loss #{f.(s.router_loss)} vs #{f.(s.rule_loss)}, accuracy #{pct.(s.router_acc)} vs #{pct.(s.rule_acc)} (#{s.n})"
      end

    cal =
      "  calibration (top type's stated chance -> how often right): " <>
        Enum.map_join(r.calibration, ", ", fn b ->
          "#{round(b.from * 100)}-#{round(b.to * 100)}%: #{if b.n == 0, do: "-", else: pct.(b.right / b.n)} of #{b.n}"
        end)

    Enum.join([head | per] ++ [cal], "\n")
  end
end
