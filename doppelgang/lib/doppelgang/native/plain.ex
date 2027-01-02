defmodule Doppelgang.Native.Plain do
  @moduledoc "What `Doppelgang.Native` does, in Elixir, for where its library couldn't be built."

  @doc "As `Doppelgang.Native.run/6`."
  def run(x, count, {k, h, o}, act, clip, {mean, sd, w1, b1, w2, b2, u}) do
    fits!(count >= 1 and k >= 1 and h >= 1 and o >= 1)
    for {b, n} <- [{w1, h * k}, {w2, h * o}], do: fits!(byte_size(b) == 4 * n)

    for {b, n} <- [{mean, k}, {sd, k}, {b1, h}, {b2, o}, {u, k * o}],
        do: fits!(b == <<>> or byte_size(b) == 4 * n)

    fits!(mean == <<>> == (sd == <<>>))

    inputs =
      if is_list(x) do
        fits!(count == 1 and length(x) >= k)
        [Enum.take(x, k)]
      else
        fits!(byte_size(x) == 4 * count * k)
        rows(x, k)
      end

    {mean, sd} = {list(mean), list(sd)}
    units = Enum.zip([rows(w1, k), if(b1 == <<>>, do: zeros(h), else: list(b1)), rows(w2, o)])
    # (A unit nothing listens to needn't be worked out.)
    units = Enum.reject(units, fn {_, _, out} -> Enum.all?(out, &(&1 == 0.0)) end)
    b2 = if b2 == <<>>, do: zeros(o), else: list(b2)
    straight = if u == <<>>, do: nil, else: rows(u, o)

    Enum.flat_map(inputs, fn x ->
      z = x |> scaled(mean, sd) |> clipped(clip)

      said =
        for {row, b, out} <- units, reduce: b2 do
          sums ->
            a = activate(act, dot(row, z, b))
            if a == 0.0, do: sums, else: add(sums, out, a)
        end

      if straight,
        do: straight |> Enum.zip(z) |> Enum.reduce(said, fn {r, zi}, s -> add(s, r, zi) end),
        else: said
    end)
  end

  @doc "As `Doppelgang.Native.set_says/6`."
  def set_says(
        x,
        rows,
        {k, h, d, e, g, m},
        clip,
        {mean, sd, w1, b1, w2, b2},
        {embed, bias, w, scales}
      ) do
    fits!(byte_size(embed) == 4 * d * e and byte_size(w) == 4 * h * (g + m) * e)
    {scales, bias} = {List.to_tuple(list(scales)), list(bias)}
    none = List.duplicate(0.0, e)

    said =
      for {group, times, _, card, now} <- rows do
        a =
          for <<at::16-native, v::float-16-native <- card <> now>>, reduce: bias do
            a -> add(a, embed |> binary_part(4 * e * at, 4 * e) |> list(), v)
          end

        {group, times * elem(scales, group), Enum.map(a, &max(&1, 0.0))}
      end

    sums =
      for i <- 0..(g - 1) do
        for {^i, by, a} <- said, reduce: none, do: (sum -> add(sum, a, by))
      end

    most =
      for i <- 0..(m - 1)//1 do
        for {^i, _, a} <- said, reduce: none, do: (most -> Enum.zip_with(most, a, &max/2))
      end

    # (The pools are inputs of the same units as the others: a mean of 0 and a spread of 1.)
    pools = Enum.concat(sums ++ most)
    z = x |> Enum.take(k) |> scaled(list(mean), list(sd)) |> clipped(clip)
    fits!(length(z) == k)

    [rows(w1, k), rows(w, length(pools)), list(b1), list(w2)]
    |> Enum.zip_with(fn [row, own, b, out] -> out * max(dot(own, pools, dot(row, z, b)), 0.0) end)
    |> Enum.sum()
    |> Kernel.+(hd(list(b2)))
  end

  @doc "As `Doppelgang.Native.set_score/7`."
  def set_score({x, blobs}, half, cards, {k, _, _, _, _, _} = shape, clip, net, set) do
    cards = Map.new(cards)
    x = Enum.flat_map(x, &rows(full(&1, half), k))
    fits!(length(x) == length(blobs))

    Enum.zip_with(x, blobs, fn x, blob ->
      rows =
        for {group, times, hash, now} <- blob |> IO.iodata_to_binary() |> objects(),
            do: {group, times, hash, Map.get(cards, hash, <<>>), now}

      set_says(x, rows, shape, clip, net, set)
    end)
    |> floats()
  end

  @doc "As `Doppelgang.Native.cards_says/6`."
  def cards_says(blobs, refs, r, cards, {h, d, e, g, m}, {embed, bias, w1, b1, w2, b2, scales}) do
    {blobs, cards} = {List.to_tuple(blobs), Map.new(cards)}
    # (One plain input that is always 0.)
    zero = <<0.0::float-32-native>>
    net = {zero, <<1.0::float-32-native>>, :binary.copy(zero, h), b1, w2, b2}

    for <<own::binary-size(4 * r) <- refs>>, into: <<>> do
      rows =
        for <<i::32-native <- own>>,
            i != 0xFFFFFFFF,
            {group, times, hash, now} <- objects(elem(blobs, i)),
            do: {group, times, hash, Map.get(cards, hash, <<>>), now}

      <<set_says([0.0], rows, {1, h, d, e, g, m}, 0.0, net, {embed, bias, w1, scales})::float-32-native>>
    end
  end

  @doc "As `Doppelgang.Native.set_cards/1`."
  def set_cards(blobs),
    do:
      for(
        b <- blobs,
        {_, _, hash, _} <- objects(IO.iodata_to_binary(b)),
        hash != 0,
        uniq: true,
        do: hash
      )

  defp objects(<<g, times, n::16-native, hash::32-native, rest::binary>>) do
    <<now::binary-size(4 * n), rest::binary>> = rest
    [{g, times, hash, now} | objects(rest)]
  end

  defp objects(<<>>), do: []

  @doc "As `Doppelgang.Native.moments/3`."
  def moments(rows, half, k) do
    rows = Enum.flat_map(rows, &rows(full(&1, half), k))
    fits!(rows != [])
    n = length(rows)
    mean = rows |> Enum.zip_with(&(Enum.sum(&1) / n))

    sd =
      rows
      |> Enum.zip_with(& &1)
      |> Enum.zip_with(mean, fn column, m ->
        :math.sqrt(Enum.sum(for x <- column, do: (x - m) * (x - m)) / n)
      end)

    {floats(mean), floats(sd)}
  end

  @doc "As `Doppelgang.Native.score/5`."
  def score(rows, half, {k, h}, clip, {mean, sd, w1, b1, w2, b2}) do
    x = rows |> Enum.map(&full(&1, half)) |> IO.iodata_to_binary()
    fits!(rem(byte_size(x), 4 * k) == 0)

    if x == <<>>,
      do: <<>>,
      else:
        x
        |> run(div(byte_size(x), 4 * k), {k, h, 1}, 0, clip, {mean, sd, w1, b1, w2, b2, <<>>})
        |> floats()
  end

  @doc "As `Doppelgang.Native.half/2`."
  def half(b, 1), do: for(<<x::float-16-native <- b>>, into: <<>>, do: <<x::float-32-native>>)

  def half(b, 0) do
    for <<x::float-32-native <- b>>,
      into: <<>>,
      do: <<x |> max(-65504.0) |> min(65504.0)::float-16-native>>
  end

  defp full(b, 0), do: b
  defp full(b, 1), do: half(b, 1)

  defp rows(b, k), do: for(<<row::binary-size(k * 4) <- b>>, do: list(row))
  defp list(b), do: for(<<x::float-32-native <- b>>, do: x)
  defp floats(list), do: for(x <- list, into: <<>>, do: <<x::float-32-native>>)
  defp zeros(n), do: List.duplicate(0.0, n)

  defp scaled(x, [], []), do: x
  defp scaled(x, mean, sd), do: Enum.zip_with([x, mean, sd], fn [x, m, s] -> (x - m) / s end)

  defp clipped(z, clip) when clip > 0, do: Enum.map(z, &(&1 |> min(clip) |> max(-clip)))
  defp clipped(z, _), do: z

  defp activate(1, x), do: :math.tanh(x)
  defp activate(0, x), do: max(x, 0.0)

  defp add([s | sums], [w | ws], a), do: [s + w * a | add(sums, ws, a)]
  defp add([], [], _), do: []

  defp dot([w | ws], [x | xs], acc), do: dot(ws, xs, acc + w * x)
  defp dot([], [], acc), do: acc

  defp fits!(true), do: :ok
  defp fits!(false), do: raise(ArgumentError, "the weights don't fit the shape")
end
