defmodule DeckManager.Sim do
  @moduledoc """
  Cube simulation: bots draft a cube, build decks, and Forge's AI plays them
  against each other, so we can see which colors, archetypes and cards win.

  Each draft is one record (decks, picks and every game's result), appended to
  `data/sim/<cube>/results.jsonl` as soon as it finishes. Runs are therefore
  resumable and cumulative: stop whenever, and the next run adds drafts on top.

  The bots' card ratings start from `Rating`'s heuristic. With `learn: true`
  they're corrected by the win rates seen in earlier drafts, so the drafters
  get better as results accumulate (and their picks start to reflect what
  actually wins in this cube rather than what the heuristic guessed).

  Experiments go to their own file, `data/sim/<cube>/<experiment>.jsonl`: e.g.
  drafts where some seats use the learned pick model (`:model_seats`) and the
  learned deckbuilder (`builder: :model`), or `mirror/2`, which rebuilds the
  pools of earlier drafts both ways and plays the two builds against each other.

  Win rates come from Forge's AI, which plays simple proactive decks better than
  control or combo; read the numbers as "worth checking", not ground truth.
  """

  alias DeckManager.Sim.{Cube, Deckbuilder, Draft, Forge, Model, Rating, Stats}

  require Logger

  @doc "Where a cube's results live (or an experiment's, if named)."
  def results_path(cube, experiment \\ nil)
  def results_path(cube, nil), do: "data/sim/#{cube}/results.jsonl"
  def results_path(cube, experiment), do: "data/sim/#{cube}/#{experiment}.jsonl"

  @doc """
  All recorded drafts for a cube (string-keyed maps), oldest first. Games
  involving a deck that isn't in the draft (stale files Forge picked up) are
  dropped.
  """
  def results(cube, experiment \\ nil) do
    path = results_path(cube, experiment)

    if File.exists?(path) do
      path |> File.stream!() |> Enum.map(&(&1 |> Jason.decode!() |> own_games()))
    else
      []
    end
  end

  @doc false
  def own_games(%{"decks" => decks, "games" => games} = record) when is_list(games) do
    names = MapSet.new(decks, & &1["name"])
    %{record | "games" => Enum.filter(games, &(&1["a"] in names and &1["b"] in names))}
  end

  def own_games(record), do: record

  @doc """
  Run `drafts` more drafts of `cube`, `workers` at a time. Calls `on_result`
  with each record (and the count done) as it lands.

  Options: `:drafts` (10), `:workers` (2), `:learn` (false), `:match`,
  `:clock`, `:background` (passed to Forge), `:on_result`, `:until` (a
  `DateTime`: start no draft after it), `:experiment` (results file name),
  `:model_seats` (seats drafted by the pick model), `:builder` (`:heuristic`
  or `:model`).
  """
  def run(cube, opts \\ []) do
    {cards, missing} = Cube.load(cube)
    if missing != [], do: Logger.warning("Not in Scryfall, left out: #{Enum.join(missing, ", ")}")

    unsupported = unsupported(cards)

    if unsupported != [],
      do: Logger.warning("Forge lacks scripts for: #{Enum.join(unsupported, ", ")}")

    cards = Enum.reject(cards, &(&1.name in unsupported))

    previous = results(cube)
    learn? = Keyword.get(opts, :learn, false)
    values = values(cards, previous, learn?)
    experiment = Keyword.get(opts, :experiment)
    if Keyword.get(opts, :model_seats, []) != [] or opts[:builder] == :model, do: ensure_model()

    start =
      cube
      |> results(experiment)
      |> Enum.map(& &1["draft"])
      |> Enum.max(fn -> -1 end)
      |> Kernel.+(1)

    ids = start..(start + Keyword.get(opts, :drafts, 10) - 1)//1
    on_result = Keyword.get(opts, :on_result, fn _, _ -> :ok end)
    path = results_path(cube, experiment)
    File.mkdir_p!(Path.dirname(path))

    ids
    |> Stream.take_while(fn _ -> before?(opts[:until]) end)
    |> Task.async_stream(&draft_and_play(cube, cards, values, &1, learn?, opts),
      max_concurrency: Keyword.get(opts, :workers, 2),
      timeout: :infinity,
      ordered: false
    )
    |> Stream.with_index(1)
    |> Enum.each(fn
      # Interrupted drafts aren't saved, so a resumed run simply redoes them.
      {{:ok, %{error: :interrupted}}, _done} ->
        :ok

      {{:ok, record}, done} ->
        File.write!(path, Jason.encode!(record) <> "\n", [:append])
        on_result.(record, done)
    end)
  end

  defp before?(nil), do: true
  defp before?(deadline), do: DateTime.compare(DateTime.utc_now(), deadline) == :lt

  defp ensure_model do
    if Process.whereis(Model) == nil, do: {:ok, _} = Model.start_link()
  end

  defp values(cards, _previous, false), do: Rating.heuristic(cards)

  defp values(cards, previous, true) do
    learned = previous |> Stats.card_stats() |> Rating.learned()
    Rating.combine(Rating.heuristic(cards), learned)
  end

  defp unsupported(cards) do
    known = Forge.known_names()

    cards
    |> Enum.reject(&MapSet.member?(known, Cube.forge_name(&1)))
    |> Enum.map(& &1.name)
    |> Enum.uniq()
  end

  @doc "Draft, build and play one draft; returns its record."
  def draft_and_play(cube, cards, values, id, learn?, opts \\ []) do
    seed = :erlang.phash2({cube, id})
    started = System.monotonic_time(:second)

    model_seats = Keyword.get(opts, :model_seats, [])
    builder = Keyword.get(opts, :builder, :heuristic)
    seats = Draft.run(cards, seed: seed, values: values, model_seats: model_seats)
    built = build(Enum.map(seats, & &1.picks), values, builder)

    decks =
      seats
      |> Enum.zip(built)
      |> Enum.map(fn {%{seat: seat, picks: picks}, deck} ->
        {"s#{seat}-#{Enum.join(deck.colors)}", seat, picks, deck}
      end)

    {games, error} =
      case Forge.round_robin(Enum.map(decks, fn {name, _, _, deck} -> {name, deck} end), opts) do
        {:ok, games} -> {games, nil}
        {:error, reason} -> {[], reason}
      end

    %{
      draft: id,
      seed: seed,
      learned: learn?,
      experiment: opts[:experiment],
      builder: builder,
      at: DateTime.utc_now() |> DateTime.to_iso8601(),
      seconds: System.monotonic_time(:second) - started,
      error: error,
      games: games,
      decks:
        Enum.map(decks, fn {name, seat, picks, deck} ->
          %{
            name: name,
            seat: seat,
            colors: Enum.join(deck.colors),
            spells: Enum.map(deck.spells, & &1.name),
            lands: Enum.map(deck.lands, & &1.name),
            basics: deck.basics,
            picks: Enum.map(picks, & &1.name),
            drafter: if(seat in model_seats, do: "model", else: "heuristic")
          }
        end)
    }
  end

  defp build(pools, values, :heuristic), do: Enum.map(pools, &Deckbuilder.build(&1, values))
  defp build(pools, _values, :model), do: Model.builds(pools)

  @doc """
  Rebuild every pool of the cube's earlier drafts (`results.jsonl`) with both
  deckbuilders and play the two builds of each pool against each other, so the
  only difference between the decks is how they were built. Identical builds
  aren't played. Appends one record per draft to `mirror.jsonl`; resumable.

  Options: `:workers` (2), `:match` (best-of, 3), `:clock`, `:background`,
  `:until`, `:limit` (drafts), `:on_result`.
  """
  def mirror(cube, opts \\ []) do
    {cards, _} = Cube.load(cube)
    by_name = Map.new(cards, &{&1.name, &1})
    values = Rating.heuristic(cards)
    ensure_model()

    done = cube |> results("mirror") |> MapSet.new(& &1["draft"])
    path = results_path(cube, "mirror")
    on_result = Keyword.get(opts, :on_result, fn _, _ -> :ok end)
    forge_opts = [match: 3] |> Keyword.merge(Keyword.take(opts, [:match, :clock, :background]))

    cube
    |> results()
    |> Enum.filter(&(&1["error"] == nil and &1["draft"] not in done))
    |> Enum.take(Keyword.get(opts, :limit, 1_000_000))
    |> Stream.take_while(fn _ -> before?(opts[:until]) end)
    |> Task.async_stream(&mirror_draft(&1, by_name, values, forge_opts),
      max_concurrency: Keyword.get(opts, :workers, 2),
      timeout: :infinity,
      ordered: false
    )
    |> Stream.with_index(1)
    |> Enum.each(fn {{:ok, record}, n} ->
      if Enum.any?(record.seats, &(&1.error == :interrupted)) do
        :ok
      else
        File.write!(path, Jason.encode!(record) <> "\n", [:append])
        on_result.(record, n)
      end
    end)
  end

  defp mirror_draft(record, by_name, values, forge_opts) do
    started = System.monotonic_time(:second)

    pools =
      record["decks"]
      |> Enum.sort_by(& &1["seat"])
      |> Enum.map(fn d -> Enum.map(d["picks"], &Map.fetch!(by_name, &1)) end)

    heuristic = Enum.map(pools, &Deckbuilder.build(&1, values))
    model = Model.builds(pools)

    seats =
      [heuristic, model]
      |> Enum.zip()
      |> Enum.with_index()
      |> Enum.map(fn {{h, m}, seat} ->
        if summary(h).cards == summary(m).cards and h.basics == m.basics do
          %{
            seat: seat,
            identical: true,
            games: [],
            error: nil,
            heuristic: summary(h),
            model: summary(m)
          }
        else
          {games, error} =
            case Forge.round_robin([{"h#{seat}", h}, {"m#{seat}", m}], forge_opts) do
              {:ok, games} -> {games, nil}
              {:error, reason} -> {[], reason}
            end

          %{
            seat: seat,
            identical: false,
            games: games,
            error: error,
            heuristic: summary(h),
            model: summary(m)
          }
        end
      end)

    %{
      draft: record["draft"],
      at: DateTime.utc_now() |> DateTime.to_iso8601(),
      seconds: System.monotonic_time(:second) - started,
      seats: seats
    }
  end

  defp summary(deck) do
    %{
      colors: Enum.join(deck.colors),
      cards: (deck.spells ++ deck.lands) |> Enum.map(& &1.name) |> Enum.sort(),
      basics: deck.basics
    }
  end

  @doc """
  Play the decks of earlier drafts (from experiment `from`, `nil` for
  `results.jsonl`) again with different Forge options, e.g. another AI
  profile, so the only change is how the games are played. Appends to
  `<to>.jsonl`, keeping each record's decks; resumable.

  Options: `:workers` (2), `:match`, `:clock`, `:background`, `:ai`,
  `:monte_carlo`, `:until`, `:limit` (drafts), `:on_result`.
  """
  def replay(cube, from, to, opts \\ []) do
    {cards, _} = Cube.load(cube)
    by_name = Map.new(cards, &{&1.name, &1})
    done = cube |> results(to) |> MapSet.new(& &1["draft"])
    path = results_path(cube, to)
    on_result = Keyword.get(opts, :on_result, fn _, _ -> :ok end)
    forge_opts = Keyword.take(opts, [:match, :clock, :background, :ai, :monte_carlo])
    File.mkdir_p!(Path.dirname(path))

    cube
    |> results(from)
    |> Enum.filter(&(&1["error"] == nil and &1["draft"] not in done))
    |> Enum.take(Keyword.get(opts, :limit, 1_000_000))
    |> Stream.take_while(fn _ -> before?(opts[:until]) end)
    |> Task.async_stream(&replay_draft(&1, by_name, from, to, forge_opts),
      max_concurrency: Keyword.get(opts, :workers, 2),
      timeout: :infinity,
      ordered: false
    )
    |> Stream.with_index(1)
    |> Enum.each(fn {{:ok, record}, n} ->
      if record["error"] != :interrupted do
        File.write!(path, Jason.encode!(record) <> "\n", [:append])
        on_result.(record, n)
      end
    end)
  end

  defp replay_draft(record, by_name, from, to, forge_opts) do
    started = System.monotonic_time(:second)

    decks =
      Enum.map(record["decks"], fn d ->
        cards = &Enum.map(d[&1], fn name -> Map.fetch!(by_name, name) end)
        {d["name"], %{spells: cards.("spells"), lands: cards.("lands"), basics: d["basics"]}}
      end)

    {games, error} =
      case Forge.round_robin(decks, forge_opts) do
        {:ok, games} -> {games, nil}
        {:error, reason} -> {[], reason}
      end

    Map.merge(record, %{
      "games" => games,
      "error" => error,
      "experiment" => to,
      "replayed_from" => from || "results",
      "forge" => forge_opts |> Keyword.drop([:background]) |> Map.new(),
      "seconds" => System.monotonic_time(:second) - started,
      "at" => DateTime.utc_now() |> DateTime.to_iso8601()
    })
  end
end
