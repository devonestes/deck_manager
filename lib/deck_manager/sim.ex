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

  Win rates come from Forge's AI, which plays simple proactive decks better than
  control or combo; read the numbers as "worth checking", not ground truth.
  """

  alias DeckManager.Sim.{Cube, Deckbuilder, Draft, Forge, Rating, Stats}

  require Logger

  @doc "Where a cube's results live."
  def results_path(cube), do: "data/sim/#{cube}/results.jsonl"

  @doc """
  All recorded drafts for a cube (string-keyed maps), oldest first. Games
  involving a deck that isn't in the draft (stale files Forge picked up) are
  dropped.
  """
  def results(cube) do
    path = results_path(cube)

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
  `:clock` (passed to Forge), `:on_result`.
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

    start = previous |> Enum.map(& &1["draft"]) |> Enum.max(fn -> -1 end) |> Kernel.+(1)
    ids = start..(start + Keyword.get(opts, :drafts, 10) - 1)//1
    on_result = Keyword.get(opts, :on_result, fn _, _ -> :ok end)
    path = results_path(cube)
    File.mkdir_p!(Path.dirname(path))

    ids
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

    decks =
      cards
      |> Draft.run(seed: seed, values: values)
      |> Enum.map(fn %{seat: seat, picks: picks} ->
        deck = Deckbuilder.build(picks, values)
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
            picks: Enum.map(picks, & &1.name)
          }
        end)
    }
  end
end
