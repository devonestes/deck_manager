defmodule Doppelgang.PickModel do
  @moduledoc """
  A draft-pick network: which card of a pack does a good drafter take, given the cards already
  drafted? Learned from what top 17Lands drafters picked (`Doppelgang.PickModel.Data`).

  Each card has a representation `h`: a learned per-card embedding (optional, `embedding?`) plus a
  projection of its general features (`row/3`: `Doppelgang.CardModel` attributes, the themes and
  roles of `Doppelgang.Archetypes`, rarity), so a model without embeddings reads only card
  attributes and carries over to a set it has not seen. A card's score in a pack is

  - its strength, an MLP of `h`;
  - plus `h` against what the pool asks for: the mean `h` of the pool's cards, the number of
    picks made, the pack and pick, and the pool's colour shares go through an MLP to a vector;
  - plus how much the card's colours match the pool's, weighted by how far into the draft it is.

  The scores of a pack's cards go through a softmax, trained on the card the drafter took.

  Added to each score is what the network's part says that reads every card of the pack, of the pool and of the packs seen
  before by itself (`Doppelgang.CardNet`).
  """

  import Nx.Defn

  alias Doppelgang.{Archetypes, Card, CardModel, CardNet, CardRows, Cube, Traits}

  @max_pack 15
  @max_pool 45
  @colours [:W, :U, :B, :R, :G]

  @doc "Most cards a pack holds, and a pool, that the network reads."
  def sizes, do: {@max_pack, @max_pool}

  ## Cards

  @doc "The theme and role names `row/3` reads, sorted: every one the cards in `cards` have."
  def feature_keys(cards) do
    cards
    |> Enum.flat_map(&Map.keys(feature_map(&1)))
    |> Enum.concat(Archetypes.themes())
    |> Enum.uniq()
    |> Enum.sort()
  end

  # A card's strength per theme and role (best face).
  defp feature_map(%Card{} = card) do
    if Card.land?(card) do
      %{}
    else
      %{faces: faces} = Archetypes.features(card)

      for f <- faces, {k, v} <- Enum.concat([f.payoff, f.enabler, f.roles]), reduce: %{} do
        acc -> Map.update(acc, k, v, &max(&1, v))
      end
    end
  end

  @doc """
  A card's raw feature row: its `CardModel.features/1`, its strength in each of `keys`, and its
  rarity (`rarity`: 0 common, 1 uncommon, 2 rare or mythic, nil unknown) as three flags, and its traits
  (`Doppelgang.Traits`). New inputs go at the end (`widen/1`).
  """
  def row(%Card{} = card, keys, rarity) do
    fm = feature_map(card)

    CardModel.features(card) ++
      Enum.map(keys, &(Map.get(fm, &1, 0.0) * 1.0)) ++
      Enum.map(0..2, &if(rarity == &1, do: 1.0, else: 0.0)) ++
      Traits.vector(card)
  end

  @doc "A card's colour flags (`W U B R G`): a land's are the colours it makes."
  def colour_flags(%Card{} = card) do
    colours = if Card.land?(card), do: Cube.fixing(card), else: Cube.colours(card)
    Enum.map(@colours, &if(&1 in colours, do: 1.0, else: 0.0))
  end

  @doc """
  The tables of a model for `cards`: `%{names, index, ftab, cflags}`: raw feature rows (`row/3`) and
  colour flags per card, with the `keys` and `rarities` (`%{name => 0..2}`) given.
  """
  def table(cards, keys, rarities) do
    rows = Enum.map(cards, &row(&1, keys, rarities[&1.name]))
    flags = Enum.map(cards, &colour_flags/1)
    %{names: Enum.map(cards, & &1.name), rows: rows, flags: flags}
  end

  ## Parameters

  @doc """
  Fresh parameters for `n` cards with `f` feature columns: embedding size `dim` and `hidden`
  units. Options: `:seed`.
  """
  def init(n, f, opts \\ []) do
    dim = Keyword.get(opts, :dim, 48)
    hidden = Keyword.get(opts, :hidden, 64)
    rng = :rand.seed_s(:exsss, {Keyword.get(opts, :seed, 1), 17, 5})
    ctx = dim + 5 + 5

    {shapes, _} =
      Enum.map_reduce(
        [
          {:e, {n, dim}, 0.1},
          {:wf, {f, dim}, :math.sqrt(1 / f)},
          {:w1, {dim, hidden}, :math.sqrt(2 / dim)},
          {:w2, {hidden}, 0.1 * :math.sqrt(1 / hidden)},
          {:wq1, {ctx, hidden}, :math.sqrt(2 / ctx)},
          {:wq2, {hidden, dim}, 0.1 * :math.sqrt(1 / hidden)},
          {:wc, {5}, 0.1}
        ],
        rng,
        fn {key, shape, sd}, rng ->
          size = shape |> Tuple.to_list() |> Enum.product()

          {vals, rng} =
            Enum.map_reduce(1..size, rng, fn _, rng ->
              {v, rng} = :rand.normal_s(rng)
              {v * sd, rng}
            end)

          {{key, vals |> Nx.tensor(type: :f32) |> Nx.reshape(shape)}, rng}
        end
      )

    shapes
    |> Map.new()
    |> Map.merge(%{
      b1: Nx.broadcast(Nx.tensor(0.0), {hidden}),
      bq1: Nx.broadcast(Nx.tensor(0.0), {hidden}),
      bc: Nx.tensor(0.0)
    })
  end

  ## The network

  # A pack's logits: `pack` [b, 15] and `pool` [b, 45] are card indexes (pad = the table's size),
  # `k` the pool's size, `packno` and `pick` where in the draft the pick is.
  defn logits(params, ftab, cflags, emb, pack, pool, k, packno, pick) do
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
    ctx = Nx.concatenate([pmean, sc, pshare], axis: 1)
    q = Nx.dot(Nx.max(Nx.dot(ctx, params.wq1) + params.bq1, 0.0), params.wq2)

    ph = Nx.take(hpad, pack)
    strength = Nx.dot(Nx.max(Nx.dot(ph, params.w1) + params.b1, 0.0), params.w2)
    inter = Nx.sum(ph * Nx.new_axis(q, 1), axes: [2])
    overlap = Nx.sum(Nx.take(cpad, pack) * Nx.new_axis(pshare, 1), axes: [2])
    coef = Nx.dot(sc, params.wc) + params.bc
    scores = strength + inter + Nx.new_axis(coef, 1) * overlap
    Nx.select(Nx.less(pack, n), scores, -1.0e9)
  end

  defn nll(params, tables, batch, decay) do
    {ftab, cflags, emb} = tables
    {pack, pool, k, packno, pick, target} = batch
    z = logits(params, ftab, cflags, emb, pack, pool, k, packno, pick)
    top = Nx.reduce_max(z, axes: [1], keep_axes: true)
    lse = Nx.log(Nx.sum(Nx.exp(z - top), axes: [1], keep_axes: true)) + top
    # `target`: how much of each pack's pick each card should have been.
    loss = Nx.mean(Nx.sum(target * (lse - z), axes: [1]))
    loss + decay * Nx.sum(params.e * params.e) + 1.0e-6 * l2(params)
  end

  deftransformp l2(params) do
    params
    |> Map.drop([:e])
    |> Map.values()
    |> Enum.map(&Nx.sum(Nx.multiply(&1, &1)))
    |> Enum.reduce(&Nx.add/2)
  end

  defn step(params, m, v, tables, data, idx, t, rate, decay) do
    {pack, pool_by_draft, draft, k, packno, pick, target} = data
    d = Nx.take(draft, idx)

    batch =
      {Nx.take(pack, idx), Nx.take(pool_by_draft, d), Nx.take(k, idx), Nx.take(packno, idx),
       Nx.take(pick, idx), Nx.take(target, idx)}

    {loss, grads} = value_and_grad(params, &nll(&1, tables, batch, decay))
    {params, m, v} = adam(params, grads, m, v, t, rate)
    {params, m, v, loss}
  end

  @doc false
  deftransform adam(params, grads, m, v, t, rate) do
    keys = Map.keys(params)

    updated =
      for key <- keys do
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

  @doc """
  Trains on `data` (`Doppelgang.PickModel.Data.tensors/2`) with `tables` `{ftab, cflags, emb}`:
  minibatch Adam over `epochs` passes. Options: `:params` (start from these), `:batch` (1024),
  `:rate` (0.003, falling to a tenth over the run), `:decay` (embedding L2, 1.0e-4), `:seed`,
  `:log` (given `{epoch, mean loss, params}`), `:dim`, `:hidden`. Returns the parameters.
  """
  def train(data, tables, epochs, opts \\ []) do
    {ftab, _, _} = tables
    n = Nx.axis_size(ftab, 0)
    f = Nx.axis_size(ftab, 1)
    batch = Keyword.get(opts, :batch, 1024)
    rate = Keyword.get(opts, :rate, 0.003)
    decay = Keyword.get(opts, :decay, 1.0e-4)
    log = Keyword.get(opts, :log, fn _ -> :ok end)
    rng = :rand.seed_s(:exsss, {Keyword.get(opts, :seed, 1), 3, 9})

    params = opts[:params] || init(n, f, Keyword.take(opts, [:dim, :hidden, :seed]))
    zeros = Map.new(params, fn {k, p} -> {k, Nx.broadcast(0.0, Nx.shape(p))} end)
    total = Nx.axis_size(data.k, 0)
    steps = div(total, batch)
    data = plain(data)

    packed = {data.pack, data.pool, data.draft, data.k, data.packno, data.pick, data.target}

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
              step(p, m, v, tables, packed, idx, Nx.tensor(t * 1.0), Nx.tensor(lr), decay)

            {p, m, v, sum + Nx.to_number(loss), t}
          end)

        log.({epoch, sum / max(steps, 1), p})
        {p, m, v, {rng, t}}
      end)

    params
  end

  # Picks to imitate, unless they are weighed.
  defp plain(%{target: _} = data), do: data

  defp plain(data) do
    {n, size} = Nx.shape(data.pack)
    nothing = Nx.broadcast(Nx.tensor(0.0, type: :f32), {n, size})

    Map.put(
      data,
      :target,
      moved(nothing, data.label, Nx.broadcast(Nx.tensor(1.0, type: :f32), {n}))
    )
  end

  @doc """
  What to say of packs a network says `before` of (chances, a row a pack), when the draft that took `label` went
  `weights` better than usual (-1 to 1): `before` moved by so much towards that pick, or away from it, never below
  never. What good and bad drafts have in common moves nothing; a weight of 1 is to imitate.
  """
  defn moved(before, label, weights) do
    took =
      Nx.as_type(Nx.equal(Nx.new_axis(label, 1), Nx.iota({1, Nx.axis_size(before, 1)})), :f32)

    target = Nx.max(before + Nx.new_axis(weights, 1) * (took - before), 0.0)
    target / Nx.max(Nx.sum(target, axes: [1], keep_axes: true), 1.0e-6)
  end

  @doc "`data` with what to learn from picks whose drafts went `weights` better than usual (`moved/3`), from `params` on."
  def weighed(data, params, tables, weights) do
    total = Nx.axis_size(data.k, 0)

    before =
      for from <- 0..(total - 1)//4096 do
        s = fn t -> Nx.slice_along_axis(t, from, min(4096, total - from), axis: 0) end

        batch =
          {s.(data.pack), Nx.take(data.pool, s.(data.draft)), s.(data.k), s.(data.packno),
           s.(data.pick)}

        chances(params, tables, batch)
      end

    Map.put(
      data,
      :target,
      moved(Nx.concatenate(before), data.label, Nx.tensor(weights, type: :f32))
    )
  end

  defn chances(params, tables, batch) do
    {ftab, cflags, emb} = tables
    {pack, pool, k, packno, pick} = batch
    z = logits(params, ftab, cflags, emb, pack, pool, k, packno, pick)
    e = Nx.exp(z - Nx.reduce_max(z, axes: [1], keep_axes: true))
    e / Nx.sum(e, axes: [1], keep_axes: true)
  end

  defp shuffled(n, rng) do
    {keyed, rng} =
      Enum.map_reduce(0..(n - 1), rng, fn i, rng ->
        {r, rng} = :rand.uniform_s(rng)
        {{r, i}, rng}
      end)

    {keyed |> Enum.sort() |> Enum.map(&elem(&1, 1)), rng}
  end

  ## Prediction

  defn predict_batch(params, tables, batch) do
    {ftab, cflags, emb} = tables
    {pack, pool, k, packno, pick} = batch
    Nx.argmax(logits(params, ftab, cflags, emb, pack, pool, k, packno, pick), axis: 1)
  end

  @doc """
  The position in each example's pack of the card `params` ranks first. `data` as for `train/4`
  (its picks are examples); done in batches of 4096.
  """
  def predict(params, tables, data) do
    total = Nx.axis_size(data.k, 0)

    0..(total - 1)//4096
    |> Enum.flat_map(fn from ->
      len = min(4096, total - from)
      s = fn t -> Nx.slice_along_axis(t, from, len, axis: 0) end
      pools = Nx.take(data.pool, s.(data.draft))

      predict_batch(
        params,
        tables,
        {s.(data.pack), pools, s.(data.k), s.(data.packno), s.(data.pick)}
      )
      |> Nx.to_flat_list()
    end)
  end

  @doc "Mean cross-entropy of the pick in each of `data`'s examples."
  def loss(params, tables, data) do
    data = plain(data)
    total = Nx.axis_size(data.k, 0)

    sums =
      for from <- 0..(total - 1)//4096 do
        len = min(4096, total - from)
        s = fn t -> Nx.slice_along_axis(t, from, len, axis: 0) end
        pools = Nx.take(data.pool, s.(data.draft))

        batch =
          {s.(data.pack), pools, s.(data.k), s.(data.packno), s.(data.pick), s.(data.target)}

        Nx.to_number(nll(params, tables, batch, 0.0)) * len
      end

    Enum.sum(sums) / total
  end

  ## Saved models and picking

  @doc """
  A model to save or use: `params` with the card `table` (`table/3`), the `keys`, and the
  scaling of the feature rows. `embedding?` says whether per-card embeddings count.
  """
  def model(params, table, keys, embedding?, info \\ %{}) do
    {ftab, mean, sd} = normalise(table.rows)

    %{
      kind: :pick_net,
      names: table.names,
      keys: keys,
      mean: mean,
      sd: sd,
      embedding?: embedding?,
      params: params,
      ftab: ftab,
      cflags: Nx.tensor(table.flags, type: :f32),
      rarities: Map.get(info, :rarities, %{}),
      info: info
    }
    |> finish()
  end

  @doc "Feature rows scaled to zero mean and unit spread: `{tensor, mean, sd}`."
  def normalise(rows, mean \\ nil, sd \\ nil) do
    x = Nx.tensor(rows, type: :f32)
    mean = mean || Nx.mean(x, axes: [0])

    sd =
      sd ||
        x |> Nx.standard_deviation(axes: [0]) |> then(&Nx.select(Nx.less(&1, 1.0e-6), 1.0, &1))

    {Nx.divide(Nx.subtract(x, mean), sd), mean, sd}
  end

  defp finish(model), do: Map.put(model, :index, index(model.names))
  defp index(names), do: names |> Enum.with_index() |> Map.new()

  @doc "The tables `{ftab, cflags, emb}` `logits/9` reads from a model."
  def tables(model),
    do: {model.ftab, model.cflags, Nx.tensor(if(model.embedding?, do: 1.0, else: 0.0))}

  @doc "Saves a model, its tensors copied off EXLA so the file is plain data."
  def save(model, path \\ "priv/pick_models/fdn.etf") do
    File.mkdir_p!(Path.dirname(path))
    copy = &Nx.backend_copy(&1, Nx.BinaryBackend)

    plain =
      model
      |> Map.delete(:index)
      |> CardNet.packed_for_file()
      |> Map.update!(:params, fn p -> Map.new(p, fn {k, t} -> {k, copy.(t)} end) end)
      |> Map.update!(:ftab, copy)
      |> Map.update!(:cflags, copy)
      |> Map.update!(:mean, copy)
      |> Map.update!(:sd, copy)

    File.write!(path, :erlang.term_to_binary(plain, [:compressed]))
  end

  @doc "Loads a saved model (`save/2`); the default is the project's `priv/pick_models/fdn.etf`."
  def load(path \\ nil) do
    path = path || Path.join([:code.priv_dir(:doppelgang), "pick_models", "fdn.etf"])
    path |> File.read!() |> :erlang.binary_to_term() |> CardNet.from_file() |> finish() |> widen()
  end

  @doc """
  `model` with today's feature columns (`row/3`), scoring every card as it did: the columns it never read have weight 0.
  """
  def widen(model), do: model |> columns() |> units()

  # Hidden units it hasn't got yet read at random and say nothing.
  defp units(%{params: %{w1: w1, wq1: wq1} = params} = model) do
    {dim, have} = Nx.shape(w1)
    more = Doppelgang.NetSizes.units(:pick) - have

    if more <= 0 do
      model
    else
      fresh = fn k ->
        more
        |> Doppelgang.Net.spare(k)
        |> Nx.from_binary(:f32)
        |> Nx.reshape({more, k})
        |> Nx.transpose()
      end

      zeros = fn shape -> Nx.broadcast(Nx.tensor(0.0, type: :f32), shape) end
      join = fn key, more, axis -> Nx.concatenate([params[key], more], axis: axis) end

      params =
        Map.merge(params, %{
          w1: join.(:w1, fresh.(dim), 1),
          b1: join.(:b1, zeros.({more}), 0),
          w2: join.(:w2, zeros.({more}), 0),
          wq1: join.(:wq1, fresh.(Nx.axis_size(wq1, 0)), 1),
          bq1: join.(:bq1, zeros.({more}), 0),
          wq2: join.(:wq2, zeros.({more, dim}), 0)
        })

      %{model | params: params}
    end
  end

  defp columns(%{ftab: ftab, params: params} = model) do
    have = Nx.axis_size(ftab, 1)
    want = length(CardModel.names()) + length(model.keys) + 3 + length(Traits.names())

    if have >= want do
      model
    else
      # The traits are the last columns; a name the engine doesn't know has none.
      none = List.duplicate(0.0, want - have)
      take = &(&1 |> Traits.vector() |> Enum.take(have - want))
      rows = for n <- model.names, do: if(Card.card?(n), do: take.(Card.get(n)), else: none)
      {more, mean, sd} = normalise(rows)
      zeros = Nx.broadcast(Nx.tensor(0.0, type: :f32), {want - have, Nx.axis_size(params.wf, 1)})

      %{
        model
        | ftab: Nx.concatenate([ftab, more], axis: 1),
          mean: Nx.concatenate([model.mean, mean]),
          sd: Nx.concatenate([model.sd, sd]),
          params: %{params | wf: Nx.concatenate([params.wf, zeros])}
      }
    end
  end

  @doc """
  The model for a drafting `environment` (`:fdn`): the one saved in `priv/pick_models`, loaded
  once; nil if there is none.
  """
  def saved(environment) do
    key = {__MODULE__, :saved, environment}

    case :persistent_term.get(key, :none) do
      :none ->
        path = Path.join([:code.priv_dir(:doppelgang), "pick_models", "#{environment}.etf"])
        model = if File.exists?(path), do: load(path)
        :persistent_term.put(key, model)
        model

      model ->
        model
    end
  end

  @doc """
  The model with rows for every card in `cards` it has not seen (their embeddings zero, their
  features as `row/3` gives them): to draft a pool of cards it was not trained on.
  """
  def with_cards(model, cards) do
    fresh = Enum.reject(cards, &Map.has_key?(model.index, &1.name))
    fresh = Enum.uniq_by(fresh, & &1.name)

    if fresh == [] do
      model
    else
      rows = Enum.map(fresh, &row(&1, model.keys, nil))
      {ftab, _, _} = normalise(rows, model.mean, model.sd)
      flags = fresh |> Enum.map(&colour_flags/1) |> Nx.tensor(type: :f32)
      dim = Nx.axis_size(model.params.e, 1)

      %{
        model
        | names: model.names ++ Enum.map(fresh, & &1.name),
          ftab: Nx.concatenate([model.ftab, ftab]),
          cflags: Nx.concatenate([model.cflags, flags]),
          params: %{
            model.params
            | e: Nx.concatenate([model.params.e, Nx.broadcast(0.0, {length(fresh), dim})])
          }
      }
      |> finish()
    end
  end

  @doc "The model's tensors on the default backend (EXLA), ready for repeated picks."
  def ready(model) do
    to = fn t -> Nx.backend_transfer(t, EXLA.Backend) end

    %{
      model
      | params: Map.new(model.params, fn {k, t} -> {k, to.(t)} end),
        ftab: to.(model.ftab),
        cflags: to.(model.cflags)
    }
  end

  @doc """
  The scores of `pack`'s cards (`Doppelgang.Card`s) for a drafter holding `pool`, at pick
  number `pick` (0-based within the pack) of pack `packno` (0-based): a list, one per card. `seen` are the packs the seat looked at
  before (oldest first), for a pool with its newest card first; without them only the plain part speaks.
  """
  def scores(model, pack, pool, packno, pick, seen \\ nil)

  def scores(model, pack, pool, packno, pick, seen) do
    plain =
      if CardNet.raw?(model),
        do: Enum.map(pack, fn _ -> 0.0 end),
        else: plain(model, pack, pool, packno, pick)

    if seen != nil and CardNet.on?(model) do
      sight = CardRows.sight(seen, Enum.reverse(pool), pack, pick + length(pack))

      Enum.zip_with(
        plain,
        CardNet.says(model, CardRows.pick(sight, CardNet.about(model))),
        &(&1 + &2)
      )
    else
      plain
    end
  end

  @doc "What `model` says without its part of the packs of `rows` (`Doppelgang.DraftLoop.pick_rows/2`): a list for each."
  def plain_scores(model, rows) do
    if CardNet.raw?(model) do
      for r <- rows, do: Enum.map(r.pack, fn _ -> 0.0 end)
    else
      data = Doppelgang.DraftLoop.tensors(rows, model.index)
      {ftab, cflags, emb} = tables(model)
      total = length(rows)

      for(from <- 0..(total - 1)//4096) do
        s = fn t -> Nx.slice_along_axis(t, from, min(4096, total - from), axis: 0) end
        pools = Nx.take(data.pool, s.(data.draft))

        logits(
          model.params,
          ftab,
          cflags,
          emb,
          s.(data.pack),
          pools,
          s.(data.k),
          s.(data.packno),
          s.(data.pick)
        )
        |> Nx.to_list()
      end
      |> Enum.concat()
      |> Enum.zip_with(rows, fn said, r -> Enum.take(said, length(r.pack)) end)
    end
  end

  defp plain(model, pack, pool, packno, pick) do
    n = length(model.names)
    idx = fn cards, size -> pad(Enum.map(cards, &Map.get(model.index, &1.name, n)), size, n) end
    pack_idx = Nx.tensor([idx.(pack, @max_pack)], type: :s32)
    pool_idx = Nx.tensor([idx.(Enum.take(pool, @max_pool), @max_pool)], type: :s32)

    z =
      logits(
        model.params,
        model.ftab,
        model.cflags,
        Nx.tensor(if(model.embedding?, do: 1.0, else: 0.0)),
        pack_idx,
        pool_idx,
        Nx.tensor([min(length(pool), @max_pool)], type: :s32),
        Nx.tensor([packno], type: :s32),
        Nx.tensor([pick], type: :s32)
      )

    z |> Nx.to_flat_list() |> Enum.take(length(pack))
  end

  defp pad(list, size, fill), do: list ++ List.duplicate(fill, size - length(list))

  @doc """
  The card a drafter holding `pool` (newest first) picks from `pack` with the network, and the
  random state after: the best score, with `noise` times a normal draw added to each (scores
  are log-odds of the pick). `pack_size` gives the pack and pick number from the pool's size; `seen` as for `scores/6`.
  """
  def pick(model, pack, pool, pack_size, noise, rng, seen \\ nil) do
    taken = length(pool)
    scores = scores(model, pack, pool, min(div(taken, pack_size), 2), rem(taken, pack_size), seen)

    {scored, rng} =
      pack
      |> Enum.zip(scores)
      |> Enum.map_reduce(rng, fn {card, s}, rng ->
        {r, rng} = :rand.normal_s(rng)
        {{s + noise * r, card}, rng}
      end)

    {scored |> Enum.max_by(&elem(&1, 0)) |> elem(1), rng}
  end
end
