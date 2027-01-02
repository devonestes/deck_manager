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

  How games ended after a choice is kept too (`remember/6`, `judge/1`), for a share of all kinds. One result says as much as
  1/280 of a deep look (its spread is 0.5, that of what a look misses about 0.03), so it teaches only choices of which
  nothing can be imagined; for the others `missed/1` tells what the looks didn't see.
  """

  alias Doppelgang.Agents.Student
  alias Doppelgang.Net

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
      # (Two decisions, or two games of a draft, can be at the same position: which one it was.)
      id = System.unique_integer([:positive])

      for {option, deep, first} <- looked do
        x = Net.floats(Student.features(view, option, option == prior))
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
      x = Net.floats(Student.features(view, choice, choice == prior))
      Process.put(@made, [{view.player, tag, kind, x, value} | Process.get(@made, [])])
    end

    :ok
  end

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

  @doc "Every row in the table, `{tag, inputs, what it says}`, then the table emptied."
  def drain do
    rows = :ets.tab2list(@table)
    :ets.delete_all_objects(@table)
    rows
  end

  ## Reading them

  @names Student.names()
  @width 4 * length(@names)
  # Before decisions were looked at as a whole: the inputs up to here. (New ones go at the end.)
  @before 4 * Enum.find_index(@names, &(&1 == "number"))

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

  @doc "Packed inputs as the networks read them today, or nil."
  def today(x) when is_list(x), do: today(Net.floats(x))
  def today(x) when byte_size(x) == @width, do: x
  def today(x) when byte_size(x) == @before, do: x <> :binary.copy(<<0>>, @width - @before)
  def today(_x), do: nil

  defp position(x), do: for(at <- @position, into: <<>>, do: binary_part(x, at, 4))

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
    x = for g <- groups, o <- g.options, do: o.x
    scale = if net[:centred], do: @scale, else: 1.0

    says =
      for <<z::float-32-native <- Net.score(net, [IO.iodata_to_binary(x)])>>,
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
  @weights [0.3, 1.0, 3.0]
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
