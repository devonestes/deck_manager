defmodule Doppelgang.ObjectNet do
  @moduledoc """
  The part of a network that reads objects one by one (`Doppelgang.Objects`): the same small layer for every object, its units summed up over
  each group (and, of both battlefields, the most of each unit). What comes of it are more inputs of the network's own hidden layer, so
  what an object is worth depends on everything else there is, and is learned.

  A network carries it as `objects:`, `%{kind: :position | :option, version:, units:, embed:, bias:, w:}`. Until it has
  learned from games with objects `w` is nil: it says what it said without them, and nobody works the rows out (`on?/1`).
  """

  alias Doppelgang.{Native, Net, NetSizes, Objects}

  # Groups whose most is read besides their sum: both battlefields.
  @most 2

  @doc "`net` with the part, one that says nothing yet if it has none (or one of other facts)."
  def widen(net, kind) do
    version = Objects.version()

    case net[:objects] do
      %{version: ^version, kind: ^kind, w: w} = own when w != nil ->
        missing = Net.units(net) * pools(own) * 4 - byte_size(w)

        if missing > 0,
          do: %{net | objects: %{own | w: w <> :binary.copy(<<0>>, missing)}},
          else: net

      _ ->
        Map.put(net, :objects, fresh(kind))
    end
  end

  @doc "A part that has learned nothing."
  def fresh(kind) do
    units = NetSizes.units(if kind == :position, do: :object, else: :object_option)
    %{kind: kind, version: Objects.version(), units: units, embed: nil, bias: nil, w: nil}
  end

  @doc "Whether `net` reads objects by now."
  def on?(%{objects: %{w: w, version: v}}) when w != nil, do: v == Objects.version()
  def on?(_net), do: false

  @doc "What must be the same in networks for their average to mean anything."
  def shape(%{objects: %{w: w} = o}) when w != nil, do: Map.take(o, [:kind, :version, :units])
  def shape(_net), do: nil

  defp groups(kind), do: length(Objects.groups(kind))
  defp pools(%{kind: kind, units: e}), do: (groups(kind) + @most) * e

  @doc "What `net` says of the plain inputs `x` and the objects `rows`, before any sigmoid."
  def says(%{objects: own} = net, x, rows),
    do: Native.set_says(x, rows, shape_of(net, own), Net.clip(net), numbers(net), set(own))

  @doc "As `Doppelgang.Net.score/3` with the objects of every row (`blobs`; nil: none are known)."
  def score(%{objects: own} = net, rows, half, blobs) do
    blobs = blobs || none(rows, half, Net.width(net))
    cards = blobs |> Objects.cards_in() |> Map.to_list()

    Native.set_score(
      {rows, blobs},
      half,
      cards,
      shape_of(net, own),
      Net.clip(net),
      numbers(net),
      set(own)
    )
  end

  defp none(rows, half, k) do
    bytes = rows |> Enum.map(&byte_size/1) |> Enum.sum()
    List.duplicate(<<>>, div(bytes, k * if(half == 1, do: 2, else: 4)))
  end

  @doc """
  `start` carried on by rows with objects (`Doppelgang.Native.set_fit/10`; the last two arguments as there): `{network, loss after}` or nil.
  """
  def fit(start, {rows, y, blobs}, {held, held_y, held_blobs}, half, dear, opts) do
    own = begun(start.objects, Net.units(start), elem(opts, 7))
    cards = (blobs ++ held_blobs) |> Objects.cards_in() |> Map.to_list()

    case Native.set_fit(
           {rows, y, blobs},
           {held, held_y, held_blobs},
           half,
           cards,
           shape_of(start, own),
           Net.clip(start),
           numbers(start),
           set(own),
           dear,
           opts
         ) do
      {{w1, b1, w2, <<b2::float-32-native>>}, {embed, bias, w}, _, loss, _, _} ->
        own = %{own | embed: embed, bias: bias, w: w}
        {%{start | w1: w1, b1: b1, w2: w2, b2: b2, objects: own}, loss}

      _ ->
        nil
    end
  end

  defp begun(%{w: w} = own, _units, _seed) when w != nil, do: own

  # New: each unit another mix of the facts, and nothing said of them yet.
  defp begun(%{units: e} = own, units, seed) do
    {embed, _} =
      Enum.map_reduce(1..(Objects.width() * e), :rand.seed_s(:exsss, {seed, e, 61}), fn _, rng ->
        {x, rng} = :rand.normal_s(rng)
        {<<0.15 * x::float-32-native>>, rng}
      end)

    zeros = &:binary.copy(<<0::32>>, &1)
    %{own | embed: IO.iodata_to_binary(embed), bias: zeros.(e), w: zeros.(units * pools(own))}
  end

  defp shape_of(net, %{units: e, kind: kind}),
    do: {Net.width(net), Net.units(net), Objects.width(), e, groups(kind), @most}

  defp numbers(net), do: {net.mean, net.sd, net.w1, net.b1, net.w2, Net.floats([net.b2])}
  defp set(%{kind: :position} = own), do: {own.embed, own.bias, own.w, scales(:position)}
  defp set(own), do: {own.embed, own.bias, own.w, scales(:option)}

  for kind <- [:position, :option] do
    @numbers Objects.scales()
             |> Enum.take(length(Objects.groups(kind)))
             |> Enum.map(&<<&1::float-32-native>>)
             |> IO.iodata_to_binary()
    defp scales(unquote(kind)), do: @numbers
  end

  @doc "The mean of the parts of `nets`, all of one `shape/1`; the first one's if they have learned nothing."
  def average([first | _] = nets) do
    if on?(first) do
      own = first.objects

      Enum.reduce([:embed, :bias, :w], own, fn key, own ->
        [one | rest] = for n <- nets, do: Nx.from_binary(n.objects[key], :f32)
        mean = rest |> Enum.reduce(one, &Nx.add/2) |> Nx.divide(length(nets))
        Map.put(own, key, mean |> Nx.as_type(:f32) |> Nx.to_binary())
      end)
      |> rounded()
    else
      first[:objects]
    end
  end

  @doc "The part with its weights as 16-bit floats would have them (`Doppelgang.Net.rounded/1`)."
  def rounded(%{w: w} = own) when w != nil do
    round = &(&1 |> Native.half_many(0) |> Native.half_many(1))
    %{own | embed: round.(own.embed), w: round.(w)}
  end

  def rounded(own), do: own

  @doc "The part as a file has it, losing nothing, and back (`full/1`)."
  def slim(%{w: w, embed: embed} = own) when is_binary(w) do
    small = fn b ->
      half = Native.half_many(b, 0)
      if Native.half_many(half, 1) == b, do: {:half, half}, else: {:whole, b}
    end

    %{own | embed: small.(embed), w: small.(w)}
  end

  def slim(own), do: own

  def full(%{w: {_, _} = w, embed: embed} = own) do
    large = fn
      {:half, b} -> Native.half_many(b, 1)
      {:whole, b} -> b
    end

    %{own | embed: large.(embed), w: large.(w)}
  end

  def full(own), do: own
end
