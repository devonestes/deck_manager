defmodule Mix.Tasks.Doppelgang.SeventeenLands do
  @shortdoc "Loads 17Lands' public draft data and finds the deck types top players draft"
  @moduledoc """
  Data from 17lands.com, CC BY 4.0.

      mix doppelgang.seventeen_lands load FDN
      mix doppelgang.seventeen_lands load FDN --min-win-rate 0.6 --decks-only
      mix doppelgang.seventeen_lands types FDN
      mix doppelgang.seventeen_lands compare FDN

  `load` reads `game_data_public.<SET>.PremierDraft.csv.gz` and
  `draft_data_public.<SET>.PremierDraft.csv.gz` from `--dir` (default `data/17lands`), streaming,
  and writes `<set>_decks.etf` (one record per deck) and `<set>_picks.etf` (one per draft,
  for drafts whose drafter's win-rate bucket is at least `--min-win-rate` (default 0.6) with a
  games bucket of at least `--min-games` (default 50);
  `--decks-only` skips the picks) next to them; see `Doppelgang.SeventeenLands`.

  `types` finds the deck types of top players (`--min-win-rate`, default 0.6, `--rank`
  tiers, default none) per colour pair with `Doppelgang.SeventeenLands.Types`, prints them and
  writes `<set>_deck_types.txt` and `.etf`. `compare` sets that against what
  `Doppelgang.Archetypes` finds in the set's cards (`<set>_archetype_comparison.txt`).
  """

  use Mix.Task

  alias Doppelgang.SeventeenLands

  @impl true
  def run(args) do
    {opts, [command, set | _], _} =
      OptionParser.parse(args,
        strict: [
          dir: :string,
          min_win_rate: :float,
          min_games: :float,
          decks_only: :boolean,
          rank: :string
        ]
      )

    Mix.Task.run("app.config")
    Application.ensure_all_started(:doppelgang)
    dir = Keyword.get(opts, :dir, "data/17lands")
    set = String.upcase(set)

    case command do
      "load" -> load(set, dir, opts)
      "types" -> types(set, dir, opts)
      "compare" -> compare(set, dir)
      other -> Mix.raise("unknown command #{inspect(other)}; load, types or compare")
    end
  end

  defp file(dir, kind, set), do: Path.join(dir, "#{kind}_data_public.#{set}.PremierDraft.csv.gz")
  defp out(dir, set, name), do: Path.join(dir, "#{String.downcase(set)}_#{name}")

  defp load(set, dir, opts) do
    {names, decks} = SeventeenLands.load_decks(file(dir, "game", set))
    unknown = SeventeenLands.unknown(names)
    IO.puts("decks #{length(decks)}, cards #{length(names)}, unknown names #{inspect(unknown)}")
    write(out(dir, set, "decks.etf"), %{names: names, decks: decks})

    unless opts[:decks_only] do
      top = Keyword.get(opts, :min_win_rate, 0.6)
      games = Keyword.get(opts, :min_games, 50.0)

      keep =
        for d <- decks, SeventeenLands.top?(d, top, games), into: MapSet.new(), do: d.draft_id

      IO.puts(
        "reading picks of #{MapSet.size(keep)} drafts (win rate >= #{top}, games >= #{games})"
      )

      {pick_names, drafts} = SeventeenLands.load_picks(file(dir, "draft", set), &(&1 in keep))

      IO.puts(
        "drafts #{length(drafts)}, picks #{drafts |> Enum.map(&length(&1.picks)) |> Enum.sum()}"
      )

      write(out(dir, set, "picks.etf"), %{names: pick_names, drafts: drafts})
    end
  end

  defp write(path, term) do
    File.write!(path, :erlang.term_to_binary(term, compressed: 6))
    IO.puts("wrote #{path} (#{div(File.stat!(path).size, 1024)} KB)")
  end

  defp compare(set, dir) do
    result = out(dir, set, "deck_types.etf") |> File.read!() |> :erlang.binary_to_term()
    env = set |> String.downcase() |> Doppelgang.Environment.parse!()

    finder =
      env
      |> Doppelgang.Environment.set()
      |> Doppelgang.Environment.cards()
      |> Doppelgang.Archetypes.analyse()

    text = result |> SeventeenLands.Compare.compare(finder) |> SeventeenLands.Compare.format()
    File.write!(out(dir, set, "archetype_comparison.txt"), text)
    IO.puts(text)
  end

  defp types(set, dir, opts) do
    read = fn name -> out(dir, set, name) |> File.read!() |> :erlang.binary_to_term() end
    picks = if File.exists?(out(dir, set, "picks.etf")), do: read.("picks.etf")

    result =
      SeventeenLands.Types.analyse(read.("decks.etf"), picks,
        min_win_rate: Keyword.get(opts, :min_win_rate, 0.6),
        min_games: Keyword.get(opts, :min_games, 50.0)
      )

    text = SeventeenLands.Types.format(result)
    File.write!(out(dir, set, "deck_types.txt"), text)
    write(out(dir, set, "deck_types.etf"), result)

    for t <- result.types do
      IO.puts(
        "#{t.name} (#{t.decks} decks): " <>
          Enum.join(Enum.take(t.signature, 5), "; ")
      )
    end
  end
end
