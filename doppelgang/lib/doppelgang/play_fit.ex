defmodule Doppelgang.PlayFit do
  @moduledoc """
  What the play networks (the judge of positions, `Doppelgang.Value`, and the rankers of options it carries,
  `Doppelgang.Agents.Student`) learn from practice games: from all types' games together first, then each type's own.

  How a game stands, and what a play is worth in it, is mostly the same for all decks; a type alone has a tenth of the
  games. A network new from two turns of everybody's games judged games it hadn't seen better than those that had
  learned from their own type's for days, and options too. So there is one network for all types (`common`), which goes on from
  turn to turn; each type's own goes on from it, or stays what it was, whichever says games held out of its own type's
  best. In the end every type has its own.

  Older turns' games are still good to learn from: they are kept (`keep/2`), and of those before the newest every other
  position is read. Positions next to each other in a game say much the same, so of a side's only every third is kept.
  """

  alias Doppelgang.Agents.Student
  alias Doppelgang.{Value, WholeDeck}

  @every 3
  @rate 0.001
  @epochs 40
  @smooth 0.5
  @hidden_times 10
  # Fits over other draws of a type's own games, averaged; everybody's are enough for one.
  @fits 5
  # The least a type's games held out must be, in positions, to tell two networks apart by.
  @least 20

  @doc """
  What of a turn's practice is kept to learn from: `games`, `[{pod, [{type id, pack}]}]` (`Doppelgang.Value.pack/1`), and `labels`
  of options, `%{id => [{piece, features, value, pod}]}`. `%{id => %{packs: [{pod, pack}], labels: [{pod, piece, features as binary, value}]}}`.
  """
  def keep(games, labels) do
    packs =
      for {pod, positions} <- games, {id, pack} <- positions, pack.n > 0 do
        {id, {pod, pack |> thinned() |> Map.delete(:thinned)}}
      end
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    ids = Enum.uniq(Map.keys(packs) ++ Map.keys(labels))

    Map.new(ids, fn id ->
      rows = for {piece, x, v, pod} <- labels[id] || [], do: {pod, piece, floats(x), v}
      {id, %{packs: packs[id] || [], labels: rows}}
    end)
  end

  @doc "The positions of a game's sides that are learned from, `[{type id, pack}]` or one `pack`; those that were thinned before as they are."
  def thinned(sides) when is_list(sides), do: for({id, pack} <- sides, do: {id, thinned(pack)})
  def thinned(%{thinned: true} = pack), do: pack
  def thinned(pack), do: pack |> thin(@every) |> Map.put(:thinned, true)

  @doc "Every `k`th position of a side's `pack`, the last of the game (its first row) among them."
  def thin(%{n: n} = pack, _k) when n == 0, do: pack

  def thin(%{x: x, y: y, n: n}, k) do
    width = div(byte_size(x), n)
    rows = 0..(n - 1)//k

    %{
      x: for(i <- rows, into: <<>>, do: binary_part(x, i * width, width)),
      y: for(i <- rows, into: <<>>, do: binary_part(y, i * 4, 4)),
      n: Enum.count(rows)
    }
  end

  @doc """
  The networks of all types after `turns` (`keep/2`, the newest first): `olds` as they were (`%{id => network}`), `common` that of all
  types or nil. `%{common:, nets: %{id => network}, notes: %{id => text}, note:}`.
  """
  def learn(olds, common, turns) do
    width = olds |> Map.values() |> hd() |> Map.fetch!(:mean) |> length()
    # Games from when the inputs were others say nothing to these networks.
    turns = Enum.map(turns, &of_width(&1, width))
    common = if common && length(common.mean) == width, do: common

    sides =
      for {turn, age} <- Enum.with_index(turns),
          {_, %{packs: packs}} <- turn,
          p <- packs,
          do: aged(p, age)

    {all, all_note} = everybody(common, sides, olds)

    labels = for turn <- turns, {_, %{labels: ls}} <- turn, l <- ls, do: l
    students = students(common[:student] || %{}, olds, labels)

    learned =
      Map.new(olds, fn {id, old} ->
        own =
          for {turn, age} <- Enum.with_index(turns),
              p <- get_in(turn, [id, :packs]) || [],
              do: aged(p, age)

        {net, note} = own(old, all, own)
        labels = for turn <- turns, l <- get_in(turn, [id, :labels]) || [], do: l
        {options, options_note} = options(old[:student] || %{}, students, labels)

        # What else the old one carries (its place, what it has counted) stays.
        net =
          old
          |> Map.merge(Map.take(net, [:mean, :sd, :w1, :b1, :w2, :b2, :names]))
          |> Map.put(:student, options)

        {id, {net, "positions #{note}, options #{options_note}"}}
      end)

    %{
      common: all && Map.put(all, :student, students),
      nets: Map.new(learned, fn {id, {net, _}} -> {id, net} end),
      notes: Map.new(learned, fn {id, {_, note}} -> {id, note} end),
      note: all_note
    }
  end

  defp of_width(turn, width) do
    Map.new(turn, fn {id, t} ->
      {id,
       %{
         t
         | packs:
             Enum.filter(t.packs, fn {_, p} -> p.n == 0 or byte_size(p.x) == p.n * width * 4 end)
       }}
    end)
  end

  defp aged({pod, pack}, 0), do: {pod, pack}
  defp aged({pod, pack}, _age), do: {pod, thin(pack, 2)}

  # The network of all types: on from the last turn's, on from the average of the types' own (they come from one network, so
  # what each learned beside it adds up), and new from nothing; the best one on the drafts held out.
  defp everybody(common, sides, olds) do
    {he, tr} = split(sides)
    held = Value.join(he)

    if tr == [] or held.n < @least do
      {common, "too few games"}
    else
      starts =
        for {what, net} <- [common: common, average: average(olds)], net != nil, do: {what, net}

      on = for {what, net} <- starts, do: {"on from the #{what}", fit(net, tr, held, 1)}

      options =
        for {what, net} <- starts ++ on ++ [{"new", fit(nil, tr, held, 1)}],
            do: {what, net, loss(net, held)}

      {what, net, _} = Enum.min_by(options, &elem(&1, 2))
      like = Map.take(hd(Map.values(olds)), [:archetype])

      {Map.merge(like, net),
       "#{length(tr)} sides, #{Enum.map_join(options, ", ", fn {w, _, l} -> "#{w} #{r3(l)}" end)}: #{what}"}
    end
  end

  # Nil when they aren't of one shape.
  defp average(olds) do
    nets = Map.values(olds)
    shape = &{length(&1.mean), length(&1.w1), Map.get(&1, :names)}

    if length(nets) > 1 and nets |> Enum.uniq_by(shape) |> length() == 1,
      do:
        nets
        |> Value.average()
        |> Map.take([:kind, :mean, :sd, :w1, :b1, :w2, :b2, :names, :archetype])
  end

  # A type's own: as it was, everybody's, or on from everybody's by its own games.
  defp own(old, nil, _sides), do: {old, "as they were"}

  defp own(old, all, sides) do
    {he, tr} = split(sides)
    held = Value.join(he)

    if held.n < @least do
      {all, "everybody's, too few games of its own"}
    else
      own = if length(tr) < 10, do: all, else: fit(all, tr, held, @fits)

      options =
        for {what, net} <- [before: old, all: all, own: own], do: {what, net, loss(net, held)}

      {what, net, _} = Enum.min_by(options, &elem(&1, 2))
      {net, "#{Enum.map_join(options, ", ", fn {w, _, l} -> "#{w} #{r3(l)}" end)}: #{what}"}
    end
  end

  defp fit(start, sides, held, fits) do
    packs = Enum.map(sides, &elem(&1, 1))

    base =
      if start,
        do: [start: Map.take(start, [:mean, :sd, :w1, :b1, :w2, :b2, :names])],
        else: [hidden: Value.units()]

    opts =
      [
        model: :mlp,
        epochs: @epochs,
        rate: @rate,
        validation: held,
        decay_inputs: Value.hidden_penalty(Value.width(held), @hidden_times)
      ] ++ base

    for k <- 1..fits do
      drawn = if fits == 1, do: packs, else: again(packs, k)
      data = if start, do: Value.smoothed(drawn, start, @smooth), else: Value.join(drawn)
      net = Value.train(data, [seed: k] ++ opts)
      # A fit's tensors are only freed when the process that dropped them is swept.
      :erlang.garbage_collect()
      net
    end
    |> Value.average()
  end

  defp again(packs, k) do
    all = List.to_tuple(packs)
    n = tuple_size(all)

    {drawn, _} =
      Enum.map_reduce(1..n, :rand.seed_s(:exsss, {k, n, 17}), fn _, rng ->
        {i, rng} = :rand.uniform_s(n, rng)
        {elem(all, i - 1), rng}
      end)

    drawn
  end

  ## Options

  # Everybody's rankers, for each kind of choice on from the last turn's or from the average of the types' own, as for positions.
  defp students(common, olds, labels) do
    rows = rows(labels)
    held = rows |> Enum.filter(&elem(&1, 3)) |> Enum.group_by(&elem(&1, 0))

    ways =
      for start <- [common, averages(olds)],
          start != %{},
          do: Map.merge(start, Student.train(rows, 200, start))

    ways = if ways == [], do: [Student.train(rows, 200, %{})], else: ways

    for piece <- ways |> Enum.flat_map(&Map.keys/1) |> Enum.uniq(), into: %{} do
      nets = for way <- ways, net = way[piece], do: net
      h = held[piece] || []

      {piece, if(length(h) < @least, do: hd(nets), else: Enum.min_by(nets, &Student.loss(&1, h)))}
    end
  end

  defp averages(olds) do
    students = for {_, %{student: %{} = student}} <- olds, do: student

    for piece <- students |> Enum.flat_map(&Map.keys/1) |> Enum.uniq(),
        nets = for(s <- students, net = s[piece], do: net),
        nets |> Enum.uniq_by(&{length(&1.mean), length(&1.w1)}) |> length() == 1,
        into: %{},
        do: {piece, Value.average(nets)}
  end

  # A type's: as they were, everybody's, or on from everybody's by its own, for each kind of choice the best on those held out.
  defp options(old, all, labels) do
    rows = rows(labels)
    own = Student.train(rows, 200, all)
    held = rows |> Enum.filter(&elem(&1, 3)) |> Enum.group_by(&elem(&1, 0))

    chosen =
      for piece <- Enum.uniq(Map.keys(old) ++ Map.keys(all)) do
        nets =
          for {what, net} <- [before: old[piece], all: all[piece], own: own[piece]],
              net != nil,
              do: {what, net}

        case held[piece] do
          [_ | _] = h when length(h) >= @least ->
            scored = for {what, net} <- nets, do: {what, net, Student.loss(net, h)}
            {what, net, now} = Enum.min_by(scored, &elem(&1, 2))
            {_, _, was} = hd(scored)
            {piece, net, if(what != :before, do: "#{piece} #{r3(was)} -> #{r3(now)} (#{what})")}

          _ ->
            # Too few of its own to tell: everybody's has seen more.
            {_, net} = List.keyfind(nets, :all, 0, hd(nets))
            {piece, net, nil}
        end
      end

    notes = for {_, _, note} <- chosen, note != nil, do: note

    {Map.new(chosen, fn {piece, net, _} -> {piece, net} end),
     "#{length(rows)} labels, " <>
       if(notes == [], do: "as they were", else: Enum.join(notes, ", "))}
  end

  defp rows(labels),
    do: for({pod, piece, x, v} <- labels, do: {piece, x, v, WholeDeck.held?(pod)})

  ## Small things

  defp split(sides) do
    {he, tr} = Enum.split_with(sides, fn {pod, _} -> WholeDeck.held?(pod) end)
    {Enum.map(he, &elem(&1, 1)), tr}
  end

  defp loss(net, held), do: Value.evaluate(net, held).log_loss
  defp floats(x) when is_binary(x), do: x
  defp floats(x), do: for(f <- x, into: <<>>, do: <<f * 1.0::float-32-native>>)
  defp r3(x), do: Float.round(x * 1.0, 3)
end
