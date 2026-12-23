defmodule Doppelgang.Entity.Belief do
  @moduledoc """
  What the opponent may be holding, guessed from public information only.

  The belief is a vector of `Doppelgang.Entity.Encode.static_size/0` numbers in 0..1: for each
  card feature (removal-like mechanics, instant, flash, counters, colours, mana value, size,
  keywords ...) the share of the opponent's hand that has it. It is read as "each card in
  their hand looks like this": `Doppelgang.Entity.Encode.add_hidden/2` gives the entity
  network one row per hidden card carrying it, so its policy and value can learn to play
  around likely removal or tricks.

  Inputs are what a player could know: the rows of the public view (the opponent's
  permanents, graveyard and exile show their colours and what they cast), the global row, the
  opponent's habits (`Doppelgang.Entity.Memory`: mana left up, spells cast, passes) and a
  prior: the mean features of the format's card pool (`pool/1`) without the cards already
  seen (`prior/3`). The network predicts a correction to the prior's logits, so it starts at
  the prior and can only improve on it by what it learns from games. The true hand is a
  training label (`target/2`), never an input.

  `sample_hand/5` turns a belief into a guess of the actual cards, for look-ahead.
  """

  alias Doppelgang.{Card, Companion, Object}
  alias Doppelgang.Entity.{Encode, Memory, Net}

  @h 64
  @mid 128

  @doc "Fresh belief-network parameters."
  def init(seed \\ 1) do
    rng = :rand.seed_s(:exsss, {seed, 29, 31})
    f = Encode.entity_size()
    g = Encode.global_size()
    s = Encode.static_size()

    shapes = [
      bw1: {f, @h, :relu},
      bw2: {@h, @h, :relu},
      bw3: {2 * @h + g + Memory.size() + s, @mid, :relu},
      bw4: {@mid, s, 0.01}
    ]

    {params, _} =
      Enum.reduce(shapes, {%{}, rng}, fn {k, {r, c, sc}}, {acc, rng} ->
        scale = if is_float(sc), do: sc, else: :math.sqrt(2.0 / (r + c))

        {list, rng} =
          Enum.map_reduce(1..(r * c), rng, fn _, rng ->
            {x, rng} = :rand.normal_s(rng)
            {x * scale, rng}
          end)

        bin = for x <- list, into: <<>>, do: <<x::float-32-native>>

        {Map.put(
           acc,
           k,
           Nx.from_binary(bin, :f32, backend: Nx.BinaryBackend) |> Nx.reshape({r, c})
         ), rng}
      end)

    z = fn n -> Nx.broadcast(0.0, {n}) |> Nx.backend_copy(Nx.BinaryBackend) end
    Map.merge(params, %{bb1: z.(@h), bb2: z.(@h), bb3: z.(@mid), bb4: z.(s)})
  end

  @doc false
  def forward(p, ents, mask, glob, hist, prior) do
    h =
      ents
      |> Nx.dot(p.bw1)
      |> Nx.add(p.bb1)
      |> Nx.max(0.0)
      |> Nx.dot(p.bw2)
      |> Nx.add(p.bb2)
      |> Nx.max(0.0)

    m = Nx.new_axis(mask, -1)

    mean =
      h |> Nx.multiply(m) |> Nx.sum(axes: [1]) |> Nx.divide(Nx.max(Nx.sum(m, axes: [1]), 1.0))

    max = h |> Nx.add(Nx.multiply(Nx.subtract(m, 1.0), 1.0e9)) |> Nx.reduce_max(axes: [1])
    x = Nx.concatenate([mean, max, glob, hist, prior], axis: 1)
    delta = x |> Nx.dot(p.bw3) |> Nx.add(p.bb3) |> Nx.max(0.0) |> Nx.dot(p.bw4) |> Nx.add(p.bb4)
    clipped = Nx.clip(prior, 0.01, 0.99)
    logit = Nx.log(Nx.divide(clipped, Nx.subtract(1.0, clipped)))
    Nx.add(logit, delta)
  end

  defp tensors(positions) do
    t = Net.batch(positions)
    b = length(positions)
    s = Encode.static_size()
    bin = &Nx.from_binary(&1, :f32, backend: Nx.BinaryBackend)
    hist = for p <- positions, into: <<>>, do: pack(p.hist)
    prior = for p <- positions, into: <<>>, do: pack(p.prior)

    t
    |> Map.take([:ents, :mask, :glob])
    |> Map.merge(%{
      hist: bin.(hist) |> Nx.reshape({b, Memory.size()}),
      prior: bin.(prior) |> Nx.reshape({b, s})
    })
  end

  defp pack(list), do: for(x <- list, into: <<>>, do: <<x * 1.0::float-32-native>>)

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
  The belief (a list of `Encode.static_size/0` probabilities) for each position, which
  carries `hist` (`Memory.vector/2`) and `prior` (`prior/3`) besides the encoding.
  """
  def predict(params, positions) when positions != [] do
    real = length(positions)
    t = tensors(positions ++ List.duplicate(List.last(positions), Net.pow2(real) - real))

    jitted(:predict, fn p, t ->
      Nx.sigmoid(forward(p, t.ents, t.mask, t.glob, t.hist, t.prior))
    end).(params, t)
    |> Nx.to_list()
    |> Enum.take(real)
  end

  @doc """
  One Adam step on positions with `target` (`target/2`'s numbers, a list) and `weight` (1 when
  the opponent holds cards). Returns `{params, m, v, loss}`.
  """
  def step(params, m, v, positions, step_n, rate \\ 0.001) do
    t = tensors(positions)
    b = length(positions)
    s = Encode.static_size()
    target = for p <- positions, into: <<>>, do: pack(p.target)
    w = for p <- positions, into: <<>>, do: pack([p.weight])

    t =
      Map.merge(t, %{
        target: Nx.from_binary(target, :f32, backend: Nx.BinaryBackend) |> Nx.reshape({b, s}),
        w: Nx.from_binary(w, :f32, backend: Nx.BinaryBackend) |> Nx.reshape({b})
      })

    {np, nm, nv, loss} =
      jitted(:step, fn params, m, v, t, n, lr ->
        {loss, grads} =
          Nx.Defn.value_and_grad(params, fn p ->
            z = forward(p, t.ents, t.mask, t.glob, t.hist, t.prior)
            bce = bce(z, t.target) |> Nx.mean(axes: [1])
            Nx.divide(Nx.sum(Nx.multiply(bce, t.w)), Nx.max(Nx.sum(t.w), 1.0))
          end)

        {np, nm, nv} = Doppelgang.Entity.Adam.update(params, grads, m, v, n, lr)
        {np, nm, nv, loss}
      end).(params, m, v, t, Nx.tensor(step_n * 1.0), Nx.tensor(rate))

    {np, nm, nv, Nx.to_number(loss)}
  end

  defp bce(z, t) do
    Nx.subtract(Nx.max(z, 0.0), Nx.multiply(z, t))
    |> Nx.add(Nx.log(Nx.add(1.0, Nx.exp(Nx.negate(Nx.abs(z))))))
  end

  @doc """
  Mean log loss per feature of `beliefs` (probabilities) against `targets` (both lists of
  lists), over rows with a weight of 1.
  """
  def log_loss(beliefs, targets, weights) do
    rows =
      for {b, t, w} <- Enum.zip([beliefs, targets, weights]), w > 0 do
        Enum.zip_with(b, t, fn p, y ->
          p = min(max(p, 1.0e-4), 1 - 1.0e-4)
          -(y * :math.log(p) + (1 - y) * :math.log(1 - p))
        end)
        |> then(&(Enum.sum(&1) / length(&1)))
      end

    if rows == [], do: 0.0, else: Enum.sum(rows) / length(rows)
  end

  ## Labels, prior, pool

  @doc """
  The label for a position: the mean static features of the cards in `hand` (objects, the
  opponent's real hand, known only to the game's own code) as `{numbers, weight}`.
  """
  def target(hand) do
    s = Encode.static_size()

    case hand do
      [] ->
        {List.duplicate(0.0, s), 0.0}

      _ ->
        sums =
          Enum.reduce(hand, List.duplicate(0.0, s), fn o, acc ->
            Enum.zip_with(acc, Encode.static(o.card), &(&1 + &2))
          end)

        {Enum.map(sums, &min(max(&1 / length(hand), 0.0), 1.0)), 1.0}
    end
  end

  @doc "The format's card pool from decklists (lists of names): `%{names: %{name => count}}`."
  def pool(decks) do
    %{names: decks |> Enum.flat_map(&Companion.starting/1) |> Enum.frequencies()}
  end

  @doc "The names of the opponent's cards that `view` has shown (permanents, graveyard, exile, stack)."
  def seen(view, opp) do
    mine =
      view.battlefield ++
        view.players[opp].graveyard ++ view.players[opp].exile ++ view.stack

    for %Object{owner: ^opp} = o <- mine, name <- Object.card_names(o), do: name
  end

  @doc """
  The prior: the mean features of the pool's cards (each as often as it appears) without the
  names in `seen`.
  """
  def prior(%{names: names}, seen, _opp \\ nil) do
    left = Enum.reduce(seen, names, fn n, acc -> Map.update(acc, n, 0, &max(&1 - 1, 0)) end)
    s = Encode.static_size()

    {sum, count} =
      Enum.reduce(left, {List.duplicate(0.0, s), 0}, fn {name, k}, {sum, count} ->
        if k > 0 and Card.card?(name),
          do: {Enum.zip_with(sum, Encode.static(Card.get(name)), &(&1 + k * &2)), count + k},
          else: {sum, count}
      end)

    if count == 0,
      do: List.duplicate(0.2, s),
      else: Enum.map(sum, &min(max(&1 / count, 0.0), 1.0))
  end

  @doc """
  A guess of the opponent's hand: `size` cards from `candidates` (the names of their deck not
  yet seen) drawn without replacement, each weighted by how well its features match the
  `belief` against the candidates' own mean (the prior), tempered so one feature cannot decide.
  """
  def sample_hand(belief, candidates, size, rng, temper \\ 6.0) do
    cands = Enum.filter(candidates, &Card.card?/1)
    feats = Enum.map(cands, &Encode.static(Card.get(&1)))
    n = max(length(cands), 1)

    mean =
      feats
      |> Enum.reduce(&Enum.zip_with(&1, &2, fn a, b -> a + b end))
      |> then(fn l -> Enum.map(l || [], &min(max(&1 / n, 0.02), 0.98)) end)

    {keyed, rng} =
      Enum.map_reduce(Enum.zip(cands, feats), rng, fn {name, x}, rng ->
        {u, rng} = :rand.uniform_s(rng)
        gumbel = -:math.log(-:math.log(max(u, 1.0e-12)))

        logw =
          for {{xf, bf}, pf} <- Enum.zip(Enum.zip(x, belief), mean), reduce: 0.0 do
            acc ->
              b = min(max(bf, 0.02), 0.98)
              xf = min(max(xf, 0.0), 1.0)
              acc + xf * :math.log(b / pf) + (1 - xf) * :math.log((1 - b) / (1 - pf))
          end

        {{logw / temper + gumbel, name}, rng}
      end)

    {keyed |> Enum.sort_by(&elem(&1, 0), :desc) |> Enum.take(size) |> Enum.map(&elem(&1, 1)), rng}
  end
end
