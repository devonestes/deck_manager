defmodule Mix.Tasks.Mtg.Calibrate do
  @shortdoc "Play real 17Lands decks in Forge to measure the AI against human results"

  @moduledoc """
  Plays real 17Lands decks against each other in Forge (pods of 8, round
  robin) so `ml/calibration_report.py` can compare Forge's win rates with the
  decks' real ones. Prepare the decks first:

      cd ml && uv run python prep_calibration.py BLB DSK FDN

  Then, for each Forge setting to test:

      mix mtg.calibrate BLB --pods 300 --workers 2
      mix mtg.calibrate BLB --experiment hardest --ai Hardest --mc max --pods 100
      mix mtg.calibrate BLB --experiment runner-forge --engine runner --pods 100

  `--engine runner` plays through our own game runner (`DeckManager.Play`) on
  Forge's rules, with `--policy` naming the policy set (`forge`: Forge's AI
  makes every decision, which should reproduce the `forge` engine's results;
  `random`: random legal choices, a fuzz test).
      cd ml && uv run python calibration_report.py BLB default hardest

  Every experiment plays the same pods. Results append to
  `data/calibration/<set>/<experiment>.jsonl`; resumable. `--fast` drops the
  background priority, `--until HH:MM` starts no pod after that time.
  """

  use Mix.Task

  alias DeckManager.Sim.Calibration

  @switches [
    experiment: :string,
    pods: :integer,
    workers: :integer,
    ai: :string,
    mc: :string,
    engine: :string,
    policy: :string,
    match: :integer,
    clock: :integer,
    until: :string,
    fast: :boolean,
    seed: :integer
  ]

  @impl Mix.Task
  def run(args) do
    case OptionParser.parse(args, strict: @switches) do
      {opts, [set], []} ->
        Mix.Task.run("app.start")
        experiment = Keyword.get(opts, :experiment, "default")
        started = System.monotonic_time(:second)

        run_opts =
          opts
          |> Keyword.take([:pods, :workers, :ai, :match, :clock, :seed, :engine, :policy])
          |> Keyword.put(:background, !opts[:fast])
          |> Keyword.merge(if opts[:mc], do: [monte_carlo: opts[:mc]], else: [])
          |> Keyword.merge(
            if opts[:until], do: [until: Mix.Tasks.Mtg.Sim.deadline(opts[:until])], else: []
          )
          |> Keyword.put(:on_result, fn record, n ->
            elapsed = div(System.monotonic_time(:second) - started, 60)

            status =
              if record.error,
                do: "FAILED: #{String.slice(inspect(record.error), 0, 300)}",
                else: "#{length(record.games)} games in #{record.seconds}s"

            Mix.shell().info("[#{n}] pod #{record.pod}: #{status} (#{elapsed}m elapsed)")
          end)

        Mix.shell().info("Calibrating #{set} as #{experiment}...")
        skipped = Calibration.run(set, experiment, run_opts)

        if skipped > 0,
          do: Mix.shell().info("#{skipped} decks left out: cards Forge doesn't know")

        Mix.shell().info(
          "Done. Run: cd ml && uv run python calibration_report.py #{set} #{experiment}"
        )

      _ ->
        Mix.raise(
          "usage: mix mtg.calibrate <SET> [--experiment NAME] [--pods N] [--workers N] [--ai PROFILE] [--mc on|max|off] [--engine forge|runner] [--policy forge|random] [--fast] [--until HH:MM]"
        )
    end
  end
end
