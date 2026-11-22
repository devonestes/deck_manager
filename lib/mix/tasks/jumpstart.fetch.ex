defmodule Mix.Tasks.Jumpstart.Fetch do
  @shortdoc "Download, price and track every Jumpstart decklist"

  @moduledoc """
  Downloads the official Jumpstart decklists (from MTGJSON), prices each card
  on Scryfall, writes `jumpstart/lists/**.txt` and updates
  `jumpstart/packs.csv` — keeping your `theme`, `tier`, `owned`, `pick` and
  `notes` edits.

      mix jumpstart.fetch              # re-price, reuse cached lists
      mix jumpstart.fetch --refresh    # re-download the lists too

  See `DeckManager.Jumpstart` for what's tracked.
  """

  use Mix.Task

  alias DeckManager.Jumpstart

  @impl Mix.Task
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: [refresh: :boolean])
    Mix.Task.run("app.start")

    rows = Jumpstart.fetch(refresh: Keyword.get(opts, :refresh, false))
    themes = Jumpstart.themes(rows)

    Mix.shell().info(
      "Wrote #{length(rows)} lists in #{length(themes)} themes to #{Jumpstart.csv_path()}"
    )
  end
end
