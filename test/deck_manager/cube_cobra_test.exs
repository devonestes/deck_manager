defmodule DeckManager.CubeCobraTest do
  use ExUnit.Case, async: true

  alias DeckManager.CubeCobra

  defp rows(csv) do
    [csv] |> CSV.decode!(headers: true) |> Enum.to_list()
  end

  test "the header has more than three commas, or Cube Cobra rejects the upload" do
    {csv, []} = CubeCobra.convert("1 Abrade (FDN) 188")
    [header | _] = String.split(csv, "\r\n")

    assert header |> String.graphemes() |> Enum.count(&(&1 == ",")) > 3
  end

  test "keeps set, collector number and finish so Cube Cobra picks the printing" do
    {csv, []} =
      CubeCobra.convert("""
      1 Ancestral Blade (PLST) 2XM-3
      1 Custodi Squire (CMM) 19 *F*
      1 Some Etched Card (CMM) 700 *E*
      """)

    assert [
             %{"Set" => "plst", "Collector Number" => "2XM-3", "Finish" => "Non-foil"},
             %{"Set" => "cmm", "Collector Number" => "19", "Finish" => "Foil"},
             %{"Finish" => "Etched"}
           ] = rows(csv)
  end

  test "every card is owned and on the mainboard" do
    {csv, []} = CubeCobra.convert("1 Abrade (FDN) 188")

    assert [%{"status" => "Owned", "board" => "mainboard", "maybeboard" => "false"}] = rows(csv)
  end

  test "uses the double-slash separator for two-part cards" do
    {csv, []} = CubeCobra.convert("1 Ardenvale Tactician / Dizzying Swoop (ELD) 5")

    assert [%{"name" => "Ardenvale Tactician // Dizzying Swoop"}] = rows(csv)
  end

  test "maps flavor names to the Oracle names Cube Cobra knows" do
    {csv, []} = CubeCobra.convert("1 Endwalker (FCA) 28")

    assert [%{"name" => "Brainstorm", "Set" => "fca", "Collector Number" => "28"}] = rows(csv)
  end

  test "quotes names with commas and writes one row per copy" do
    {csv, []} = CubeCobra.convert("2 Oroku Saki, Shredder Rising (TMT) 68")

    assert [
             %{"name" => "Oroku Saki, Shredder Rising"},
             %{"name" => "Oroku Saki, Shredder Rising"}
           ] =
             rows(csv)
  end

  test "reports lines that aren't cards and skips blank ones" do
    {csv, unparsed} = CubeCobra.convert("SIDEBOARD:\n\n1 Abrade (FDN) 188\n")

    assert unparsed == ["SIDEBOARD:"]
    assert [%{"name" => "Abrade"}] = rows(csv)
  end
end
