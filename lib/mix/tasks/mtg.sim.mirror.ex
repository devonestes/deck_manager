defmodule Mix.Tasks.Mtg.Sim.Mirror do
  @shortdoc "Play the learned deck model's builds against the heuristic builder's"

  @moduledoc """
  For every pool in a cube's earlier drafts, build it with both the heuristic
  deckbuilder and the learned deck model and have Forge play the two builds
  against each other (best of 3). Same pool, so the result measures only the
  deckbuilding. Appends to `data/sim/<cube>/mirror.jsonl`; resumable.

      mix mtg.sim.mirror pauper_cube --workers 6 --fast --until 02:30
      mix mtg.sim.report pauper_cube --experiment mirror
  """

  use Mix.Task

  alias DeckManager.Sim

  @switches [
    workers: :integer,
    match: :integer,
    clock: :integer,
    until: :string,
    fast: :boolean,
    limit: :integer
  ]

  @impl Mix.Task
  def run(args) do
    case OptionParser.parse(args, strict: @switches) do
      {opts, [cube], []} ->
        Mix.Task.run("app.start")
        started = System.monotonic_time(:second)

        opts =
          opts
          |> Keyword.drop([:until, :fast])
          |> Keyword.put(:background, !opts[:fast])
          |> Keyword.merge(
            if opts[:until], do: [until: Mix.Tasks.Mtg.Sim.deadline(opts[:until])], else: []
          )
          |> Keyword.put(:on_result, fn record, n ->
            played = Enum.reject(record.seats, & &1.identical)
            games = played |> Enum.flat_map(& &1.games)
            won = Enum.count(games, &String.starts_with?(&1.winner || "", "m"))
            elapsed = div(System.monotonic_time(:second) - started, 60)

            Mix.shell().info(
              "[#{n}] draft #{record.draft}: #{length(played)}/8 pools differ, model won #{won}/#{length(games)} games (#{record.seconds}s, #{elapsed}m elapsed)"
            )
          end)

        Mix.shell().info(
          "Deckbuilder mirror for #{cube} with #{Keyword.get(opts, :workers, 2)} workers..."
        )

        Sim.mirror(cube, opts)
        Mix.shell().info("Done. Run: mix mtg.sim.report #{cube} --experiment mirror")

      _ ->
        Mix.raise(
          "usage: mix mtg.sim.mirror <cube> [--workers N] [--until HH:MM] [--fast] [--limit N]"
        )
    end
  end
end
