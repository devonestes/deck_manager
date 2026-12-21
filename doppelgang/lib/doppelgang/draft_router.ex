defmodule Doppelgang.DraftRouter do
  @moduledoc """
  Which deck type a drafting seat is heading for, and how sure that is: the probability over
  the format's deck types (an `Doppelgang.ArchetypeLean` table's types) plus "unclear", which
  a seat that has not yet settled keeps most of its weight on.

  The same small network, with the same weights, scores every type from features that
  describe that type relative to this seat, and one more score is "unclear"; a softmax over
  the two. There are no type ids and no card or set names in it, so one router works for any
  number of types in any format. The seat gives it only what it can see itself: the cards it
  has taken (`probabilities/3`) and the packs it has been passed (`see/2`). Per type: log
  evidence and share of the pool, its rank and gap to the best other type, how much of that
  type's cards the packs have shown lately and overall against what the format shows in
  general (`flow`, a stand-in for how open the lane is), its prior, how much of the pool
  it can use. Overall: how far into the draft the seat is, the pool's size, how concentrated
  its shares are, how much of the pool the table knows.

  Training labels are the type of the final maindeck (the `ArchetypeLean` mixture of its
  cards) once the seat's own cards give that type a 0.25 share, "unclear" before that and when the
  deck has no clear type. `weights/3` turns the probabilities into who decides the pick: the
  router's best guess is no better than the pool's top type, what it adds is knowing how sure to be.
  Probabilities are tempered
  (`temperature` fitted on held-out data) and floored, so no type is ever at 0 or 1.

  A router is a map `%{weights, temperature, floor, meta}` with plain-list weights, so a call
  costs microseconds and needs no tensors. `nil` stands for the rule used before it: the
  top type only, weight 0 below share 0.4, growing linearly to 1 at share 1.

  Data from 17lands.com, CC BY 4.0 (the human drafts it is first trained on).
  """

  alias Doppelgang.ArchetypeLean

  @min_share 0.4
  @floor 0.004
  @hand_from 0.4
  @hand_full 0.8
  @recent 0.75
  @settle_packs 6
  @type_features 10
  @global_features 7

  def type_features, do: @type_features
  def global_features, do: @global_features
  def min_share, do: @min_share
  def floor_p, do: @floor

  ## State

  @doc """
  One seat's state. `table` is an `ArchetypeLean` table; options `:cards_total` (picks in the
  whole draft, default 45) and `:colours` (a list with each type's colours, kept for callers;
  the router reads lanes from card flow instead).
  """
  def new_state(table, opts \\ []) do
    k = max(Map.get(table || %{}, :k, 0), 0)

    %{
      table: table,
      k: k,
      total: max(Keyword.get(opts, :cards_total, 45), 1),
      colours: Keyword.get(opts, :colours),
      base: base(table, k),
      packs: 0,
      recent: nil,
      overall: List.duplicate(0.0, k)
    }
  end

  # What a random card of the format shows: the mean of the table's fits (cached in the table).
  defp base(nil, _), do: []

  defp base(table, k) do
    case table[:base] do
      b when is_list(b) and length(b) == k ->
        b

      _ ->
        fits = table |> Map.get(:fit, %{}) |> Map.values()
        mean_vectors(fits, k, Map.get(table, :prior))
    end
  end

  @doc "The table with its format baseline computed once (`new_state/2` reuses it)."
  def prepare(%{k: k} = table), do: Map.put(table, :base, base(Map.delete(table, :base), k))

  defp mean_vectors([], k, prior), do: prior || List.duplicate(1.0 / max(k, 1), k)

  defp mean_vectors(vs, k, _) do
    n = length(vs)
    sums = Enum.reduce(vs, List.duplicate(0.0, k), fn v, acc -> add(acc, v) end)
    Enum.map(sums, &(&1 / n))
  end

  @doc "The seat looks at a pack (card names) before its pick."
  def see(%{k: 0} = state, _pack), do: state

  def see(state, pack) do
    fits = for n <- pack_names(pack), f = state.table.fit[n], is_list(f), do: f

    case fits do
      [] ->
        state

      _ ->
        m = mean_vectors(fits, state.k, nil)
        packs = state.packs + 1

        recent =
          if state.recent == nil,
            do: m,
            else: Enum.zip_with(state.recent, m, fn r, x -> @recent * r + (1 - @recent) * x end)

        overall = Enum.zip_with(state.overall, m, fn o, x -> o + (x - o) / packs end)
        %{state | packs: packs, recent: recent, overall: overall}
    end
  end

  defp pack_names(pack) when is_list(pack), do: Enum.map(pack, &name/1)
  defp pack_names(_), do: []

  defp name(%{name: n}), do: n
  defp name(n), do: n

  ## Features

  @doc """
  `{type_features, global_features}` of a seat holding `pool_names`: a list of `k` feature
  lists and one list. The training rows and `probabilities/3` both use it.
  """
  def features(%{k: 0}, _pool), do: {[], List.duplicate(0.0, @global_features)}

  def features(state, pool) do
    t = state.table
    k = state.k
    names = Enum.map(pool, &name/1)
    lifts = for n <- names, l = t.lift[n], is_list(l), do: l
    known = length(lifts)
    mix = ArchetypeLean.mixture(t, lifts)
    sums = if lifts == [], do: List.duplicate(0.0, k), else: Enum.zip_with(lifts, &Enum.sum/1)

    ranked = mix |> Enum.with_index() |> Enum.sort(:desc) |> Enum.map(&elem(&1, 1))
    rank = ranked |> Enum.with_index() |> Map.new()
    {top, second} = top_two(mix)
    n = max(length(names), 1)
    pos = length(names) / state.total
    flow? = state.recent != nil
    reliable = min(state.packs, @settle_packs) / @settle_packs

    per_type =
      for {j, s} <- Enum.with_index(mix) |> Enum.map(fn {s, j} -> {j, s} end) do
        other = if j == hd(ranked), do: second, else: top
        b = max(Enum.at(state.base, j, 1.0 / k), 1.0e-3)
        r = if flow?, do: Enum.at(state.recent, j), else: b
        o = if flow?, do: Enum.at(state.overall, j), else: b
        usable = if known == 0, do: 0.0, else: Enum.count(lifts, &(Enum.at(&1, j) > 0.0)) / known

        [
          :math.log(s + 1.0e-3),
          s,
          rank[j] / max(k - 1, 1),
          s - other,
          reliable * clip(:math.log((r + 1.0e-3) / b)),
          reliable * clip(:math.log((o + 1.0e-3) / b)),
          reliable * clip(:math.log((r + 1.0e-3) / (o + 1.0e-3))),
          :math.log(max(Enum.at(t.prior, j, 1.0 / k), 1.0e-3) * k),
          usable,
          clip(Enum.at(sums, j) / n)
        ]
      end

    entropy = -Enum.sum(for s <- mix, s > 0, do: s * :math.log(s)) / max(:math.log(k), 1.0e-9)

    global = [
      min(pos, 1.0),
      min(length(names) / 45.0, 1.0),
      top,
      top - second,
      entropy,
      known / n,
      if(flow?, do: min(state.packs / state.total, 1.0), else: 0.0)
    ]

    {per_type, global}
  end

  defp top_two(mix) do
    case Enum.sort(mix, :desc) do
      [a, b | _] -> {a, b}
      [a] -> {a, 0.0}
      [] -> {0.0, 0.0}
    end
  end

  defp clip(x), do: x |> max(-2.0) |> min(2.0)
  defp add(a, b), do: Enum.zip_with(a, b, &(&1 + &2))

  ## Inference

  @doc """
  `%{types: [p per type], unclear: p}` for a seat holding `pool_names`; sums to 1. With no
  router (`nil`) the rule used before: the top type's weight (0 below share 0.4, linear to 1
  at share 1) and the rest unclear.
  """
  def probabilities(router, state, pool)

  def probabilities(_router, %{k: 0}, _pool), do: %{types: [], unclear: 1.0}

  def probabilities(nil, state, pool) do
    lifts = for n <- Enum.map(pool, &name/1), l = state.table.lift[n], is_list(l), do: l
    mix = ArchetypeLean.mixture(state.table, lifts)
    {share, i} = mix |> Enum.with_index() |> Enum.max()
    w = if share >= @min_share, do: min((share - @min_share) / (1.0 - @min_share), 1.0), else: 0.0
    %{types: for(j <- 0..(state.k - 1), do: if(j == i, do: w, else: 0.0)), unclear: 1.0 - w}
  end

  def probabilities(%{weights: _} = router, state, pool) do
    {per_type, global} = features(state, pool)
    from_features(router, per_type, global)
  end

  @doc """
  How much of the pick each type's own network decides: `%{types: [w per type], shared: w}`,
  summing to 1. Not the probabilities themselves, which would give a seat that is 30% one deck and
  25% another half to networks that are mostly wrong: a type has no say below probability
  #{@hand_from}, all of it from #{@hand_full}, and the shared network has the rest. Worked out afresh
  at every pick, so control goes back when a deck stops being likely. Without a router it is the
  old rule.
  """
  def weights(nil, state, pool), do: nil |> probabilities(state, pool) |> shared()

  def weights(router, state, pool) do
    %{types: types} = probabilities(router, state, pool)

    types =
      Enum.map(types, &(((&1 - @hand_from) / (@hand_full - @hand_from)) |> max(0.0) |> min(1.0)))

    total = Enum.sum(types)
    types = if total > 1.0, do: Enum.map(types, &(&1 / total)), else: types
    shared(%{types: types, unclear: max(1.0 - total, 0.0)})
  end

  defp shared(%{types: types, unclear: u}), do: %{types: types, shared: u}

  @doc "`probabilities/3` from the features of `features/2` (what training rows hold); `nil` is the old rule."
  def from_features(nil, per_type, _global) do
    shares = Enum.map(per_type, fn [_, s | _] -> s end)
    k = length(shares)
    {share, i} = shares |> Enum.with_index() |> Enum.max(fn -> {0.0, 0} end)
    w = if share >= @min_share, do: min((share - @min_share) / (1.0 - @min_share), 1.0), else: 0.0
    %{types: for(j <- 0..(k - 1)//1, do: if(j == i, do: w, else: 0.0)), unclear: 1.0 - w}
  end

  def from_features(%{weights: w} = router, per_type, global) do
    hg = hidden_global(w, global)
    scores = Enum.map(per_type, &score(w, &1, hg))
    unclear = unclear_score(w, global)
    t = Map.get(router, :temperature, 1.0)
    softmax_floor([unclear | scores], t, Map.get(router, :floor, @floor), length(per_type))
  end

  defp hidden_global(%{wg: wg, b1: b1}, global) do
    Enum.zip_with(wg, b1, fn col, b -> dot(col, global) + b end)
  end

  defp score(%{wf: wf, w2: w2, b2: b2}, feats, hg) do
    h = Enum.zip_with([wf, hg, w2], fn [col, g, o] -> :math.tanh(dot(col, feats) + g) * o end)
    Enum.sum(h) + b2
  end

  defp unclear_score(%{uw: uw, ub: ub, u2: u2, u0: u0}, global) do
    h = Enum.zip_with([uw, ub, u2], fn [col, b, o] -> :math.tanh(dot(col, global) + b) * o end)
    Enum.sum(h) + u0
  end

  defp softmax_floor(logits, t, floor, k) do
    z = Enum.map(logits, &(&1 / t))
    top = Enum.max(z)
    e = Enum.map(z, &:math.exp(&1 - top))
    total = Enum.sum(e)
    f = min(floor, 1.0 / (k + 1) / 2)
    p = Enum.map(e, &(f + (1.0 - f * (k + 1)) * &1 / total))
    [u | types] = p
    %{types: types, unclear: u}
  end

  defp dot(a, b), do: dot(a, b, 0.0)
  defp dot([x | xs], [y | ys], acc), do: dot(xs, ys, acc + x * y)
  defp dot(_, _, acc), do: acc

  ## Files

  @doc "The environment's router, else the base one, else nil."
  def load(env) do
    own = Path.join(Doppelgang.TrainEnv.dir(env, :draft), "router.etf")
    Enum.find_value([own, base_path()], &read/1)
  end

  def base_path, do: Path.join(:code.priv_dir(:doppelgang), "router_model.etf")

  defp read(path) do
    with true <- File.exists?(path),
         {:ok, bin} <- File.read(path),
         %{weights: %{wf: _}} = router <- safe_decode(bin) do
      router
    else
      _ -> nil
    end
  end

  defp safe_decode(bin) do
    :erlang.binary_to_term(bin)
  rescue
    _ -> nil
  end

  @doc "Saves a router to `path` (default the base router's)."
  def save(router, path \\ nil) do
    path = path || base_path()
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, :erlang.term_to_binary(router))
    path
  end

  defdelegate rows(table, packs, picks, final_deck, opts), to: Doppelgang.DraftRouter.Train
  defdelegate train(rows, held, opts), to: Doppelgang.DraftRouter.Train
  defdelegate fine_tune(router, rows_by_pod, opts), to: Doppelgang.DraftRouter.Train
  defdelegate evaluate(router, rows), to: Doppelgang.DraftRouter.Train
end
