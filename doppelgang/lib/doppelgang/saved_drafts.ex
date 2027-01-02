defmodule Doppelgang.SavedDrafts do
  @moduledoc """
  Drafts and games in which our own finished bots were measured (the comparison with 17lands plays hundreds), kept so that
  a later training turn can learn from them (`mix doppelgang.improve <env> --also data/saved_drafts`).

  A run of such drafts is a folder `<root>/<environment>/<first seed>/`: `run.json` (what it is and since when its networks
  were as they are), a file for each draft (`write/4`, so a stopped run has lost nothing) and `learned.jsonl`, which
  training learned from which drafts (`mark/3`).

    * A turn takes at most half as many as it has practice drafts of its own (`times:`; with twice as many it needed over
      11 GB), and 70% of that for each turn that has changed the networks since (`share/1`, by which everything that
      counts games of older turns lets them fade). What it leaves is there for the turns after it.
    * No training takes a draft twice: what cards and mana are worth goes on from what earlier games said, and would
      count the same game again as another one.
    * Drafts bots learned from can't measure them any more. So every run has seeds of its own (`start/4`), and seeds
      that were learned from are refused.

  Nothing but what our bots played may get here, never what people did: a file says that it is ours (`@kind`), anything
  else is refused, and so is a folder of 17lands data.
  """

  alias Doppelgang.{Agents, HandModel, PickTiming, PlayFit, Value}

  @kind "drafts of our own bots"
  @keep 0.7
  @times 0.5
  @picks 3
  # Seeds a run may use, and where they begin: no practice, check or search has any as high.
  @run 10_000
  @first 1_000_000_000
  @since 1_767_225_600
  # The seeds of the runs from before each had its own.
  @old 990_000

  ## Measuring

  @doc """
  The run whose drafts go to the folder `out`, `%{base:, dir:}`: the one begun there, or a new one with seeds nobody has
  used (`base:` other ones). Its draft k has the seed base + k. `networks_at` is when its networks were last changed (unix
  seconds), `drafts` how many it will play. Raises if any training learned from drafts with these seeds.
  """
  def start(root, env, out, opts) do
    own!(root)
    note = Path.join(out, "seeds.json")
    base = opts[:base] || begun(note, out) || fresh()

    if opts[:drafts] > @run, do: raise(ArgumentError, "a run has at most #{@run} drafts")
    seeds = (base + 1)..(base + opts[:drafts])

    if learned?(root, env, seeds) do
      raise ArgumentError,
            "bots learned from drafts with the seeds #{inspect(seeds)}, which can't measure them any more: " <>
              "give the new run a folder of its own, #{out} holds the old one"
    end

    dir = Path.join([root, to_string(env), to_string(base)])
    File.mkdir_p!(out)
    File.mkdir_p!(dir)
    json!(note, %{base: base, saved: dir})
    run = Path.join(dir, "run.json")

    if not File.exists?(run),
      do: json!(run, %{kind: @kind, env: env, base: base, networks_at: opts[:networks_at]})

    %{base: base, dir: dir}
  end

  defp begun(note, out) do
    cond do
      File.exists?(note) -> read_json(note)["base"]
      Path.wildcard(Path.join(out, "pods_*.jsonl")) != [] -> @old
      true -> nil
    end
  end

  # A run a minute, for ever.
  defp fresh, do: @first + div(System.os_time(:second) - @since, 60) * @run

  defp learned?(root, env, seeds) do
    [root, to_string(env), "**", "learned.jsonl"]
    |> Path.join()
    |> Path.wildcard()
    |> Enum.any?(fn file ->
      file |> Path.dirname() |> marks() |> Enum.any?(&any_in?(&1, seeds))
    end)
  end

  defp any_in?(mark, seeds), do: Enum.any?(mark["seeds"], &(&1 in seeds))

  @doc """
  Keeps a draft: `pod` as `Doppelgang.WholeDeck.lesson/6` gives it and the options `taught` in it
  (`Doppelgang.Agents.Lessons.drain/1`).
  """
  def write(%{dir: dir}, env, pod, taught) do
    labels =
      Enum.group_by(taught, fn {{{id, _}, _}, _, _} -> id end, fn {{{_, seed}, piece}, x, v} ->
        {piece, x, v, seed}
      end)

    games = for g <- pod.games, g.won != nil, do: {pod.seed, g.positions}

    term = %{
      kind: @kind,
      env: to_string(env),
      names: names(),
      pod: %{
        pod
        | games: Enum.map(pod.games, &Map.delete(&1, :positions)),
          seats: Enum.map(pod.seats, &%{&1 | picks: some(&1.picks, &1.seat)})
      },
      play: PlayFit.keep(games, labels)
    }

    file = Path.join(dir, "#{pod.seed}.etf")
    File.write!(file <> ".tmp", :erlang.term_to_binary(term, [:compressed]))
    File.rename!(file <> ".tmp", file)
  end

  # When to take what is learned from how a whole draft went, so its picks say much the same, and they are most of what
  # there is to keep: every third is, others for each seat.
  defp some(picks, seat),
    do: for({pick, i} <- Enum.with_index(picks), rem(i + seat, @picks) == 0, do: pick)

  # What the numbers kept are of. Networks that read other inputs by now can't read them.
  defp names,
    do: %{
      positions: Value.names(),
      options: Agents.Student.names(),
      timing: PickTiming.names(),
      hands: HandModel.names()
    }

  ## Learning

  @doc "Raises unless there are saved drafts of environment `env` in `folder`."
  def check!(folder, env) do
    own!(folder)

    if runs(folder, env) == [],
      do: raise(ArgumentError, "#{folder} has no saved drafts of #{env}")

    :ok
  end

  @doc "How much drafts still count when `age` turns have changed the networks since."
  def share(age), do: :math.pow(@keep, age)

  @doc """
  The saved drafts in `folder` a training turn is to learn from, the newest runs first: `%{pods:, play:, taken: [{run's
  folder, seeds}], note:}`, `pods` in the form of `Doppelgang.WholeDeck.practice/5` without the opening hands, `play` as
  `Doppelgang.PlayFit.keep/2` gives it. Options: `ids` (the types there are; games of others are left out), `home` (whose
  training it is: it gets no draft twice), `drafts` (its own practice drafts), `ended` (when each of its turns ended, unix
  seconds).
  """
  def take(folder, env, opts) do
    own!(folder)

    {taken, _} =
      folder
      |> runs(env)
      |> Enum.map_reduce(0, fn {dir, run}, sum ->
        age = Enum.count(opts[:ended], &(&1 > run["networks_at"]))
        room = max(round(Keyword.get(opts, :times, @times) * opts[:drafts] * share(age)) - sum, 0)

        old =
          for m <- marks(dir),
              m["home"] == opts[:home],
              s <- m["seeds"],
              into: MapSet.new(),
              do: s

        left = for s <- seeds(dir), s not in old, do: s
        seeds = Enum.take(left, room)

        {%{dir: dir, age: age, seeds: seeds, left: length(left) - length(seeds)},
         sum + length(seeds)}
      end)

    files = for t <- taken, s <- t.seeds, do: load(Path.join(t.dir, "#{s}.etf"), env, opts[:ids])

    %{
      pods: Enum.map(files, & &1.pod),
      play: files |> Enum.map(& &1.play) |> together(),
      taken: for(%{seeds: [_ | _]} = t <- taken, do: {t.dir, t.seeds}),
      note: Enum.map_join(taken, "; ", &say/1)
    }
  end

  defp say(t),
    do:
      "#{length(t.seeds)} of the run #{Path.basename(t.dir)}, whose networks #{t.age} turns have changed since " <>
        "(#{t.left} not learned from yet)"

  @doc "Notes that the training `home` learned from the drafts `taken` (`take/3`) in `turn`."
  def mark(%{taken: taken}, home, turn) do
    for {dir, seeds} <- taken do
      line = [encode(%{home: home, turn: turn, seeds: seeds}), "\n"]
      File.write!(Path.join(dir, "learned.jsonl"), line, [:append])
    end

    :ok
  end

  @doc """
  What `fun` makes of the newest `count` drafts of `env` in `folder` whose hands are described as today, one after the
  other (`%{games:, seats:}`): for the first networks of another environment (`Doppelgang.PlayStart`). Nothing is marked: those
  who played these drafts can still learn from them.
  """
  def recent(folder, env, count, fun) do
    own!(folder)

    for(
      {dir, _} <- runs(folder, env),
      s <- Enum.reverse(seeds(dir)),
      do: Path.join(dir, "#{s}.etf")
    )
    |> Enum.take(count)
    |> Enum.flat_map(fn file ->
      term = file |> File.read!() |> :erlang.binary_to_term()

      if match?(%{kind: @kind}, term) and term.names[:hands] == HandModel.names(),
        do: fun.(term.pod),
        else: []
    end)
  end

  defp load(file, env, ids) do
    term = file |> File.read!() |> :erlang.binary_to_term()
    env = to_string(env)

    unless match?(%{kind: @kind, env: ^env}, term),
      do: raise(ArgumentError, "#{file} is no draft of our own #{env} bots")

    now = names()
    reads? = fn what -> term.names[what] == now[what] end
    here? = fn g -> Enum.all?(g.ids, &(&1 in ids)) end

    games =
      for g <- term.pod.games, here?.(g) do
        # Those bots keep no hand they think little of: how hands do that they keep says nothing of the others.
        shown = Map.new(g.shown, fn {p, shown} -> {p, %{shown | hand: nil}} end)
        %{g | hands: [], shown: shown}
      end

    seats =
      for s <- term.pod.seats, s.id in ids do
        if reads?.(:timing), do: s, else: %{s | picks: []}
      end

    PlayFit.known(term.play)

    play =
      for {id, t} <- term.play, id in ids, into: %{} do
        {id,
         %{
           # (At once, one draft after the other: hundreds of them are gigabytes.)
           packs:
             for(
               {pod, pack} <- t.packs,
               pack = Doppelgang.Value.filled(pack, term.names.positions),
               do: {pod, Doppelgang.Value.halved(pack)}
             ),
           # (Lessons whose inputs begin as today's are read: what came later is 0 in them, `Doppelgang.Agents.Lessons`.)
           labels: if(List.starts_with?(now.options, term.names.options), do: t.labels, else: [])
         }}
      end

    %{pod: %{term.pod | games: games, seats: seats}, play: play}
  end

  defp together([]), do: nil

  defp together(plays) do
    for play <- plays, {id, _} <- play, uniq: true, into: %{} do
      own = for play <- plays, t = play[id], do: t
      {id, %{packs: Enum.flat_map(own, & &1.packs), labels: Enum.flat_map(own, & &1.labels)}}
    end
  end

  # The runs of an environment, those with the newest networks first.
  defp runs(folder, env) do
    for(
      file <- Path.wildcard(Path.join(folder, "**/run.json")),
      %{"kind" => @kind} = run <- [read_json(file)],
      run["env"] == to_string(env),
      do: {Path.dirname(file), run}
    )
    |> Enum.sort_by(fn {_, run} -> {-run["networks_at"], -run["base"]} end)
  end

  defp seeds(dir) do
    for(
      f <- Path.wildcard(Path.join(dir, "*.etf")),
      do: f |> Path.basename(".etf") |> String.to_integer()
    )
    |> Enum.sort()
  end

  defp marks(dir) do
    case File.read(Path.join(dir, "learned.jsonl")) do
      {:ok, text} -> for line <- String.split(text, "\n", trim: true), do: :json.decode(line)
      _ -> []
    end
  end

  defp own!(folder) do
    if folder |> Path.expand() |> String.downcase() |> String.contains?("17lands"),
      do: raise(ArgumentError, "#{folder} is for 17lands data, from which our bots don't learn")
  end

  defp read_json(file), do: file |> File.read!() |> :json.decode()
  defp json!(file, map), do: File.write!(file, encode(map))
  defp encode(map), do: map |> :json.encode() |> IO.iodata_to_binary()
end
