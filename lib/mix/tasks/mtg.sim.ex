defmodule Mix.Tasks.Mtg.Sim do
  @shortdoc "Simulate drafts of a cube and play them out with Forge's AI"

  @moduledoc """
  Bots draft the cube (8 seats, 3×15), build 40-card decks, and Forge's AI
  plays every deck against every other (28 games per draft). Results append
  to `data/sim/<cube>/results.jsonl`, so runs resume and accumulate.

      mix mtg.sim pauper_cube                     # 10 drafts, 2 workers
      mix mtg.sim pauper_cube --drafts 100        # leave it running
      mix mtg.sim pauper_cube --workers 1         # lighter on the machine
      mix mtg.sim pauper_cube --learn             # draft with ratings learned so far
      mix mtg.sim pauper_cube --match 3           # best-of-3 instead of single games
      mix mtg.sim pauper_cube --dry-run           # draft + build one, print decks, no Forge

  Learned models (`ml/`, run through `DeckManager.Sim.Model`), as experiments
  written to `data/sim/<cube>/<experiment>.jsonl`:

      mix mtg.sim pauper_cube --drafters mixed --builder model --experiment mixed
          # seats 0,2,4,6 drafted by the pick model, the rest by heuristic bots;
          # every deck built by the deck model
      mix mtg.sim pauper_cube --drafters model --builder model --experiment learned

  Unattended runs: `--until 06:45` starts no draft after that (local) time;
  `--fast` drops the background priority so Forge can use every core.

  Each worker is one low-priority Java process (~1 GB RAM, ~1 core). Ctrl-C
  twice stops; finished drafts are already saved.

  See the results with `mix mtg.sim.report <cube>`. Needs Forge and Java; see
  `DeckManager.Sim.Forge`.
  """

  use Mix.Task

  alias DeckManager.Sim
  alias DeckManager.Sim.{Cube, Deckbuilder, Draft, Rating}

  @switches [
    drafts: :integer,
    workers: :integer,
    learn: :boolean,
    match: :integer,
    clock: :integer,
    dry_run: :boolean,
    drafters: :string,
    builder: :string,
    experiment: :string,
    until: :string,
    fast: :boolean
  ]

  @impl Mix.Task
  def run(args) do
    case OptionParser.parse(args, strict: @switches) do
      {opts, [cube], []} ->
        Mix.Task.run("app.start")
        if opts[:dry_run], do: dry_run(cube), else: simulate(cube, sim_opts(opts))

      _ ->
        Mix.raise("usage: mix mtg.sim <cube> [--drafts N] [--workers N] [--learn] [--dry-run]")
    end
  end

  defp sim_opts(opts) do
    model_seats =
      case Keyword.get(opts, :drafters, "heuristic") do
        "heuristic" -> []
        "mixed" -> [0, 2, 4, 6]
        "model" -> Enum.to_list(0..7)
        other -> Mix.raise("--drafters must be heuristic, mixed or model, not #{other}")
      end

    builder =
      case Keyword.get(opts, :builder, "heuristic") do
        "heuristic" -> :heuristic
        "model" -> :model
        other -> Mix.raise("--builder must be heuristic or model, not #{other}")
      end

    opts
    |> Keyword.drop([:drafters, :until, :fast])
    |> Keyword.merge(model_seats: model_seats, builder: builder, background: !opts[:fast])
    |> Keyword.merge(if opts[:until], do: [until: deadline(opts[:until])], else: [])
  end

  @doc """
  The next `HH:MM` (local time) as a UTC `DateTime`. A time that passed less
  than 6 hours ago counts as already passed (so a restarted overnight script
  skips phases whose time is up instead of running them until tomorrow).
  """
  def deadline(hh_mm, local_now \\ NaiveDateTime.local_now()) do
    [h, m] = hh_mm |> String.split(":") |> Enum.map(&String.to_integer/1)
    target = %{local_now | hour: h, minute: m, second: 0, microsecond: {0, 0}}
    diff = NaiveDateTime.diff(target, local_now)

    seconds =
      cond do
        diff > 0 -> diff
        diff > -6 * 3600 -> diff
        true -> diff + 86_400
      end

    DateTime.add(DateTime.utc_now(), seconds, :second)
  end

  defp simulate(cube, opts) do
    total = Keyword.get(opts, :drafts, 10)
    started = System.monotonic_time(:second)

    Mix.shell().info(
      "Simulating #{total} drafts of #{cube} with #{Keyword.get(opts, :workers, 2)} workers..."
    )

    Sim.run(
      cube,
      Keyword.put(opts, :on_result, fn record, done ->
        elapsed = System.monotonic_time(:second) - started
        eta = div(elapsed * (total - done), done)

        status =
          if record.error,
            do: "FAILED: #{String.slice(record.error, 0, 300)}",
            else: "#{length(record.games)} games in #{record.seconds}s"

        Mix.shell().info(
          "[#{done}/#{total}] draft #{record.draft}: #{status} (ETA #{div(eta, 60)}m)"
        )
      end)
    )

    Mix.shell().info("Done. Run: mix mtg.sim.report #{cube}")
  end

  defp dry_run(cube) do
    {cards, missing} = Cube.load(cube)
    if missing != [], do: Mix.shell().info("Not found: #{Enum.join(missing, ", ")}")
    values = Rating.heuristic(cards)

    cards
    |> Draft.run(seed: :rand.uniform(1_000_000), values: values)
    |> Enum.each(fn %{seat: seat, picks: picks} ->
      deck = Deckbuilder.build(picks, values)

      Mix.shell().info("""

      Seat #{seat} (#{Enum.join(deck.colors)}), first picks: #{picks |> Enum.take(5) |> Enum.map_join(", ", & &1.name)}
        #{deck.spells |> Enum.sort_by(& &1.cmc) |> Enum.map_join("\n  ", &"#{&1.cmc |> trunc()} #{&1.name}")}
        #{Enum.map_join(deck.lands, ", ", & &1.name)} #{inspect(deck.basics)}
      """)
    end)
  end
end
