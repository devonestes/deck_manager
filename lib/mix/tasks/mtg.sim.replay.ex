defmodule Mix.Tasks.Mtg.Sim.Replay do
  @shortdoc "Replay earlier drafts' decks with different Forge AI settings"

  @moduledoc """
  Plays the decks of earlier drafts again with other Forge settings, so the
  only difference from the original results is how the games were played.
  Appends to `data/sim/<cube>/<to>.jsonl`; resumable.

      mix mtg.sim.replay pauper_cube --from learned --to learned-hardest \\
        --ai Hardest --mc max --workers 2 --fast
      mix mtg.sim.report pauper_cube --experiment learned-hardest

  `--from` defaults to the main `results.jsonl`. `--ai` is a profile from
  Forge's `res/ai` (Default, Cautious, Reckless, Experimental, Hard, Hardest);
  `--mc` is Forge's flat Monte Carlo search: on, max or off.
  """

  use Mix.Task

  alias DeckManager.Sim

  @switches [
    from: :string,
    to: :string,
    ai: :string,
    mc: :string,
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
      {opts, [cube], []} when is_list(opts) ->
        unless opts[:to], do: Mix.raise("--to is required")
        Mix.Task.run("app.start")
        started = System.monotonic_time(:second)

        sim_opts =
          opts
          |> Keyword.take([:ai, :workers, :match, :clock, :limit])
          |> Keyword.put(:background, !opts[:fast])
          |> Keyword.merge(if opts[:mc], do: [monte_carlo: opts[:mc]], else: [])
          |> Keyword.merge(
            if opts[:until], do: [until: Mix.Tasks.Mtg.Sim.deadline(opts[:until])], else: []
          )
          |> Keyword.put(:on_result, fn record, n ->
            elapsed = div(System.monotonic_time(:second) - started, 60)

            status =
              if record["error"],
                do: "FAILED: #{String.slice(inspect(record["error"]), 0, 300)}",
                else: "#{length(record["games"])} games in #{record["seconds"]}s"

            Mix.shell().info("[#{n}] draft #{record["draft"]}: #{status} (#{elapsed}m elapsed)")
          end)

        Mix.shell().info("Replaying #{opts[:from] || "results"} as #{opts[:to]}...")
        Sim.replay(cube, opts[:from], opts[:to], sim_opts)
        Mix.shell().info("Done. Run: mix mtg.sim.report #{cube} --experiment #{opts[:to]}")

      _ ->
        Mix.raise(
          "usage: mix mtg.sim.replay <cube> --to NAME [--from NAME] [--ai PROFILE] [--mc on|max|off] [--workers N] [--fast] [--limit N] [--until HH:MM]"
        )
    end
  end
end
