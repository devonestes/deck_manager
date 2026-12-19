defmodule Doppelgang.ArchetypeModel.Net do
  @moduledoc """
  The network of `Doppelgang.ArchetypeModel`, a neural topic model over decks.

  A deck is a bag of card tokens. The encoder embeds each card from its mechanic features
  plus a small per-card residual (`we`, `re`), mean-pools the deck's cards and maps that to a
  mixture `theta` over `k` archetypes (softmax). The decoder gives archetype `j` a card
  distribution `p_j = softmax_v(a_j . c_v + bias_v)` with the card vector
  `c_v = f_v fw + rd_v`: features projected, plus a small per-card residual, so a card
  without a residual (a new set's) still gets a vector. A deck's likelihood is the mixture
  `prod_tokens sum_j theta_j p_j(token)`.

  A success head predicts a deck's wins of its games: logit = bias + `gamma` * the drafter's
  skill + `theta . g` + the mean over cards of `sum_j theta_j s_{j,card}` where the
  card-in-archetype contribution `s_{j,v} = a2_j . c_v + sigma_v`. Training pushes the
  archetypes to be the ones that explain wins, and `s` is the success contribution of a card
  within an archetype.

  The encoder sees a random subset of the deck's cards while the decoder rebuilds all of
  them, so `theta` is also good for partial pools.
  """

  import Nx.Defn

  @tokens 40

  @doc "Initial parameters for `m` features, `v` cards, `k` archetypes."
  def init(m, v, k, opts \\ []) do
    d = Keyword.get(opts, :dim, 24)
    h = Keyword.get(opts, :hidden, 64)
    key = Nx.Random.key(Keyword.get(opts, :seed, 1))

    shapes = [
      fw: {{m, d}, 0.3},
      rd: {{v, d}, 0.01},
      a: {{k, d}, 0.5},
      we: {{m, d}, 0.3},
      re: {{v, d}, 0.01},
      w1: {{d, h}, 0.3},
      w2: {{h, k}, 0.3},
      a2: {{k, d}, 0.1}
    ]

    {params, _} =
      Enum.reduce(shapes, {%{}, key}, fn {name, {shape, scale}}, {acc, key} ->
        {t, key} = Nx.Random.normal(key, 0.0, scale, shape: shape, type: :f32)
        {Map.put(acc, name, t), key}
      end)

    Map.merge(params, %{
      bias: Nx.broadcast(0.0, {v}),
      w1n: Nx.broadcast(0.0, {h}),
      b1: Nx.broadcast(0.0, {h}),
      b2: Nx.broadcast(0.0, {k}),
      g: Nx.broadcast(0.0, {k}),
      sigma: Nx.broadcast(0.0, {v}),
      b0: Nx.tensor(0.0),
      gamma: Nx.tensor(0.0)
    })
  end

  defnp softmax(x, opts \\ []) do
    opts = keyword!(opts, axis: -1)
    z = x - Nx.reduce_max(x, axes: [opts[:axis]], keep_axes: true)
    e = Nx.exp(z)
    e / Nx.sum(e, axes: [opts[:axis]], keep_axes: true)
  end

  defnp(log_sigmoid(x), do: Nx.min(x, 0.0) - Nx.log1p(Nx.exp(-Nx.abs(x))))

  @doc "The decoder's card vectors `{v, d}`."
  defn(card_vectors(params, f), do: Nx.dot(f, params.fw) + params.rd)

  @doc "Each archetype's card distribution `{k, v}`."
  defn card_dist(params, f) do
    c = card_vectors(params, f)
    softmax(Nx.dot(params.a, [1], c, [1]) + params.bias)
  end

  @doc "Each archetype's card success contribution `s` `{k, v}`."
  defn success_table(params, f) do
    c = card_vectors(params, f)
    Nx.dot(params.a2, [1], c, [1]) + params.sigma
  end

  @doc "The mixture over archetypes `{b, k}` of decks `ids` (`{b, l}`, clipped to 0) with `mask` (`{b, l}`, 0/1)."
  defn encode(params, f, ids, mask) do
    e = Nx.dot(f, params.we) + params.re
    tok = Nx.take(e, ids)
    n = Nx.sum(mask, axes: [1], keep_axes: true)
    mean = Nx.sum(tok * Nx.new_axis(mask, 2), axes: [1]) / Nx.max(n, 1.0)
    h = Nx.tanh(Nx.dot(mean, params.w1) + n / 23.0 * params.w1n + params.b1)
    softmax(Nx.dot(h, params.w2) + params.b2)
  end

  defnp mixture_ll(theta, p, ids) do
    ptok = Nx.take(Nx.transpose(p), ids)
    Nx.log(Nx.sum(Nx.new_axis(theta, 1) * ptok, axes: [2]) + 1.0e-9)
  end

  @doc """
  Per-deck log-likelihood of all the deck's cards under the mixture the encoder gives from
  the cards `enc_mask` keeps (`{b}`).
  """
  defn deck_ll(params, f, ids, enc_mask) do
    mask = Nx.greater_equal(ids, 0)
    idc = Nx.max(ids, 0)
    theta = encode(params, f, idc, enc_mask * mask)
    Nx.sum(mixture_ll(theta, card_dist(params, f), idc) * mask, axes: [1])
  end

  defn loss(params, f, batch, hyper) do
    {ids, u, wins, games, skill, weight} = batch
    {lam_succ, lam_reg, lam_use, lam_sharp} = hyper

    mask = Nx.greater_equal(ids, 0)
    idc = Nx.max(ids, 0)
    keep = 0.4 + 0.6 * u[[.., 0..0]]
    enc_mask = Nx.less(u[[.., 1..-1//1]], keep) * mask

    theta = encode(params, f, idc, enc_mask)
    p = card_dist(params, f)
    ll = Nx.sum(mixture_ll(theta, p, idc) * mask, axes: [1])
    rec = -Nx.sum(weight * ll) / Nx.sum(weight * Nx.sum(mask, axes: [1]))

    s = success_table(params, f)
    stok = Nx.take(Nx.transpose(s), idc)
    per_card = Nx.sum(Nx.new_axis(theta, 1) * stok, axes: [2]) * mask
    contrib = Nx.sum(per_card, axes: [1]) / 10.0
    logit = params.b0 + params.gamma * skill + Nx.dot(theta, params.g) + contrib
    won = wins * log_sigmoid(logit) + (games - wins) * log_sigmoid(-logit)
    succ = -Nx.sum(weight * won) / Nx.sum(weight * games)

    mean_theta = Nx.sum(Nx.new_axis(weight, 1) * theta, axes: [0]) / Nx.sum(weight)
    use = -Nx.sum(mean_theta * Nx.log(mean_theta + 1.0e-9))

    entropy = -Nx.sum(theta * Nx.log(theta + 1.0e-9), axes: [1])
    sharp = Nx.sum(weight * entropy) / Nx.sum(weight)

    reg =
      (Nx.sum(params.rd * params.rd) + Nx.sum(params.re * params.re)) / Nx.axis_size(params.rd, 0) +
        10.0 * Nx.sum(params.sigma * params.sigma) / Nx.axis_size(params.rd, 0)

    rec + lam_succ * succ + lam_reg * reg - lam_use * use + lam_sharp * sharp
  end

  defn step(params, m, v, f, data, idx, u, t, rate, hyper) do
    {ids, wins, games, skill, weight} = data

    batch =
      {Nx.take(ids, idx), u, Nx.take(wins, idx), Nx.take(games, idx), Nx.take(skill, idx),
       Nx.take(weight, idx)}

    {loss, grads} = value_and_grad(params, &loss(&1, f, batch, hyper))
    {params, m, v} = adam(params, grads, m, v, t, rate)
    {params, m, v, loss}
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
  Trains on `rows` (deck indexes) of `d` (`Doppelgang.ArchetypeModel.Data.decks/2`) with
  feature matrix `f` and per-deck `weight` (a list). Options: `:k` (15), `:epochs` (12),
  `:batch` (512), `:rate` (0.004, falling to a tenth), `:lam_succ` (0.5), `:lam_reg` (0.002),
  `:lam_use` (0.3), `:lam_sharp` (0.5, the penalty on a deck's mixture entropy), `:seed`, `:dim`, `:hidden`, `:log` (given `{epoch, mean loss}`).
  Returns the parameters.
  """
  def train(f, d, rows, weight, opts \\ []) do
    k = Keyword.get(opts, :k, 15)
    epochs = Keyword.get(opts, :epochs, 12)
    batch = Keyword.get(opts, :batch, 512)
    rate = Keyword.get(opts, :rate, 0.004)
    log = Keyword.get(opts, :log, fn _ -> :ok end)
    seed = Keyword.get(opts, :seed, 1)

    lam_sharp = Keyword.get(opts, :lam_sharp, 0.5)
    total_steps = max(epochs * div(length(rows), batch), 1)

    # The per-deck entropy penalty ramps in over the first 40% of training.
    hyper = fn t ->
      {Nx.tensor(Keyword.get(opts, :lam_succ, 0.5)),
       Nx.tensor(Keyword.get(opts, :lam_reg, 0.002)), Nx.tensor(Keyword.get(opts, :lam_use, 0.3)),
       Nx.tensor(lam_sharp * min(t / (0.4 * total_steps), 1.0))}
    end

    params = init(Nx.axis_size(f, 1), Nx.axis_size(f, 0), k, Keyword.put(opts, :seed, seed))
    zeros = Map.new(params, fn {key, p} -> {key, Nx.broadcast(0.0, Nx.shape(p))} end)
    data = {d.ids, d.wins, d.games, d.skill, Nx.tensor(weight, type: :f32)}
    rng = :rand.seed_s(:exsss, {seed, 5, 11})
    noise = Nx.Random.key(seed + 1000)
    steps = div(length(rows), batch)
    row_tensor = Nx.tensor(rows, type: :s32)

    {params, _, _, _} =
      Enum.reduce(1..epochs, {params, zeros, zeros, {rng, noise, 0}}, fn epoch,
                                                                         {p, m, v, {rng, nk, t0}} ->
        {order, rng} = shuffled(length(rows), rng)

        {p, m, v, sum, t, nk} =
          order
          |> Enum.chunk_every(batch, batch, :discard)
          |> Enum.reduce({p, m, v, 0.0, t0, nk}, fn chunk, {p, m, v, sum, t, nk} ->
            t = t + 1
            lr = rate * (1.0 - 0.9 * min(t / max(epochs * steps, 1), 1.0))
            idx = Nx.take(row_tensor, Nx.tensor(chunk, type: :s32))
            {u, nk} = Nx.Random.uniform(nk, shape: {batch, @tokens + 1})

            {p, m, v, loss} =
              step(p, m, v, f, data, idx, u, Nx.tensor(t * 1.0), Nx.tensor(lr), hyper.(t))

            {p, m, v, sum + Nx.to_number(loss), t, nk}
          end)

        log.({epoch, sum / max(steps, 1)})
        {p, m, v, {rng, nk, t}}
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
end
