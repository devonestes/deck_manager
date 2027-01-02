defmodule Doppelgang.CardNet do
  @moduledoc """
  The part of every network before the game that reads cards one by one (`Doppelgang.CardRows`): the same small layer for every card with
  what there is to know of it here, its units summed up over each group of cards (and of some groups the most of each unit), then a layer of
  hidden units over all groups and one number. That number is added to what the network said without it. So what a card is worth here
  depends on everything else there is, and no one tells it how.

  A network carries it as `cards:`. Until it has learned anything there are no weights (`on?/1`): the network says what it said, and
  nobody works rows out. The same part, in the same size, is in all of them: picks (`Doppelgang.PickModel`) and their timing
  (`Doppelgang.PickTiming`), the builder's choice of cards (`Doppelgang.BuildStudent`), the deck judge (`Doppelgang.DeckModel`), opening
  hands (`Doppelgang.HandModel`), what cards are worth (`Doppelgang.CardModel`), mana (`Doppelgang.ManaFit`), the router
  (`Doppelgang.DraftRouter`) and what a deck comes to (`Doppelgang.DeckChoice`). They differ in what is asked (`fit/5`).

  A network of an environment that began from nothing is `raw:` it doesn't read the inputs that were worked out by hand for it at all, only
  these (`raw?/1`).
  """

  alias Doppelgang.{CardRows, Native, Net, NetSizes, Objects}

  @none 0xFFFFFFFF
  @losses %{chance: 0, taken: 1, beats: 2, square: 3}
  # A part is taken over if it says more than this, as a share of the loss without what it learned.
  @margin 0.0005
  # More cases than this at once are drawn from, by lot.
  @most_cases 9000

  @scales CardRows.scales() |> Enum.map(&<<&1::float-32-native>>) |> IO.iodata_to_binary()

  @doc "Whether the part of `net` has learned anything it can still read."
  def on?(%{cards: %{w1: w, version: v}}) when w != nil, do: v == version()
  def on?(_net), do: false

  @doc "Whether `net` reads nothing but cards."
  def raw?(net), do: is_map(net) and Map.get(net, :raw, false)

  defp version, do: {Objects.version(), CardRows.version()}

  @doc "What the part of `net` adds to each example of `{shared, own}` (`Doppelgang.CardRows`): 0.0 before it has learned."
  def says(net, {shared, own}) do
    if on?(net), do: said(net.cards, {shared, own}), else: List.duplicate(0.0, length(own))
  end

  defp said(_part, {_, []}), do: []

  defp said(part, examples) do
    {blobs, refs, r} = packed([examples])
    Net.list(Native.cards_says(blobs, refs, r, parts(blobs), shape(part), numbers(part)))
  end

  defp parts(blobs), do: blobs |> Objects.cards_in() |> Map.to_list()

  # Every blob once, and for each example which are its own.
  defp packed(cases) do
    r =
      for({shared, own} <- cases, o <- own, do: length(shared) + length(o))
      |> Enum.max(fn -> 1 end)

    {refs, {index, _}} =
      Enum.map_reduce(cases, {%{}, 0}, fn {shared, own}, acc ->
        {shared, acc} = Enum.map_reduce(shared, acc, &number/2)

        Enum.map_reduce(own, acc, fn blobs, acc ->
          {own, acc} = Enum.map_reduce(blobs, acc, &number/2)
          refs = shared ++ own
          {for(i <- refs ++ List.duplicate(@none, r - length(refs)), do: <<i::32-native>>), acc}
        end)
      end)

    blobs = index |> Enum.sort_by(&elem(&1, 1)) |> Enum.map(&elem(&1, 0))
    {blobs, IO.iodata_to_binary(refs), r}
  end

  defp number(blob, {index, n}) do
    case index do
      %{^blob => i} -> {i, {index, n}}
      _ -> {n, {Map.put(index, blob, n), n + 1}}
    end
  end

  defp shape(%{b1: b1, bias: bias}),
    do: {size(b1), Objects.width(), size(bias), length(CardRows.groups()), CardRows.most()}

  defp size(b), do: div(byte_size(b), 4)
  defp numbers(p), do: {p.embed, p.bias, p.w1, p.b1, p.w2, p.b2, @scales}

  ## Learning

  @doc """
  `net` with its part carried on by `taught`, as it was when it told `held` best: `{net, {loss before, after}}`, or `{net, nil}` if it
  learned nothing that holds. A case is `{examples, base, target, weight}`: `examples` `{shared, own}`, and of each what the network says without
  the part and what should be said. `loss` is what is asked: `:chance` (each example's target is a chance), `:taken` (one of a case is
  taken, the targets how likely each), `:beats` (the first of two beats the second, its target how likely) or `:square`.
  Options: `:by` (everything said is multiplied by it before it is judged, 1.0), `:epochs` (12), `:rate`, `:batch` (cases, 64), `:seed`, `:least` (60
  cases), `:margin`.
  """
  def fit(net, taught, held, loss, opts \\ []) do
    {taught, held} = {drawn(taught), drawn(held, div(@most_cases, 3))}

    if length(taught) < Keyword.get(opts, :least, 60) or length(held) < 12 or not Native.native?() do
      {net, nil}
    else
      part = if on?(net), do: net.cards, else: fresh(Keyword.get(opts, :seed, 1))
      {blobs, refs, r} = packed(Enum.map(taught ++ held, &elem(&1, 0)))
      examples = taught |> Enum.map(fn {{_, own}, _, _, _} -> length(own) end) |> Enum.sum()
      <<taught_refs::binary-size(examples * 4 * r), held_refs::binary>> = refs
      n = length(taught)
      batch = opts |> Keyword.get(:batch, 64) |> min(max(div(n, 12), 4))
      epoch = max(div(n, batch), 1)
      rate = Keyword.get(opts, :rate, if(on?(net), do: 0.0003, else: 0.001))

      how =
        {rate, 1.0, batch, epoch |> div(2) |> max(4) |> min(200), 6, 1,
         epoch * Keyword.get(opts, :epochs, 12), Keyword.get(opts, :seed, 1)}

      case Native.cards_fit(
             data(taught, blobs, taught_refs),
             data(held, blobs, held_refs),
             r,
             parts(blobs),
             shape(part),
             numbers(part),
             {Map.fetch!(@losses, loss), Keyword.get(opts, :by, 1.0) * 1.0},
             how
           ) do
        {{embed, bias, w1, b1, w2, b2}, before, now, _, _} ->
          if now < before - Keyword.get(opts, :margin, @margin) * abs(before) do
            part = %{part | embed: embed, bias: bias, w1: w1, b1: b1, w2: w2, b2: b2}
            {Map.put(net, :cards, rounded(part)), {before, now}}
          else
            {net, nil}
          end

        _ ->
          {net, nil}
      end
    end
  end

  @doc """
  What a turn teaches a network's part, after the rest of it was fitted: `old` is the network before the turn, `new` it with the rest
  carried on (or `old` itself). `taught` and `held` are rows `%{see:, target:, weight:}`: `see` gives the examples of a case
  (`fn -> {shared, own} end`), `target` what should be said of them, or a function that makes it of what `old` said of them as a whole. `base`
  says what a network says without its part (`fn net, rows -> [numbers of each case] end`). Options as for `fit/5`.

  `{network, nil | {loss before, after}}`: of the new rest with the part carried on and, if that tells the held-out cases worse than all of
  it did before the turn, the old rest with the part carried on, never less than it knew.
  """
  def learn(old, new, {taught, held}, base, loss, opts \\ []) do
    {taught, held} = {drawn(taught), drawn(held, div(@most_cases, 3))}

    if length(taught) < Keyword.get(opts, :least, 60) or
         length(held) < Keyword.get(opts, :least_held, 12) or not Native.native?() do
      {new, nil}
    else
      by = Keyword.get(opts, :by, 1.0)

      {taught, held} = {ready(taught, old, base, by), ready(held, old, base, by)}

      cases = fn rows, net ->
        for {row, said} <- Enum.zip(rows, base.(net, rows)),
            do: {row.see, said, row.target, row.weight}
      end

      {net, info} = fit(new, cases.(taught, new), cases.(held, new), loss, opts)

      if on?(old) and new != old do
        was = loss(old, cases.(held, old), loss, by)
        now = if info, do: elem(info, 1), else: loss(net, cases.(held, new), loss, by)

        if was != nil and now != nil and now > was,
          do: fit(old, cases.(taught, old), cases.(held, old), loss, opts),
          else: {net, info}
      else
        {net, info}
      end
    end
  end

  # The rows with their examples looked at and what should be said of them settled.
  defp ready(rows, old, base, by) do
    rows = Enum.map(rows, &%{&1 | see: &1.see.()})

    if Enum.any?(rows, &is_function(&1.target)) do
      for {row, said} <- Enum.zip(rows, base.(old, rows)) do
        z = Enum.zip_with(said, says(old, row.see), &(by * (&1 + &2)))
        %{row | target: row.target.(z)}
      end
    else
      rows
    end
  end

  @doc """
  What to say of a pack of which a network said `z`, when the draft that took its card `i` went `weight` better than usual
  (`Doppelgang.PickModel.moved/3`): its chances moved by so much towards that card, or away from it.
  """
  def moved(z, i, weight) do
    top = Enum.max(z)
    e = Enum.map(z, &:math.exp(&1 - top))
    sum = Enum.sum(e)

    target =
      for {x, j} <- Enum.with_index(e) do
        p = x / sum
        max(p + weight * (if(j == i, do: 1.0, else: 0.0) - p), 0.0)
      end

    all = max(Enum.sum(target), 1.0e-6)
    Enum.map(target, &(&1 / all))
  end

  @doc "`net` knowing at which place and for whose card worths (`Doppelgang.CardRows.about/2`) it is asked."
  def at(nil, _place, _ratings), do: nil
  def at(net, place, ratings), do: Map.put(net, :reads, {place, ratings})

  @doc "As `at/3`, for a network that is only asked: one whose part has nothing to say stays as it is."
  def asked(net, place, ratings), do: if(on?(net), do: at(net, place, ratings), else: net)

  @doc "What is known of cards where `net` is asked (`at/3`)."
  def about(net) do
    {place, ratings} = Map.get(net, :reads) || {nil, nil}
    CardRows.about(place, ratings)
  end

  @doc "How badly `net` with its part tells `cases` (`fit/5`): the loss a case, nil if it can't be told."
  def loss(net, cases, loss, by \\ 1.0) do
    part = if on?(net), do: net.cards, else: fresh()
    {blobs, refs, r} = packed(Enum.map(cases, &elem(&1, 0)))
    data = data(cases, blobs, refs)
    asked = {Map.fetch!(@losses, loss), by * 1.0}
    how = {0.001, 0.0, 1, 1, 1, 0, 0, 1}

    case Native.cards_fit(data, data, r, parts(blobs), shape(part), numbers(part), asked, how) do
      {_, before, _, _, _} -> before
      _ -> nil
    end
  end

  # (Fewer, if there are more than are needed: the same ones every time.)
  defp drawn(cases, most \\ @most_cases) do
    if length(cases) <= most do
      cases
    else
      cases
      |> Enum.with_index()
      |> Enum.sort_by(fn {_, i} -> :erlang.phash2({i, :case}) end)
      |> Enum.take(most)
      |> Enum.map(&elem(&1, 0))
    end
  end

  defp data(cases, blobs, refs) do
    join = fn at -> cases |> Enum.map(&elem(&1, at)) |> Net.floats() end
    sizes = for {{_, own}, _, _, _} <- cases, into: <<>>, do: <<length(own)::32-native>>
    {blobs, refs, sizes, join.(1), join.(2), join.(3)}
  end

  @doc "A part that says nothing yet, each unit another mix of the facts: what a first fit begins with."
  def fresh(seed \\ 1) do
    {e, h} = {NetSizes.units(:card_seen), NetSizes.units(:cards)}
    pools = (length(CardRows.groups()) + CardRows.most()) * e
    zeros = &:binary.copy(<<0::32>>, &1)

    %{
      kind: :cards,
      version: version(),
      embed: random(Objects.width() * e, 0.15, {seed, 1}),
      bias: zeros.(e),
      w1: random(pools * h, :math.sqrt(2 / pools), {seed, 2}),
      b1: zeros.(h),
      w2: zeros.(h),
      b2: zeros.(1)
    }
  end

  defp random(n, spread, seed) do
    {xs, _} =
      Enum.map_reduce(1..n, :rand.seed_s(:exsss, :erlang.phash2(seed)), fn _, rng ->
        {x, rng} = :rand.normal_s(rng)
        {<<spread * x::float-32-native>>, rng}
      end)

    IO.iodata_to_binary(xs)
  end

  @doc "`net` with the part of `other`, if its own hasn't learned anything yet."
  def begun(net, other),
    do: if(on?(net) or not on?(other), do: net, else: Map.put(net, :cards, other.cards))

  @doc "`net` whose part says `by` times what it said."
  def times(net, by) do
    if on?(net) and by != 1.0 do
      scaled = fn b ->
        for <<x::float-32-native <- b>>, into: <<>>, do: <<x * by::float-32-native>>
      end

      update_in(net.cards, &%{&1 | w2: scaled.(&1.w2), b2: scaled.(&1.b2)})
    else
      net
    end
  end

  @doc "`new`, fitted without its part, with that of `old` and whether it is raw."
  def carry(new, old) when is_map(new) and is_map(old),
    do: Map.merge(new, Map.take(old, [:cards, :raw, :reads]))

  def carry(new, _old), do: new

  ## Files

  defp rounded(part) do
    round = &(&1 |> Native.half_many(0) |> Native.half_many(1))
    %{part | embed: round.(part.embed), w1: round.(part.w1)}
  end

  @doc "The part as a file has it, losing nothing, and back (`full/1`)."
  def slim(%{embed: embed, w1: w1} = part) when is_binary(embed) do
    small = fn b ->
      half = Native.half_many(b, 0)
      if Native.half_many(half, 1) == b, do: {:half, half}, else: {:whole, b}
    end

    %{part | embed: small.(embed), w1: small.(w1)}
  end

  def slim(part), do: part

  def full(%{embed: {_, _} = embed, w1: w1} = part) do
    large = fn
      {:half, b} -> Native.half_many(b, 1)
      {:whole, b} -> b
    end

    %{part | embed: large.(embed), w1: large.(w1)}
  end

  def full(part), do: part

  @doc "`net` with its part small, or as it was: for networks whose files don't go through `Doppelgang.Net`."
  def packed_for_file(net) do
    net = bare(net)
    with(%{cards: part} <- net, do: %{net | cards: slim(part)})
  end

  @doc "`net` without the card worths it was asked with (`at/3`), which aren't its own; where it is asked it still knows."
  def bare(%{reads: {place, _}} = net),
    do: if(on?(net), do: %{net | reads: {place, nil}}, else: Map.delete(net, :reads))

  def bare(net), do: net

  def from_file(net), do: with(%{cards: part} <- net, do: %{net | cards: full(part)})
end
