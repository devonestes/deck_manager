defmodule Doppelgang.PickTiming do
  @moduledoc """
  What a card is worth more or less at this very pick: a small network of a deck type's own, whose
  output is added to the type's card value (`Doppelgang.DeckNets.rate/3`), which is the same at every
  pick. A card nobody wants first can be welcome in the third pack of a deck that needs it, and a
  card everybody needs can wait if it tends to come back.

  It reads (`rows/5`) the card's worth against the rest of the pack and its general attributes, how
  many copies the pool holds and the pack has, how often and how late the seat has seen it in the
  packs passed to it, how the pool and the card reward each other's themes, where in the draft the
  pick is, and what the pool is made of. Only what the seat itself has looked at, and no names.

  A fresh network (`new/1`) adds nothing. `vary/3` gives a seat its own way of timing its picks for a
  whole draft; `fit/4` moves a network towards the drafts that went well (`Doppelgang.TimingLoop`).
  """

  import Nx.Defn

  alias Doppelgang.{Archetypes, Card, Cube, PickModel}

  @names ~w(worth cost cheap creature land colourless removal held here seen latest rewarded rewards
            pick pack1 pack2 pack3 progress creatures cheaps removals lands one)a
  @width length(@names)
  @hidden 24
  @max_pack 15
  @temperature 0.5

  @doc "The inputs' names, in order."
  def names, do: @names

  @doc "A network that adds nothing yet: its hidden units are drawn from `seed`, their weights are 0."
  def new(seed \\ 1) do
    rng = :rand.seed_s(:exsss, {seed, 23, 71})

    {w1, _} =
      Enum.map_reduce(1..@hidden, rng, fn _, rng ->
        Enum.map_reduce(1..@width, rng, fn _, rng ->
          {x, rng} = :rand.normal_s(rng)
          {0.7 * x, rng}
        end)
      end)

    %{kind: :pick_timing, names: @names, w1: w1, w2: List.duplicate(0.0, @hidden)}
  end

  @doc "The network with its output weights moved at random by about `spread`: another way of timing picks."
  def vary(model, spread, seed) do
    rng = :rand.seed_s(:exsss, {seed, 29, 73})

    {w2, _} =
      Enum.map_reduce(model.w2, rng, fn w, rng ->
        {x, rng} = :rand.normal_s(rng)
        {w + spread * x, rng}
      end)

    %{model | w2: w2}
  end

  ## Inputs

  @doc """
  The inputs of each card of `pack` for a seat holding `pool`, which has looked at the packs `seen`
  before this one (cards or names, any order). `values` are the cards' ratings at this pick.
  """
  def rows(pack, pool, values, seen, pack_size) do
    worth = Enum.map(pack, &Map.get(values, &1.name, 0.0))
    middle = Enum.sum(worth) / max(length(worth), 1)
    held = Enum.frequencies_by(pool, & &1.name)
    here = Enum.frequencies_by(pack, & &1.name)
    taken = length(pool)
    round = min(div(taken, pack_size), 2)
    mine = Enum.map(pool, &traits/1)
    packs = for p <- seen, do: {MapSet.new(p, &name/1), pack_size - length(p)}
    count = max(length(packs), 1)
    {payoffs, enablers} = {themes(mine, :payoff), themes(mine, :enabler)}
    total = fn key -> Enum.sum(Enum.map(mine, & &1[key])) end

    situation = [
      rem(taken, pack_size) / max(pack_size - 1, 1),
      flag(round == 0),
      flag(round == 1),
      flag(round == 2),
      taken / (3 * pack_size),
      total.(:creature) / 15,
      total.(:cheap) / 10,
      total.(:removal) / 5,
      total.(:land) / 10,
      1.0
    ]

    for {card, w} <- Enum.zip(pack, worth) do
      t = traits(card)
      met = for {names, at} <- packs, MapSet.member?(names, card.name), do: at

      [
        (w - middle) / 3,
        t.cost / 5,
        t.cheap,
        t.creature,
        t.land,
        t.colourless,
        t.removal,
        min(Map.get(held, card.name, 0), 15) / 5,
        here[card.name] / 4,
        length(met) / count,
        Enum.max(met, fn -> 0 end) / max(pack_size - 1, 1),
        min(dot(t.payoff, enablers) / 8, 2.0),
        min(dot(t.enabler, payoffs) / 8, 2.0)
        | situation
      ]
    end
  end

  defp name(%{name: name}), do: name
  defp name(name), do: name

  defp themes(traits, key),
    do: Enum.reduce(traits, %{}, fn t, acc -> Map.merge(acc, t[key], fn _, a, b -> a + b end) end)

  defp dot(a, b), do: Enum.reduce(a, 0.0, fn {k, x}, sum -> sum + x * Map.get(b, k, 0.0) end)

  # What the inputs need of a card, worked out once per card.
  defp traits(%Card{} = card) do
    key = {__MODULE__, card.name}

    with nil <- :persistent_term.get(key, nil) do
      land? = Card.land?(card)
      faces = if land?, do: [], else: Archetypes.features(card).faces

      best = fn part ->
        Enum.reduce(faces, %{}, &Map.merge(&2, &1[part], fn _, a, b -> max(a, b) end))
      end

      cost = if land?, do: 0, else: Card.mana_value(card)

      traits = %{
        cost: cost,
        cheap: flag(not land? and cost <= 2),
        creature: flag(:creature in card.types),
        land: flag(land?),
        colourless: flag(not land? and Cube.colours(card) == []),
        removal: min(Map.get(best.(:roles), :removal, 0.0) * 1.0, 1.0),
        payoff: best.(:payoff),
        enabler: best.(:enabler)
      }

      :persistent_term.put(key, traits)
      traits
    end
  end

  defp flag(true), do: 1.0
  defp flag(false), do: 0.0

  @doc "What `model` adds to each card's value, for the inputs of `rows/5`."
  def score(model, rows) do
    for x <- rows do
      model.w1
      |> Enum.zip_reduce(model.w2, 0.0, fn w, out, sum ->
        sum + out * :math.tanh(Enum.zip_reduce(w, x, 0.0, fn a, b, s -> s + a * b end))
      end)
    end
  end

  @doc "What the types' networks `[{model, p}]` add together to the cards of `rows`, each by its share `p`."
  def added(models, rows) do
    models
    |> Enum.map(fn {model, p} -> model |> score(rows) |> Enum.map(&(&1 * p)) end)
    |> Enum.zip_with(&Enum.sum/1)
  end

  ## Learning

  @doc """
  What a pick teaches (`%{rows:, base:, label:}`: the inputs of a pack's cards, their scores without this
  network, which was taken) in the compact form `data/1` puts together.
  """
  def pack(%{rows: rows, base: base, label: label}) do
    missing = @max_pack - length(rows)
    zeros = :binary.copy(<<0.0::float-32-native>>, missing * @width)
    never = :binary.copy(<<-1.0e6::float-32-native>>, missing)

    {IO.iodata_to_binary([for(row <- rows, x <- row, do: <<x::float-32-native>>), zeros]),
     IO.iodata_to_binary([for(x <- base, do: <<x::float-32-native>>), never]), label}
  end

  @doc "Packed picks (`pack/1`) as the tensors `fit/4` learns from."
  def data(picks) do
    n = length(picks)

    join = fn at ->
      picks |> Enum.map(&elem(&1, at)) |> IO.iodata_to_binary() |> Nx.from_binary(:f32)
    end

    {Nx.reshape(join.(0), {n, @max_pack, @width}), Nx.reshape(join.(1), {n, @max_pack}),
     Nx.tensor(Enum.map(picks, &elem(&1, 2)), type: :s64)}
  end

  @doc """
  `model` moved towards the picks of `data` (`data/1`), each as much as its weight says that drafter's
  way is worth following. Options: `:epochs` (20), `:rate` (0.003), `:batch` (512), `:seed`.
  """
  def fit(model, {rows, base, label}, weights, opts \\ []) do
    n = length(weights)
    epochs = Keyword.get(opts, :epochs, 20)
    batch = min(Keyword.get(opts, :batch, 512), n)
    rate = Keyword.get(opts, :rate, 0.003)
    params = %{w1: Nx.tensor(model.w1, type: :f32), w2: Nx.tensor(model.w2, type: :f32)}
    start = params
    zeros = Map.new(params, fn {k, p} -> {k, Nx.broadcast(0.0, Nx.shape(p))} end)
    data = {rows, base, label, Nx.tensor(weights, type: :f32)}
    :rand.seed(:exsss, {Keyword.get(opts, :seed, 1), 31, 79})

    {params, _, _, _} =
      for _ <- 1..epochs//1, reduce: {params, zeros, zeros, 0} do
        state ->
          0..(n - 1)
          |> Enum.shuffle()
          |> Enum.chunk_every(batch, batch, :discard)
          |> Enum.reduce(state, fn ids, {p, m, v, t} ->
            {p, m, v} = step(p, m, v, start, data, Nx.tensor(ids), t + 1.0, rate)
            {p, m, v, t + 1}
          end)
      end

    %{model | w1: Nx.to_list(params.w1), w2: Nx.to_list(params.w2)}
  end

  defnp nll(params, {rows, base, label, weight}) do
    added = rows |> Nx.dot(Nx.transpose(params.w1)) |> Nx.tanh() |> Nx.dot(params.w2)
    z = (base + added) / @temperature
    top = Nx.reduce_max(z, axes: [1], keep_axes: true)
    all = Nx.log(Nx.sum(Nx.exp(z - top), axes: [1])) + Nx.squeeze(top, axes: [1])
    took = z |> Nx.take_along_axis(Nx.new_axis(label, 1), axis: 1) |> Nx.squeeze(axes: [1])
    Nx.sum(weight * (all - took)) / Nx.sum(weight)
  end

  defnp step(params, m, v, start, {rows, base, label, weight}, ids, t, rate) do
    batch = {Nx.take(rows, ids), Nx.take(base, ids), Nx.take(label, ids), Nx.take(weight, ids)}

    # Held loosely to where it began, so one round of drafts can't throw it far.
    grads =
      grad(params, fn p ->
        nll(p, batch) + 0.001 * (Nx.sum((p.w1 - start.w1) ** 2) + Nx.sum((p.w2 - start.w2) ** 2))
      end)

    PickModel.adam(params, grads, m, v, t, rate)
  end

  ## Files

  def save(model, path) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, :erlang.term_to_binary(model, [:compressed]))
  end

  @doc "A saved network; nil if it reads other inputs than today's (it is learned again then)."
  def load(path) do
    path |> File.read!() |> :erlang.binary_to_term() |> current()
  end

  @doc "`model` if it reads today's inputs, else nil."
  def current(model), do: if(model.names == @names, do: model)
end
