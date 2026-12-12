defmodule Mix.Tasks.Mtg.Sim.Report do
  @shortdoc "Summarise simulated drafts of a cube"

  @moduledoc """
  Win rates by color pair and card from `mix mtg.sim` runs, written to
  `reports/sim/<cube>.md` (or `<cube>.learned.md` / `<cube>.heuristic.md`
  when filtered) and printed.

      mix mtg.sim.report pauper_cube
      mix mtg.sim.report pauper_cube --learned     # only drafts run with --learn
      mix mtg.sim.report pauper_cube --heuristic   # only drafts run without it
      mix mtg.sim.report pauper_cube --experiment mixed   # an experiment's file
      mix mtg.sim.report pauper_cube --experiment mirror  # deckbuilder mirror
  """

  use Mix.Task

  alias DeckManager.Sim
  alias DeckManager.Sim.Stats

  @impl Mix.Task
  def run(args) do
    {opts, rest} =
      OptionParser.parse!(args,
        strict: [learned: :boolean, heuristic: :boolean, experiment: :string]
      )

    cube = with [cube] <- rest, do: cube, else: (_ -> Mix.raise(usage()))
    Mix.Task.run("app.start")

    {records, suffix} =
      case opts do
        [learned: true] -> {Enum.filter(Sim.results(cube), & &1["learned"]), ".learned"}
        [heuristic: true] -> {Enum.reject(Sim.results(cube), & &1["learned"]), ".heuristic"}
        [] -> {Sim.results(cube), ""}
        [experiment: e] -> {Sim.results(cube, e), "." <> e}
        _ -> Mix.raise(usage())
      end

    case records do
      [] ->
        Mix.raise("No matching results yet for #{cube}. Run: mix mtg.sim #{cube}")

      records ->
        report =
          if opts[:experiment] == "mirror",
            do: Stats.mirror_report(cube, records),
            else: Stats.report(cube, records)

        path = "reports/sim/#{cube}#{suffix}.md"
        File.mkdir_p!(Path.dirname(path))
        File.write!(path, report)
        Mix.shell().info(report)
        Mix.shell().info("Wrote #{path}")
    end
  end

  defp usage, do: "usage: mix mtg.sim.report <cube> [--learned | --heuristic | --experiment NAME]"
end
