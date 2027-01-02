defmodule Doppelgang.DraftRouter.Train do
  @moduledoc """
  Rows, fitting, fine-tuning and evaluation of `Doppelgang.DraftRouter`.

  A row is one pick of one draft as the seat saw it: `%{k, pick, draft, group, label, feats,
  global}`, `feats` the `k` types' features as 32-bit floats in one binary, `label` the type
  of the final deck once the seat's own cards give that type at least a #{0.25} share of the pool's
  mixture, else `-1` (unclear: nothing it holds yet supports the type it ends in, or the final
  deck has no type); `final` is the final deck's type (`-1` for none). Rows hold no card names and nothing from after the
  pick except the label.
  """

  import Nx.Defn
  alias Doppelgang.{ArchetypeLean, CardNet, DraftRouter}

  @f DraftRouter.type_features()
  @g DraftRouter.global_features()
  @eps 0.02
  @live 0.25

  ## Rows

  @doc """
  The rows of one draft. `packs` is the pack (names) the seat looked at before each pick,
  `picks` the cards it took (names, in order), `final_deck` the names of its maindeck (basic
  lands may be left out). Options: `:positions` (pick numbers, 1-based, to keep; default all),
  `:cards_total` (default the number of picks), `:draft` (an id kept in the rows), `:group`.
  """
  def rows(table, packs, picks, final_deck, opts \\ []) do
    k = Map.get(table || %{}, :k, 0)

    if k == 0 or picks == [] do
      []
    else
      table = DraftRouter.prepare(table)
      total = Keyword.get(opts, :cards_total, max(length(picks), 1))
      keep = Keyword.get(opts, :positions)
      final = label(table, final_deck)
      state = DraftRouter.new_state(table, cards_total: total)

      {rows, _} =
        picks
        |> Enum.with_index()
        |> Enum.reduce({[], {state, []}}, fn {card, i}, {rows, {state, pool}} ->
          state = DraftRouter.see(state, Enum.at(packs, i, []))

          rows =
            if keep == nil or (i + 1) in keep do
              {per_type, global} = DraftRouter.features(state, pool)

              [
                %{
                  k: k,
                  pick: i + 1,
                  draft: opts[:draft],
                  group: opts[:group],
                  final: final,
                  label: pick_label(final, per_type, global),
                  feats: pack(per_type),
                  global: pack([global])
                }
                | rows
              ]
            else
              rows
            end

          {rows, {state, [card | pool]}}
        end)

      Enum.reverse(rows)
    end
  end

  # The type the seat is heading for at this pick: the final deck's type once the seat's own
  # cards already give it a live share, else unclear.
  defp pick_label(final, per_type, global) do
    known = Enum.at(global, 5)
    share = if final >= 0, do: per_type |> Enum.at(final) |> Enum.at(1), else: 0.0
    if final >= 0 and known > 0.0 and share >= @live, do: final, else: -1
  end

  @doc "The label of a final deck: its top type, `-1` (unclear) when that type's share is under the minimum."
  def label(table, deck) do
    lifts = for n <- deck, l = table.lift[n], is_list(l), do: l
    mix = ArchetypeLean.mixture(table, lifts)
    {share, i} = mix |> Enum.with_index() |> Enum.max(fn -> {0.0, -1} end)
    if lifts != [] and share >= DraftRouter.min_share(), do: i, else: -1
  end

  defp pack(lists) do
    for l <- lists, x <- l, into: <<>>, do: <<x * 1.0::float-32-native>>
  end

  defp unpack(bin), do: for(<<x::float-32-native <- bin>>, do: x)

  @doc "A row's `{per_type_features, global}`."
  def decode(%{feats: feats, global: global}),
    do: {feats |> unpack() |> Enum.chunk_every(@f), unpack(global)}

  ## Tensors

  defp tensors(rows, kmax) do
    n = length(rows)
    zero = <<0::32>>

    feats = for r <- rows, into: <<>>, do: r.feats <> :binary.copy(zero, (kmax - r.k) * @f)

    mask =
      for r <- rows,
          j <- 0..(kmax - 1),
          into: <<>>,
          do: <<if(j < r.k, do: 1.0, else: 0.0)::float-32-native>>

    global = for r <- rows, into: <<>>, do: r.global

    labels =
      for r <- rows,
          into: <<>>,
          do: <<if(r.label < 0, do: kmax, else: r.label)::signed-32-native>>

    weight = for r <- rows, into: <<>>, do: <<(r[:weight] || 1.0) * 1.0::float-32-native>>

    %{
      x: feats |> Nx.from_binary(:f32) |> Nx.reshape({n, kmax, @f}),
      mask: mask |> Nx.from_binary(:f32) |> Nx.reshape({n, kmax}),
      g: global |> Nx.from_binary(:f32) |> Nx.reshape({n, @g}),
      y: Nx.from_binary(labels, :s32),
      w: Nx.from_binary(weight, :f32)
    }
  end

  ## Network

  defn logits(p, x, mask, g) do
    hg = Nx.dot(g, p.wg) + p.b1
    h = Nx.tanh(Nx.dot(x, p.wf) + Nx.new_axis(hg, 1))
    s = Nx.dot(h, p.w2) + p.b2
    s = Nx.select(mask > 0.5, s, -1.0e9)
    hu = Nx.tanh(Nx.dot(g, p.uw) + p.ub)
    u = Nx.dot(hu, p.u2) + p.u0
    Nx.concatenate([s, Nx.new_axis(u, 1)], axis: 1)
  end

  defn loss(p, anchor, batch, lam) do
    {x, mask, g, y, w} = batch
    z = logits(p, x, mask, g)
    z = z - Nx.reduce_max(z, axes: [1], keep_axes: true)
    logp = z - Nx.log(Nx.sum(Nx.exp(z), axes: [1], keep_axes: true))
    k1 = Nx.axis_size(z, 1)
    oh = Nx.equal(Nx.new_axis(y, 1), Nx.iota({1, k1}))
    nll = -Nx.sum(logp * oh, axes: [1])
    ce = Nx.sum(w * nll) / Nx.sum(w)
    ce + lam * l2(p, anchor)
  end

  deftransformp l2(p, anchor) do
    Enum.reduce(Map.keys(p), Nx.tensor(0.0), fn key, acc ->
      d = Nx.subtract(p[key], anchor[key])
      Nx.add(acc, Nx.sum(Nx.multiply(d, d)))
    end)
  end

  defn step(p, m, v, anchor, batch, t_step, rate, lam) do
    {l, grads} = value_and_grad(p, &loss(&1, anchor, batch, lam))
    {p, m, v} = adam(p, grads, m, v, t_step, rate)
    {p, m, v, l}
  end

  deftransformp adam(params, grads, m, v, t, rate) do
    updated =
      for key <- Map.keys(params) do
        g = grads[key]
        mk = Nx.add(Nx.multiply(0.9, m[key]), Nx.multiply(0.1, g))
        vk = Nx.add(Nx.multiply(0.999, v[key]), Nx.multiply(0.001, Nx.multiply(g, g)))
        mh = Nx.divide(mk, Nx.subtract(1.0, Nx.pow(0.9, t)))
        vh = Nx.divide(vk, Nx.subtract(1.0, Nx.pow(0.999, t)))

        p =
          Nx.subtract(params[key], Nx.multiply(rate, Nx.divide(mh, Nx.add(Nx.sqrt(vh), 1.0e-8))))

        {key, {p, mk, vk}}
      end

    {Map.new(updated, fn {k, {p, _, _}} -> {k, p} end),
     Map.new(updated, fn {k, {_, mk, _}} -> {k, mk} end),
     Map.new(updated, fn {k, {_, _, vk}} -> {k, vk} end)}
  end

  defp init(seed) do
    hidden = Doppelgang.NetSizes.units(:router)
    unclear = Doppelgang.NetSizes.units(:router_unclear)
    key = Nx.Random.key(seed)

    {p, _} =
      Enum.reduce(
        [
          wf: {{@f, hidden}, 0.3},
          wg: {{@g, hidden}, 0.3},
          w2: {{hidden}, 0.3},
          uw: {{@g, unclear}, 0.5},
          u2: {{unclear}, 0.5}
        ],
        {%{}, key},
        fn {name, {shape, scale}}, {acc, key} ->
          {t, key} = Nx.Random.normal(key, 0.0, scale, shape: shape, type: :f32)
          {Map.put(acc, name, t), key}
        end
      )

    Map.merge(p, %{
      b1: Nx.broadcast(0.0, {hidden}),
      b2: Nx.tensor(0.0),
      ub: Nx.broadcast(0.0, {unclear}),
      u0: Nx.tensor(0.0)
    })
  end

  defp to_router(p, temperature, meta) do
    lists = fn key -> p[key] |> Nx.transpose() |> Nx.to_list() end

    %{
      weights: %{
        wf: lists.(:wf),
        wg: lists.(:wg),
        b1: Nx.to_list(p.b1),
        w2: Nx.to_list(p.w2),
        b2: Nx.to_number(p.b2),
        uw: lists.(:uw),
        ub: Nx.to_list(p.ub),
        u2: Nx.to_list(p.u2),
        u0: Nx.to_number(p.u0)
      },
      temperature: temperature,
      floor: DraftRouter.floor_p(),
      meta: meta
    }
  end

  defp from_router(%{weights: w}) do
    t = fn key -> w[key] |> Nx.tensor(type: :f32) |> Nx.transpose() end

    %{
      wf: t.(:wf),
      wg: t.(:wg),
      b1: Nx.tensor(w.b1, type: :f32),
      w2: Nx.tensor(w.w2, type: :f32),
      b2: Nx.tensor(w.b2 * 1.0, type: :f32),
      uw: t.(:uw),
      ub: Nx.tensor(w.ub, type: :f32),
      u2: Nx.tensor(w.u2, type: :f32),
      u0: Nx.tensor(w.u0 * 1.0, type: :f32)
    }
  end

  ## Fitting

  @doc """
  Fits a router on `rows`, with `held` rows (other drafts, other sets) for choosing the
  epoch and the temperature. Options: `:start` (a router to continue from), `:epochs` (8),
  `:batch` (512), `:rate` (0.003), `:seed`, `:anchor` (L2 weight towards the start, 0),
  `:log` (given `{epoch, train_loss, held_loss}`). Rows may carry a `:weight`.
  Returns the router; with no usable rows, `start` (or nil).
  """
  def train(rows, held, opts \\ []) do
    start = opts[:start]
    rows = Enum.filter(rows, &(&1.k > 0))
    held = Enum.filter(held || [], &(&1.k > 0))

    if rows == [] do
      start
    else
      kmax = (rows ++ held) |> Enum.map(& &1.k) |> Enum.max()
      epochs = Keyword.get(opts, :epochs, 8)
      batch = Keyword.get(opts, :batch, 512)
      rate = Keyword.get(opts, :rate, 0.003)
      seed = Keyword.get(opts, :seed, 1)
      lam = Nx.tensor(Keyword.get(opts, :anchor, 0.0) * 1.0)
      log = Keyword.get(opts, :log, fn _ -> :ok end)

      p0 = if start, do: from_router(start), else: init(seed)
      zeros = Map.new(p0, fn {k, t} -> {k, Nx.broadcast(0.0, Nx.shape(t))} end)
      held_t = if held == [], do: nil, else: tensors(held, kmax)

      shuffled = fn rows, ep ->
        rng = :rand.seed_s(:exsss, {seed, ep, 7})

        {keyed, _} =
          Enum.map_reduce(rows, rng, fn r, rng ->
            {x, rng} = :rand.uniform_s(rng)
            {{x, r}, rng}
          end)

        keyed |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1))
      end

      {best, _, _} =
        Enum.reduce(1..epochs, {{p0, held_loss(p0, held_t), 0}, {p0, zeros, zeros}, 0}, fn ep,
                                                                                           {best,
                                                                                            {p, m,
                                                                                             v},
                                                                                            t0} ->
          chunks = rows |> shuffled.(ep) |> Enum.chunk_every(batch)

          {p, m, v, t, sum} =
            Enum.reduce(chunks, {p, m, v, t0, 0.0}, fn chunk, {p, m, v, t, sum} ->
              d = tensors(chunk, kmax)
              t = t + 1

              {p, m, v, l} =
                step(
                  p,
                  m,
                  v,
                  p0,
                  {d.x, d.mask, d.g, d.y, d.w},
                  Nx.tensor(t * 1.0),
                  Nx.tensor(rate),
                  lam
                )

              {p, m, v, t, sum + Nx.to_number(l)}
            end)

          hl = held_loss(p, held_t)
          log.({ep, sum / max(length(chunks), 1), hl})
          {_, bl, _} = best
          best = if held_t == nil or hl < bl, do: {p, hl, ep}, else: best
          {best, {p, m, v}, t}
        end)

      {p, hl, ep} = best
      meta = %{epochs: ep, held_loss: hl, rows: length(rows), sets: opts[:sets]}
      router = to_router(p, 1.0, meta)
      temperature = if held == [], do: 1.0, else: fit_temperature(router, held)
      %{router | temperature: temperature}
    end
  end

  defp held_loss(_p, nil), do: 1.0e9

  defp held_loss(p, d) do
    z = logits(p, d.x, d.mask, d.g)
    z = Nx.subtract(z, Nx.reduce_max(z, axes: [1], keep_axes: true))
    logp = Nx.subtract(z, Nx.log(Nx.sum(Nx.exp(z), axes: [1], keep_axes: true)))
    oh = Nx.equal(Nx.new_axis(d.y, 1), Nx.iota({1, Nx.axis_size(z, 1)}))
    Nx.to_number(Nx.negate(Nx.divide(Nx.sum(Nx.multiply(logp, oh)), Nx.axis_size(z, 0))))
  end

  defp fit_temperature(router, held) do
    sample = Enum.take_every(held, max(div(length(held), 8000), 1))
    decoded = Enum.map(sample, &{&1, decode(&1)})

    Enum.min_by([0.7, 0.85, 1.0, 1.15, 1.3, 1.5, 1.75, 2.0, 2.5], fn t ->
      r = %{router | temperature: t}
      Enum.sum(for {row, {f, g}} <- decoded, do: nll(DraftRouter.from_features(r, f, g), row))
    end)
  end

  # Log loss of a distribution on a row, with the evaluation's common floor.
  defp nll(%{types: types, unclear: u}, %{label: label}) do
    k = length(types)
    p = if label < 0, do: u, else: Enum.at(types, label)
    -:math.log((1 - @eps) * p + @eps / (k + 1))
  end

  ## Fine-tuning

  @doc """
  Continues `router` on `rows_by_pod` (a list of pods, each a list of rows). The newest
  quarter of the pods (the last ones) is held out and judged: the fine-tuned router
  replaces the old one only if its log loss there improves; the fit stays near the start (an
  L2 pull that is stronger the fewer rows there are) and uses a small rate. Options:
  `:epochs` (3), `:rate` (0.0005), `:min_rows` (400), `:seed`.
  Returns `{router, report}`.
  """
  def fine_tune(router, rows_by_pod, opts \\ []) do
    pods = Enum.reject(rows_by_pod, &(&1 == []))
    min_rows = Keyword.get(opts, :min_rows, 400)
    n_hold = max(div(length(pods), 4), 1)
    {fit, held} = Enum.split(pods, max(length(pods) - n_hold, 0))
    fit_rows = List.flatten(fit)
    held_rows = List.flatten(held)

    cond do
      router == nil ->
        {nil, %{kept: :old, reason: "no router to fine-tune"}}

      length(fit_rows) < min_rows or held_rows == [] ->
        {router, %{kept: :old, reason: "too few rows", rows: length(fit_rows)}}

      true ->
        lam = 2000.0 / length(fit_rows)

        trained =
          train(fit_rows, [],
            start: router,
            epochs: Keyword.get(opts, :epochs, 3),
            rate: Keyword.get(opts, :rate, 0.0005),
            anchor: lam,
            seed: Keyword.get(opts, :seed, 1)
          )

        trained =
          CardNet.carry(
            %{
              trained
              | temperature: router.temperature,
                meta: Map.put(trained.meta, :fine_tuned, true)
            },
            router
          )

        old = evaluate(router, held_rows).logloss
        new = evaluate(trained, held_rows).logloss

        report = %{
          old_logloss: old,
          new_logloss: new,
          rows: length(fit_rows),
          held_rows: length(held_rows)
        }

        if new < old - 1.0e-4,
          do: {trained, Map.put(report, :kept, :new)},
          else: {router, Map.put(report, :kept, :old)}
    end
  end

  @doc """
  The part of a router that reads single cards, `old` before a turn and `new` after the rest of it was fitted, from the seats `drafts` of pods
  (`[[%{packs:, picks:, rows:}]]`: names, and `rows/5` of all its picks; `packs` hold `pack_size` cards at first), the newest quarter held out as in
  `fine_tune/3`. Every third pick is asked about. `{router, nil | {loss before, after}}`.
  """
  def cards(old, new, drafts, table, pack_size, opts \\ []) do
    pods = Enum.reject(drafts, &(&1 == []))
    {fit, held} = Enum.split(pods, max(length(pods) - max(div(length(pods), 4), 1), 0))

    cases = fn pods ->
      for seats <- pods,
          {d, seat} <- Enum.with_index(seats),
          {row, i} <- Enum.with_index(d.rows),
          rem(i + seat, 3) == 0 do
        see = fn ->
          {seen, [pack | _]} = Enum.split(d.packs, i)

          {shared, own} =
            DraftRouter.examples(table, seen, Enum.take(d.picks, i), pack, pack_size)

          {shared, [[] | own]}
        end

        target = for j <- -1..(row.k - 1), do: if(j == row.label, do: 1.0, else: 0.0)
        %{row: row, see: see, target: target, weight: 1.0}
      end
    end

    base = fn net, rows ->
      for %{row: row} <- rows do
        {per_type, global} = decode(row)
        DraftRouter.plain_scores(net, per_type, global)
      end
    end

    if match?([_ | _], table[:types]),
      do:
        CardNet.learn(old, new, {cases.(fit), cases.(held)}, base, :taken,
          by: 1 / Map.get(new, :temperature, 1.0),
          batch: 32,
          seed: Keyword.get(opts, :seed, 1)
        ),
      else: {new, nil}
  end

  ## Evaluation

  @doc """
  Metrics of `router` (or nil for the old rule) on `rows`: `%{logloss, by_pick, calibration,
  switches}`. `by_pick` is `%{pick => %{n, logloss, accuracy, confidence, unclear}}`
  (accuracy: the top type is the final deck's, over decks with a type; confidence: the top
  type's mean probability); `calibration` bins the top type's probability (picks 5 and
  later) into `[lo, hi)`: `%{lo, hi, n, said, right}`; `switches` counts, after pick 15, how
  often the top type changes between consecutive picks of a draft and how often the new top
  is the final deck's type. The same floor (#{@eps} of uniform) is applied to every router.
  """
  def evaluate(router, rows) do
    scored =
      Enum.map(rows, fn row ->
        {f, g} = decode(row)
        d = DraftRouter.from_features(router, f, g)
        {top, i} = d.types |> Enum.with_index() |> Enum.max(fn -> {0.0, 0} end)
        %{row: row, d: d, top: top, i: i, nll: nll(d, row)}
      end)

    by_pick =
      scored
      |> Enum.group_by(& &1.row.pick)
      |> Map.new(fn {pick, xs} ->
        typed = Enum.filter(xs, &(&1.row.final >= 0))

        {pick,
         %{
           n: length(xs),
           logloss: mean(Enum.map(xs, & &1.nll)),
           accuracy: mean(Enum.map(typed, &if(&1.i == &1.row.final, do: 1.0, else: 0.0))),
           confidence: mean(Enum.map(xs, & &1.top)),
           unclear: mean(Enum.map(xs, & &1.d.unclear))
         }}
      end)

    bins = [{0.0, 0.2}, {0.2, 0.4}, {0.4, 0.5}, {0.5, 0.7}, {0.7, 0.9}, {0.9, 1.01}]

    calibration =
      for {lo, hi} <- bins do
        xs = Enum.filter(scored, &(&1.row.pick >= 5 and &1.top >= lo and &1.top < hi))

        %{
          lo: lo,
          hi: hi,
          n: length(xs),
          said: mean(Enum.map(xs, & &1.top)),
          right: mean(Enum.map(xs, &if(&1.i == &1.row.label, do: 1.0, else: 0.0)))
        }
      end

    %{
      logloss: mean(Enum.map(scored, & &1.nll)),
      by_pick: by_pick,
      calibration: calibration,
      switches: switches(scored)
    }
  end

  defp switches(scored) do
    pairs =
      scored
      |> Enum.filter(&(&1.row.draft != nil and &1.row.pick >= 15))
      |> Enum.group_by(&{&1.row.group, &1.row.draft})
      |> Enum.flat_map(fn {_, xs} ->
        xs |> Enum.sort_by(& &1.row.pick) |> Enum.chunk_every(2, 1, :discard)
      end)

    changed = Enum.filter(pairs, fn [a, b] -> a.i != b.i end)

    %{
      steps: length(pairs),
      switched: length(changed),
      toward_final: Enum.count(changed, fn [_, b] -> b.i == b.row.final end),
      away_from_final: Enum.count(changed, fn [a, _] -> a.i == a.row.final end)
    }
  end

  defp mean([]), do: nil
  defp mean(xs), do: Enum.sum(xs) / length(xs)
end
