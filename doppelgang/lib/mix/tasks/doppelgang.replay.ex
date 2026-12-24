defmodule Mix.Tasks.Doppelgang.Replay do
  @shortdoc "Top players' play from 17Lands replay data, against the engine's"

  @moduledoc """
  Steps, each reading and writing files in `--dir` (default `data/replay/<set>`):

      mix doppelgang.replay load fdn
      mix doppelgang.replay human fdn
      mix doppelgang.replay engine fdn --games 400
      mix doppelgang.replay compare fdn
      mix doppelgang.replay train fdn
      mix doppelgang.replay eval fdn --pairs 150

    * `load`: streams `data/17lands/replay_data_public.<SET>.PremierDraft.csv.gz` (see
      `Doppelgang.SeventeenLands.Replays`; `data/17lands/cards.csv` maps card ids), keeps top
      players' games (win-rate bucket at least `--min-rate`, default 0.6, and `--min-games`
      games, default 50) of the decks in `data/17lands/<set>_decks.etf` and gives each its
      deck's archetype (`Doppelgang.PlayModel.archetype/2`).
    * `human`: the statistics of `Doppelgang.Replay.Stats` for those games, by archetype.
    * `engine`: the same statistics for the engine, `--games` games per archetype of top
      players' decks of the archetype (the human sample's decks) played by the agent
      against top players' decks of any archetype, both with the play model.
    * `compare`: the largest differences, human against engine.
    * `train`: `Doppelgang.Replay.Imitation` models of the human decisions.
    * `eval`: engine statistics with the imitation agent, then games of the imitation agent
      against the current agent on the same decks.

  Data from 17lands.com, CC BY 4.0.
  """

  use Mix.Task

  alias Doppelgang.{Card, PlayModel}
  alias Doppelgang.Agents.Rules
  alias Doppelgang.Value.MLP
  alias Doppelgang.Replay.{Imitation, Stats, Trace}
  alias Doppelgang.SeventeenLands, as: SL
  alias Doppelgang.SeventeenLands.Replays

  @switches [
    dir: :string,
    min_rate: :float,
    min_games: :float,
    games: :integer,
    pairs: :integer,
    workers: :integer,
    limit: :integer,
    name: :string,
    imitate: :boolean,
    guides: :string,
    slack: :float
  ]

  @impl Mix.Task
  def run(args) do
    {opts, [step, set], _} = OptionParser.parse(args, strict: @switches)
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    Doppelgang.MemoryWatchdog.ensure_started()
    {:ok, _} = Application.ensure_all_started(:exla)
    dir = Keyword.get(opts, :dir, Path.join("data/replay", set))
    File.mkdir_p!(dir)

    ctx = %{
      set: set,
      dir: dir,
      opts: opts,
      workers: Keyword.get(opts, :workers, Doppelgang.Workers.default())
    }

    case step do
      "load" -> load(ctx)
      "human" -> human(ctx)
      "engine" -> engine(ctx)
      "compare" -> compare(ctx)
      "train" -> train(ctx)
      "eval" -> eval(ctx)
    end
  end

  defp load(%{set: set, dir: dir, opts: opts, workers: workers}) do
    min_rate = Keyword.get(opts, :min_rate, 0.6)
    min_games = Keyword.get(opts, :min_games, 50.0)
    upper = String.upcase(set)
    info = Replays.card_info("data/17lands/cards.csv")
    keep? = fn top -> SL.top?(top, min_rate, min_games) end
    path = "data/17lands/replay_data_public.#{upper}.PremierDraft.csv.gz"
    loaded = Replays.load(path, info, keep?, workers: workers, limit: opts[:limit])
    info("#{length(loaded.games)} top players' games")

    keys = loaded.games |> Enum.map(&{&1.draft_id, &1.build}) |> MapSet.new()
    blob = "data/17lands/#{set}_decks.etf" |> File.read!() |> :erlang.binary_to_term()
    names = List.to_tuple(blob.names)

    cache =
      for d <- blob.decks, MapSet.member?(keys, {d.draft_id, d.build}), into: %{} do
        cards =
          d |> SL.decode_deck(names) |> Enum.flat_map(fn {n, k} -> List.duplicate(n, k) end)

        {{d.draft_id, d.build},
         if(Enum.all?(cards, &Card.card?/1), do: {PlayModel.archetype(set, cards), cards})}
      end

    games =
      for g <- loaded.games, {archetype, cards} = cache[{g.draft_id, g.build}], cards != nil do
        g |> Map.put(:archetype, archetype) |> Map.put(:deck, cards)
      end

    info("#{length(games)} with a deck the engine can play")

    for {id, n} <- games |> Enum.frequencies_by(& &1.archetype) |> Enum.sort(),
        do: info("archetype #{inspect(id)}: #{n} games")

    write(dir, "games.etf", %{games: games, fields: loaded.fields})
  end

  ## Statistics

  defp human(%{dir: dir}) do
    %{games: games} = read(dir, "games.etf")

    stats =
      games
      |> Stream.filter(& &1.archetype)
      |> Stream.map(fn g ->
        %{archetype: g.archetype, won: g.won, segments: Replays.segments(g)}
      end)
      |> Stats.collect()

    write(dir, "human_stats.etf", stats)
    summary("top players", stats)
  end

  defp summary(label, stats) do
    info("\n== #{label}: all games")

    for {metric, value} <- Enum.sort_by(stats[:all], fn {m, _} -> Stats.order(m) end) do
      info(
        "  #{inspect(metric)}: #{Float.round(Stats.rate(value) || 0.0, 3)} (n=#{elem(value, 1)})"
      )
    end
  end

  # The engine's play: `--games` games per archetype of a top player's deck of it against a top
  # player's deck of any archetype, the first seat playing first in half of them.
  defp engine(%{dir: dir, opts: opts, workers: workers} = ctx) do
    per = Keyword.get(opts, :games, 200)
    pools = pools(dir)
    ids = pools |> Map.keys() |> Enum.sort()
    everyone = Enum.flat_map(pools, fn {_, decks} -> decks end)
    agent = agent_options(ctx)

    jobs =
      for id <- ids, n <- 1..per do
        rng = :rand.seed_s(:exsss, {id, n, 71})
        {mine, rng} = pick(pools[id], rng)
        {theirs, _} = pick(everyone, rng)
        {id, mine, theirs, id * 100_000 + n, rem(n, 2)}
      end

    info("#{length(jobs)} games")

    games =
      jobs
      |> Task.async_stream(
        fn {id, mine, theirs, seed, first} -> traced(id, mine, theirs, seed, first, agent) end,
        max_concurrency: workers,
        timeout: :infinity
      )
      |> Enum.flat_map(fn
        {:ok, nil} -> []
        {:ok, game} -> [game]
      end)

    info("#{length(games)} games finished, #{length(jobs) - length(games)} crashed")
    stats = Stats.collect(games)
    name = Keyword.get(opts, :name, "engine")
    write(dir, "#{name}_stats.etf", stats)
    summary(name, stats)
  end

  @guides %{"attack" => :attack, "hold" => :hold, "spend" => :spend}

  # The agent under test: the current one, or with `--imitate` the imitation model in `dir`
  # (`--guides attack,hold,spend` to use some of the guides, `--slack` for :spend's shift).
  defp agent_options(%{dir: dir, opts: opts}) do
    if opts[:imitate] do
      guides =
        opts
        |> Keyword.get(:guides, "attack,hold,spend")
        |> String.split(",")
        |> Enum.map(&Map.fetch!(@guides, &1))

      [imitate: Path.join(dir, "imitation.etf"), imitate_guides: guides] ++
        if(opts[:slack], do: [imitate_slack: opts[:slack]], else: [])
    else
      []
    end
  end

  defp pools(dir) do
    %{games: games} = read(dir, "games.etf")

    games
    |> Enum.filter(& &1.archetype)
    |> Enum.uniq_by(&{&1.draft_id, &1.build})
    |> Enum.filter(&(length(&1.deck) == 40))
    |> Enum.group_by(& &1.archetype, & &1.deck)
  end

  defp pick(list, rng) do
    {i, rng} = :rand.uniform_s(length(list), rng)
    {Enum.at(list, i - 1), rng}
  end

  # One game of `mine` (a deck, played with `agent`) against `theirs` (the default agent), the
  # user's turn segments, or nil if it crashed or never ended.
  defp traced(id, mine, theirs, seed, first, agent) do
    {decks, agents, user} =
      if first == 0,
        do: {[mine, theirs], [{Rules, [play_or_draw: :play] ++ agent}, {Rules, []}], 0},
        else: {[theirs, mine], [{Rules, [play_or_draw: :play]}, {Rules, agent}], 1}

    task =
      Task.async(fn ->
        try do
          Trace.play(decks, agents, seed: seed, max_decisions: 20_000, user: user)
        rescue
          _ -> nil
        end
      end)

    case Task.yield(task, 60_000) || Task.shutdown(task, :brutal_kill) do
      {:ok, %{result: %{winner: winner}, segments: segments}} ->
        %{archetype: id, won: winner == user, on_play: first == 0, segments: segments}

      _ ->
        nil
    end
  end

  # Imitation models from `--games` (default 60,000) of the top players' games, evaluated on
  # 5,000 others: cross-entropy against the share of the training targets as a constant.
  defp train(%{set: set, dir: dir, opts: opts}) do
    %{games: games} = read(dir, "games.etf")
    n = Keyword.get(opts, :games, 60_000)

    games =
      games
      |> Enum.filter(& &1.archetype)
      |> Enum.shuffle()
      |> Enum.map(&%{archetype: &1.archetype, segments: Replays.segments(&1)})

    {held, fit} = Enum.split(games, 5_000)
    rows = fit |> Enum.take(n) |> Imitation.rows()
    test = Imitation.rows(held)
    info("rows: " <> Enum.map_join(rows, ", ", fn {k, r} -> "#{k} #{length(r)}" end))
    model = Imitation.train(rows, set: set, epochs: Keyword.get(opts, :epochs, 12))

    for kind <- Imitation.kinds() do
      base = rows[kind] |> Enum.map(&elem(&1, 1)) |> then(&(Enum.sum(&1) / length(&1)))

      ce = fn p, y ->
        -(y * :math.log(max(p, 1.0e-6)) + (1 - y) * :math.log(max(1 - p, 1.0e-6)))
      end

      pairs = for {x, y} <- test[kind], do: {MLP.predict(model.nets[kind], x), y}
      m = length(pairs)
      loss = Enum.sum(for {p, y} <- pairs, do: ce.(p, y)) / m
      const = Enum.sum(for {_, y} <- pairs, do: ce.(base, y)) / m

      info(
        "#{kind}: held-out loss #{Float.round(loss, 4)} against constant #{Float.round(const, 4)} (#{m} rows)"
      )
    end

    Imitation.save(model, Path.join(dir, "imitation.etf"))
  end

  # The imitation agent against the current agent on the same deck: `--pairs` games per
  # archetype (default 100) with a deck of the archetype on both sides, the imitation agent
  # in either seat and either player going first, alternately.
  defp eval(%{dir: dir, opts: opts, workers: workers} = ctx) do
    per = Keyword.get(opts, :pairs, 100)
    pools = pools(dir)
    ids = pools |> Map.keys() |> Enum.sort()
    agent = agent_options(ctx)
    if agent == [], do: raise(ArgumentError, "eval needs --imitate")

    jobs =
      for id <- ids, n <- 1..per do
        {deck, _} = pick(pools[id], :rand.seed_s(:exsss, {id, n, 91}))
        {id, deck, id * 100_000 + n, rem(n, 2), rem(div(n, 2), 2)}
      end

    info("#{length(jobs)} games")

    results =
      jobs
      |> Task.async_stream(
        fn {id, deck, seed, first, seat} -> {id, mirror(deck, agent, seed, first, seat)} end,
        max_concurrency: workers,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, r} -> r end)

    info("crashes: #{Enum.count(results, fn {_, r} -> r == :crash end)}")
    for id <- ids, do: line(Integer.to_string(id), for({^id, r} <- results, do: score(r)))
    line("ALL", for({_, r} <- results, do: score(r)))
  end

  defp score(:win), do: 1.0
  defp score(:draw), do: 0.5
  defp score(_), do: 0.0

  defp line(label, scores) do
    scores = Enum.reject(scores, &is_nil/1)
    n = length(scores)
    mean = Enum.sum(scores) / n
    se = :math.sqrt(Enum.sum(Enum.map(scores, &((&1 - mean) * (&1 - mean)))) / max(n - 1, 1) / n)

    info(
      "#{String.pad_leading(label, 4)} n=#{n} imitation wins #{Float.round(100 * mean, 1)}% +-#{Float.round(196 * se, 1)}%"
    )
  end

  # `deck` against itself, the imitation agent in seat `seat`; seat `first` plays first.
  defp mirror(deck, agent, seed, first, seat) do
    agents =
      for s <- [0, 1] do
        base = if s == seat, do: agent, else: []
        {Rules, if(s == first, do: [play_or_draw: :play] ++ base, else: base)}
      end

    task =
      Task.async(fn ->
        try do
          Doppelgang.Game.play([deck, deck], agents, seed: seed, max_decisions: 20_000).result
        rescue
          _ -> :crash
        end
      end)

    case Task.yield(task, 60_000) || Task.shutdown(task, :brutal_kill) do
      {:ok, %{winner: ^seat}} -> :win
      {:ok, %{winner: nil}} -> :draw
      {:ok, %{winner: _}} -> :loss
      _ -> :crash
    end
  end

  defp compare(%{dir: dir, opts: opts}) do
    human = read(dir, "human_stats.etf")
    engine = read(dir, Keyword.get(opts, :name, "engine") <> "_stats.etf")
    info("metric: human, engine, relative difference, n (all archetypes)")
    show(Stats.compare(human, engine, :all, 500), 18)

    for id <- human |> Map.keys() |> Enum.reject(&(&1 == :all)) |> Enum.sort() do
      info("\narchetype #{id}")
      show(Stats.compare(human, engine, id, 150), 5)
    end
  end

  defp show(rows, n) do
    for {metric, h, e, diff, count} <- Enum.take(rows, n) do
      info(
        "  #{String.pad_trailing(inspect(metric), 24)} #{Float.round(h, 3)} #{Float.round(e, 3)} #{signed(diff)} n=#{count}"
      )
    end
  end

  defp signed(x), do: "#{if x >= 0, do: "+", else: ""}#{Float.round(100 * x, 0)}%"

  defp read(dir, name), do: dir |> Path.join(name) |> File.read!() |> :erlang.binary_to_term()

  defp write(dir, name, term), do: File.write!(Path.join(dir, name), :erlang.term_to_binary(term))
  defp info(text), do: Mix.shell().info(text)
end
