defmodule Doppelgang.Direction do
  @moduledoc """
  Where a drafter is going: from the draft so far (the pool, and every pack seen with what had
  been taken from it) a network predicts the colour pair and the archetype
  (`Doppelgang.ArchetypeModel`) of the drafter's final deck.

  Each card has a row of `G = k + 5` numbers: its fit to each of the `k` archetypes
  (`ArchetypeModel.fit/2`) and its colour flags, scaled by the card's value (how early drafters
  take it). The features at a pick are

  - the pool's mean of those rows (plain and value-weighted), the pick's place in the draft;
  - per pack round, the sum over the packs seen of how far the pack's total of each column is
    from what a pack at that pick usually holds (in standard deviations): a colour that keeps
    coming round is open, one that is gone is being cut upstream;
  - the wheel: a pack back after one lap (`seats` picks on) shows what the other drafters took
    from it; the sum of how far each column of that is from usual.

  So a pack's contents at each pick and the pack it wheels from are all it needs; the network
  (a small MLP, Nx) has two heads: archetype and colour pair. `train/4` fits it to top drafters'
  drafts (`Doppelgang.Direction.Data`), `predict/2` reads a draft in progress.
  """

  import Nx.Defn

  alias Doppelgang.{ArchetypeModel, PickModel}
  alias Doppelgang.Direction.Data

  @colours 5
  @pools 2 * (@colours + 20) + 5

  ## Card tables

  @doc """
  The card tables for `cards` (`Doppelgang.Card`s) under the archetype model `arch`: rows of
  `[fit..., colour flags...]` (`m0`) and the same scaled by the card's value (`m`, from `value`: a
  `%{name => 0..1}` map, default 0.5), the last row zeros (no card).
  """
  def tables(cards, %ArchetypeModel{} = arch, value \\ %{}) do
    names = cards |> Enum.map(& &1.name) |> Enum.uniq()
    by_name = Map.new(cards, &{&1.name, &1})

    rows =
      for name <- names do
        fit =
          if ArchetypeModel.embedding(arch, name),
            do: ArchetypeModel.fit(arch, name),
            else: List.duplicate(0.0, arch.k)

        fit ++ PickModel.colour_flags(by_name[name])
      end

    vals = for name <- names, do: Map.get(value, name, 0.5)
    g = arch.k + @colours
    zero = List.duplicate(0.0, g)
    m0 = Nx.tensor(rows ++ [zero], type: :f32)
    m = Nx.multiply(m0, Nx.tensor(vals ++ [0.0], type: :f32) |> Nx.new_axis(1))
    %{names: names, index: names |> Enum.with_index() |> Map.new(), m0: m0, m: m}
  end

  ## Features

  defn raw(pack, chosen, m0, m, opts \\ []) do
    opts = keyword!(opts, seats: 8)
    t = Nx.axis_size(pack, 1)
    pm = m |> Nx.take(pack) |> Nx.sum(axes: [2])
    own = Nx.take(m, chosen)
    own0 = Nx.take(m0, chosen)
    taken = shift(pm, opts[:seats], t) - shift(own, opts[:seats], t) - pm
    {pm, taken, own, own0}
  end

  defn shift(x, s, t) do
    x |> Nx.pad(0.0, [{0, 0, 0}, {s, 0, 0}, {0, 0, 0}]) |> Nx.slice_along_axis(0, t, axis: 1)
  end

  defn assemble(pm, taken, own, own0, stats, opts \\ []) do
    opts = keyword!(opts, ps: 14, rounds: 3, seats: 8)
    {ps, rounds, seats} = {opts[:ps], opts[:rounds], opts[:seats]}
    t = Nx.axis_size(pm, 1)
    pos = Nx.iota({t})
    pip = Nx.remainder(pos, ps)
    rnd = Nx.quotient(pos, ps)
    clamp = Nx.min(pip, Nx.axis_size(stats.mean, 0) - 1)
    mean = Nx.take(stats.mean, clamp)
    std = Nx.take(stats.std, clamp)
    tmean = Nx.take(stats.tmean, clamp)
    tstd = Nx.take(stats.tstd, clamp)

    seen = Nx.new_axis(Nx.new_axis(Nx.greater(pip, 0), 0), 2)
    excess = (pm - Nx.new_axis(mean, 0)) / Nx.new_axis(std, 0) * seen

    by_round = Nx.equal(Nx.reshape(rnd, {t, 1}), Nx.iota({1, rounds}))
    g = Nx.axis_size(pm, 2)

    signals =
      (Nx.new_axis(excess, 2) * Nx.reshape(by_round, {1, t, rounds, 1}))
      |> Nx.cumulative_sum(axis: 1)
      |> Nx.reshape({Nx.axis_size(pm, 0), t, rounds * g})

    wheel_mask = Nx.new_axis(Nx.new_axis(Nx.greater_equal(pip, seats), 0), 2)

    wheel =
      Nx.cumulative_sum(
        (taken - Nx.new_axis(tmean, 0)) / Nx.new_axis(tstd, 0) * wheel_mask,
        axis: 1
      )

    count = Nx.max(Nx.reshape(pos, {1, t, 1}), 1)
    pool = (Nx.cumulative_sum(own0, axis: 1) - own0) / count
    pool_m = (Nx.cumulative_sum(own, axis: 1) - own) / count
    d = Nx.axis_size(pm, 0)

    scalars =
      Nx.concatenate(
        [
          Nx.reshape(pos / (ps * rounds), {1, t, 1}),
          Nx.reshape(pip / ps, {1, t, 1}),
          Nx.new_axis(Nx.equal(Nx.reshape(rnd, {t, 1}), Nx.iota({1, rounds})), 0)
        ],
        axis: 2
      )
      |> Nx.broadcast({d, t, 2 + rounds})

    Nx.concatenate([pool, pool_m, scalars, signals, wheel], axis: 2)
  end

  @doc "Number of leading columns that are the pool alone (a pool-only network uses just these)."
  def pool_columns(g), do: 2 * g + 5

  @doc """
  Per-pick statistics of the raw signals for `stats`: `%{mean, std, tmean, tstd}`, each
  `{ps, g}`, from `{pm, taken}` over the drafts of `ps` picks a round.
  """
  def stats_of(pm, taken, ps, seats) do
    {d, t, g} = Nx.shape(pm)
    rounds = div(t, ps)
    by = fn x -> Nx.reshape(x, {d, rounds, ps, g}) end
    mean = fn x, axes -> Nx.mean(by.(x), axes: axes) end

    sd = fn x ->
      m = Nx.reshape(mean.(x, [0, 1]), {1, 1, ps, g})
      v = by.(x) |> Nx.subtract(m) |> Nx.pow(2) |> Nx.mean(axes: [0, 1])
      Nx.max(Nx.sqrt(v), 0.05)
    end

    # The wheel only exists from pick `seats` of a round.
    %{
      mean: mean.(pm, [0, 1]),
      std: sd.(pm),
      tmean: mean.(taken, [0, 1]),
      tstd:
        Nx.select(
          Nx.iota({ps, g}, axis: 0) |> Nx.greater_equal(seats),
          sd.(taken),
          Nx.broadcast(1.0, {ps, g})
        )
    }
  end

  ## Network

  @doc "Fresh parameters for `f` inputs, `k` archetypes."
  def init(f, k, opts \\ []) do
    {h1, h2} = {Keyword.get(opts, :h1, 128), Keyword.get(opts, :h2, 64)}
    key = Nx.Random.key(Keyword.get(opts, :seed, 7))
    {w1, key} = Nx.Random.normal(key, 0.0, :math.sqrt(2 / f), shape: {f, h1})
    {w2, key} = Nx.Random.normal(key, 0.0, :math.sqrt(2 / h1), shape: {h1, h2})
    {wa, key} = Nx.Random.normal(key, 0.0, 0.05, shape: {h2, k})
    {wc, _} = Nx.Random.normal(key, 0.0, 0.05, shape: {h2, 10})
    z = &Nx.broadcast(0.0, {&1})
    %{w1: w1, b1: z.(h1), w2: w2, b2: z.(h2), wa: wa, ba: z.(k), wc: wc, bc: z.(10)}
  end

  defn forward(params, x) do
    h = Nx.max(Nx.dot(x, params.w1) + params.b1, 0.0)
    h = Nx.max(Nx.dot(h, params.w2) + params.b2, 0.0)
    {Nx.dot(h, params.wa) + params.ba, Nx.dot(h, params.wc) + params.bc}
  end

  defnp log_softmax(z) do
    top = Nx.reduce_max(z, axes: [1], keep_axes: true)
    z - top - Nx.log(Nx.sum(Nx.exp(z - top), axes: [1], keep_axes: true))
  end

  defnp nll(params, x, arch, pair, decay) do
    {la, lc} = forward(params, x)
    lpa = log_softmax(la)
    lpc = log_softmax(lc)
    a = Nx.take_along_axis(lpa, Nx.new_axis(arch, 1), axis: 1) |> Nx.squeeze(axes: [1])
    valid = Nx.greater_equal(pair, 0)
    safe = Nx.max(pair, 0)
    c = Nx.take_along_axis(lpc, Nx.new_axis(safe, 1), axis: 1) |> Nx.squeeze(axes: [1])
    loss = -Nx.mean(a) - Nx.sum(c * valid) / Nx.max(Nx.sum(valid), 1)
    loss + decay * (Nx.sum(params.w1 * params.w1) + Nx.sum(params.w2 * params.w2))
  end

  defn step(params, m, v, x, arch, pair, t, rate, decay) do
    {loss, grads} = value_and_grad(params, &nll(&1, x, arch, pair, decay))
    {params, m, v} = PickModel.adam(params, grads, m, v, t, rate)
    {params, m, v, loss}
  end

  @doc """
  Fits the network to rows `x` (normalised features) with archetype and colour-pair labels
  (`arch`, `pair`, s32 vectors, -1 pair for none). Options `:epochs` (6), `:batch` (1024),
  `:rate` (0.002), `:decay` (1.0e-5), `:seed`, `:hidden`, `:log`.
  """
  def train(x, arch, pair, k, opts \\ []) do
    epochs = Keyword.get(opts, :epochs, 6)
    batch = Keyword.get(opts, :batch, 1024)
    rate = Keyword.get(opts, :rate, 0.002)
    decay = Keyword.get(opts, :decay, 1.0e-5)
    log = Keyword.get(opts, :log, fn _ -> :ok end)
    rows = Nx.axis_size(x, 0)
    params = init(Nx.axis_size(x, 1), k, Keyword.take(opts, [:seed]))
    zeros = Map.new(params, fn {key, p} -> {key, Nx.broadcast(0.0, Nx.shape(p))} end)
    steps = div(rows, batch)
    rng = :rand.seed_s(:exsss, {Keyword.get(opts, :seed, 1), 5, 11})

    {params, _, _, _} =
      Enum.reduce(1..epochs, {params, zeros, zeros, {rng, 0}}, fn epoch, {p, m, v, {rng, t0}} ->
        {order, rng} = shuffled(rows, rng)

        {p, m, v, sum, t} =
          order
          |> Enum.chunk_every(batch, batch, :discard)
          |> Enum.reduce({p, m, v, 0.0, t0}, fn ids, {p, m, v, sum, t} ->
            t = t + 1
            lr = rate * (1.0 - 0.9 * min(t / (epochs * steps), 1.0))
            idx = Nx.tensor(ids, type: :s32)

            {p, m, v, loss} =
              step(
                p,
                m,
                v,
                Nx.take(x, idx),
                Nx.take(arch, idx),
                Nx.take(pair, idx),
                Nx.tensor(t * 1.0),
                Nx.tensor(lr),
                decay
              )

            {p, m, v, sum + Nx.to_number(loss), t}
          end)

        log.({epoch, sum / max(steps, 1), p})
        {p, m, v, {rng, t}}
      end)

    params
  end

  defp shuffled(n, rng) do
    {keyed, rng} =
      Enum.map_reduce(0..(n - 1), rng, fn i, rng ->
        {r, rng} = :rand.uniform_s(rng)
        {{r, i}, rng}
      end)

    {keyed |> Enum.sort() |> Enum.map(&elem(&1, 1)), rng}
  end

  ## Models

  @doc """
  A model: card `tables` (`tables/3`), signal `stats`, column normalisation `norm` (`{mean, std}`
  of the features), `params`, with `k` archetypes, `ps` picks a round, `seats` drafters and
  `columns` (how many leading feature columns the network reads).
  """
  def model(tables, stats, norm, params, k, opts \\ []) do
    %{
      kind: :direction,
      tables: tables,
      stats: stats,
      norm: norm,
      params: params,
      k: k,
      ps: Keyword.get(opts, :ps, 14),
      seats: Keyword.get(opts, :seats, 8),
      rounds: Keyword.get(opts, :rounds, 3),
      columns: Keyword.get(opts, :columns, :all),
      table: nil,
      info: Keyword.get(opts, :info, %{})
    }
  end

  @doc """
  Features of drafts' tensors (`pack` `{d, picks, size}` and `chosen` `{d, picks}`, row indexes
  into the model's tables): `{d, picks, f}`, normalised by the model.
  """
  def features(model, pack, chosen) do
    t = model.tables
    {pm, taken, own, own0} = raw(pack, chosen, t.m0, t.m, seats: model.seats)

    x =
      assemble(pm, taken, own, own0, model.stats,
        ps: model.ps,
        rounds: model.rounds,
        seats: model.seats
      )

    {mean, std} = model.norm
    x |> Nx.subtract(mean) |> Nx.divide(std) |> columns(model)
  end

  defp columns(x, %{columns: :all}), do: x

  defp columns(x, %{columns: n}) when is_integer(n), do: Nx.slice_along_axis(x, 0, n, axis: 2)
  defp columns(x, %{columns: list}), do: Nx.take(x, Nx.tensor(list, type: :s32), axis: 2)

  @doc """
  The network's output for features `x` (`{rows, f}`): `{archetype probabilities, colour-pair
  probabilities}`, tensors.
  """
  def probabilities(model, x) do
    {la, lc} = forward(model.params, x)
    {Nx.exp(log_softmax(la)), Nx.exp(log_softmax(lc))}
  end

  @doc """
  The probabilities (`{archetype list, colour-pair list}`) for the pick after `history`: a list
  of `{pack names, chosen name}` for the picks so far, oldest first, then the pack in front of
  the drafter as the last entry's `{pack names, nil}`. Names the tables do not hold count as
  nothing.
  """
  def predict(model, history) do
    {pa, pc, _} = read(model, history)
    {pa, pc}
  end

  @doc """
  As `predict/2`, plus the table model (`table` in the model, if it has one): `{archetype
  probabilities, colour-pair probabilities, table}` where `table` is nil or `%{neighbour:
  archetype probabilities of the drafter passing to this one, open: probabilities of each colour
  pair being the least contested at the table}`.
  """
  def read(model, history) do
    size = model.ps
    picks = model.ps * model.rounds
    history = Enum.take(history, picks)
    n = Nx.axis_size(model.tables.m, 0) - 1
    idx = fn name -> Map.get(model.tables.index, name, n) end

    pad = fn list, len ->
      Enum.take(list, len) ++ List.duplicate(n, len - min(length(list), len))
    end

    packs = for {pack, _} <- history, do: pad.(Enum.map(pack, idx), size)
    chosen = for {_, c} <- history, do: if(c, do: idx.(c), else: n)
    blank = List.duplicate(List.duplicate(n, size), picks - length(packs))

    pack = Nx.tensor([packs ++ blank], type: :s32)
    chosen = Nx.tensor([chosen ++ List.duplicate(n, picks - length(chosen))], type: :s32)

    row = fn m ->
      x = features(m, pack, chosen)
      Nx.slice_along_axis(x, length(history) - 1, 1, axis: 1) |> Nx.squeeze(axes: [1])
    end

    {pa, pc} = probabilities(model, row.(model))

    table =
      case Map.get(model, :table) do
        nil ->
          nil

        params ->
          {na, op} = probabilities(%{params: params}, row.(%{model | columns: :all}))
          %{neighbour: Nx.to_flat_list(na), open: Nx.to_flat_list(op)}
      end

    {Nx.to_flat_list(pa), Nx.to_flat_list(pc), table}
  end

  ## Saving

  @doc "Saves a model (default `priv/pick_models/fdn_direction.etf`)."
  def save(model, path \\ "priv/pick_models/fdn_direction.etf") do
    File.mkdir_p!(Path.dirname(path))

    pack = fn t ->
      t = Nx.backend_copy(t, Nx.BinaryBackend)
      {Nx.shape(t), Nx.type(t), Nx.to_binary(t)}
    end

    packed = Map.new(model.params, fn {k, t} -> {k, pack.(t)} end)
    table = if model[:table], do: Map.new(model.table, fn {k, t} -> {k, pack.(t)} end)

    blob =
      model
      |> Map.update!(:params, fn _ -> packed end)
      |> Map.put(:table, table)
      |> Map.update!(:stats, fn s -> Map.new(s, fn {k, t} -> {k, pack.(t)} end) end)
      |> Map.update!(:norm, fn {a, b} -> {pack.(a), pack.(b)} end)
      |> Map.update!(:tables, fn t ->
        %{names: t.names, m0: pack.(t.m0), m: pack.(t.m)}
      end)

    File.write!(path, :erlang.term_to_binary(blob))
  end

  @doc "Loads a model saved by `save/2` (default the one in `priv/pick_models`)."
  def load(path \\ nil) do
    path = path || Path.join([:code.priv_dir(:doppelgang), "pick_models", "fdn_direction.etf"])
    blob = path |> File.read!() |> :erlang.binary_to_term()
    un = fn {shape, type, bin} -> bin |> Nx.from_binary(type) |> Nx.reshape(shape) end
    names = blob.tables.names

    blob = Map.put_new(blob, :table, nil)

    %{
      blob
      | table: blob.table && Map.new(blob.table, fn {k, t} -> {k, un.(t)} end),
        params: Map.new(blob.params, fn {k, t} -> {k, un.(t)} end),
        stats: Map.new(blob.stats, fn {k, t} -> {k, un.(t)} end),
        norm: {un.(elem(blob.norm, 0)), un.(elem(blob.norm, 1))},
        tables: %{
          names: names,
          index: names |> Enum.with_index() |> Map.new(),
          m0: un.(blob.tables.m0),
          m: un.(blob.tables.m)
        }
    }
  end

  @doc "Colour pairs and archetype helpers re-exported for callers."
  def pairs, do: Data.pairs()

  @doc false
  def pool_width, do: @pools
end
