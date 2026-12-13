defmodule DeckManager.Sim.Calibration do
  @moduledoc """
  How well does Forge's AI reproduce human results? Real 17Lands decks (from
  `ml/prep_calibration.py`, with each deck's real record) are played against
  each other in Forge, pods of 8 in a round robin, and
  `ml/calibration_report.py` compares Forge's win rates with the real ones:
  by color, by color pair, by card, and deck by deck.

  Pods are fixed by the seed, so every experiment (Forge settings) plays the
  same decks against the same opponents and experiments compare pod for pod.
  Results go to `data/calibration/<set>/<experiment>.jsonl`; resumable.
  """

  alias DeckManager.Scryfall
  alias DeckManager.Sim.{Cube, Forge}

  @basics ~w(Plains Island Swamp Mountain Forest Wastes)
  @pod 8

  def dir(set), do: "data/calibration/#{set}"
  def results_path(set, experiment), do: Path.join(dir(set), "#{experiment}.jsonl")

  @doc """
  The set's decks as `{id, deck}` (shaped for `Forge.dck/2`), shuffled into
  pod order by `seed`, leaving out decks with cards Forge doesn't know.
  Returns `{decks, skipped}`.
  """
  def decks(set, seed \\ 0) do
    index = name_index()
    known = Forge.known_names()

    {ok, skipped} =
      Path.join(dir(set), "decks.jsonl")
      |> File.stream!()
      |> Enum.map(&Jason.decode!/1)
      |> Enum.map(&{&1["id"], to_deck(&1["cards"], index)})
      |> Enum.split_with(fn {_, deck} ->
        deck != nil and Enum.all?(deck.spells, &(Cube.forge_name(&1) in known))
      end)

    :rand.seed(:exsss, {seed, 17, 42})
    {Enum.shuffle(ok), length(skipped)}
  end

  # 17Lands names two-faced cards (adventures, transforming cards, ...) by their
  # front face; Scryfall by the full "Front // Back" name.
  defp name_index do
    index = Scryfall.by_name()

    Enum.reduce(index, index, fn {name, card}, acc ->
      case String.split(name, " // ") do
        [front, _ | _] -> Map.put_new(acc, front, card)
        _ -> acc
      end
    end)
  end

  defp to_deck(cards, index) do
    {basics, rest} = Enum.split_with(cards, fn {name, _} -> name in @basics end)

    spells =
      Enum.flat_map(rest, fn {name, n} ->
        case index do
          %{^name => card} -> List.duplicate(card, n)
          _ -> [nil]
        end
      end)

    if nil in spells, do: nil, else: %{spells: spells, lands: [], basics: Map.new(basics)}
  end

  @doc """
  Play up to `:pods` pods (default 100) of `set` with the given Forge options
  (`:ai`, `:monte_carlo`, `:match`, `:clock`, `:background`), `:workers` at a
  time, into `<experiment>.jsonl`. Also `:until`, `:seed`, `:on_result`.
  """
  def run(set, experiment, opts \\ []) do
    {decks, skipped} = decks(set, Keyword.get(opts, :seed, 0))
    path = results_path(set, experiment)

    done =
      if File.exists?(path),
        do: path |> File.stream!() |> MapSet.new(&Jason.decode!(&1)["pod"]),
        else: MapSet.new()

    forge_opts =
      Keyword.take(opts, [:ai, :monte_carlo, :match, :clock, :background, :engine, :policy])

    on_result = Keyword.get(opts, :on_result, fn _, _ -> :ok end)
    deadline = opts[:until]

    decks
    |> Enum.chunk_every(@pod, @pod, :discard)
    |> Enum.with_index()
    |> Enum.take(Keyword.get(opts, :pods, 100))
    |> Enum.reject(fn {_, pod} -> pod in done end)
    |> Stream.take_while(fn _ ->
      deadline == nil or DateTime.compare(DateTime.utc_now(), deadline) == :lt
    end)
    |> Task.async_stream(&play_pod(&1, forge_opts),
      max_concurrency: Keyword.get(opts, :workers, 2),
      timeout: :infinity,
      ordered: false
    )
    |> Stream.with_index(1)
    |> Enum.each(fn {{:ok, record}, n} ->
      if record.error != :interrupted do
        File.write!(path, Jason.encode!(record) <> "\n", [:append])
        on_result.(record, n)
      end
    end)

    skipped
  end

  # engine "forge": Forge's own simulator; "runner": our game runner on Forge's rules, with a policy set.
  defp play(named, opts) do
    case Keyword.get(opts, :engine, "forge") do
      "forge" ->
        Forge.round_robin(named, Keyword.drop(opts, [:engine, :policy]))

      "runner" ->
        DeckManager.Play.round_robin(named,
          match: Keyword.get(opts, :match, 1),
          clock: Keyword.get(opts, :clock, 180),
          policies: DeckManager.Play.policies(Keyword.get(opts, :policy, "forge")),
          ai: opts[:ai],
          monte_carlo: opts[:monte_carlo]
        )
    end
  end

  defp play_pod({pod_decks, pod}, forge_opts) do
    started = System.monotonic_time(:second)
    named = Enum.map(pod_decks, fn {id, deck} -> {"d#{id}", deck} end)

    {games, error} =
      case play(named, forge_opts) do
        {:ok, games} -> {games, nil}
        {:error, reason} -> {[], reason}
      end

    %{
      pod: pod,
      decks: Enum.map(pod_decks, &elem(&1, 0)),
      games: games,
      error: error,
      forge: forge_opts |> Keyword.drop([:background]) |> Map.new(),
      seconds: System.monotonic_time(:second) - started,
      at: DateTime.utc_now() |> DateTime.to_iso8601()
    }
  end
end
