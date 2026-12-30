defmodule Doppelgang.NativeTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Native, Net, NetSizes, Value}
  alias Doppelgang.Native.Plain

  defp numbers(n, seed) do
    {xs, _} = Enum.map_reduce(1..n, :rand.seed_s(:exsss, seed), fn _, r -> :rand.normal_s(r) end)
    xs
  end

  defp net(k, h, o, seed) do
    f = fn n, s -> Net.floats(numbers(n, seed + s)) end
    sd = Net.floats(for x <- numbers(k, seed + 2), do: abs(x) + 0.1)
    {f.(k, 1), sd, f.(h * k, 3), f.(h, 4), f.(h * o, 5), f.(o, 6), f.(k * o, 7)}
  end

  defp near(a, b) do
    assert length(a) == length(b)
    for {x, y} <- Enum.zip(a, b), do: assert_in_delta(x, y, 1.0e-3)
  end

  test "the library is built and does the work" do
    assert Native.native?()
    refute Process.get({Native, :never})
  end

  test "the library and Elixir say the same, whatever the shape" do
    for {k, h, o, n} <- [{1, 1, 1, 1}, {7, 5, 3, 4}, {33, 40, 1, 300}, {200, 64, 2, 3}],
        act <- [0, 1],
        clip <- [0.0, 1.5] do
      {mean, sd, w1, b1, w2, b2, _} = whole = net(k, h, o, k + h)
      x = numbers(n * k, 99)
      shape = {k, h, o}

      for some <- [
            whole,
            {<<>>, <<>>, w1, <<>>, w2, <<>>, <<>>},
            {mean, sd, w1, b1, w2, b2, <<>>}
          ] do
        a = Native.run(Net.floats(x), n, shape, act, clip, some)
        assert length(a) == n * o
        near(a, Plain.run(Net.floats(x), n, shape, act, clip, some))
        near(a, Native.run_many(Net.floats(x), n, shape, act, clip, some))
        near(Enum.take(a, o), Native.run(Enum.take(x, k), 1, shape, act, clip, some))
        near(Enum.take(a, o), Plain.run(Enum.take(x, k), 1, shape, act, clip, some))

        # Units nothing listens to change nothing, wherever they stand.
        idle = :binary.copy(<<0.0::float-32-native>>, 4 * o)
        w1x = w1 <> Net.floats(numbers(4 * k, 5))
        b1x = if elem(some, 3) == <<>>, do: <<>>, else: b1 <> Net.floats([1, 2, 3, 4])
        wide = some |> put_elem(2, w1x) |> put_elem(3, b1x) |> put_elem(4, w2 <> idle)
        near(a, Native.run(Net.floats(x), n, {k, h + 4, o}, act, clip, wide))
      end
    end
  end

  test "many rows, of 16-bit floats too, in one binary or several" do
    {mean, sd, w1, b1, w2, b2, _} = net(20, 9, 1, 3)
    x = Net.floats(numbers(20 * 50, 4))
    half = Native.half(x, 0)
    assert half == Plain.half(x, 0) and Native.half(half, 1) == Plain.half(half, 1)
    parts = [binary_part(half, 0, 40 * 7), <<>>, binary_part(half, 280, byte_size(half) - 280)]
    args = [{20, 9}, 3.0, {mean, sd, w1, b1, w2, b2}]
    want = Net.list(apply(Plain, :score, [[x], 0 | args]))
    near(want, Net.list(apply(Native, :score, [[x], 0 | args])))

    for {a, b} <- Enum.zip(want, Net.list(apply(Native, :score, [parts, 1 | args]))),
        do: assert_in_delta(a, b, 0.05)

    {m, s} = Native.moments([x], 0, 20)
    {pm, ps} = Plain.moments([x], 0, 20)
    near(Net.list(m), Net.list(pm))
    near(Net.list(s), Net.list(ps))
  end

  test "what doesn't fit is refused, by both" do
    {mean, sd, w1, b1, w2, b2, u} = whole = net(4, 3, 1, 1)
    x = [1, 2.5, 0, -3]
    short = binary_part(w1, 0, byte_size(w1) - 4)

    wrong = [
      [[1.0, 2.0], 1, {4, 3, 1}, 0, 0.0, whole],
      [x, 2, {4, 3, 1}, 0, 0.0, whole],
      [Net.floats([1.0]), 1, {4, 3, 1}, 0, 0.0, whole],
      [x, 1, {4, 4, 1}, 0, 0.0, whole],
      [x, 1, {5, 3, 1}, 0, 0.0, whole],
      [x, 1, {0, 3, 1}, 0, 0.0, whole],
      [x, 1, {4, -3, 1}, 0, 0.0, whole],
      [x, 1, {4, 3, 1}, 0, 0.0, {mean, sd, short, b1, w2, b2, u}],
      [x, 1, {4, 3, 1}, 0, 0.0, {mean, <<>>, w1, b1, w2, b2, u}],
      [x, 1, {4, 3, 1}, 0, 0.0, {mean, sd, w1, b1, w2, <<1>>, u}]
    ]

    for args <- wrong,
        m <- [Native, Plain],
        do: assert_raise(ArgumentError, fn -> apply(m, :run, args) end)

    # What the library alone looks at.
    for args <- [
          [[:a, 1, 2, 3], 1, {4, 3, 1}, 0, 0.0, whole],
          [[1, 2, 3 | 4], 1, {4, 3, 1}, 0, 0.0, whole],
          [x, 1, {1_000_000_000, 1_000_000_000, 1}, 0, 0.0, whole],
          [x, 1, {4, 3, 1}, 0, 0.0, {1, 2}],
          [nil, 1, {4, 3, 1}, 0, 0.0, whole]
        ],
        do: assert_raise(ArgumentError, fn -> apply(Native, :run, args) end)

    assert_raise ArgumentError, fn ->
      Native.score([<<1, 2, 3>>], 0, {4, 3}, 0.0, {mean, sd, w1, b1, w2, b2})
    end

    assert_raise ArgumentError, fn -> Native.moments([], 0, 4) end
    assert_raise ArgumentError, fn -> Native.half(<<1, 2, 3>>, 0) end
    how = {0.001, 1.0, 4, 5, 3, 1, 10, 1}

    fit = fn y, net ->
      Native.fit(
        [Net.floats(x)],
        y,
        [Net.floats(x)],
        Net.floats([1]),
        0,
        {4, 3},
        0.0,
        net,
        <<>>,
        how
      )
    end

    assert_raise ArgumentError, fn -> fit.(Net.floats([1, 0]), {mean, sd, w1, b1, w2, b2}) end
    assert_raise ArgumentError, fn -> fit.(Net.floats([1]), {mean, sd, short, b1, w2, b2}) end
  end

  test "broken weights and huge inputs say nothing instead of breaking anything" do
    {mean, sd, w1, b1, w2, b2, u} = net(4, 3, 1, 1)
    <<_::binary-4, rest::binary>> = w1
    nan = <<0x7FC00000::32-native>>
    x = [1.0e300, -1.0e300, 5, 0.0]

    assert [+0.0] ==
             Native.run(
               [1.0, 1.0, 1.0, 1.0],
               1,
               {4, 3, 1},
               1,
               0.0,
               {mean, sd, nan <> rest, b1, w2, b2, u}
             )

    assert [y] = Native.run(x, 1, {4, 3, 1}, 0, 0.0, {mean, sd, w1, b1, w2, b2, u})
    assert is_float(y)
    row = Net.floats([1, 1, 1, 1])
    broken = {mean, sd, nan <> rest, b1, w2, b2}
    how = {0.001, 1.0, 4, 5, 3, 1, 10, 1}

    assert Native.fit(
             [row],
             Net.floats([1]),
             [row],
             Net.floats([1]),
             0,
             {4, 3},
             0.0,
             broken,
             <<>>,
             how
           ) == :diverged
  end

  test "a network learns with the library and without it" do
    rows = for i <- 1..1500, do: Enum.take(numbers(6, i), 6)
    won = for [a, b | _] <- rows, do: if(a * b > 0, do: 1.0, else: 0.0)
    {x, y} = {Nx.tensor(rows, type: :f32), Nx.tensor(won, type: :f32)}
    net = Value.MLP.fit(x, y, hidden: 64, epochs: 60, rate: 0.01)

    right = fn net ->
      Enum.count(Enum.zip(rows, won), fn {r, w} -> Value.predict(net, r) > 0.5 == (w == 1.0) end) /
        1500
    end

    assert right.(net) > 0.9
    # Rounded as a file keeps it.
    assert Net.rounded(net) == net
    # On from there it doesn't get worse, and its standardising stays.
    on = Value.MLP.fit(x, y, start: net, epochs: 2)
    assert on.mean == net.mean and right.(on) > 0.9

    start = %{
      net
      | w1: Net.floats(numbers(6 * 64, 8)),
        w2: Net.floats(Enum.map(numbers(64, 9), &(&1 / 8)))
    }

    plain =
      Value.MLP.nx_fit(
        start,
        {[Nx.to_binary(x)], Nx.to_binary(y)},
        {[Nx.to_binary(x)], Nx.to_binary(y)},
        0,
        <<>>,
        {0.01, 1.0, 256, 5, 10, 1, 180, 1}
      )

    assert right.(plain) > 0.85
  end

  test "files keep networks smaller and lose nothing" do
    path = Path.join(System.tmp_dir!(), "net_#{System.unique_integer([:positive])}.etf")
    on_exit(fn -> File.rm(path) end)
    names = for i <- 1..50, do: "n#{i}"

    listed = %{
      kind: :mlp,
      names: names,
      mean: numbers(50, 1),
      sd: List.duplicate(1.0, 50),
      w1: Enum.chunk_every(numbers(200, 2), 50),
      b1: numbers(4, 3),
      w2: numbers(4, 4),
      b2: 0.5
    }

    wide = Doppelgang.Widen.lists(listed, names, 512)
    assert Net.units(wide) == 512

    whole = %{
      decks: %{"a" => Map.put(wide, :student, %{target: Net.rounded(wide)})},
      notes: ["x", {1, 2}]
    }

    Net.write(path, whole)
    assert Net.read!(path) == whole
    # 508 units nobody uses yet take no room.
    assert File.stat!(path).size < 8_000
    # A network of before, its numbers as lists, is read packed.
    File.write!(path, :erlang.term_to_binary(listed))
    old = Net.read!(path)
    assert old == Net.pack(listed)
    x = numbers(50, 7)
    assert_in_delta Value.predict(old, x), Value.predict(listed, x), 1.0e-6
    assert_in_delta Value.predict(wide, x), Value.predict(listed, x), 1.0e-6
  end

  test "every network's size is said in one place" do
    assert Value.units() == NetSizes.units(:position)
    assert Enum.all?(NetSizes.all(), fn {_, units} -> units > 0 end)
  end
end
