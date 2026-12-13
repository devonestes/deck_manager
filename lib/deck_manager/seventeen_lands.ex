defmodule DeckManager.SeventeenLands do
  @moduledoc """
  17Lands public datasets (CC BY 4.0): every pick of every draft, every game's
  deck and result, and turn-by-turn replay summaries, per expansion and event
  type. Used to train drafters and deckbuilders on what strong players do.

  Files are gzipped CSVs, kept compressed in `data/17lands/` (gitignored); the
  dataset index comes from the same API the site's Public Datasets page uses.
  """

  @index_url "https://www.17lands.com/api/public_datasets"
  @headers [{"user-agent", "deck_manager/0.1"}]

  def dir, do: "data/17lands"

  @doc "Every published dataset: `[%{expansion, event_type, last_updated, urls}]`."
  def datasets do
    @index_url
    |> Req.get!(headers: @headers)
    |> Map.fetch!(:body)
    |> Enum.map(fn d ->
      %{
        expansion: d["expansion"],
        event_type: d["event_type"],
        last_updated: d["last_updated"],
        urls: Map.new(d["urls"], fn {kind, url} -> {kind, url} end)
      }
    end)
  end

  @doc "Local path for a dataset file, named as 17Lands names it."
  def path(url), do: Path.join(dir(), url |> URI.parse() |> Map.fetch!(:path) |> Path.basename())

  @doc """
  Download `kinds` ("draft", "game", "replay") of one expansion's event type.
  Skips files already present with the server's size. Returns `[{kind, path,
  :downloaded | :cached | :missing}]`.
  """
  def fetch(datasets, expansion, event_type, kinds) do
    case Enum.find(datasets, &(&1.expansion == expansion and &1.event_type == event_type)) do
      nil ->
        raise ArgumentError, "no #{event_type} dataset for #{expansion}"

      dataset ->
        Enum.map(kinds, fn kind ->
          case dataset.urls[kind] do
            nil -> {kind, nil, :missing}
            url -> {kind, path(url), download(url, path(url))}
          end
        end)
    end
  end

  @lookups_url "https://data.17landscapes.com/analysis_data/cards"

  @doc """
  17Lands' lookup tables, which replay data needs: `cards.csv` (Arena card id,
  expansion, name, rarity, color identity, mana value, types) and
  `abilities.csv` (Arena ability id, rules text; the `*_abilities` columns).
  Re-downloaded when the server's copy changes size. Returns `[{path, status}]`.
  """
  def fetch_cards do
    for file <- ~w(cards.csv abilities.csv) do
      path = Path.join(dir(), file)
      {path, download("#{@lookups_url}/#{file}", path)}
    end
  end

  defp download(url, path) do
    File.mkdir_p!(dir())
    size = remote_size(url)

    if size && File.exists?(path) && File.stat!(path).size == size do
      :cached
    else
      # Stream to a temp file so an interrupted download never looks complete.
      tmp = path <> ".part"
      File.rm(tmp)
      %{status: 200} = Req.get!(url, headers: @headers, raw: true, into: File.stream!(tmp))
      File.rename!(tmp, path)
      :downloaded
    end
  end

  defp remote_size(url) do
    case Req.head!(url, headers: @headers) do
      %{status: 200} = resp ->
        case Req.Response.get_header(resp, "content-length") do
          [len | _] -> String.to_integer(len)
          [] -> nil
        end

      _ ->
        nil
    end
  end
end
