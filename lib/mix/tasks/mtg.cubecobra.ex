defmodule Mix.Tasks.Mtg.Cubecobra do
  @shortdoc "Convert a Moxfield text export into a Cube Cobra CSV"

  @moduledoc """
  Turn a Moxfield text export (`1 Name (SET) 123 *F*` lines) into a CSV for
  Cube Cobra → List → Replace with CSV.

      mix mtg.cubecobra                     # read the export from the clipboard
      mix mtg.cubecobra pauper_cube         # read decks/pauper_cube.txt
      mix mtg.cubecobra path/to/export.txt
      mix mtg.cubecobra pauper_cube --out ~/Desktop/cube.csv

  Writes to `~/Downloads/<name>_cubecobra.csv` unless `--out` is given
  (`cube_cubecobra.csv` when reading the clipboard). Lines that aren't card
  lines are listed and skipped. See `DeckManager.CubeCobra`.
  """

  use Mix.Task

  alias DeckManager.CubeCobra

  @impl Mix.Task
  def run(args) do
    {opts, rest, _} = OptionParser.parse(args, strict: [out: :string])

    {export, name} =
      case rest do
        [] -> {clipboard(), "cube"}
        [source] -> {read(source), source |> Path.basename() |> Path.rootname()}
        _ -> Mix.raise("Usage: mix mtg.cubecobra [DECK_OR_FILE] [--out PATH]")
      end

    out = Path.expand(opts[:out] || "~/Downloads/#{name}_cubecobra.csv")
    {csv, unparsed} = CubeCobra.convert(export)
    rows = csv |> String.split("\n", trim: true) |> length() |> Kernel.-(1)

    if rows == 0, do: Mix.raise("No card lines found in the export")

    File.write!(out, csv)
    Mix.shell().info("Wrote #{rows} cards to #{out}")

    if unparsed != [] do
      Mix.shell().info("Skipped #{length(unparsed)} lines that aren't cards:")
      Enum.each(unparsed, &Mix.shell().info("  " <> &1))
    end
  end

  defp read(source) do
    cond do
      File.regular?(source) -> File.read!(source)
      File.regular?("decks/#{source}.txt") -> File.read!("decks/#{source}.txt")
      true -> Mix.raise("No file at #{source} or decks/#{source}.txt")
    end
  end

  defp clipboard do
    case System.cmd("pbpaste", []) do
      {text, 0} -> text
      _ -> Mix.raise("Couldn't read the clipboard; pass a file instead")
    end
  end
end
