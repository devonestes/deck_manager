defmodule Doppelgang.Entity.Net do
  @moduledoc """
  The entity network: it derives its own features from the rows `Doppelgang.Entity.Encode`
  makes (every visible object, a global row, and one row per card the opponent may hold
  from `Doppelgang.Entity.Belief`), and plays by scoring each legal option.

    * Encoder: each row goes through a two-layer embedding; the global row and the rows go
      through two transformer layers (4 heads, width 64, padding masked); the global row's
      output is the state.
    * Value head: the state's chance of winning (a logit).
    * Policy head: each option is scored from its type (a learned embedding of the hashed
      kind), the output rows of the entities it names, the state and its few numbers,
      the last of which is whether the rules agent would choose it, which also adds
      directly to the score (starting at a weight of 1, so a fresh network follows the
      rules until training says otherwise). A softmax over the legal options is the policy.

  Parameters are a flat map of 32-bit tensors on the binary backend (serialisable); the
  network has no environment in it, so one can be trained anywhere and carried to another.
  `batch/1` pads positions to a few fixed sizes so the compiled programs are reused.
  """

  alias Doppelgang.Entity.Encode

  @d 64
  @heads 4
  @temb 32
  @hid 96
  @row_buckets [24, 48, 104]
  @opt_buckets [8, 32, 96]
  @type_vocab 1024

  defstruct [:params, :belief, :pool, :id, :server]

  @doc "Row and option bucket sizes positions are padded to."
  def buckets, do: {@row_buckets, @opt_buckets}

  ## Parameters

  @doc "Fresh parameters (a map name => tensor)."
  def init(seed \\ 1) do
    rng = :rand.seed_s(:exsss, {seed, 17, 23})
    f = Encode.entity_size()
    g = Encode.global_size()
    e = Encode.extras()

    shapes =
      [
        ew1: {f, @d},
        ew2: {@d, @d},
        gw: {g, @d},
        vw1: {@d, 32},
        vw2: {32, 1},
        temb: {@type_vocab, @temb},
        pw1: {@temb + 4 * @d + e, @hid},
        pw2: {@hid, 1}
      ] ++
        for l <- 0..1, {k, s} <- layer_shapes(), do: {:"l#{l}_#{k}", s}

    {params, _} =
      Enum.reduce(shapes, {%{}, rng}, fn {k, {r, c}}, {acc, rng} ->
        scale = if k == :temb, do: 0.1, else: :math.sqrt(2.0 / (r + c))
        {t, rng} = normal(r * c, scale, rng)

        {Map.put(
           acc,
           k,
           Nx.from_binary(t, :f32, backend: Nx.BinaryBackend) |> Nx.reshape({r, c})
         ), rng}
      end)

    zeros = fn n -> Nx.broadcast(0.0, {n}) |> Nx.backend_copy(Nx.BinaryBackend) end
    ones = fn n -> Nx.broadcast(1.0, {n}) |> Nx.backend_copy(Nx.BinaryBackend) end

    params
    |> Map.merge(%{
      eb1: zeros.(@d),
      eb2: zeros.(@d),
      gb: zeros.(@d),
      vb1: zeros.(32),
      vb2: zeros.(1),
      pb1: zeros.(@hid),
      pb2: zeros.(1),
      hint_w: Nx.tensor(1.0, type: :f32, backend: Nx.BinaryBackend)
    })
    |> Map.merge(
      Map.new(
        for(
          l <- 0..1,
          {k, v} <- [
            {:b1, zeros},
            {:b2, zeros},
            {:g1, ones},
            {:g2, ones},
            {:c1, zeros},
            {:c2, zeros},
            {:f1, zeros},
            {:f2, zeros}
          ],
          do: {:"l#{l}_#{k}", v.(if k in [:f1], do: 2 * @d, else: @d)}
        )
      )
    )
  end

  defp layer_shapes,
    do: [
      wq: {@d, @d},
      wk: {@d, @d},
      wv: {@d, @d},
      wo: {@d, @d},
      w1: {@d, 2 * @d},
      w2: {2 * @d, @d}
    ]

  defp normal(n, scale, rng) do
    {list, rng} =
      Enum.map_reduce(1..n, rng, fn _, rng ->
        {x, rng} = :rand.normal_s(rng)
        {x * scale, rng}
      end)

    {for(x <- list, into: <<>>, do: <<x::float-32-native>>), rng}
  end

  @doc """
  A network struct from parameters, the belief network's parameters (`Doppelgang.Entity.Belief`,
  or nil for none) and the format's card pool for its prior (`Doppelgang.Entity.Belief.pool/1`).
  """
  def new(params, belief \\ nil, pool \\ nil),
    do: %__MODULE__{
      params: params,
      belief: belief,
      pool: pool,
      id: :erlang.phash2({params, belief})
    }

  @doc "The network without a running server, as it is saved."
  def strip(%__MODULE__{} = net), do: %{net | server: nil}

  ## Forward

  @doc false
  def forward(p, ents, mask, glob, types, refs, extras, amask) do
    {b, _, _} = Nx.shape(ents)
    {_, a} = Nx.shape(types)

    h = ents |> Nx.dot(p.ew1) |> Nx.add(p.eb1) |> Nx.max(0.0) |> Nx.dot(p.ew2) |> Nx.add(p.eb2)
    g = glob |> Nx.dot(p.gw) |> Nx.add(p.gb) |> Nx.new_axis(1)
    seq = Nx.concatenate([g, h], axis: 1)
    m = Nx.concatenate([Nx.broadcast(1.0, {b, 1}), mask], axis: 1)

    seq = seq |> layer(m, p, 0) |> layer(m, p, 1)
    state = Nx.squeeze(Nx.slice_along_axis(seq, 0, 1, axis: 1), axes: [1])

    value =
      state
      |> Nx.dot(p.vw1)
      |> Nx.add(p.vb1)
      |> Nx.max(0.0)
      |> Nx.dot(p.vw2)
      |> Nx.add(p.vb2)
      |> Nx.reshape({b})

    idx = refs |> Nx.reshape({b, a * 3}) |> Nx.new_axis(-1) |> Nx.broadcast({b, a * 3, @d})
    gathered = Nx.take_along_axis(seq, idx, axis: 1) |> Nx.reshape({b, a, 3, @d})
    present = refs |> Nx.greater(0) |> Nx.as_type(:f32) |> Nx.new_axis(-1)
    refs_emb = gathered |> Nx.multiply(present) |> Nx.reshape({b, a, 3 * @d})
    temb = Nx.take(p.temb, types)
    sb = state |> Nx.new_axis(1) |> Nx.broadcast({b, a, @d})
    x = Nx.concatenate([temb, refs_emb, sb, extras], axis: 2)

    score =
      x
      |> Nx.dot(p.pw1)
      |> Nx.add(p.pb1)
      |> Nx.max(0.0)
      |> Nx.dot(p.pw2)
      |> Nx.add(p.pb2)
      |> Nx.reshape({b, a})

    hint = Nx.slice_along_axis(extras, 0, 1, axis: 2) |> Nx.reshape({b, a})

    logits =
      score
      |> Nx.add(Nx.multiply(hint, p.hint_w))
      |> Nx.add(Nx.multiply(Nx.subtract(1.0, amask), -1.0e9))

    {value, logits}
  end

  defp layer(x, m, p, l) do
    k = fn name -> Map.fetch!(p, :"l#{l}_#{name}") end
    {b, t, _} = Nx.shape(x)
    dh = div(@d, @heads)
    xn = norm(x, k.(:g1), k.(:b1))

    split = fn w ->
      xn |> Nx.dot(w) |> Nx.reshape({b, t, @heads, dh}) |> Nx.transpose(axes: [0, 2, 1, 3])
    end

    {q, kk, v} = {split.(k.(:wq)), split.(k.(:wk)), split.(k.(:wv))}
    scores = Nx.dot(q, [3], [0, 1], kk, [3], [0, 1]) |> Nx.divide(:math.sqrt(dh))
    bias = m |> Nx.subtract(1.0) |> Nx.multiply(1.0e9) |> Nx.reshape({b, 1, 1, t})
    attn = softmax(Nx.add(scores, bias))

    ctx =
      Nx.dot(attn, [3], [0, 1], v, [2], [0, 1])
      |> Nx.transpose(axes: [0, 2, 1, 3])
      |> Nx.reshape({b, t, @d})

    x = Nx.add(x, Nx.dot(ctx, k.(:wo)))
    xn = norm(x, k.(:g2), k.(:b2))

    ff =
      xn
      |> Nx.dot(k.(:w1))
      |> Nx.add(k.(:f1))
      |> Nx.max(0.0)
      |> Nx.dot(k.(:w2))
      |> Nx.add(k.(:f2))

    Nx.add(x, ff)
  end

  defp norm(x, gamma, beta) do
    mean = Nx.mean(x, axes: [-1], keep_axes: true)
    c = Nx.subtract(x, mean)
    var = Nx.mean(Nx.multiply(c, c), axes: [-1], keep_axes: true)
    c |> Nx.multiply(Nx.rsqrt(Nx.add(var, 1.0e-5))) |> Nx.multiply(gamma) |> Nx.add(beta)
  end

  @doc false
  def softmax(z) do
    e = z |> Nx.subtract(Nx.reduce_max(z, axes: [-1], keep_axes: true)) |> Nx.exp()
    Nx.divide(e, Nx.sum(e, axes: [-1], keep_axes: true))
  end

  ## Batches

  @doc """
  Pads `positions` (from `Doppelgang.Entity.Encode.position/3`, possibly with belief rows
  appended) to one bucket size and gives the tensors `forward/8` takes, as a map. Raises if a
  position is bigger than the largest bucket (`fits?/1`).
  """
  def batch(positions) do
    n = bucket(@row_buckets, Enum.max(Enum.map(positions, & &1.n)))
    a = bucket(@opt_buckets, Enum.max(Enum.map(positions, & &1.a)))
    f = Encode.entity_size()
    e = Encode.extras()
    bin = &Nx.from_binary(&1, &2, backend: Nx.BinaryBackend)

    ents = for p <- positions, into: <<>>, do: p.entities <> zeros((n - p.n) * f * 4)

    mask =
      for p <- positions,
          into: <<>>,
          do: row(List.duplicate(1.0, p.n) ++ List.duplicate(0.0, n - p.n))

    glob = for p <- positions, into: <<>>, do: p.global
    types = for p <- positions, into: <<>>, do: ints(p.types ++ List.duplicate(0, a - p.a))

    refs =
      for p <- positions,
          into: <<>>,
          do: ints(List.flatten(p.refs) ++ List.duplicate(0, (a - p.a) * 3))

    extras = for p <- positions, into: <<>>, do: p.extras <> zeros((a - p.a) * e * 4)

    amask =
      for p <- positions,
          into: <<>>,
          do: row(List.duplicate(1.0, p.a) ++ List.duplicate(0.0, a - p.a))

    b = length(positions)

    %{
      ents: bin.(ents, :f32) |> Nx.reshape({b, n, f}),
      mask: bin.(mask, :f32) |> Nx.reshape({b, n}),
      glob: bin.(glob, :f32) |> Nx.reshape({b, Encode.global_size()}),
      types: bin.(types, :s32) |> Nx.reshape({b, a}) |> Nx.as_type(:s64),
      refs: bin.(refs, :s32) |> Nx.reshape({b, a, 3}) |> Nx.as_type(:s64),
      extras: bin.(extras, :f32) |> Nx.reshape({b, a, e}),
      amask: bin.(amask, :f32) |> Nx.reshape({b, a})
    }
  end

  @doc "Whether a position is within the largest buckets."
  def fits?(%{n: n, a: a}), do: n <= List.last(@row_buckets) and a <= List.last(@opt_buckets)

  defp bucket(buckets, x), do: Enum.find(buckets, List.last(buckets), &(&1 >= x))
  defp zeros(bytes), do: :binary.copy(<<0>>, max(bytes, 0))
  defp row(list), do: for(x <- list, into: <<>>, do: <<x::float-32-native>>)
  defp ints(list), do: for(x <- list, into: <<>>, do: <<x::signed-32-native>>)

  ## Prediction

  defp jitted(name, fun) do
    key = {__MODULE__, name}

    case :persistent_term.get(key, nil) do
      nil ->
        j = Nx.Defn.jit(fun, compiler: EXLA)
        :persistent_term.put(key, j)
        j

      j ->
        j
    end
  end

  @doc """
  `[{win_probability, [option_probability]}]` for each position (options in the position's order).
  """
  def predict(%__MODULE__{} = net, positions) when positions != [] do
    params = device(:policy, net)
    real = length(positions)
    # Whole powers of two, so a few compiled programs serve every batch size.
    padded = positions ++ List.duplicate(List.last(positions), pow2(real) - real)
    t = batch(padded)

    {value, logits} =
      jitted(:predict, fn p, t ->
        {v, l} = forward(p, t.ents, t.mask, t.glob, t.types, t.refs, t.extras, t.amask)
        {Nx.sigmoid(v), softmax(l)}
      end).(params, t)

    values = Nx.to_flat_list(value)
    probs = Nx.to_list(logits)

    for {{v, row}, pos} <- Enum.zip(Enum.zip(values, probs), padded) |> Enum.take(real) do
      {v, Enum.take(row, pos.a)}
    end
  end

  @doc """
  The parameters of the network (`:policy`) or its belief (`:belief`) on the compute device,
  kept for the life of the VM per network so a call does not copy them (`release/1` forgets).
  """
  def device(kind, %__MODULE__{} = net) do
    key = {__MODULE__, :device, kind, net.id}

    case :persistent_term.get(key, nil) do
      nil ->
        params = if kind == :policy, do: net.params, else: net.belief
        on = to_device(params)
        :persistent_term.put(key, on)
        on

      on ->
        on
    end
  end

  @doc "Parameters moved to the compute device."
  def to_device(params),
    do: Map.new(params, fn {k, x} -> {k, Nx.backend_transfer(x, EXLA.Backend)} end)

  @doc "Forgets the device copies of `net`."
  def release(%__MODULE__{id: id}) do
    :persistent_term.erase({__MODULE__, :device, :policy, id})
    :persistent_term.erase({__MODULE__, :device, :belief, id})
    :ok
  end

  @doc false
  def pow2(n), do: Stream.iterate(1, &(&1 * 2)) |> Enum.find(&(&1 >= n))

  ## Training

  @doc """
  One Adam step on a batch: `t` from `batch/1` plus `pi` (rows × options target
  distributions), `wp` (rows: 1 where a policy target exists), `v` (rows: outcome 0..1) and
  `wv` (rows: value weight). Returns `{params, m, v, losses}`; `m`/`v` start as zero maps.
  """
  def step(params, m, v, t, step_n, opts \\ []) do
    lr = Keyword.get(opts, :rate, 0.001)
    cv = Keyword.get(opts, :value_weight, 0.5)
    decay = Keyword.get(opts, :decay, 0.01)

    out =
      jitted(:step, fn params, m, v, t, step_n, lr, cv, decay ->
        {loss, grads} =
          Nx.Defn.value_and_grad(params, fn p ->
            {vl, logits} = forward(p, t.ents, t.mask, t.glob, t.types, t.refs, t.extras, t.amask)

            logp =
              Nx.subtract(
                logits,
                Nx.log(
                  Nx.sum(
                    Nx.exp(
                      Nx.subtract(logits, Nx.reduce_max(logits, axes: [-1], keep_axes: true))
                    ),
                    axes: [-1],
                    keep_axes: true
                  )
                )
              )
              |> Nx.subtract(Nx.reduce_max(logits, axes: [-1], keep_axes: true))

            ce = t.pi |> Nx.multiply(logp) |> Nx.sum(axes: [1]) |> Nx.negate()
            lp = Nx.divide(Nx.sum(Nx.multiply(ce, t.wp)), Nx.max(Nx.sum(t.wp), 1.0))

            bce =
              Nx.add(
                Nx.max(vl, 0.0) |> Nx.subtract(Nx.multiply(vl, t.v)),
                Nx.log(Nx.add(1.0, Nx.exp(Nx.negate(Nx.abs(vl)))))
              )

            lv = Nx.divide(Nx.sum(Nx.multiply(bce, t.wv)), Nx.max(Nx.sum(t.wv), 1.0))
            Nx.add(lp, Nx.multiply(cv, lv))
          end)

        {np, nm, nv} = Doppelgang.Entity.Adam.update(params, grads, m, v, step_n, lr, decay)
        {np, nm, nv, loss}
      end).(
        params,
        m,
        v,
        t,
        Nx.tensor(step_n * 1.0),
        Nx.tensor(lr),
        Nx.tensor(cv),
        Nx.tensor(decay)
      )

    {np, nm, nv, loss} = out
    {np, nm, nv, %{loss: Nx.to_number(loss)}}
  end

  @doc "Zero Adam moments for `params`."
  def zeros_like(params), do: Map.new(params, fn {k, x} -> {k, Nx.multiply(x, 0.0)} end)

  @doc "Parameters on the binary backend, ready to save."
  def to_binary(params),
    do: Map.new(params, fn {k, x} -> {k, Nx.backend_copy(x, Nx.BinaryBackend)} end)
end
