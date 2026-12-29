defmodule Doppelgang.Value.MLP do
  @moduledoc """
  A small neural network for the value model (`Doppelgang.Value`): the
  position's features, standardised, go through one hidden layer of
  `hidden:` units (ReLU) to the chance of winning (sigmoid). Unlike the
  logistic model it can learn how features combine: being far behind on
  board counts for more when the opponent's creatures are untapped, a big
  hand matters more with the mana to cast it.

  Fitted with Nx (compiled by EXLA for the CPU): Adam on shuffled
  mini-batches, cross-entropy with an L2 penalty on the weights (`decay:`).
  Rows held back (`validation:`, best whole games, since positions from one
  game are much alike; else a random tenth) choose the epoch whose weights
  are kept, so more epochs can't overfit. As with the
  logistic model, predicting stays plain Elixir (`predict/2`): one position
  at a time, inside the agents' search.
  """

  import Nx.Defn

  @least_sd 1.0e-3

  @doc "A spread below this is that of an input that (nearly) never changed: it counts as 1."
  def least_sd, do: @least_sd

  @doc """
  Fits `x` (rows × features) to `y` (rows of 0/1 outcomes or chances).
  Options: `hidden:` units (default 16), `epochs:` (default 40), `batch:`
  rows per step (default 512), `rate:` Adam's learning rate (default 0.003),
  `validation:` `{x, y}` to choose the epoch by (default a random tenth of `x`),
  `decay:` the L2 penalty (default 1.0e-3; 1.0e-4 overfits within a few
  epochs), `seed:` for the starting weights
  and the shuffles (default 1), `start:` a fitted model to carry on from (its standardising
  and weights; `hidden:` is ignored), `log:` a function given `{epoch, train_loss,
  held_out_loss}` after each epoch.

  `shares:` is the number of the first input that is a share (`least_share_sd/0`).

  `decay_inputs:` is how many times the L2 penalty each input's weights into the hidden layer get (a list, one
  number an input; default 1 for all): what an input says is believed less the more its weights cost.

  Returns `%{kind: :mlp, mean, sd, w1, b1, w2, b2}` as lists: `w1` one list
  of input weights per hidden unit.
  """
  def fit(x, y, opts \\ []) do
    hidden = Keyword.get(opts, :hidden, 16)
    epochs = Keyword.get(opts, :epochs, 40)
    batch = Keyword.get(opts, :batch, 512)
    rate = Keyword.get(opts, :rate, 0.003)
    decay = Keyword.get(opts, :decay, 1.0e-3)
    log = Keyword.get(opts, :log, fn _ -> :ok end)
    rng = :rand.seed_s(:exsss, {Keyword.get(opts, :seed, 1), 3, 5})

    x = Nx.as_type(x, :f32)
    y = Nx.as_type(y, :f32)
    start = Keyword.get(opts, :start)

    start = start && Doppelgang.Widen.settle(start, x, Keyword.get(opts, :shares))

    {mean, sd} =
      if start do
        {Nx.tensor(start.mean, type: :f32), Nx.tensor(start.sd, type: :f32)}
      else
        sd = Nx.standard_deviation(x, axes: [0])

        # What was the same in every row has a spread of rounding only: divided by that, the first row that differs
        # would drown everything else.
        sd = Nx.select(Nx.greater(sd, @least_sd), sd, 1.0)
        {Nx.mean(x, axes: [0]), floor_shares(sd, Keyword.get(opts, :shares))}
      end

    z = Nx.divide(Nx.subtract(x, mean), sd)

    weigh =
      case Keyword.get(opts, :decay_inputs) do
        nil -> Nx.broadcast(Nx.tensor(1.0, type: :f32), {Nx.axis_size(z, 1), 1})
        list -> list |> Nx.tensor(type: :f32) |> Nx.reshape({:auto, 1})
      end

    # Rows to choose the epoch by: those given, or a tenth held back.
    n = Nx.axis_size(z, 0)

    {zh, yh, zt, yt, train_n, rng} =
      case Keyword.get(opts, :validation) do
        {xv, yv} ->
          zv = Nx.divide(Nx.subtract(Nx.as_type(xv, :f32), mean), sd)
          {zv, Nx.as_type(yv, :f32), z, y, n, rng}

        nil ->
          {order, rng} = shuffle(n, rng)
          {held_idx, train_idx} = Enum.split(order, max(div(n, 10), 1))

          {take(z, held_idx), take(y, held_idx), take(z, train_idx), take(y, train_idx),
           length(train_idx), rng}
      end

    {params, rng} =
      if start,
        do: {resume(start), rng},
        else: initial(Nx.axis_size(z, 1), hidden, rng)

    zeros = map(params, &Nx.multiply(&1, 0.0))
    first = {params, zeros, zeros, 0, rng, {params, held_loss(params, zh, yh)}}

    {_, _, _, _, _, {best, _}} =
      Enum.reduce(1..epochs, first, fn epoch, {params, m, v, t, rng, best} ->
        {idx, rng} = shuffle(train_n, rng)

        {params, m, v, t, losses} =
          idx
          |> Enum.chunk_every(batch)
          |> Enum.reduce({params, m, v, t, []}, fn rows, {params, m, v, t, losses} ->
            rows = Nx.tensor(rows)
            t = t + 1

            {params, m, v, loss} =
              step(params, m, v, Nx.take(zt, rows), Nx.take(yt, rows), t, weigh,
                rate: rate,
                decay: decay
              )

            {params, m, v, t, [Nx.to_number(loss) | losses]}
          end)

        held_out = held_loss(params, zh, yh)
        log.({epoch, Enum.sum(losses) / length(losses), held_out})
        best = if held_out < elem(best, 1), do: {params, held_out}, else: best
        {params, m, v, t, rng, best}
      end)

    {w1, b1, w2, b2} = best

    %{
      kind: :mlp,
      mean: Nx.to_flat_list(mean),
      sd: Nx.to_flat_list(sd),
      w1: w1 |> Nx.transpose() |> Nx.to_list(),
      b1: Nx.to_flat_list(b1),
      w2: Nx.to_flat_list(w2),
      b2: Nx.to_number(b2)
    }
    # What it reads is said by the network itself, so that it can be told from what later ones read.
    |> Map.merge(Map.take(start || %{}, [:names]))
  end

  @least_share_sd 0.3

  @doc """
  The least an input that is a share (0 to 1: how much a deck is of each type) is scaled by. A
  type hardly any of the training decks was of varies by next to nothing, and a deck that is of
  this type later would count a thousand times what the network has ever seen.
  """
  def least_share_sd, do: @least_share_sd

  # The inputs from number `from` on are shares.
  defp floor_shares(sd, nil), do: sd

  defp floor_shares(sd, from) do
    width = Nx.axis_size(sd, 0)

    if from >= width,
      do: sd,
      else: Nx.max(sd, Nx.select(Nx.less(Nx.iota({width}), from), 0.0, @least_share_sd))
  end

  @doc "The chance of winning for each row of `x` (a tensor of features), with Nx."
  def predict_all(model, x) do
    z =
      x
      |> Nx.as_type(:f32)
      |> Nx.subtract(Nx.tensor(model.mean, type: :f32))
      |> Nx.divide(Nx.tensor(model.sd, type: :f32))

    params =
      {Nx.tensor(model.w1, type: :f32) |> Nx.transpose(), Nx.tensor(model.b1, type: :f32),
       Nx.tensor(model.w2, type: :f32), Nx.tensor(model.b2, type: :f32)}

    Nx.sigmoid(logits(params, z))
  end

  @doc "The chance of winning from one position's features (a list), in plain Elixir."
  def predict(model, features) do
    z = scaled(features, model.mean, model.sd)

    out =
      units(model.w1, model.b1, model.w2, z, model.b2)

    sigmoid(out)
  end

  # Plain walks: a game asks this some hundred thousand times.
  defp scaled([x | xs], [m | ms], [s | ss]), do: [(x - m) / s | scaled(xs, ms, ss)]
  defp scaled(_, _, _), do: []

  # A unit nothing listens to yet needn't be worked out.
  defp units([_ | rows], [_ | bs], [w | ws], z, acc) when w == 0.0,
    do: units(rows, bs, ws, z, acc)

  defp units([row | rows], [b | bs], [w | ws], z, acc),
    do: units(rows, bs, ws, z, acc + w * max(dot(row, z, b), 0.0))

  defp units([], _, _, _, acc), do: acc

  # (Four at a time, known to be floats, takes a quarter of the time: the sum between them needn't be stored. In the
  # same order, so it's the same to the last bit.)
  defp dot([a, b, c, d | ws], [x, y, z, u | xs], acc)
       when is_float(a) and is_float(b) and is_float(c) and is_float(d) and is_float(x) and
              is_float(y) and is_float(z) and is_float(u) and is_float(acc),
       do: dot(ws, xs, acc + a * x + b * y + c * z + d * u)

  defp dot([w | ws], [x | xs], acc), do: dot(ws, xs, acc + w * x)
  defp dot([], [], acc), do: acc

  defp sigmoid(z) when z >= 0, do: 1 / (1 + :math.exp(-z))
  defp sigmoid(z), do: :math.exp(z) / (1 + :math.exp(z))

  # He initialisation for the ReLU layer, small weights out.
  defp initial(k, hidden, rng) do
    {w1, rng} = normals(k * hidden, :math.sqrt(2 / k), rng)
    {w2, rng} = normals(hidden, :math.sqrt(1 / hidden), rng)

    params =
      {Nx.tensor(w1, type: :f32) |> Nx.reshape({k, hidden}),
       Nx.broadcast(Nx.tensor(0.0), {hidden}), Nx.tensor(w2, type: :f32), Nx.tensor(0.0)}

    {params, rng}
  end

  defp resume(model) do
    {Nx.tensor(model.w1, type: :f32) |> Nx.transpose(), Nx.tensor(model.b1, type: :f32),
     Nx.tensor(model.w2, type: :f32), Nx.tensor(model.b2, type: :f32)}
  end

  defp normals(n, sd, rng) do
    Enum.map_reduce(1..n, rng, fn _, rng ->
      {x, rng} = :rand.normal_s(rng)
      {x * sd, rng}
    end)
  end

  defp shuffle(n, rng) do
    {keyed, rng} =
      Enum.map_reduce(0..(n - 1)//1, rng, fn i, rng ->
        {r, rng} = :rand.uniform_s(rng)
        {{r, i}, rng}
      end)

    {keyed |> Enum.sort() |> Enum.map(&elem(&1, 1)), rng}
  end

  defp take(t, idx), do: Nx.take(t, Nx.tensor(idx))

  defp map({a, b, c, d}, f), do: {f.(a), f.(b), f.(c), f.(d)}

  defp held_loss(params, z, y), do: Nx.to_number(loss(params, z, y, 0.0, 1.0))

  defn logits({w1, b1, w2, b2}, z) do
    hidden = Nx.max(Nx.dot(z, w1) + b1, 0)
    Nx.dot(hidden, w2) + b2
  end

  # Cross-entropy on the logits (computed stably), plus the L2 penalty, each input's weights counted `weigh` times.
  defn loss(params, z, y, decay, weigh) do
    {w1, _b1, w2, _b2} = params
    l = logits(params, z)
    cross = Nx.mean(Nx.max(l, 0) - l * y + Nx.log1p(Nx.exp(-Nx.abs(l))))
    cross + decay * (Nx.sum(w1 * w1 * weigh) + Nx.sum(w2 * w2))
  end

  defn step(params, m, v, z, y, t, weigh, opts \\ []) do
    opts = keyword!(opts, rate: 0.003, decay: 1.0e-4)
    {loss, grads} = value_and_grad(params, &loss(&1, z, y, opts[:decay], weigh))
    {p1, p2, p3, p4} = params
    {g1, g2, g3, g4} = grads
    {m1, m2, m3, m4} = m
    {v1, v2, v3, v4} = v
    {p1, m1, v1} = adam(p1, g1, m1, v1, t, opts[:rate])
    {p2, m2, v2} = adam(p2, g2, m2, v2, t, opts[:rate])
    {p3, m3, v3} = adam(p3, g3, m3, v3, t, opts[:rate])
    {p4, m4, v4} = adam(p4, g4, m4, v4, t, opts[:rate])
    {{p1, p2, p3, p4}, {m1, m2, m3, m4}, {v1, v2, v3, v4}, loss}
  end

  defn adam(p, g, m, v, t, rate) do
    m = 0.9 * m + 0.1 * g
    v = 0.999 * v + 0.001 * g * g
    m_hat = m / (1 - Nx.pow(0.9, t))
    v_hat = v / (1 - Nx.pow(0.999, t))
    {p - rate * m_hat / (Nx.sqrt(v_hat) + 1.0e-8), m, v}
  end
end
