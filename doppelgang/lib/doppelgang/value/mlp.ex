defmodule Doppelgang.Value.MLP do
  @moduledoc """
  A neural network for the value model (`Doppelgang.Value`) and for everything else that is learned as a chance: the
  inputs, standardised, go through one hidden layer of `hidden:` units (ReLU) to the chance of winning (sigmoid). Unlike the
  logistic model it can learn how features combine: being far behind on
  board counts for more when the opponent's creatures are untapped, a big
  hand matters more with the mana to cast it.

  Fitted by Adam on shuffled mini-batches, cross-entropy, the weights shrinking a little at every step (`decay:`); what is judged
  and kept is the running average of the weights. Rows held back (`validation:`, best whole games, since positions from one
  game are much alike; else a random tenth) choose when to stop, so more epochs can't overfit. The work is
  done by `Doppelgang.Native`; without its library by Nx. A network is kept as `Doppelgang.Net` describes.
  """

  alias Doppelgang.{Native, Net, ObjectNet}

  import Nx.Defn

  @least_sd 1.0e-3

  # The spread of an input a network doesn't read: whatever it is, it counts as 0.
  @unread 1.0e30

  @doc "Whether the spread `sd` is that of an input a network was made not to read (`unread:`)."
  def unread?(sd), do: sd > 1.0e29

  @doc "A spread below this is that of an input that (nearly) never changed: it counts as 1."
  def least_sd, do: @least_sd

  @doc """
  Fits `x` (rows × features: a tensor, or `{binaries of rows, 0 | 1}`, of 32-bit or 16-bit floats) to `y` (rows of 0/1
  outcomes or chances, a tensor or a binary of 32-bit floats).
  Options: `hidden:` units (default 16), `epochs:` at most (default 40), `batch:`
  rows per step at most (default 1024; so few that an epoch has fifty steps), `rate:` Adam's learning rate (default 0.001),
  `validation:` `{x, y}` to choose the stop by (default a random tenth of `x`),
  `decay:` how fast the weights shrink, in rates a step (default 1.0; of a list the one that foretells the held rows best: the
  fewer rows, the more helps), `patience:` how many judgements (four an epoch, or every
  300 steps) without gain it waits before it goes on more slowly, and then stops (default 10), `seed:` for the starting weights
  and the shuffles (default 1), `start:` a fitted model to carry on from (its standardising
  and weights; `hidden:` is ignored), `clip:` how far from 0 a scaled input may be (default 10.0; a start keeps its own).

  `objects:` `{blobs of the rows, blobs of the validation rows (nil without one), :position | :option}` has the network read each row's objects
  too (`Doppelgang.ObjectNet`). `unread:` lists inputs a new network isn't to read at all (their numbers, from 0).

  `shares:` is the number of the first input that is a share (`least_share_sd/0`).

  `decay_inputs:` is how many times as fast each input's weights into the hidden layer shrink (a list, one
  number an input; default 1 for all): what an input says is believed less the more its weights cost.
  """
  def fit(x, y, opts \\ []) do
    seed = Keyword.get(opts, :seed, 1)
    {rows, half} = rows(x)
    y = answers(y)
    n = div(byte_size(y), 4)
    k = div(rows |> Enum.map(&byte_size/1) |> Enum.sum(), n * if(half == 1, do: 2, else: 4))

    {blobs, held_blobs, kind} = Keyword.get(opts, :objects) || {nil, nil, nil}

    {{rows, y, blobs}, {held, held_y, held_blobs}} =
      case Keyword.get(opts, :validation) do
        nil ->
          apart(rows, y, blobs, n, k, half, seed)

        {xv, yv} ->
          {held, ^half} = rows(xv)
          {{rows, y, blobs}, {held, answers(yv), held_blobs}}
      end

    n = div(byte_size(y), 4)
    start = begun(rows, half, k, opts)

    start =
      if kind && start[:objects] == nil,
        do: Map.put(start, :objects, ObjectNet.fresh(kind)),
        else: start

    # (Rows from before objects were kept teach the plain part alone.)
    objects? = blobs != nil and (ObjectNet.on?(start) or Enum.any?(blobs, &(&1 != <<>>)))
    # (Few rows are gone through in small steps, or a rate that suits the size would get nowhere.)
    few = n |> div(4) |> min(64) |> max(1)
    batch = opts |> Keyword.get(:batch, 1024) |> min(max(div(n, 50), few))
    epoch = max(div(n, batch), 1)

    how = fn decay ->
      {Keyword.get(opts, :rate, 0.001) * 1.0, decay * 1.0, batch,
       epoch |> div(4) |> max(5) |> min(300), Keyword.get(opts, :patience, 10), 1,
       epoch * Keyword.get(opts, :epochs, 40), seed}
    end

    dear = Net.floats(Keyword.get(opts, :decay_inputs) || [])
    args = [rows, y, held, held_y, half, {k, Net.units(start)}, Net.clip(start), numbers(start)]
    decays = opts |> Keyword.get(:decay, 1.0) |> List.wrap()

    if objects? and Native.native?() do
      held_blobs = held_blobs || List.duplicate(<<>>, div(byte_size(held_y), 4))

      decays
      |> Enum.map(
        &ObjectNet.fit(start, {rows, y, blobs}, {held, held_y, held_blobs}, half, dear, how.(&1))
      )
      |> Enum.filter(& &1)
      |> Enum.min_by(&elem(&1, 1), fn -> {start, nil} end)
      |> elem(0)
      |> Net.rounded()
    else
      plain(start, {args, dear, decays, how}, {rows, y}, {held, held_y}, half)
    end
  end

  defp plain(start, {args, dear, decays, how}, {rows, y}, {held, held_y}, half) do
    decays
    |> Enum.map(&apply(Native, :fit, args ++ [dear, how.(&1)]))
    |> Enum.filter(&is_tuple/1)
    |> Enum.min_by(&elem(&1, 5), fn -> nil end)
    |> case do
      {w1, b1, w2, b2, _, _, _, _} ->
        <<b2::float-32-native>> = b2
        Net.rounded(%{start | w1: w1, b1: b1, w2: w2, b2: b2})

      # What it learned from can't be learned from: as it was.
      nil ->
        if Native.native?(),
          do: start,
          else:
            Net.rounded(nx_fit(start, {rows, y}, {held, held_y}, half, dear, how.(hd(decays))))
    end
  end

  defp numbers(net), do: {net.mean, net.sd, net.w1, net.b1, net.w2, Net.floats([net.b2])}

  # What the fit goes on from: `start:`, or random weights and the rows' own means and spreads.
  defp begun(rows, half, k, opts) do
    shares = Keyword.get(opts, :shares)
    moments = fn -> Native.moments(rows, half, k) end

    case Keyword.get(opts, :start) do
      nil ->
        {mean, sd} = moments.()
        hidden = Keyword.get(opts, :hidden, 16)
        rng = :rand.seed_s(:exsss, {Keyword.get(opts, :seed, 1), 3, 5})
        {w1, rng} = normals(k * hidden, :math.sqrt(2 / k), rng)
        {w2, _} = normals(hidden, :math.sqrt(1 / hidden) / 2, rng)

        # What was the same in every row has a spread of rounding only: divided by that, the first row that differs
        # would drown everything else.
        unread = MapSet.new(Keyword.get(opts, :unread, []))

        sd =
          for {s, i} <- Enum.with_index(Net.list(sd)) do
            cond do
              MapSet.member?(unread, i) -> @unread
              s > @least_sd -> s
              true -> 1.0
            end
          end

        %{
          kind: :mlp,
          mean: mean,
          sd: sd |> floor_shares(shares) |> Net.floats(),
          clip: Keyword.get(opts, :clip, 10.0),
          w1: w1,
          b1: Net.floats(List.duplicate(0.0, hidden)),
          w2: w2,
          b2: 0.0
        }

      start ->
        # What it reads is said by the network itself, so that it can be told from what later ones read.
        start
        |> Net.pack()
        |> Map.take([:names, :mean, :sd, :clip, :w1, :b1, :w2, :b2, :objects])
        |> Map.put(:kind, :mlp)
        |> Doppelgang.Widen.settle(moments.(), shares)
    end
  end

  @doc "The mean and spread of each column of the tensor `x`, as binaries of floats."
  def moments(%Nx.Tensor{} = x) do
    {rows, half} = rows(x)
    Native.moments(rows, half, Nx.axis_size(x, 1))
  end

  defp rows(%Nx.Tensor{} = x), do: {[x |> Nx.as_type(:f32) |> Nx.to_binary()], 0}
  defp rows({rows, half}) when half in [0, 1], do: {rows, half}

  defp answers(%Nx.Tensor{} = y), do: y |> Nx.as_type(:f32) |> Nx.to_binary()
  defp answers(y) when is_binary(y), do: y

  # A tenth of the rows held back.
  defp apart(rows, y, blobs, n, k, half, seed) do
    width = k * if(half == 1, do: 2, else: 4)
    x = IO.iodata_to_binary(rows)
    {order, _} = shuffle(n, :rand.seed_s(:exsss, {seed, 7, 11}))
    {held, taught} = Enum.split(order, max(div(n, 10), 1))
    taught = if taught == [], do: held, else: taught
    of = fn b, w, ids -> for i <- ids, into: <<>>, do: binary_part(b, i * w, w) end
    all = blobs && List.to_tuple(blobs)
    some = fn ids -> if all, do: for(i <- ids, do: elem(all, i)) end

    {{[of.(x, width, taught)], of.(y, 4, taught), some.(taught)},
     {[of.(x, width, held)], of.(y, 4, held), some.(held)}}
  end

  @doc "What `fit/3` does where there is no library (`Doppelgang.Native.fit/10`), by Nx: the best of its epochs."
  def nx_fit(
        start,
        {rows, y},
        {held, held_y},
        half,
        dear,
        {rate, decay, batch, _, wait, _, steps, seed}
      ) do
    k = Net.width(start)
    n = div(byte_size(y), 4)
    {mean, sd} = {tensor(start.mean, {k}), tensor(start.sd, {k})}

    scaled = fn rows ->
      type = if half == 1, do: :f16, else: :f32
      x = rows |> IO.iodata_to_binary() |> Nx.from_binary(type) |> Nx.reshape({:auto, k})
      z = x |> Nx.as_type(:f32) |> Nx.subtract(mean) |> Nx.divide(sd)
      if Net.clip(start) > 0, do: Nx.clip(z, -Net.clip(start), Net.clip(start)), else: z
    end

    {z, zh} = {scaled.(rows), scaled.(held)}
    {y, yh} = {Nx.from_binary(y, :f32), Nx.from_binary(held_y, :f32)}
    weigh = if dear == <<>>, do: Nx.broadcast(1.0, {k, 1}), else: tensor(dear, {k, 1})
    params = params(start)
    zeros = map(params, &Nx.multiply(&1, 0.0))

    first =
      {params, zeros, zeros, 0, :rand.seed_s(:exsss, {seed, 3, 7}),
       {params, held_loss(params, zh, yh)}, 0}

    {_, _, _, _, _, {{w1, b1, w2, b2}, _}, _} =
      Enum.reduce_while(1..max(div(steps, max(div(n, batch), 1)), 1), first, fn _,
                                                                                {p, m, v, t, rng,
                                                                                 best, waited} ->
        {order, rng} = shuffle(n, rng)

        {p, m, v, t} =
          for ids <- Enum.chunk_every(order, batch), reduce: {p, m, v, t} do
            {p, m, v, t} ->
              ids = Nx.tensor(ids)
              opts = [rate: rate, decay: decay]
              {p, m, v} = step(p, m, v, Nx.take(z, ids), Nx.take(y, ids), t + 1, weigh, opts)
              {p, m, v, t + 1}
          end

        now = held_loss(p, zh, yh)
        {best, waited} = if now < elem(best, 1), do: {{p, now}, 0}, else: {best, waited + 1}
        {if(4 * waited > 2 * wait, do: :halt, else: :cont), {p, m, v, t, rng, best, waited}}
      end)

    f32 = &(&1 |> Nx.as_type(:f32) |> Nx.to_binary())
    %{start | w1: f32.(Nx.transpose(w1)), b1: f32.(b1), w2: f32.(w2), b2: Nx.to_number(b2)}
  end

  defp tensor(b, shape), do: b |> Nx.from_binary(:f32) |> Nx.reshape(shape)

  defp params(net) do
    {k, h} = {Net.width(net), Net.units(net)}

    {net.w1 |> tensor({h, k}) |> Nx.transpose(), tensor(net.b1, {h}), tensor(net.w2, {h}),
     Nx.tensor(net.b2, type: :f32)}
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
    for {s, i} <- Enum.with_index(sd), do: if(i < from, do: s, else: max(s, @least_share_sd))
  end

  @doc "The chance of winning for each row of `x` (a tensor of features), `objects` as for `Doppelgang.Net.score/4`."
  def predict_all(model, x, objects \\ nil) do
    {rows, half} = rows(x)
    model |> Net.score(rows, half, objects) |> Nx.from_binary(:f32) |> Nx.sigmoid()
  end

  @doc "The chance of winning from one position's features (a list) and, for a network that reads them, its objects."
  def predict(model, features, objects),
    do:
      if(ObjectNet.on?(model),
        do: model |> ObjectNet.says(features, objects || []) |> sigmoid(),
        else: predict(model, features)
      )

  def predict(%{w1: w1} = model, features) when is_binary(w1),
    do: model |> Net.says(features) |> sigmoid()

  # A network whose numbers are lists.
  def predict(model, features) do
    z = scaled(features, model.mean, model.sd)
    sigmoid(units(model.w1, model.b1, model.w2, z, model.b2))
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

  defp normals(n, sd, rng) do
    {numbers, rng} =
      Enum.map_reduce(1..n, rng, fn _, rng ->
        {x, rng} = :rand.normal_s(rng)
        {<<x * sd::float-32-native>>, rng}
      end)

    {IO.iodata_to_binary(numbers), rng}
  end

  defp shuffle(n, rng) do
    {keyed, rng} =
      Enum.map_reduce(0..(n - 1)//1, rng, fn i, rng ->
        {r, rng} = :rand.uniform_s(rng)
        {{r, i}, rng}
      end)

    {keyed |> Enum.sort() |> Enum.map(&elem(&1, 1)), rng}
  end

  defp map({a, b, c, d}, f), do: {f.(a), f.(b), f.(c), f.(d)}

  defp held_loss(params, z, y), do: Nx.to_number(loss(params, z, y))

  defn logits({w1, b1, w2, b2}, z) do
    hidden = Nx.max(Nx.dot(z, w1) + b1, 0)
    Nx.dot(hidden, w2) + b2
  end

  # Cross-entropy on the logits (computed stably).
  defn loss(params, z, y) do
    l = logits(params, z)
    Nx.mean(Nx.max(l, 0) - l * y + Nx.log1p(Nx.exp(-Nx.abs(l))))
  end

  # The weights of each input shrink `weigh` times as fast.
  defn step(params, m, v, z, y, t, weigh, opts \\ []) do
    opts = keyword!(opts, rate: 0.001, decay: 1.0)
    {g1, g2, g3, g4} = grad(params, &loss(&1, z, y))
    {p1, p2, p3, p4} = params
    {m1, m2, m3, m4} = m
    {v1, v2, v3, v4} = v
    {p1, m1, v1} = adam(p1, g1, m1, v1, t, opts[:rate])
    {p2, m2, v2} = adam(p2, g2, m2, v2, t, opts[:rate])
    {p3, m3, v3} = adam(p3, g3, m3, v3, t, opts[:rate])
    {p4, m4, v4} = adam(p4, g4, m4, v4, t, opts[:rate])
    by = opts[:rate] * opts[:decay]

    {{p1 * Nx.max(1 - by * weigh, 0.0), p2, p3 * (1 - by), p4}, {m1, m2, m3, m4},
     {v1, v2, v3, v4}}
  end

  defn adam(p, g, m, v, t, rate) do
    m = 0.9 * m + 0.1 * g
    v = 0.999 * v + 0.001 * g * g
    m_hat = m / (1 - Nx.pow(0.9, t))
    v_hat = v / (1 - Nx.pow(0.999, t))
    {p - rate * m_hat / (Nx.sqrt(v_hat) + 1.0e-8), m, v}
  end
end
