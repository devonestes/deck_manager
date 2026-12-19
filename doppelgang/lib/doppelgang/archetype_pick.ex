defmodule Doppelgang.ArchetypePick do
  @moduledoc """
  A draft-pick network conditioned on the archetype the drafter is building: the score of a card
  is `Doppelgang.PickModel`'s, plus what the archetype `a` (one of `k`, from
  `Doppelgang.ArchetypeModel`) adds to it.

  The trunk (card representation `h`, strength MLP, pool-interaction MLP, colour overlap) is the
  pick network's, started from its parameters. The archetype adds

  - `aq`: a vector against `h` (what the archetype's pools ask for),
  - `wq1` rows: the archetype as part of the pool context the interaction MLP reads,
  - `w2a`: its own strength head, added to the shared `w2`,
  - `ab`: a bias per card (a card's value in this archetype),
  - `ac`: how much colour overlap with the pool counts.

  All start at zero, so an untrained condition is the pick network. Trained on top drafters'
  picks with the archetype of the drafter's final deck (`Doppelgang.ArchetypePick.Data`) as the
  condition. `Doppelgang.ArchetypePick.Selector` chooses the archetype during a draft.
  """

  import Nx.Defn

  alias Doppelgang.PickModel

  @doc "The pick network `base`'s parameters with the zeroed archetype parameters for `k` archetypes."
  def init(base_params, k) do
    n = Nx.axis_size(base_params.e, 0)
    dim = Nx.axis_size(base_params.e, 1)
    {_, hidden} = Nx.shape(base_params.wq1)
    z = fn shape -> Nx.broadcast(Nx.tensor(0.0), shape) end

    base_params
    |> Map.put(:wq1, Nx.concatenate([base_params.wq1, z.({k, hidden})]))
    |> Map.merge(%{
      aq: z.({k, dim}),
      w2a: z.({k, hidden}),
      ab: z.({k, n}),
      ac: z.({k})
    })
  end

  ## The network

  # `a` [b, k]: the archetype (one-hot or a mixture). As `PickModel.logits/9` otherwise.
  defn logits(params, ftab, cflags, emb, pack, pool, k, packno, pick, a) do
    n = Nx.axis_size(ftab, 0)
    dim = Nx.axis_size(params.e, 1)
    h = emb * params.e + Nx.dot(ftab, params.wf)
    hpad = Nx.concatenate([h, Nx.broadcast(0.0, {1, dim})])
    cpad = Nx.concatenate([cflags, Nx.broadcast(0.0, {1, 5})])

    pmask = Nx.less(Nx.iota({1, 45}), Nx.new_axis(k, 1))
    pmask = Nx.new_axis(pmask, 2)
    pooled = Nx.sum(Nx.take(hpad, pool) * pmask, axes: [1])
    kf = Nx.as_type(k, :f32)
    pmean = pooled / Nx.max(Nx.new_axis(kf, 1), 1.0)
    ccount = Nx.sum(Nx.take(cpad, pool) * pmask, axes: [1])
    pshare = ccount / Nx.max(Nx.sum(ccount, axes: [1], keep_axes: true), 1.0)

    sc =
      Nx.concatenate(
        [
          Nx.new_axis(kf / 42.0, 1),
          Nx.new_axis(Nx.equal(packno, 0), 1),
          Nx.new_axis(Nx.equal(packno, 1), 1),
          Nx.new_axis(Nx.equal(packno, 2), 1),
          Nx.new_axis(Nx.as_type(pick, :f32) / 14.0, 1)
        ],
        axis: 1
      )

    sc = Nx.as_type(sc, :f32)
    ctx = Nx.concatenate([pmean, sc, pshare, a], axis: 1)

    q =
      Nx.dot(Nx.max(Nx.dot(ctx, params.wq1) + params.bq1, 0.0), params.wq2) + Nx.dot(a, params.aq)

    ph = Nx.take(hpad, pack)
    hid = Nx.max(Nx.dot(ph, params.w1) + params.b1, 0.0)
    w2 = Nx.new_axis(params.w2, 0) + Nx.dot(a, params.w2a)
    strength = Nx.sum(hid * Nx.new_axis(w2, 1), axes: [2])
    inter = Nx.sum(ph * Nx.new_axis(q, 1), axes: [2])
    overlap = Nx.sum(Nx.take(cpad, pack) * Nx.new_axis(pshare, 1), axes: [2])
    coef = Nx.dot(sc, params.wc) + params.bc + Nx.dot(a, params.ac)

    ab =
      Nx.concatenate([Nx.dot(a, params.ab), Nx.broadcast(0.0, {Nx.axis_size(a, 0), 1})], axis: 1)

    bias = Nx.take_along_axis(ab, pack, axis: 1)

    scores = strength + inter + Nx.new_axis(coef, 1) * overlap + bias
    Nx.select(Nx.less(pack, n), scores, -1.0e9)
  end

  defnp(onehot(arch, k), do: Nx.as_type(Nx.equal(Nx.new_axis(arch, 1), Nx.iota({1, k})), :f32))

  defn nll(params, tables, batch, decay, bdecay) do
    {ftab, cflags, emb} = tables
    {pack, pool, k, packno, pick, label, arch} = batch
    a = onehot(arch, Nx.axis_size(params.ac, 0))
    z = logits(params, ftab, cflags, emb, pack, pool, k, packno, pick, a)
    top = Nx.reduce_max(z, axes: [1], keep_axes: true)
    lse = Nx.log(Nx.sum(Nx.exp(z - top), axes: [1], keep_axes: true)) + top
    chosen = Nx.take_along_axis(z, Nx.new_axis(label, 1), axis: 1)
    loss = Nx.mean(lse - chosen)

    loss + decay * Nx.sum(params.e * params.e) + bdecay * Nx.sum(params.ab * params.ab) +
      1.0e-6 * l2(params)
  end

  deftransformp l2(params) do
    params
    |> Map.drop([:e, :ab])
    |> Map.values()
    |> Enum.map(&Nx.sum(Nx.multiply(&1, &1)))
    |> Enum.reduce(&Nx.add/2)
  end

  defn step(params, m, v, tables, data, idx, t, rate, decay, bdecay) do
    {pack, pool_by_draft, draft, k, packno, pick, label, arch_by_draft} = data
    d = Nx.take(draft, idx)

    batch =
      {Nx.take(pack, idx), Nx.take(pool_by_draft, d), Nx.take(k, idx), Nx.take(packno, idx),
       Nx.take(pick, idx), Nx.take(label, idx), Nx.take(arch_by_draft, d)}

    {loss, grads} = value_and_grad(params, &nll(&1, tables, batch, decay, bdecay))
    {params, m, v} = PickModel.adam(params, grads, m, v, t, rate)
    {params, m, v, loss}
  end

  @doc """
  Trains on `data` (`Doppelgang.PickModel.Data.tensors/3`) plus `arch` (a tensor: the archetype
  of each draft, in the order of `data.pool`'s rows) with `tables` `{ftab, cflags, emb}`.
  Options: `:params` (required: from `init/2`), `:batch` (1024), `:rate` (0.002, falling to a
  tenth), `:decay` (embedding L2, 1.0e-4), `:bdecay` (card-bias L2, 2.0e-5), `:seed`, `:log`
  (given `{epoch, mean loss, params}`). Returns the parameters.
  """
  def train(data, arch, tables, epochs, opts) do
    batch = Keyword.get(opts, :batch, 1024)
    rate = Keyword.get(opts, :rate, 0.002)
    decay = Keyword.get(opts, :decay, 1.0e-4)
    bdecay = Keyword.get(opts, :bdecay, 2.0e-5)
    log = Keyword.get(opts, :log, fn _ -> :ok end)
    rng = :rand.seed_s(:exsss, {Keyword.get(opts, :seed, 1), 3, 9})

    params = Keyword.fetch!(opts, :params)
    zeros = Map.new(params, fn {k, p} -> {k, Nx.broadcast(0.0, Nx.shape(p))} end)
    total = Nx.axis_size(data.k, 0)
    steps = div(total, batch)

    packed =
      {data.pack, data.pool, data.draft, data.k, data.packno, data.pick, data.label, arch}

    {params, _, _, _} =
      Enum.reduce(1..epochs, {params, zeros, zeros, {rng, 0}}, fn epoch, {p, m, v, {rng, t0}} ->
        {order, rng} = shuffled(total, rng)

        {p, m, v, sum, t} =
          order
          |> Enum.chunk_every(batch, batch, :discard)
          |> Enum.reduce({p, m, v, 0.0, t0}, fn ids, {p, m, v, sum, t} ->
            t = t + 1
            frac = min(t / max(epochs * steps, 1), 1.0)
            lr = rate * (1.0 - 0.9 * frac)
            idx = Nx.tensor(ids, type: :s32)

            {p, m, v, loss} =
              step(p, m, v, tables, packed, idx, Nx.tensor(t * 1.0), Nx.tensor(lr), decay, bdecay)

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

  ## Evaluation

  defn predict_batch(params, tables, batch, arch) do
    {ftab, cflags, emb} = tables
    {pack, pool, k, packno, pick} = batch
    a = onehot(arch, Nx.axis_size(params.ac, 0))
    Nx.argmax(logits(params, ftab, cflags, emb, pack, pool, k, packno, pick, a), axis: 1)
  end

  @doc """
  The position in each example's pack the network ranks first given each draft's archetype
  `arch` (a tensor, as `train/5`); `data` as for `train/5`. Batches of 4096.
  """
  def predict(params, tables, data, arch) do
    total = Nx.axis_size(data.k, 0)

    0..(total - 1)//4096
    |> Enum.flat_map(fn from ->
      len = min(4096, total - from)
      s = fn t -> Nx.slice_along_axis(t, from, len, axis: 0) end
      d = s.(data.draft)

      predict_batch(
        params,
        tables,
        {s.(data.pack), Nx.take(data.pool, d), s.(data.k), s.(data.packno), s.(data.pick)},
        Nx.take(arch, d)
      )
      |> Nx.to_flat_list()
    end)
  end

  ## Models and picking

  @doc """
  A model to save or use: as `PickModel.model/5` with `k` archetypes, `params` from `train/5`.
  """
  def model(params, table, keys, embedding?, info \\ %{}) do
    PickModel.model(params, table, keys, embedding?, info)
    |> Map.merge(%{kind: :archetype_pick_net, k: Nx.axis_size(params.ac, 0)})
  end

  @doc "Saves a model (`PickModel.save/2`'s format); default `priv/pick_models/fdn_archetypes.etf`."
  def save(model, path \\ "priv/pick_models/fdn_archetypes.etf"), do: PickModel.save(model, path)

  @doc "Loads a model by path; default the project's `priv/pick_models/fdn_archetypes.etf`."
  def load(path \\ nil) do
    path = path || Path.join([:code.priv_dir(:doppelgang), "pick_models", "fdn_archetypes.etf"])
    PickModel.load(path)
  end

  @doc "As `PickModel.with_cards/2`: rows for cards the model has not seen, zero card biases."
  def with_cards(model, cards) do
    n = length(model.names)
    extended = PickModel.with_cards(model, cards)
    fresh = length(extended.names) - n

    if fresh == 0 do
      model
    else
      ab =
        Nx.concatenate([model.params.ab, Nx.broadcast(Nx.tensor(0.0), {model.k, fresh})], axis: 1)

      %{extended | params: %{extended.params | ab: ab}}
    end
  end

  @doc "The model's tensors on the default backend, as `PickModel.ready/1`."
  def ready(model), do: PickModel.ready(model)

  @doc """
  The log-probabilities of `pack`'s cards for a drafter holding `pool` at pick `pick` of pack
  `packno`, under each archetype: a list of `k` lists, one per archetype (or, with `only` a list
  of archetype indexes, one per archetype of it).
  """
  def archetype_scores(model, pack, pool, packno, pick, only \\ nil) do
    n = length(model.names)
    size = length(pack)
    {max_pack, max_pool} = PickModel.sizes()
    pad = fn list, len -> list ++ List.duplicate(n, len - length(list)) end
    idx = fn cards -> Enum.map(cards, &Map.get(model.index, &1.name, n)) end
    only = only || Enum.to_list(0..(model.k - 1))
    k = length(only)
    rows = fn list -> list |> List.duplicate(k) |> Nx.tensor(type: :s32) end

    z =
      logits(
        model.params,
        model.ftab,
        model.cflags,
        Nx.tensor(if(model.embedding?, do: 1.0, else: 0.0)),
        rows.(pad.(idx.(pack), max_pack)),
        rows.(pad.(idx.(Enum.take(pool, max_pool)), max_pool)),
        Nx.broadcast(Nx.tensor(min(length(pool), max_pool), type: :s32), {k}),
        Nx.broadcast(Nx.tensor(packno, type: :s32), {k}),
        Nx.broadcast(Nx.tensor(pick, type: :s32), {k}),
        Nx.take(Nx.eye(model.k), Nx.tensor(only, type: :s32))
      )

    z
    |> Nx.slice_along_axis(0, size, axis: 1)
    |> then(&Nx.subtract(&1, Nx.logsumexp(&1, axes: [1], keep_axes: true)))
    |> Nx.to_list()
  end
end
