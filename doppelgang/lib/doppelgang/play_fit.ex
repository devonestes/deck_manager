defmodule Doppelgang.PlayFit do
  @moduledoc """
  What the play networks (the judge of positions, `Doppelgang.Value`, and the rankers of options it carries,
  `Doppelgang.Agents.Student`) learn from practice games: from all types' games together first, then each type's own.

  How a game stands, and what a play is worth in it, is mostly the same for all decks; a type alone has a tenth of the
  games. A network new from two turns of everybody's games judged games it hadn't seen better than those that had
  learned from their own type's for days, and options too. So there is one network for all types (`common`), which goes on from
  turn to turn; each type's own goes on from it, or stays what it was, whichever says games held out of its own type's
  best. In the end every type has its own.

  The rankers learn from lessons, whole decisions with what each option was worth (`Doppelgang.Agents.Lessons`), and are
  held against each other by how near they come to that on decisions held out. Which kinds of choice each then leads is told by
  the same decisions: where it would have chosen better than the bot did. That is a part of the network, and kept or taken back with it.

  Older turns' games are still good to learn from: they are kept (`keep/2`), and of those before the newest every other
  position is read. Positions next to each other in a game say much the same, so of a side's only every third is kept.
  """

  alias Doppelgang.Agents.{Lessons, Student}
  alias Doppelgang.{Net, ObjectNet, Objects, Value, WholeDeck, Workers}

  @every 3
  # A new network's learning rate, and one's that goes on from what it knows.
  @rate 0.001
  @on_rate 0.0003
  @epochs 40
  @smooth 0.5
  # Hidden cards are only guessed at in a game: what the networks read of them is believed less.
  @hidden_times 5
  # Fits over other draws of a type's own games, averaged; everybody's are enough for one.
  @fits 5
  # The labels a new network for a kind of choice needs.
  @enough 400
  # The least a type's games held out must be, in positions, to tell two networks apart by.
  @least 20

  @doc """
  What of a turn's practice is kept to learn from: `games`, `[{pod, [{type id, pack}]}]` (`Doppelgang.Value.pack/1`), and `labels`
  of options, `%{id => [{piece, features, what it says, pod}]}`. `%{id => %{packs: [{pod, pack}], labels: [{pod, piece, features as binary, what it says}], cards: what its objects' cards say}}`.
  """
  def keep(games, labels) do
    packs =
      for {pod, positions} <- games, {id, pack} <- positions, pack.n > 0 do
        {id, {pod, pack |> thinned() |> Map.delete(:thinned) |> Value.halved()}}
      end
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    ids = Enum.uniq(Map.keys(packs) ++ Map.keys(labels))

    Map.new(ids, fn id ->
      rows = for {piece, x, v, pod} <- labels[id] || [], do: {pod, piece, floats(x), v}
      {id, %{packs: packs[id] || [], labels: rows, cards: cards(packs[id] || [], rows)}}
    end)
  end

  # What the cards say that the objects of these games are (`Doppelgang.Objects.cards_in/1`): a file has to have them with it.
  defp cards(packs, rows) do
    (for({_, pack} <- packs, do: Value.blobs(pack)) ++
       [for({_, _, x, _} <- rows, do: Lessons.blobs(x))])
    |> Enum.concat()
    |> Objects.cards_in()
  end

  @doc "Games from a file (`keep/2`), their cards made known here."
  def known(kept) do
    for {_, %{cards: cards}} <- kept, do: Objects.know(cards)
    kept
  end

  @doc "The positions of a game's sides that are learned from, `[{type id, pack}]` or one `pack`; those that were thinned before as they are."
  def thinned(sides) when is_list(sides), do: for({id, pack} <- sides, do: {id, thinned(pack)})
  def thinned(%{thinned: true} = pack), do: pack
  def thinned(pack), do: pack |> thin(@every) |> Map.put(:thinned, true)

  @doc "Every `k`th position of a side's `pack`, the last of the game (its first row) among them."
  def thin(%{n: n} = pack, _k) when n == 0, do: pack

  def thin(%{x: x, y: y, n: n} = pack, k) do
    width = div(byte_size(x), n)
    rows = 0..(n - 1)//k

    pack
    |> Map.take([:half])
    |> Map.merge(%{
      x: for(i <- rows, into: <<>>, do: binary_part(x, i * width, width)),
      y: for(i <- rows, into: <<>>, do: binary_part(y, i * 4, 4)),
      n: Enum.count(rows)
    })
    |> Map.merge(
      with %{objects: objects} <- pack,
           do: %{objects: Enum.take_every(objects, k), facts: pack.facts},
           else: (_ -> %{})
    )
  end

  @doc """
  The networks of all types after `turns` (`keep/2`, the newest first): `olds` as they were (`%{id => network}`), `common` that of all
  types or nil. `workers` fits at once. `%{common:, nets: %{id => network}, notes: %{id => text}, note:}`.
  """
  def learn(olds, common, turns, workers \\ 1) do
    olds = Map.new(olds, fn {id, net} -> {id, Net.pack(net)} end)
    width = olds |> Map.values() |> hd() |> Net.width()
    # Games from when the inputs were others say nothing to these networks.
    turns = Enum.map(turns, &of_width(&1, width))
    common = if common && Net.width(common) == width, do: Net.pack(common)

    sides =
      for {turn, age} <- Enum.with_index(turns),
          {_, %{packs: packs}} <- turn,
          p <- packs,
          do: aged(p, age)

    starts =
      for {what, net} <- [common: common, average: average(olds)], net != nil, do: {what, net}

    {all, all_note} = everybody(starts, sides, workers)
    all = if all, do: olds |> Map.values() |> hd() |> Map.take([:archetype]) |> Map.merge(all)
    all = all || common

    labels = for turn <- turns, {_, %{labels: ls}} <- turn, l <- ls, do: l
    # (Networks of before the lessons were whole decisions are held against the same ones.)
    lessons = lessons(labels)
    students = students([common[:student] || %{}, averages(olds)], lessons, workers)

    learned =
      olds
      |> Workers.map(workers, fn {id, old} ->
        own =
          for {turn, age} <- Enum.with_index(turns),
              p <- get_in(turn, [id, :packs]) || [],
              do: aged(p, age)

        {net, note} = own(old, all, own)
        labels = for turn <- turns, l <- get_in(turn, [id, :labels]) || [], do: l

        {options, options_note} =
          options(old[:student] || %{}, students, lessons(labels), lessons)

        # What else the old one carries (its place, what it has counted) stays.
        net =
          old
          |> Map.merge(Map.take(net, [:mean, :sd, :clip, :w1, :b1, :w2, :b2, :names, :objects]))
          |> Map.put(:student, options)

        {id, {net, "positions #{note}, options #{options_note}"}}
      end)
      |> Map.new()

    %{
      common: all && Map.put(all, :student, students),
      nets: Map.new(learned, fn {id, {net, _}} -> {id, net} end),
      notes: Map.new(learned, fn {id, {_, note}} -> {id, note} end),
      note:
        "#{all_note}; #{length(lessons.groups)} decisions, #{led(students)}#{missed(labels)}; prices #{said(lessons.prices)}"
    }
  end

  # In points of winning: swing back, a thrown attacker, what could wait, a spent answer, idle, free; and what is left of the
  # margin against going another way than the rules.
  defp said(%{costs: [swing, thrown | rest], against: against, games: games}) do
    costs = Enum.map_join([swing, thrown / 3 | rest], ", ", &Float.to_string(r3(100 * &1)))
    "#{costs} (by #{games} results), margins x #{r3(against)}"
  end

  # What the games said beside the looks, where that was more than luck.
  defp missed(labels) do
    case for {kind, mean, error, n} <- Lessons.missed(labels),
             abs(mean) > 2 * error,
             do: {kind, mean, n} do
      [] ->
        ""

      found ->
        "; won more (or less) often than looked for: " <>
          Enum.map_join(found, ", ", fn {k, m, n} -> "#{k} #{r3(m)} in #{n}" end)
    end
  end

  @doc """
  One network, with its rankers of options, from the games of several environments (`turns`, as in `learn/4`, a map for each
  age, the newest first): on from each of `starts` (`[{name, network}]`, one of each environment, all reading the same) and
  new from nothing, the best on the drafts held out. Networks of different environments come from different ones, so an
  average of them would say nothing. `{network or nil, note}`.
  """
  def pool(starts, turns, workers \\ 1) do
    starts = for {what, net} <- starts, do: {what, Net.pack(net)}

    sides =
      for {turn, age} <- Enum.with_index(turns),
          {_, %{packs: ps}} <- turn,
          p <- ps,
          do: aged(p, age)

    labels = for turn <- turns, {_, %{labels: ls}} <- turn, l <- ls, do: l
    {net, note} = everybody(starts, sides, workers)

    students =
      students(for({_, net} <- starts, do: net[:student] || %{}), lessons(labels), workers)

    {net && Map.put(net, :student, students), "#{note}; #{length(labels)} labels of options"}
  end

  defp of_width(turn, width) do
    Map.new(turn, fn {id, t} ->
      {id,
       %{
         t
         | packs:
             for(
               {pod, p} <- t.packs,
               p.n > 0,
               Value.width(p) == width,
               do: {pod, Value.halved(p)}
             )
       }}
    end)
  end

  defp aged({pod, pack}, 0), do: {pod, pack}
  defp aged({pod, pack}, _age), do: {pod, thin(pack, 2)}

  # The network of all types: on from each of `starts` (the last turn's; the average of the types' own: they come from one
  # network, so what each learned beside it adds up), and new from nothing; the best one on the drafts held out. Nil without
  # enough games.
  defp everybody(starts, sides, workers) do
    {he, tr} = split(sides)
    held = Value.join(he)

    if tr == [] or held.n < @least do
      {nil, "too few games"}
    else
      # How a game stood later is told by the best network there is; without any, by one that learned the results.
      teacher =
        case starts do
          [] -> fit(nil, nil, tr, held, 1)
          _ -> starts |> Enum.map(&elem(&1, 1)) |> Enum.min_by(&loss(&1, held))
        end

      ways = for({what, net} <- starts, do: {"on from the #{what}", net}) ++ [{"new", nil}]

      fitted =
        Workers.map(ways, workers, fn {what, net} -> {what, fit(net, teacher, tr, held, 1)} end)

      options = for {what, net} <- starts ++ fitted, do: {what, net, loss(net, held)}

      {what, net, _} = Enum.min_by(options, &elem(&1, 2))

      {net,
       "#{length(tr)} sides, #{Enum.map_join(options, ", ", fn {w, _, l} -> "#{w} #{r3(l)}" end)}: #{what}"}
    end
  end

  # Nil when they aren't of one shape.
  defp average(olds) do
    nets = Map.values(olds)

    shape =
      &{Net.width(&1), Net.units(&1), Map.get(&1, :names), Net.clip(&1), ObjectNet.shape(&1)}

    if length(nets) > 1 and nets |> Enum.uniq_by(shape) |> length() == 1,
      do:
        nets
        |> Value.average()
        |> Map.take([:kind, :mean, :sd, :clip, :w1, :b1, :w2, :b2, :names, :archetype, :objects])
  end

  # A type's own: as it was, everybody's, or on from everybody's by its own games.
  defp own(old, nil, _sides), do: {old, "as they were"}

  defp own(old, all, sides) do
    {he, tr} = split(sides)
    held = Value.join(he)

    if held.n < @least do
      {all, "everybody's, too few games of its own"}
    else
      own = if length(tr) < 10, do: all, else: fit(all, all, tr, held, @fits)

      options =
        for {what, net} <- [before: old, all: all, own: own], do: {what, net, loss(net, held)}

      {what, net, _} = Enum.min_by(options, &elem(&1, 2))
      {net, "#{Enum.map_join(options, ", ", fn {w, _, l} -> "#{w} #{r3(l)}" end)}: #{what}"}
    end
  end

  # `start` (nil: a new network) carried on by the games of `sides`, each position taught half the result and half what
  # `teacher` says of the game a little later (nil: the result alone).
  defp fit(start, teacher, sides, held, fits) do
    packs = Enum.map(sides, &elem(&1, 1))

    base =
      if start,
        do: [
          start: Map.take(start, [:mean, :sd, :clip, :w1, :b1, :w2, :b2, :names, :objects]),
          rate: @on_rate
        ],
        else: [hidden: Value.units(), rate: @rate]

    dear = Value.hidden_penalty(Value.width(held), @hidden_times)
    opts = [model: :mlp, epochs: @epochs, validation: held, decay_inputs: dear] ++ base

    1..fits
    |> Enum.map(fn k ->
      drawn = if fits == 1, do: packs, else: again(packs, k)
      data = if teacher, do: {drawn, Value.targets(drawn, teacher, @smooth)}, else: drawn
      Value.train(data, [seed: k] ++ opts)
    end)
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

  # The fewest decisions held out to tell two rankers apart by.
  @decisions 20

  # The decisions in `labels`, those held out by kind of network, and the rows to fit on.
  defp lessons(labels) do
    prices = Lessons.prices(labels)
    groups = labels |> Lessons.groups() |> Lessons.priced(prices)

    %{
      prices: prices,
      groups: groups,
      held: groups |> Enum.filter(&WholeDeck.held?(&1.pod)) |> Enum.group_by(& &1.piece),
      rows: Lessons.rows(groups, labels, &WholeDeck.held?/1)
    }
  end

  @doc "The rankers of one player, `old`, after `labels` (`keep/2`): for each kind the better one of before and after."
  def rankers(old, labels) do
    lessons = lessons(labels)
    students([old], lessons, 1) |> then(&Map.merge(old, &1))
  end

  # Everybody's rankers, for each kind of choice on from one of `starts` (`%{kind => network}`), as for positions.
  defp students(starts, lessons, workers) do
    # As they were; on from what there is; and a new one from what these turns showed.
    starts = Enum.reject(starts, &(&1 == %{}))

    taught =
      Workers.map(Enum.map(starts, &{&1, 200}) ++ [{%{}, @enough}], workers, fn {start, least} ->
        fitted(lessons.rows, least, start)
      end)

    ways = starts ++ taught

    for piece <- ways |> Enum.flat_map(&Map.keys/1) |> Enum.uniq(), into: %{} do
      nets = for way <- ways, net = way[piece], do: net
      held = lessons.held[piece] || []

      net =
        if length(held) < @decisions,
          do: hd(nets),
          else: Enum.min_by(nets, &Lessons.error(&1, held))

      {piece, leading(net, held)}
    end
  end

  # Only those the rows changed: they say how much better an option is than the average, not who wins.
  defp fitted(rows, least, start) do
    for {piece, net} <- Student.train(rows, least, start), net != start[piece], into: %{} do
      was = Map.get(start[piece] || %{}, :leads, %{})
      {piece, Map.merge(net, %{centred: true, leads: was})}
    end
  end

  # Which kinds it leads, by decisions it hasn't seen. Without enough of them a kind stays as it was.
  defp leading(%{centred: true} = net, held) do
    was = Map.get(net, :leads) || %{}
    asked = for g <- held, g.kind != nil, do: g.kind
    told = for {kind, n} <- Enum.frequencies(asked), n >= 30, do: kind
    Map.put(net, :leads, Map.merge(Map.drop(was, told), Lessons.leads(net, held, was)))
  end

  defp leading(net, _held), do: net

  defp averages(olds) do
    students = for {_, %{student: %{} = student}} <- olds, do: student

    for piece <- students |> Enum.flat_map(&Map.keys/1) |> Enum.uniq(),
        nets = for(s <- students, net = s[piece], do: net),
        nets
        |> Enum.uniq_by(
          &{Net.width(&1), Net.units(&1), Net.clip(&1), &1[:centred], ObjectNet.shape(&1)}
        )
        |> length() == 1,
        into: %{},
        do: {piece, Value.average(nets)}
  end

  # A type's: as they were, everybody's, or on from everybody's by its own, for each kind of choice the best on those held
  # out. Which kinds it leads is asked of everybody's decisions (`every`): its own are too few to tell.
  defp options(old, all, own, every) do
    taught = fitted(own.rows, 200, all)

    chosen =
      for piece <- Enum.uniq(Map.keys(old) ++ Map.keys(all)) do
        nets =
          for {what, net} <- [before: old[piece], all: all[piece], own: taught[piece]],
              net != nil,
              do: {what, net}

        {net, note} =
          case own.held[piece] do
            [_ | _] = held when length(held) >= @decisions ->
              scored = for {what, net} <- nets, do: {what, net, Lessons.error(net, held)}
              {what, net, now} = Enum.min_by(scored, &elem(&1, 2))
              {_, _, was} = hd(scored)
              {net, if(what != :before, do: "#{piece} #{r3(was)} -> #{r3(now)} (#{what})")}

            _ ->
              # Too few of its own to tell: everybody's has seen more.
              {_, net} = List.keyfind(nets, :all, 0, hd(nets))
              {net, nil}
          end

        {piece, leading(net, every.held[piece] || []), note}
      end

    notes = for {_, _, note} <- chosen, note != nil, do: note
    nets = Map.new(chosen, fn {piece, net, _} -> {piece, net} end)

    {nets,
     "#{length(own.groups)} decisions, " <>
       if(notes == [], do: "as they were", else: Enum.join(notes, ", ")) <> ", #{led(nets)}"}
  end

  # What the networks lead, for the log: how much better they choose, in chance of winning a decision.
  defp led(nets) do
    case for({_, %{leads: leads}} <- nets, {kind, how} <- leads, do: {kind, how}) do
      [] ->
        "leading nothing yet"

      leads ->
        "leading " <>
          Enum.map_join(Enum.sort(leads), ", ", fn {kind, how} ->
            "#{kind} (#{r3(100 * how.gain)} +-#{r3(100 * how.error)} points, weight #{how.weight}, within #{how.gap})"
          end)
    end
  end

  ## Small things

  defp split(sides) do
    {he, tr} = Enum.split_with(sides, fn {pod, _} -> WholeDeck.held?(pod) end)
    {Enum.map(he, &elem(&1, 1)), tr}
  end

  defp loss(net, held), do: Value.evaluate(net, held).log_loss
  # (Inputs with the objects of the position and of the option behind them.)
  defp floats({x, board, own}), do: {floats(x), board, own}
  defp floats(x) when is_binary(x), do: x
  defp floats(x), do: for(f <- x, into: <<>>, do: <<f * 1.0::float-32-native>>)
  defp r3(x), do: Float.round(x * 1.0, 3)
end
