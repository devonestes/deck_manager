defmodule Doppelgang.SynergyModel do
  @moduledoc """
  How much cards are worth together, learned from drafted decks' games: what
  `Doppelgang.CardModel` can't see, since it values each card alone.

  Each card gets a vector (an embedding, `k` numbers): the sum of its terms'
  vectors, where a card's terms (`terms/1`) are read from its parsed rules
  (what it does, what it costs, what it triggers on, its keywords, types and
  subtypes), plus a projection of its attributes (`CardModel.features/1`). Two
  cards' synergy is their vectors' dot product, and a deck's is the sum over
  each pair of its cards (a factorization machine): a deck's strength is its
  cards' values (the environment's `CardModel`, fixed) plus its synergy. Terms
  are shared between cards, so a card can be learned from others that do or
  care about the same things, in any environment.

  A card's synergy with a pool, `bonus/3`, is what the card would add to a deck
  of those cards: its dot product with their sum.
  """

  import Nx.Defn

  alias Doppelgang.{Card, CardModel}

  # Fields of a card that aren't rules.
  @skip [:name, :text, :image, :mana_cost, :power, :toughness, :original, :extra_land_plays]

  ## Terms

  @doc """
  A card's terms: every rule it has, as words. A field it has (`"triggers"`),
  each tuple's head with and without what holds it (`"enters"`,
  `"when:enters"`), each atom with what holds it (`"enters/self"`,
  `"subtypes/vampire"`), each key of a map it has. No card names: two
  cards that do the same thing share terms.
  """
  def terms(%Card{} = card) do
    card
    |> Map.from_struct()
    |> Enum.reject(fn {field, v} -> field in @skip or empty?(v) end)
    |> Enum.flat_map(fn {field, v} -> [to_string(field) | walk(v, field)] end)
    |> Enum.uniq()
  end

  defp walk(v, _parent) when is_map(v) and not is_struct(v) do
    Enum.flat_map(v, fn {k, v} ->
      if empty?(v) or k == :text, do: [], else: [term(k) | walk(v, k)]
    end)
  end

  defp walk(list, parent) when is_list(list), do: Enum.flat_map(list, &walk(&1, parent))

  defp walk(tuple, parent) when is_tuple(tuple) and tuple_size(tuple) > 0 do
    case Tuple.to_list(tuple) do
      [head | rest] when is_atom(head) and head not in [nil, true, false] ->
        [term(head), "#{term(parent)}:#{term(head)}" | Enum.flat_map(rest, &walk(&1, head))]

      items ->
        Enum.flat_map(items, &walk(&1, parent))
    end
  end

  defp walk(atom, parent) when is_atom(atom) and atom not in [nil, true, false],
    do: ["#{term(parent)}/#{term(atom)}"]

  defp walk(_, _), do: []

  defp term(k) when is_atom(k), do: Atom.to_string(k)
  defp term(k) when is_binary(k), do: k
  defp term(k), do: inspect(k)

  defp empty?(v), do: v in [nil, false, [], %{}, 0, ""]

  ## Embeddings

  @doc "The cards' vectors by `model`: an `{n, k}` tensor."
  def embeddings(model, cards) do
    {m, z} = inputs(model, cards)
    embed(model.params, m, z)
  end

  @doc "`%{name => [float]}`, each card's vector, for drafting and building without Nx."
  def vectors(model, cards) do
    model
    |> embeddings(cards)
    |> Nx.to_list()
    |> then(&Enum.zip(Enum.map(cards, fn c -> c.name end), &1))
    |> Map.new()
  end

  @doc "What `card` would add to a deck holding `pool` (vectors by `vectors/2`), in log-odds."
  def bonus(vectors, card, pool) do
    case vectors[card.name] do
      nil ->
        0.0

      v ->
        sum = Enum.reduce(pool, nil, fn c, acc -> add(acc, vectors[c.name]) end)
        if sum, do: dot(v, sum), else: 0.0
    end
  end

  @doc "The sum of the vectors of `cards` that have one (nil if none)."
  def sum(vectors, cards), do: Enum.reduce(cards, nil, &add(&2, vectors[&1.name]))

  def dot(nil, _), do: 0.0
  def dot(_, nil), do: 0.0
  def dot(a, b), do: a |> Enum.zip_with(b, &(&1 * &2)) |> Enum.sum()

  def add(acc, nil), do: acc
  def add(nil, v), do: v
  def add(acc, v), do: Enum.zip_with(acc, v, &(&1 + &2))

  # The term-incidence matrix (each card's terms, scaled by 1/sqrt(count)) and the
  # standardized attributes.
  defp inputs(model, cards) do
    index = model.vocabulary |> Enum.with_index() |> Map.new()

    m =
      cards
      |> Enum.map(fn card ->
        ids = card |> terms() |> Enum.map(&index[&1]) |> Enum.reject(&is_nil/1)
        w = if ids == [], do: 0.0, else: 1 / :math.sqrt(length(ids))
        row = List.duplicate(0.0, length(model.vocabulary))
        Enum.reduce(ids, row, &List.replace_at(&2, &1, w))
      end)
      |> Nx.tensor(type: :f32)

    x = cards |> Enum.map(&CardModel.features/1) |> Nx.tensor(type: :f32)
    {m, Nx.divide(Nx.subtract(x, model.mean), model.sd)}
  end

  defn(embed({e, p, _play}, m, z), do: Nx.dot(m, e) + Nx.dot(z, p))

  ## Fitting

  @doc """
  Fits a synergy model. `cards` are the cards decks are made of (indexes into
  it), `decks` lists of card indexes, `base` each deck's strength without
  synergy (the sum of its cards' values, a list), `games` `{deck, deck, first
  won?}` with the first deck going first, `held` games choosing the step.

  Options: `k` (8), `steps` (400), `rate` (0.01), `decay` (1.0e-3, on the
  vectors), `min_cards` (a term is used if at least this many cards have it,
  3), `seed`, `log`.
  """
  def fit(cards, decks, base, games, held, opts \\ []) do
    k = Keyword.get(opts, :k, 8)
    steps = Keyword.get(opts, :steps, 400)
    rate = Keyword.get(opts, :rate, 0.01)
    decay = Keyword.get(opts, :decay, 1.0e-3)
    min_cards = Keyword.get(opts, :min_cards, 3)
    log = Keyword.get(opts, :log, fn _ -> :ok end)
    rng = :rand.seed_s(:exsss, Keyword.get(opts, :seed, 1))

    vocabulary =
      cards
      |> Enum.flat_map(&terms/1)
      |> Enum.frequencies()
      |> Enum.filter(fn {_, n} -> n >= min_cards end)
      |> Enum.map(&elem(&1, 0))
      |> Enum.sort()

    x = cards |> Enum.map(&CardModel.features/1) |> Nx.tensor(type: :f32)
    mean = Nx.mean(x, axes: [0])
    sd = x |> Nx.standard_deviation(axes: [0]) |> Nx.max(1.0e-3)
    model = %{vocabulary: vocabulary, mean: mean, sd: sd, k: k}
    {m, z} = inputs(model, cards)

    {e, rng} = normals({length(vocabulary), k}, 0.01, rng)
    {p, _} = normals({elem(Nx.shape(z), 1), k}, 0.01, rng)
    params = {e, p, Nx.tensor(0.0, type: :f32)}
    zeros = map(params, &Nx.multiply(&1, 0.0))

    data = {m, z, entries(decks), Nx.tensor(base, type: :f32)}
    {a, b, y} = game_tensors(games)
    {ha, hb, hy} = game_tensors(held)

    {_, _, _, {params, _}} =
      Enum.reduce(1..steps, {params, zeros, zeros, {params, :infinity}}, fn t,
                                                                            {params, mo, v, best} ->
        {params, mo, v, l} = step(params, mo, v, data, a, b, y, t, rate: rate, decay: decay)

        if rem(t, 20) == 0 do
          held_loss = Nx.to_number(loss(params, data, ha, hb, hy, 0.0))
          log.({t, Nx.to_number(l), held_loss})
          best = if held_loss < elem(best, 1), do: {params, held_loss}, else: best
          {params, mo, v, best}
        else
          {params, mo, v, best}
        end
      end)

    Map.put(model, :params, params)
  end

  @doc "Log loss and accuracy on `games`, with and without the synergy."
  def evaluate(model, cards, decks, base, games) do
    {m, z} = inputs(model, cards)
    data = {m, z, entries(decks), Nx.tensor(base, type: :f32)}
    {a, b, y} = game_tensors(games)
    {l, acc} = scores(model.params, data, a, b, y, 1.0)
    {l0, acc0} = scores(model.params, data, a, b, y, 0.0)

    %{
      log_loss: Nx.to_number(l),
      accuracy: Nx.to_number(acc),
      without: {Nx.to_number(l0), Nx.to_number(acc0)}
    }
  end

  defnp scores(params, data, a, b, y, on) do
    s = strengths(params, data, on)
    {_, _, play} = params
    d = Nx.take(s, a) - Nx.take(s, b) + play
    l = Nx.mean(softplus(-d) * y + softplus(d) * (1 - y))
    acc = Nx.mean(Nx.select(d > 0, y, 1 - y))
    {l, acc}
  end

  # log(1 + e^x), without overflowing.
  defnp(softplus(x), do: Nx.max(x, 0) + Nx.log1p(Nx.exp(-Nx.abs(x))))

  # Each deck's strength: its base plus the sum over pairs of its cards of their dot
  # products, ½(|Σc|² − Σ|c|²).
  defn strengths(params, {m, z, {zeros, deck, card}, base}, on) do
    c = embed(params, m, z)
    taken = Nx.take(c, card)
    k = Nx.axis_size(c, 1)
    sums = Nx.indexed_add(Nx.broadcast(0.0, {Nx.axis_size(zeros, 0), k}), deck, taken)
    squares = Nx.indexed_add(zeros, deck, Nx.sum(taken * taken, axes: [1]))
    base + on * 0.5 * (Nx.sum(sums * sums, axes: [1]) - squares)
  end

  defn loss(params, data, a, b, y, decay) do
    {e, p, _} = params
    {l, _} = scores(params, data, a, b, y, 1.0)
    l + decay * (Nx.sum(e * e) + Nx.sum(p * p))
  end

  defn step(params, m, v, data, a, b, y, t, opts \\ []) do
    opts = keyword!(opts, rate: 0.01, decay: 1.0e-3)
    {l, grads} = value_and_grad(params, &loss(&1, data, a, b, y, opts[:decay]))
    {p1, p2, p3} = params
    {g1, g2, g3} = grads
    {m1, m2, m3} = m
    {v1, v2, v3} = v
    {p1, m1, v1} = adam(p1, g1, m1, v1, t, opts[:rate])
    {p2, m2, v2} = adam(p2, g2, m2, v2, t, opts[:rate])
    {p3, m3, v3} = adam(p3, g3, m3, v3, t, opts[:rate])
    {{p1, p2, p3}, {m1, m2, m3}, {v1, v2, v3}, l}
  end

  defnp adam(p, g, m, v, t, rate) do
    m = 0.9 * m + 0.1 * g
    v = 0.999 * v + 0.001 * g * g
    mh = m / (1 - 0.9 ** t)
    vh = v / (1 - 0.999 ** t)
    {p - rate * mh / (Nx.sqrt(vh) + 1.0e-8), m, v}
  end

  defp map({a, b, c}, f), do: {f.(a), f.(b), f.(c)}

  defp entries(decks) do
    pairs = for {deck, row} <- Enum.with_index(decks), card <- deck, do: {row, card}

    {Nx.broadcast(Nx.tensor(0.0, type: :f32), {length(decks)}),
     pairs |> Enum.map(&[elem(&1, 0)]) |> Nx.tensor(type: :s64),
     pairs |> Enum.map(&elem(&1, 1)) |> Nx.tensor(type: :s64)}
  end

  defp game_tensors(games) do
    {Nx.tensor(Enum.map(games, &elem(&1, 0)), type: :s64),
     Nx.tensor(Enum.map(games, &elem(&1, 1)), type: :s64),
     Nx.tensor(Enum.map(games, &if(elem(&1, 2), do: 1.0, else: 0.0)), type: :f32)}
  end

  defp normals(shape, sd, rng) do
    n = Tuple.product(shape)

    {xs, rng} =
      Enum.map_reduce(1..n, rng, fn _, rng ->
        {x, rng} = :rand.normal_s(rng)
        {x * sd, rng}
      end)

    {xs |> Nx.tensor(type: :f32) |> Nx.reshape(shape), rng}
  end

  ## Saving

  def save(model, path) do
    model
    |> Map.update!(:params, fn {e, p, play} -> {binary(e), binary(p), binary(play)} end)
    |> Map.update!(:mean, &binary/1)
    |> Map.update!(:sd, &binary/1)
    |> :erlang.term_to_binary()
    |> then(&File.write!(path, &1))
  end

  defp binary(t), do: Nx.backend_copy(t, Nx.BinaryBackend)

  def load(path), do: path |> File.read!() |> :erlang.binary_to_term()
end
