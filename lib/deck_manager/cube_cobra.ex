defmodule DeckManager.CubeCobra do
  @moduledoc """
  Converts a Moxfield text export (`1 Name (SET) 123 *F*` lines) into a CSV
  that Cube Cobra's "Replace with CSV" upload accepts.

  Cube Cobra only treats an upload as CSV when its header row has more than
  three commas, so this writes the full header from Cube Cobra's own export
  and leaves the columns it fills from its card database blank. A row is
  matched to a printing by name + `Set` + `Collector Number`. Flavor names
  are mapped to Oracle names with `DeckManager.normalize_name/1`, because
  Cube Cobra doesn't know a card by its flavor name.
  """

  @headers ~w(name CMC Type Color Set) ++
             ["Collector Number", "Rarity", "Color Category", "status", "Finish", "board"] ++
             ["maybeboard", "image URL", "image Back URL", "tags", "Notes", "MTGO ID"] ++
             ~w(Custom Voucher Artist) ++ ["Voucher Cards"]

  @line ~r/^\s*(\d+)\s+(.+?)\s+\(([^)]+)\)\s+(\S+)(?:\s+\*([FE])\*)?\s*$/

  @doc """
  Parse a Moxfield export. Returns `{cards, unparsed_lines}`; each card is a
  map with `:count`, `:name`, `:set`, `:collector_number` and `:finish`.
  Blank lines are ignored.
  """
  def parse(export) do
    export
    |> String.split(~r/\R/, trim: true)
    |> Enum.reject(&(String.trim(&1) == ""))
    |> Enum.reduce({[], []}, fn line, {cards, unparsed} ->
      case Regex.run(@line, line) do
        [_, count, name, set, number | finish] ->
          card = %{
            count: String.to_integer(count),
            name: name |> String.replace(" / ", " // ") |> DeckManager.normalize_name(),
            set: String.downcase(set),
            collector_number: number,
            finish: finish(finish)
          }

          {[card | cards], unparsed}

        nil ->
          {cards, [line | unparsed]}
      end
    end)
    |> then(fn {cards, unparsed} -> {Enum.reverse(cards), Enum.reverse(unparsed)} end)
  end

  @doc """
  Render parsed cards as Cube Cobra CSV text, one row per copy. Every card
  goes on the mainboard, marked as owned.
  """
  def to_csv(cards) do
    rows =
      for card <- cards, _ <- 1..card.count do
        row = %{
          "name" => card.name,
          "Set" => card.set,
          "Collector Number" => card.collector_number,
          "status" => "Owned",
          "Finish" => card.finish,
          "board" => "mainboard",
          "maybeboard" => "false"
        }

        Enum.map(@headers, &Map.get(row, &1, ""))
      end

    [@headers | rows] |> CSV.encode() |> Enum.join()
  end

  @doc "Parse an export and render it. Returns `{csv, unparsed_lines}`."
  def convert(export) do
    {cards, unparsed} = parse(export)
    {to_csv(cards), unparsed}
  end

  defp finish(["F"]), do: "Foil"
  defp finish(["E"]), do: "Etched"
  defp finish(_), do: "Non-foil"
end
