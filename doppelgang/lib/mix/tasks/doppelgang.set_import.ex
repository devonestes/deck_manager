defmodule Mix.Tasks.Doppelgang.SetImport do
  @shortdoc "Import a set's booster collation from MTGJSON into priv/sets"
  @moduledoc """
      mix doppelgang.set_import FDN
      mix doppelgang.set_import FDN --booster play --text fdn_text.txt

  Downloads the set's MTGJSON data (and that of every set its booster takes cards from),
  writes `priv/sets/<set>.txt` and fails if a card of a sheet can't be named. `--text FILE`
  also writes the oracle text of the booster's cards the engine doesn't have yet, laid out
  like `priv/cards.txt`, ready for `mix doppelgang.cube_gaps FILE --readable` and adding.
  `--booster` picks the booster type (default `play`).
  """

  use Mix.Task

  alias Doppelgang.SetImport

  @impl true
  def run(args) do
    {opts, [code], _} = OptionParser.parse(args, strict: [booster: :string, text: :string])
    Mix.Task.run("compile")
    type = opts[:booster] || "play"

    data = SetImport.load(String.upcase(code), type)
    path = Path.join("priv/sets", String.downcase(code) <> ".txt")
    File.write!(path, SetImport.booster_file(data, type))
    Mix.shell().info("wrote #{path}")

    if file = opts[:text] do
      File.write!(file, SetImport.text_file(data, type))
      Mix.shell().info("wrote #{file}")
    end
  end
end
