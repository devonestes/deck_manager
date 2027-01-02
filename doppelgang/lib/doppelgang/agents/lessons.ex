defmodule Doppelgang.Agents.Lessons do
  @moduledoc """
  What teaches the networks that like some options better than others (`Doppelgang.Agents.Student`), for every kind of
  choice in one way.

  A lesson is one decision of a practice game, looked at more deeply: each option (`@options` at most) with its inputs, its
  value on guesses of the hidden cards the bot did not decide by (`deep`), what the bot saw when it decided (`first`,
  nil if nothing was imagined) and whether it was what the bot took (`now`). They are taken of a share of the decisions
  (`teach_rate:`, `take?/4`), the first ones of a kind in a game more often than the twentieth, so that rare kinds
  have lessons too. Nothing of it is known of the opponent's real cards.

  What is learned is how much better an option is than the average one of its decision (`groups/1`, `rows/1`), on the scale values
  are compared on (`Doppelgang.Agents.Consider.on_scale/2`): most of a chance of winning is the position, the same for
  all options, and a network that learned that would have little left for telling them apart.

  A network leads a kind of choice (`leads/3`) once it has shown on decisions held out that it would have chosen better than the
  bot did.

  A deep look is still played on by the rules, and some of what it leaves out is known: that it pays to wait with what can wait,
  to keep an answer, not to open up the swing back. People put prices on that by hand. Here they are where the prices begin
  (`prices/1`): what an option is worth is its deep look less them, so a network learns them with everything else.

  And how games ended after a choice, kept for a share of all kinds (`remember/6`, `judge/1`), moves the prices: what was won
  less often than looked for has a higher one. One result says as much as 1/280 of what is known beforehand (its
  spread is 0.5, that of a price about 0.03), too little to teach a network of hundreds of inputs, enough for seven prices.
  Of choices nothing can be imagined of the results alone teach. `missed/1` tells what the looks didn't see, by kind.
  """

  alias Doppelgang.Agents.Student
  alias Doppelgang.{Net, Objects}

  @table :doppelgang_teacher
  @made :doppelgang_choices_made
  @asked :doppelgang_choices_asked
  # Rows kept between drains: more than a generation uses, so a run that never drains stays bounded.
  @max_rows 3_000_000
  @options 8
  # The first choices of a kind in a game are taken this many times as often, the next half as often, and so on.
  @early 6
  # How often a result is kept, in times of `teach_rate`.
  @ends 2
  # A network says 0.5 + @scale x how much better an option is, within 0.05 and 0.95.
  @scale 4.0

  @doc "What a network's answer is divided by to have a liking on the scale of values."
  def scale, do: @scale

  ## Taking them

  @doc "The ETS table lessons are written to."
  def table, do: @table

  @doc "Creates the table (public, named) if it is missing; returns it."
  def init_table do
    if :ets.whereis(@table) == :undefined,
      do: :ets.new(@table, [:named_table, :public, :bag, write_concurrency: true])

    @table
  end

  @doc "Whether this decision of `kind` becomes a lesson. (Asked once for each decision: it counts them.)"
  def take?(view, config, kind, salt) do
    rate = Map.get(config, :teach_rate, 0.0)

    if rate > 0 and :ets.whereis(@table) != :undefined do
      asked = Process.get(@asked, %{})
      n = Map.get(asked, {view.player, kind}, 0)
      Process.put(@asked, Map.put(asked, {view.player, kind}, n + 1))
      roll(view, salt) < rate * max(@early / (1 + n), 1)
    else
      false
    end
  end

  defp roll(view, salt),
    do: :erlang.phash2({view.turn, view.next_id, salt, view.player}, 100_000) / 100_000

  @doc "Which of `options` a lesson has, those in `first` always: `@options` at most, the rest in the order they come."
  def some(options, first),
    do: Enum.take(Enum.uniq(first ++ options), max(@options, length(first)))

  @doc """
  Writes a lesson: `looked`, `[{option, deep, first}]`, values on the scale they are compared on, `now` the option the
  bot took, `prior` the rules' proposal. `tag` says whose it is (`{{type, pod}, piece}` or the piece).
  """
  def record(tag, kind, view, looked, now, prior) do
    if match?([_, _ | _], looked) and :ets.info(@table, :size) < @max_rows do
      # (Two decisions, or two games of a draft, can be at the same position: which one it was. A game is a process.)
      id = {:erlang.phash2(self()), System.unique_integer([:positive])}

      board = Objects.pack(Objects.position(view, view.player))

      for {option, deep, first} <- looked do
        x = inputs(view, option, option == prior, board)
        :ets.insert(@table, {tag, x, {:look, {kind, id}, deep, first, option == now}})
      end
    end

    :ok
  end

  @doc """
  Keeps a choice made in a game others learn from (`teach_as:`) until the game says how it went (`judge/1`), in a share
  of them: `value` is the chance of winning it was made with, nil if nothing was imagined.
  """
  def remember(tag, kind, view, choice, {prior, value}, config) do
    if Map.get(config, :teach_as) != nil and
         (value == nil or roll(view, {:ends, kind}) < @ends * Map.get(config, :teach_rate, 0.0)) do
      board = if value == nil, do: Objects.pack(Objects.position(view, view.player))
      x = inputs(view, choice, choice == prior, board)
      Process.put(@made, [{view.player, tag, kind, x, value} | Process.get(@made, [])])
    end

    :ok
  end

  # An option's inputs and, to learn from, the objects of the position and its own. (A result with a value beside it only
  # moves prices: nothing reads the objects of it.)
  defp inputs(view, option, prior?, nil), do: Net.floats(Student.features(view, option, prior?))

  defp inputs(view, option, prior?, board),
    do: {inputs(view, option, prior?, nil), board, Objects.pack(Objects.option(view, option))}

  @doc "The plain inputs of a row, without its objects."
  def plain({x, _board, _own}), do: x
  def plain(x), do: x

  @doc "The objects of a row (`[the position's, the option's]`), none if it has none."
  def blobs({_x, board, own}), do: [board, own]
  def blobs(_x), do: <<>>

  @doc "Teaches from the choices kept in this process: `won` is a function of the player, 1.0 for the winner. A game is over."
  def judge(won) do
    if :ets.whereis(@table) != :undefined do
      for {p, tag, kind, x, value} <- Process.get(@made, []),
          do: :ets.insert(@table, {tag, x, {:end, kind, won.(p), value}})
    end

    Process.delete(@made)
    Process.delete(@asked)
    :ok
  end

  @doc "The rows of the practice draft `pod` (`teach_as: {type id, pod}`) in the form of `drain/0`, taken out of the table."
  def drain(pod) do
    rows = :ets.match_object(@table, {{{:_, pod}, :_}, :_, :_})
    :ets.match_delete(@table, {{{:_, pod}, :_}, :_, :_})
    rows
  end

  @doc """
  Rows without a draft (`drain/0`) as labels (`PlayFit.rankers/2`): the game stands for the draft, so that whole games are
  held out, neither none nor all of them.
  """
  def labels(rows) do
    for {piece, x, says} <- rows do
      game =
        case says do
          {:look, {_, {game, _}}, _, _, _} -> game
          {:look, {_, id}, _, _, _} -> id
          _ -> :erlang.phash2(x)
        end

      {game, piece, x, says}
    end
  end

  @doc "Every row in the table, `{tag, inputs, what it says}`, then the table emptied."
  def drain do
    rows = :ets.tab2list(@table)
    :ets.delete_all_objects(@table)
    rows
  end

  ## Reading them

  @names Student.names()
  @width 4 * length(@names)
  # How wide lessons were before decisions were looked at as a whole, and before the steps between counters: the inputs up
  # to these. (New ones go at the end.)
  @before for first <- ["number", hd(Doppelgang.Steps.names())],
              do: 4 * Enum.find_index(@names, &(&1 == first))

  # Inputs that say nothing of the option: equal for all options of a decision.
  @position ~w(turn my_life their_life hand lands my_creatures their_creatures my_turn late_step open_mana their_open
               my_power their_power graveyard_mine graveyard_theirs stack_theirs stack_mine lands_in_hand main_one)
            |> Enum.map(fn name -> 4 * Enum.find_index(@names, &(&1 == name)) end)

  @doc """
  The decisions in `labels` (`[{pod, piece, inputs, what it says}]`), those with two options or more: `[%{pod:, piece:, kind:, options:
  [%{x:, deep:, first:, now:}]}]`. Lessons of before this had other inputs (the new ones are 0 for them) and only the value
  (`kind: nil`); what belongs to one decision is told by its equal position. Inputs nobody reads any more are left out.
  """
  def groups(labels) do
    labels
    |> Enum.flat_map(fn {pod, piece, x, says} ->
      with x when x != nil <- today(x), {kind, id, deep, first, now} <- said(says) do
        [{{pod, piece, kind, id, position(x)}, %{x: x, deep: deep, first: first, now: now}}]
      else
        _ -> []
      end
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.flat_map(fn {{pod, piece, kind, _, _}, options} ->
      options = Enum.uniq_by(options, & &1.x)

      if match?([_, _ | _], options),
        do: [%{pod: pod, piece: piece, kind: kind, options: options}],
        else: []
    end)
  end

  defp said({:look, {kind, id}, deep, first, now}), do: {kind, id, deep, first, now}
  defp said({:end, _, _, _}), do: nil
  # (A result by itself.)
  defp said(value) when value in [0.0, 1.0], do: nil
  defp said(value), do: {nil, nil, Doppelgang.Agents.Consider.on_scale(%{}, value), nil, nil}

  @doc "Packed inputs as the networks read them today (with their objects, if they have any), or nil."
  def today({x, board, own}), do: if(x = today(x), do: {x, board, own})
  def today(x) when is_list(x), do: today(Net.floats(x))
  def today(x) when byte_size(x) == @width, do: x

  def today(x) when byte_size(x) in @before,
    do: x <> :binary.copy(<<0>>, @width - byte_size(x))

  def today(_x), do: nil

  defp position({x, _, _}), do: position(x)
  defp position(x), do: for(at <- @position, into: <<>>, do: binary_part(x, at, 4))

  # What the inputs for costs cost to begin with, in chance of winning, in the order of the inputs; and to go against the
  # rules' proposal, for each network.
  @costs_at 4 * Enum.find_index(@names, &(&1 == "risks_the_swing_back"))
  @costs [0.1, 0.24, 0.04, 0.08, 0.05, -0.04]
  @against %{priority: 0.04, attack: 0.04, block: 0.04}
  @against_other 0.02
  @prior_at 4 * Enum.find_index(@names, &(&1 == "prior"))
  @known 280

  @doc """
  What costs an option something, by what the games said: `%{costs: [price for each input], against: price, games: results}`,
  `against` as a multiple of what it was. From `labels` with results: how much less often than looked for games were won in
  which what was chosen had such a cost, for each price as far from where it began as the games are many.
  """
  def prices(labels) do
    rows =
      for {_, piece, x, {:end, kind, won, value}} when is_number(value) <- labels,
          x = today(x),
          do: {kind, signs(piece, x), won - value}

    # (What the looks miss of a kind as a whole, told by choices that cost nothing, is no option's doing.)
    means =
      for({kind, signs, y} <- rows, free?(signs), do: {kind, y})
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Map.new(fn {kind, ys} -> {kind, Enum.sum(ys) / (length(ys) + @known)} end)

    first = @costs ++ [1.0]
    # What the prices move by: (X'X + known) moved = X'(what was missed beyond them).
    data =
      for {kind, signs, y} <- rows, not free?(signs) do
        {signs, -(y - Map.get(means, kind, 0.0)) - dot(signs, first)}
      end

    n = length(first)
    gram = for i <- 0..(n - 1), j <- 0..(n - 1), do: if(i == j, do: known(i), else: 0.0)

    {gram, right} =
      Enum.reduce(data, {gram, List.duplicate(0.0, n)}, fn {signs, y}, {gram, right} ->
        {Enum.zip_with(gram, for(a <- signs, b <- signs, do: a * b), &+/2),
         Enum.zip_with(right, signs, &(&1 + &2 * y))}
      end)

    moved =
      Nx.LinAlg.solve(
        gram |> Nx.tensor(type: :f64) |> Nx.reshape({n, n}),
        Nx.tensor(right, type: :f64)
      )
      |> Nx.to_flat_list()

    {costs, [against]} = first |> Enum.zip_with(moved, &+/2) |> Enum.split(n - 1)
    %{costs: costs, against: max(against, 0.0), games: length(data)}
  end

  defp free?(signs), do: Enum.all?(signs, &(&1 == 0.0))

  # How sure a price is beforehand, in games. (Going against the proposal is counted in its own price, about 0.04.)
  defp known(6), do: @known * 0.0016
  defp known(_), do: @known * 1.0

  defp dot(a, b), do: a |> Enum.zip_with(b, &*/2) |> Enum.sum()

  # The costs of an option, and the price of going against the proposal if it does.
  defp signs(piece, {x, _, _}), do: signs(piece, x)

  defp signs(piece, x) do
    <<costs::binary-size(4 * 6)>> = binary_part(x, @costs_at, 24)
    against? = binary_part(x, @prior_at, 4) != <<1.0::float-32-native>>
    Net.list(costs) ++ [if(against?, do: Map.get(@against, piece, @against_other), else: 0.0)]
  end

  @doc "`groups` with what each option is worth after `prices`."
  def priced(groups, prices) do
    prices = prices.costs ++ [prices.against]

    for g <- groups do
      %{
        g
        | options: for(o <- g.options, do: %{o | deep: o.deep - dot(signs(g.piece, o.x), prices)})
      }
    end
  end

  @doc """
  What a network learns from `groups` (`groups/1`) and from the results in `labels` of choices nothing could be imagined of:
  `[{piece, inputs, answer, held out?}]` for `Doppelgang.Agents.Student.train/3`.
  """
  def rows(groups, labels, held?) do
    looks =
      for g <- groups, mean = mean(g.options), o <- g.options do
        {g.piece, o.x, answer(o.deep - mean), held?.(g.pod)}
      end

    ends =
      for {pod, piece, x, {:end, _, won, nil}} <- labels,
          x = today(x),
          do: {piece, x, answer((won - 0.5) / 10), held?.(pod)}

    looks ++ ends
  end

  defp mean(options), do: Enum.sum(Enum.map(options, & &1.deep)) / length(options)
  defp answer(better), do: 0.5 + min(max(@scale * better, -0.45), 0.45)

  ## Judging networks

  @doc "How far what `net` likes is from what the options of `groups` were worth, the mean square in hundredths; 0.0 without any."
  def error(_net, []), do: 0.0

  def error(net, groups) do
    squares =
      for {g, likes} <- liked(net, groups),
          mean = mean(g.options),
          {o, l} <- Enum.zip(g.options, likes),
          do: (100 * (o.deep - mean - l)) ** 2

    Enum.sum(squares) / length(squares)
  end

  # Each of `groups` with how much `net` likes its options.
  defp liked(net, groups) do
    rows = for g <- groups, o <- g.options, do: o.x
    x = Enum.map(rows, &plain/1)
    scale = if net[:centred], do: @scale, else: 1.0

    says =
      for <<z::float-32-native <-
              Net.score(net, [IO.iodata_to_binary(x)], 0, Enum.map(rows, &blobs/1))>>,
          do: 1 / (1 + :math.exp(-max(min(z, 50.0), -50.0)))

    {out, []} =
      Enum.map_reduce(groups, says, fn g, says ->
        {own, rest} = Enum.split(says, length(g.options))
        mean = Enum.sum(own) / length(own)
        {{g, Enum.map(own, &((&1 - mean) / scale))}, rest}
      end)

    out
  end

  # Decisions of a kind there must be to tell, and how the liking may count beside the first look.
  @enough 30
  @weights [0.3, 1.0, 3.0, 10.0]
  @gaps [0.02, 0.05, 0.1]
  # What skipping may lose a decision, in chance of winning.
  @next_to_nothing 0.0005

  @doc """
  Which kinds of choice `net` is to lead, by the decisions `groups` of its piece that it hasn't seen: those in which its liking, added to
  the first look with one of `#{inspect(@weights)}`, chooses options worth more than what the bot took, by more than the
  error of that; one it leads already (`was`) until it chooses clearly worse. `%{kind => %{weight:, gap:, gain:, error:, decisions:}}`; `gap` is how far behind
  its favourite an option may be and still be looked into, nil for any.
  """
  def leads(net, groups, was \\ %{}) do
    groups = for g <- groups, g.kind != nil, Enum.any?(g.options, & &1.now), do: g

    for {kind, own} <- net |> liked(groups) |> Enum.group_by(fn {g, _} -> g.kind end),
        length(own) >= @enough,
        how = best(own),
        (was[kind] != nil and how.gain >= -how.error) or how.gain > how.error,
        into: %{},
        do: {kind, how}
  end

  defp best(own) do
    {weight, gains} =
      @weights
      |> Enum.map(fn w -> {w, Enum.map(own, &gain(&1, w, nil))} end)
      |> Enum.max_by(fn {_, gains} -> Enum.sum(gains) end)

    n = length(own)
    mean = Enum.sum(gains) / n
    spread = :math.sqrt(Enum.sum(for g <- gains, do: (g - mean) ** 2) / max(n - 1, 1))

    gap =
      Enum.find(@gaps, fn gap ->
        Enum.sum(Enum.map(own, &gain(&1, weight, gap))) / n >= mean - @next_to_nothing
      end)

    %{weight: weight, gap: gap, gain: mean, error: spread / :math.sqrt(n), decisions: n}
  end

  # How much more than what the bot took the option is worth that first look and liking choose, among those the network likes no less than
  # its favourite by more than `gap`.
  defp gain({g, likes}, weight, gap) do
    top = Enum.max(likes)
    now = Enum.find(g.options, & &1.now).deep

    {chosen, _} =
      g.options
      |> Enum.zip(likes)
      |> Enum.filter(fn {_, l} -> gap == nil or l >= top - gap end)
      |> Enum.max_by(fn {o, l} -> (o.first || 0.0) + weight * l end)

    chosen.deep - now
  end

  @doc "What the looks missed: how often the game was won less what the choice was made with, by kind: `[{kind, mean, error, games}]`."
  def missed(labels) do
    for(
      {_, _, _, {:end, kind, won, value}} when is_number(value) <- labels,
      do: {kind, won - value}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.filter(fn {_, xs} -> length(xs) >= @enough end)
    |> Enum.map(fn {kind, xs} ->
      mean = Enum.sum(xs) / length(xs)
      {kind, mean, 0.5 / :math.sqrt(length(xs)), length(xs)}
    end)
    |> Enum.sort_by(&(-abs(elem(&1, 1) / elem(&1, 2))))
  end
end
