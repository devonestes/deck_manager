defmodule Mix.Tasks.Mtg.SeventeenLands do
  @shortdoc "Download 17Lands public draft/game/replay datasets"

  @moduledoc """
  Download 17Lands public datasets into `data/17lands/`.

      mix mtg.seventeen_lands --list                         # what's published
      mix mtg.seventeen_lands TLA FDN "Powered Cube"         # draft + game data
      mix mtg.seventeen_lands TLA --kinds draft,game,replay
      mix mtg.seventeen_lands TLA --event TradDraft

  Defaults: `--event PremierDraft`, `--kinds draft,game`. Files already
  downloaded (same size) are skipped.
  """

  use Mix.Task

  alias DeckManager.SeventeenLands

  @impl Mix.Task
  def run(args) do
    {opts, expansions} =
      OptionParser.parse!(args, strict: [list: :boolean, event: :string, kinds: :string])

    Mix.Task.run("app.start")
    datasets = SeventeenLands.datasets()

    if opts[:list] || expansions == [] do
      datasets
      |> Enum.filter(&(&1.event_type == Keyword.get(opts, :event, &1.event_type)))
      |> Enum.each(fn d ->
        Mix.shell().info(
          "#{d.expansion}\t#{d.event_type}\t#{d.last_updated}\t#{d.urls |> Map.keys() |> Enum.sort() |> Enum.join(",")}"
        )
      end)
    else
      event = Keyword.get(opts, :event, "PremierDraft")
      kinds = opts |> Keyword.get(:kinds, "draft,game") |> String.split(",", trim: true)

      # Replay data names cards by Arena id; cards.csv maps them.
      if "replay" in kinds do
        for {path, status} <- SeventeenLands.fetch_cards() do
          Mix.shell().info("lookup: #{status} #{path}")
        end
      end

      for expansion <- expansions,
          {kind, path, status} <- SeventeenLands.fetch(datasets, expansion, event, kinds) do
        Mix.shell().info("#{expansion} #{kind}: #{status} #{path}")
      end
    end
  end
end
