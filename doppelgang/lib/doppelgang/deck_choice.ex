defmodule Doppelgang.DeckChoice do
  @moduledoc """
  What a deck comes to from here: how likely a seat of a draft is to win its games if it goes for this deck type now, by
  what it holds, what the packs have shown it, how far the draft is and how strong the type has been.

  The router (`Doppelgang.DraftRouter`) foretells which deck a seat will end in, whether that deck wins or not. This says
  which would be worth ending in, and a seat that has not settled heads for those (`Doppelgang.DeckNets.draft_view/4`): so
  strong decks are drafted more, and as what is worth having in them then no longer comes round, others look better to
  the seats behind.

  A small network over the same inputs as the router's, the type's own and those of the whole seat, with no names of
  types, colours or cards in it: one works for any number of types in any set or cube. It learns from our own drafts
  (`rows/3`, `learn/3`): each seat's types and how many of its games it then won. In practice drafts seats are dealt their
  types, so what a deck comes to is learned also where nobody would have chosen it.

  Added to what it says is what its part says that reads single cards (`Doppelgang.CardNet`), the same ones as the router's. One that began
  with nothing (`raw/0`) reads only those.

  A model is a map of plain lists, so a call costs microseconds. `nil`, before anything was learned, says the same of every type.
  """

  import Nx.Defn
  alias Doppelgang.{CardNet, DraftRouter}

  # The picks a draft is read at: positions next to each other say much the same.
  @picks [0, 1, 2, 3, 5, 7, 9, 11, 14, 18, 22, 28, 34, 40]
  @width DraftRouter.type_features() + DraftRouter.global_features()
  @rate 0.002
  @epochs 12
  @batch 1024
  # How strongly it stays what it was, in seats: so many new ones count as much.
  @doubt 100.0
  @games 7
  # An input this far from its mean, in standard deviations, says no more than that.
  @clip 4.0

  @doc """
  What the types come to, one number each, 0 on average: the logarithm of the odds to win a game. `per_type` and `global`
  as `Doppelgang.DraftRouter.features/2` gives them, `seen` as `Doppelgang.DraftRouter.seen/2` does.
  """
  def says(net, per_type, global, seen \\ nil)
  def says(nil, per_type, _global, _seen), do: Enum.map(per_type, fn _ -> 0.0 end)

  def says(net, per_type, global, seen) do
    raw = Enum.map(per_type, &says_of(net, &1 ++ global))

    raw =
      if seen != nil and CardNet.on?(net),
        do: Enum.zip_with(raw, CardNet.says(net, seen), &(&1 + &2)),
        else: raw

    mean = Enum.sum(raw) / max(length(raw), 1)
    Enum.map(raw, &(&1 - mean))
  end

  @doc "The logarithm of the odds to win a game with the type whose inputs, then the seat's, are `x`."
  def says_of(%{raw: true}, _x), do: 0.0

  def says_of(net, x) do
    x = scaled(x, net.mean, net.sd)

    hidden =
      Enum.zip_with([net.a, net.b, net.w], fn [col, b, w] -> :math.tanh(dot(col, x, b)) * w end)

    Enum.sum(hidden) + dot(net.l, x, net.c)
  end

  defp scaled([x | xs], [m | ms], [s | ss]),
    do: [((x - m) / s) |> max(-@clip) |> min(@clip) | scaled(xs, ms, ss)]

  defp scaled(_, _, _), do: []

  defp dot([x | xs], [y | ys], sum), do: dot(xs, ys, sum + x * y)
  defp dot(_, _, sum), do: sum

  @doc "A model for an environment that begins from nothing: it reads single cards, not the inputs of the router."
  def raw, do: %{raw: true}

  ## Learning

  @doc """
  The examples of `Doppelgang.CardNet` for the rows `rows/4` makes of the same seat: functions, in their order.
  """
  def looks(table, seat, j, pack_size) do
    packs = Enum.map(seat.rows, & &1.pack)

    for {r, i} <- seat.rows |> Enum.with_index() |> Enum.reverse(), i in @picks do
      fn ->
        {shared, own} =
          DraftRouter.examples(table, Enum.take(packs, i), r.pool, r.pack, pack_size)

        {shared, [Enum.at(own, j)]}
      end
    end
  end

  @doc """
  The part of a model that reads single cards, `old` before a turn and `new` after the rest was fitted, from seats `[{rows, looks}]` (`rows/4`,
  `looks/4`), a quarter of them held out. `{model, nil | {loss before, after}}`.
  """
  def cards(old, new, seats, opts \\ []) do
    {held, taught} =
      seats
      |> Enum.with_index()
      |> Enum.split_with(fn {_, i} -> rem(:erlang.phash2(i), 4) == 0 end)

    cases = fn seats ->
      for {{rows, looks}, _} <- seats,
          {{x, rate, weight}, see} <- Enum.zip(rows, looks),
          do: %{x: x, see: see, target: [rate * 1.0], weight: weight}
    end

    base = fn net, rows -> for r <- rows, do: [if(net, do: says_of(net, r.x), else: 0.0)] end

    if old == nil or new == nil,
      do: {new, nil},
      else:
        CardNet.learn(
          old,
          new,
          {cases.(taught), cases.(held)},
          base,
          :chance,
          Keyword.take(opts, [:seed])
        )
  end

  @doc """
  The rows of a seat of a finished draft as `Doppelgang.WholeDeck.lesson/6` keeps it (`rows`, its packs and pools, and `rate`,
  the share of its games won) whose deck was type `j` of `table`: `[{inputs, rate, weight}]`. `total` is how many cards a seat
  takes; a seat that played fewer games than the seven of a whole table (`games`) counts for less.
  """
  def rows(table, seat, j, total) do
    weight = min(Map.get(seat, :games, @games) / @games, 1.0)

    {rows, _} =
      seat.rows
      |> Enum.with_index()
      |> Enum.reduce({[], DraftRouter.new_state(table, cards_total: total)}, fn {r, i},
                                                                                {rows, state} ->
        state = DraftRouter.see(state, r.pack)

        if i in @picks do
          {per_type, global} = DraftRouter.features(state, r.pool)
          {[{Enum.at(per_type, j) ++ global, seat.rate, weight} | rows], state}
        else
          {rows, state}
        end
      end)

    rows
  end

  @doc "As `rows/4` for a model that reads none of the inputs."
  def bare_rows(seat) do
    weight = min(Map.get(seat, :games, @games) / @games, 1.0)

    for {_, i} <- seat.rows |> Enum.with_index() |> Enum.reverse(),
        i in @picks,
        do: {[], seat.rate, weight}
  end

  @doc """
  `old` (nil at first) after the seats `seats`, each the rows of one (`rows/4`): `{model, note}`. It stays near what it was,
  the more the fewer seats there are. A quarter of the seats is asked first whether it foretells them better: unless it is
  clearly worse, all are learned from.
  """
  def learn(old, seats, opts \\ [])

  def learn(%{raw: true} = net, _seats, _opts), do: {net, "it reads single cards only"}

  def learn(old, seats, opts) do
    seats = Enum.reject(seats, &(&1 == []))

    if length(seats) < Keyword.get(opts, :least, 40) do
      {old, "too few seats"}
    else
      {held, rest} =
        seats
        |> Enum.with_index()
        |> Enum.split_with(fn {_, i} -> rem(:erlang.phash2(i), 4) == 0 end)

      seats_of = fn list -> Enum.map(list, &elem(&1, 0)) end
      trial = fit(old, seats_of.(rest), opts)
      {before, now} = {loss(old, seats_of.(held)), loss(trial, seats_of.(held))}
      note = "#{Float.round(before, 4)} -> #{Float.round(now, 4)}"

      if now > before + 0.003,
        do: {old, "as it was (#{note})"},
        else: {fit(old, seats, opts), note}
    end
  end

  @doc "How badly a model foretells the seats' results: the logarithmic loss a game."
  def loss(net, seats) do
    losses =
      for seat <- seats, {x, rate, weight} <- seat do
        z = if net, do: says_of(net, x), else: 0.0
        {weight * (:math.log(1 + :math.exp(-abs(z))) + max(z, 0) - z * rate), weight}
      end

    {sum, weights} = Enum.unzip(losses)
    Enum.sum(sum) / max(Enum.sum(weights), 1.0e-9)
  end

  defp fit(old, seats, opts) do
    rows = Enum.concat(seats)
    n = length(rows)

    order =
      Enum.sort_by(Enum.with_index(rows), fn {_, i} ->
        :erlang.phash2({i, Keyword.get(opts, :seed, 1)})
      end)

    x = order |> Enum.map(fn {{x, _, _}, _} -> x end) |> Nx.tensor(type: :f32)
    y = order |> Enum.map(fn {{_, y, _}, _} -> y end) |> Nx.tensor(type: :f32)
    counts = order |> Enum.map(fn {{_, _, w}, _} -> w end) |> Nx.tensor(type: :f32)
    old = old || new(x)

    x =
      x
      |> Nx.subtract(Nx.tensor(old.mean, type: :f32))
      |> Nx.divide(Nx.tensor(old.sd, type: :f32))
      |> Nx.clip(-@clip, @clip)

    start = tensors(old)
    zeros = Map.new(start, fn {k, t} -> {k, Nx.broadcast(Nx.tensor(0.0), Nx.shape(t))} end)
    lam = Nx.tensor(@doubt / length(seats) / @width)
    size = min(@batch, n)

    {{p, _, _}, _} =
      for _ <- 1..Keyword.get(opts, :epochs, @epochs),
          i <- 0..(div(n, size) - 1),
          reduce: {{start, zeros, zeros}, 1} do
        {{p, m, v}, t} ->
          at = i * size
          xs = Nx.slice_along_axis(x, at, size, axis: 0)
          ys = Nx.slice_along_axis(y, at, size, axis: 0)
          ws = Nx.slice_along_axis(counts, at, size, axis: 0)
          {step(p, m, v, start, xs, ys, ws, lam, Nx.tensor(t * 1.0)), t + 1}
      end

    %{
      mean: old.mean,
      sd: old.sd,
      a: p.a |> Nx.transpose() |> Nx.to_list(),
      b: Nx.to_list(p.b),
      w: Nx.to_list(p.w),
      l: Nx.to_list(p.l),
      c: Nx.to_number(p.c)
    }
    |> CardNet.carry(old)
  end

  defp units, do: Doppelgang.NetSizes.units(:deck_choice)

  @doc "`net` with as many hidden units as there are now, saying what it said."
  def widen(nil), do: nil
  def widen(%{raw: true} = net), do: net

  def widen(net) do
    more = units() - length(net.b)
    zeros = List.duplicate(0.0, max(more, 0))

    %{
      net
      | a: net.a ++ Doppelgang.Net.spare_rows(more, @width, 0.05),
        b: net.b ++ zeros,
        w: net.w ++ zeros
    }
  end

  # Before anything was learned every type is as good; the hidden units start a little apart.
  defp new(x) do
    units = units()
    {a, _} = 3 |> Nx.Random.key() |> Nx.Random.normal(0.0, 0.05, shape: {units, @width})

    %{
      mean: x |> Nx.mean(axes: [0]) |> Nx.to_list(),
      sd: x |> Nx.standard_deviation(axes: [0]) |> Nx.max(1.0e-3) |> Nx.to_list(),
      a: Nx.to_list(a),
      b: List.duplicate(0.0, units),
      w: List.duplicate(0.0, units),
      l: List.duplicate(0.0, @width),
      c: 0.0
    }
  end

  defp tensors(net) do
    t = &Nx.tensor(&1, type: :f32)
    %{a: net.a |> t.() |> Nx.transpose(), b: t.(net.b), w: t.(net.w), l: t.(net.l), c: t.(net.c)}
  end

  defn objective(p, start, x, y, counts, lam) do
    z = Nx.dot(Nx.tanh(Nx.dot(x, p.a) + p.b), p.w) + Nx.dot(x, p.l) + p.c
    fit = Nx.sum(counts * (Nx.log1p(Nx.exp(-Nx.abs(z))) + Nx.max(z, 0) - z * y)) / Nx.sum(counts)
    moved = Nx.sum((p.a - start.a) ** 2) + Nx.sum((p.w - start.w) ** 2)
    fit + lam * (moved + 4 * Nx.sum((p.l - start.l) ** 2))
  end

  defn step(p, m, v, start, x, y, counts, lam, t) do
    g = grad(p, &objective(&1, start, x, y, counts, lam))
    adam(p, g, m, v, t)
  end

  deftransformp adam(p, g, m, v, t) do
    moved =
      for {k, x} <- p do
        mk = Nx.add(Nx.multiply(0.9, m[k]), Nx.multiply(0.1, g[k]))
        vk = Nx.add(Nx.multiply(0.999, v[k]), Nx.multiply(0.001, Nx.multiply(g[k], g[k])))
        mh = Nx.divide(mk, Nx.subtract(1.0, Nx.pow(0.9, t)))
        vh = Nx.divide(vk, Nx.subtract(1.0, Nx.pow(0.999, t)))
        by = Nx.multiply(@rate, Nx.divide(mh, Nx.add(Nx.sqrt(vh), 1.0e-8)))
        {k, {Nx.subtract(x, by), mk, vk}}
      end

    pick = fn i -> Map.new(moved, fn {k, t} -> {k, elem(t, i)} end) end
    {pick.(0), pick.(1), pick.(2)}
  end

  ## Files

  @doc "The model saved with a draft champion (`<champion>/choice.etf`), or nil: also when it reads other inputs than there are now."
  def load(champion) do
    file = Path.join(champion, "choice.etf")

    with true <- File.exists?(file) do
      case file |> File.read!() |> :erlang.binary_to_term() |> CardNet.from_file() do
        %{raw: true} = net -> net
        %{mean: mean} = net when length(mean) == @width -> widen(net)
        _ -> nil
      end
    else
      _ -> nil
    end
  end

  @doc "Saves a model with the draft champion `champion`; nil is nothing to save."
  def save(nil, _champion), do: :ok

  def save(net, champion) do
    file = Path.join(champion, "choice.etf")
    File.mkdir_p!(champion)
    File.write!(file <> ".new", :erlang.term_to_binary(CardNet.packed_for_file(net)))
    File.rename!(file <> ".new", file)
  end
end
