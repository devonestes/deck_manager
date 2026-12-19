defmodule Doppelgang.BuildModel.Net do
  @moduledoc """
  The network of `Doppelgang.BuildModel`: P(card is in the maindeck | the card, its pool, the
  archetype). A shared trunk reads an item (mechanic vector and `Doppelgang.BuildModel.Features`
  scalars) into `h`; the logit is `h . (wo + wa[archetype]) + bo + ba[archetype]`, so each
  archetype has its own output weights over shared features, held near the shared ones by an
  L2 penalty.
  """

  import Nx.Defn

  @doc "Initial parameters for `m` mechanic keys, `s` scalars, `k` archetypes."
  def init(m, s, k, opts \\ []) do
    hidden = Keyword.get(opts, :hidden, 48)
    h = Keyword.get(opts, :dim, 24)
    key = Nx.Random.key(Keyword.get(opts, :seed, 1))

    {w1, key} = Nx.Random.normal(key, 0.0, 0.2, shape: {m + s, hidden}, type: :f32)
    {w2, key} = Nx.Random.normal(key, 0.0, 0.3, shape: {hidden, h}, type: :f32)
    {wo, _} = Nx.Random.normal(key, 0.0, 0.1, shape: {h}, type: :f32)

    %{
      w1: w1,
      b1: Nx.broadcast(0.0, {hidden}),
      w2: w2,
      b2: Nx.broadcast(0.0, {h}),
      wo: wo,
      bo: Nx.tensor(-0.5),
      wa: Nx.broadcast(0.0, {k, h}),
      ba: Nx.broadcast(0.0, {k})
    }
  end

  defn logits(params, mech, s, a) do
    x = Nx.concatenate([mech, s], axis: 1)
    h = x |> Nx.dot(params.w1) |> Nx.add(params.b1) |> Nx.tanh()
    h = h |> Nx.dot(params.w2) |> Nx.add(params.b2) |> Nx.tanh()
    wa = Nx.take(params.wa, a)
    ba = Nx.take(params.ba, a)
    Nx.sum(h * (params.wo + wa), axes: [1]) + params.bo + ba
  end

  defn loss(params, mech, s, a, y, decay) do
    z = logits(params, mech, s, a)
    # Stable sigmoid cross entropy.
    nll = Nx.mean(Nx.max(z, 0.0) - z * y + Nx.log(1.0 + Nx.exp(-Nx.abs(z))))
    nll + decay * (Nx.sum(params.wa * params.wa) + Nx.sum(params.ba * params.ba))
  end

  defn step(params, m, v, table, tidx, s, a, y, idx, t, rate, decay) do
    mech = Nx.take(table, Nx.take(tidx, idx))
    sb = Nx.take(s, idx)
    ab = Nx.take(a, idx)
    yb = Nx.take(y, idx)
    {l, grads} = value_and_grad(params, &loss(&1, mech, sb, ab, yb, decay))
    {params, m, v} = adam(params, grads, m, v, t, rate)
    {params, m, v, l}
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

  @doc """
  Trains on `data` (`%{table, tidx, s, a, y}` tensors: the mechanic table `{cards, m}`, each
  item's card index, scalars `{n, s}`, archetype and 0/1 label) with minibatch Adam.
  Options: `:epochs` (6), `:batch` (2048), `:rate` (0.003, falling to a tenth), `:decay`
  (archetype L2, 3.0e-4), `:seed`, `:log` (`{epoch, mean loss}`). Returns the parameters.
  """
  def train(data, k, opts \\ []) do
    epochs = Keyword.get(opts, :epochs, 6)
    batch = Keyword.get(opts, :batch, 2048)
    rate = Keyword.get(opts, :rate, 0.003)
    decay = Keyword.get(opts, :decay, 3.0e-4)
    log = Keyword.get(opts, :log, fn _ -> :ok end)
    total = Nx.axis_size(data.s, 0)
    steps = div(total, batch)
    rng = :rand.seed_s(:exsss, {Keyword.get(opts, :seed, 1), 5, 7})

    params =
      init(
        Nx.axis_size(data.table, 1),
        Nx.axis_size(data.s, 1),
        k,
        Keyword.take(opts, [:hidden, :dim, :seed])
      )

    zeros = Map.new(params, fn {key, p} -> {key, Nx.broadcast(0.0, Nx.shape(p))} end)

    {params, _, _, _} =
      Enum.reduce(1..epochs, {params, zeros, zeros, {rng, 0}}, fn epoch, {p, m, v, {rng, t0}} ->
        {order, rng} = shuffled(total, rng)

        {p, m, v, sum, t} =
          order
          |> Enum.chunk_every(batch, batch, :discard)
          |> Enum.reduce({p, m, v, 0.0, t0}, fn ids, {p, m, v, sum, t} ->
            t = t + 1
            lr = rate * (1.0 - 0.9 * min(t / max(epochs * steps, 1), 1.0))
            idx = Nx.tensor(ids, type: :s32)

            {p, m, v, l} =
              step(
                p,
                m,
                v,
                data.table,
                data.tidx,
                data.s,
                data.a,
                data.y,
                idx,
                Nx.tensor(t * 1.0),
                Nx.tensor(lr),
                Nx.tensor(decay)
              )

            {p, m, v, sum + Nx.to_number(l), t}
          end)

        log.({epoch, sum / max(steps, 1)})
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

  @doc "P(in the maindeck) for rows of mechanic vectors `{n, m}`, scalars `{n, s}` and archetype ids `{n}`."
  def probabilities(params, mech, s, a) do
    mech |> then(&logits(params, &1, s, a)) |> Nx.sigmoid() |> Nx.to_flat_list()
  end
end
