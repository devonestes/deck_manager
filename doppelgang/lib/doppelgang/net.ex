defmodule Doppelgang.Net do
  @moduledoc """
  A network of one hidden layer as the agents keep it: a map whose numbers (`mean`, `sd`, `w1` a row a unit, `b1`, `w2`
  and, if it has one, `u`) are binaries of 32-bit floats, `b2` a number and `clip` how far from 0 a scaled input may be
  (none: as far as it likes). As lists of numbers 512 units would be eight times as large, and copied to every process.

  Networks saved as lists are read as they are (`pack/1`), and `unpack/1` gives the lists to look at.

  A file has them smaller (`slim/1`, `full/1`), losing nothing: the weights as 16-bit floats, to which a fit rounds them
  (`rounded/1`), and the units a network was widened by and hasn't used yet (`spare/2`) only as their number.
  """

  alias Doppelgang.{CardNet, Native, ObjectNet}

  @vectors [:mean, :sd, :w1, :b1, :w2, :u]

  @doc "`net` with its numbers as binaries."
  def pack(net) do
    Enum.reduce(@vectors, net, fn key, net ->
      case net do
        %{^key => list} when is_list(list) -> Map.put(net, key, floats(list))
        _ -> net
      end
    end)
  end

  @doc "`net` with its numbers as lists, `w1` one of every unit's weights."
  def unpack(%{w1: w1} = net) do
    k = width(net)

    net =
      Enum.reduce(@vectors -- [:w1], net, fn key, net ->
        case net do
          %{^key => b} when is_binary(b) -> Map.put(net, key, list(b))
          _ -> net
        end
      end)

    if is_binary(w1),
      do: %{net | w1: for(<<row::binary-size(k * 4) <- w1>>, do: list(row))},
      else: net
  end

  @doc "How many inputs `net` reads."
  def width(%{mean: mean}), do: size(mean)

  @doc "How many hidden units `net` has."
  def units(%{b1: b1}), do: size(b1)

  @doc "Whether any hidden unit of `net` that counts (its output weight isn't 0) reads its input `i` (from 0)."
  def reads?(%{w1: w1, w2: w2} = net, i) when is_binary(w1) do
    row = 4 * width(net)
    weight = fn b, at -> with(<<x::float-32-native>> <- binary_part(b, at, 4), do: x) end

    Enum.any?(
      0..(units(net) - 1),
      &(weight.(w1, &1 * row + 4 * i) != 0.0 and weight.(w2, 4 * &1) != 0.0)
    )
  end

  def reads?(%{w1: rows, w2: w2}, i),
    do: rows |> Enum.zip(w2) |> Enum.any?(fn {row, w} -> w != 0.0 and Enum.at(row, i) != 0.0 end)

  defp size(b) when is_binary(b), do: div(byte_size(b), 4)
  defp size(list), do: length(list)

  @doc "What `net` says of the inputs `x` (a list): the sum before any sigmoid."
  def says(net, x) do
    [out] =
      Native.run(
        x,
        1,
        {width(net), units(net), 1},
        0,
        clip(net),
        {net.mean, net.sd, net.w1, net.b1, net.w2, number(Map.get(net, :b2, 0.0)),
         Map.get(net, :u) || <<>>}
      )

    out
  end

  @doc "The logits `net` gives the rows of `rows` (binaries; `half` 1 if of 16-bit floats), a binary of floats; `objects` are each row's (`Doppelgang.Objects.pack/1`), for a network that reads them."
  def score(net, rows, half \\ 0, objects \\ nil) do
    net = pack(net)

    if ObjectNet.on?(net),
      do: ObjectNet.score(net, rows, half, objects),
      else: plain(net, rows, half)
  end

  defp plain(net, rows, half) do
    Native.score(
      rows,
      half,
      {width(net), units(net)},
      clip(net),
      {net.mean, net.sd, net.w1, net.b1, net.w2, number(net.b2)}
    )
  end

  @doc "How far from 0 a scaled input of `net` may be, 0.0 for as far as it likes."
  def clip(net), do: Map.get(net, :clip) || 0.0

  @doc "Binary to list."
  def list(b) when is_binary(b), do: for(<<x::float-32-native <- b>>, do: x)
  def list(l) when is_list(l), do: l

  @doc "Numbers, nested as they like, as a binary of 32-bit floats."
  def floats(b) when is_binary(b), do: b
  def floats(l), do: IO.iodata_to_binary(floats_of(l))

  defp floats_of([]), do: []
  defp floats_of([x | rest]) when is_number(x), do: [number(x) | floats_of(rest)]
  defp floats_of([l | rest]), do: [floats_of(l) | floats_of(rest)]

  defp number(x), do: <<x::float-32-native>>

  @doc "`net` with the weights of its inputs as 16-bit floats would have them: what is saved is then what played."
  def rounded(net) do
    net = pack(net)
    net = %{net | w1: net.w1 |> Native.half_many(0) |> Native.half_many(1)}
    if own = net[:objects], do: %{net | objects: ObjectNet.rounded(own)}, else: net
  end

  @doc "The random weights of `rows` units more that read `k` inputs: always the same."
  def spare(rows, k, seed \\ 43) do
    key = {__MODULE__, :spare, rows, k, seed}

    case :persistent_term.get(key, nil) do
      nil ->
        spread = :math.sqrt(2 / k)

        {fresh, _} =
          Enum.map_reduce(1..(rows * k), :rand.seed_s(:exsss, {k, rows, seed}), fn _, rng ->
            {x, rng} = :rand.normal_s(rng)
            {<<x * spread::float-16-native>>, rng}
          end)

        fresh = fresh |> IO.iodata_to_binary() |> Native.half_many(1)
        :persistent_term.put(key, fresh)
        fresh

      fresh ->
        fresh
    end
  end

  @doc "As `spare/3`, a list for each unit of its weights, `reach` their spread."
  def spare_rows(rows, _k, _reach) when rows <= 0, do: []

  def spare_rows(rows, k, reach) do
    by = reach * :math.sqrt(k / 2)
    for <<row::binary-size(k * 4) <- spare(rows, k)>>, do: for(x <- list(row), do: x * by)
  end

  ## Files

  @doc "`term` with every network in it as small as it can be kept without losing anything."
  def slim(%_{} = struct), do: struct

  def slim(%{kind: :cards} = part), do: CardNet.slim(part)

  def slim(%{w1: w1, w2: w2} = net) when is_binary(w1) and is_binary(w2) do
    h = size(w2)
    k = div(size(w1), h)
    idle = idle(w2, Map.get(net, :b1) || w2, h)

    {w1, spare} =
      with true <- idle > 0,
           {used, rest} = split(w1, (h - idle) * k),
           true <- rest == spare(idle, k) do
        {used, idle}
      else
        _ -> {w1, 0}
      end

    half = Native.half_many(w1, 0)

    w1 =
      if Native.half_many(half, 1) == w1,
        do: {:half, half, spare, k},
        else: {:whole, w1, spare, k}

    net
    |> Map.put(:w1, w1)
    |> Map.new(fn {key, v} -> {key, if(key == :w1, do: v, else: slim(v))} end)
  end

  def slim(%{embed: _, w: _} = objects), do: ObjectNet.slim(objects)
  def slim(%{} = map), do: Map.new(map, fn {k, v} -> {k, slim(v)} end)
  def slim([x | _] = list) when is_map(x) or is_tuple(x), do: Enum.map(list, &slim/1)
  def slim(other), do: other

  @doc "What `slim/1` made small, as it was; networks kept as lists packed."
  def full(%_{} = struct), do: struct

  def full(%{kind: :cards} = part), do: CardNet.full(part)

  def full(%{w1: {kind, w1, spare, k}} = net) when kind in [:half, :whole] do
    w1 = if kind == :half, do: Native.half_many(w1, 1), else: w1
    w1 = if spare > 0, do: w1 <> spare(spare, k), else: w1
    full(%{net | w1: w1})
  end

  def full(%{kind: kind, w1: w1} = net) when kind in [:mlp, :deck_mlp, :pick_timing] do
    net = if is_list(w1), do: pack(net), else: net
    Map.new(net, fn {k, v} -> {k, full(v)} end)
  end

  def full(%{embed: _, w: _} = objects), do: ObjectNet.full(objects)
  def full(%{} = map), do: Map.new(map, fn {k, v} -> {k, full(v)} end)
  def full([x | _] = list) when is_map(x) or is_tuple(x), do: Enum.map(list, &full/1)
  def full(other), do: other

  @doc "Writes `term` to `path`, its networks small (`slim/1`)."
  def write(path, term) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, term |> slim() |> :erlang.term_to_binary([:compressed]))
  end

  @doc "What is in the file `path`, its networks ready to play."
  def read!(path), do: path |> File.read!() |> :erlang.binary_to_term() |> full()

  # How many units at the end nothing listens to.
  defp idle(w2, b1, h), do: idle(w2, b1, h, 0)
  defp idle(_w2, _b1, h, n) when n == h, do: n

  defp idle(w2, b1, h, n) do
    at = 4 * (h - n - 1)

    if zero?(binary_part(w2, at, 4)) and zero?(binary_part(b1, at, 4)),
      do: idle(w2, b1, h, n + 1),
      else: n
  end

  defp zero?(<<x::float-32-native>>), do: x == 0.0

  defp split(b, floats),
    do: {binary_part(b, 0, 4 * floats), binary_part(b, 4 * floats, byte_size(b) - 4 * floats)}
end
