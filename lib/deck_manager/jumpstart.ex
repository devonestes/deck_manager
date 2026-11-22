defmodule DeckManager.Jumpstart do
  @moduledoc """
  Tracks Jumpstart packs for a "Jumpstart battle box": every official decklist
  from the Jumpstart releases worth playing, priced, grouped into themes, with
  which ones you own and which version of each theme goes in the box.

  ## Files

    * `jumpstart/packs.csv` — the tracker, one row per official list. Safe to
      edit by hand (or in a spreadsheet); `mix jumpstart.fetch` keeps your
      edits to the `theme`, `tier`, `owned`, `pick` and `notes` columns.
    * `jumpstart/lists/<set>/<slug>.txt` — each list in the same
      `1 Name (SET) 123` format as `decks/`.

  ## Columns you edit

    * `owned` — `y` when you have the physical pack.
    * `pick` — `y` puts the pack in the box (any number per theme); `n` rules
      it out; blank leaves it as a candidate.
    * `theme` — lists sharing a theme (and color) are versions of the same
      thing; the box gets one of them. Starts as the list name without its
      version number; edit it to merge or split themes.
    * `tier` — `common`/`rare` (or anything else you like). Starts as `rare`
      for packs with two rares/mythics among their spells (about a third of
      every set's packs), `common` for the rest. The `rares` column has the
      count.
    * `notes` — free text.

  Everything else (prices, top card, colors, lands, rares, collection coverage) is
  regenerated on every fetch.

  ## Shared lands

  The box uses shared land sets, so a pack only counts if its lands are
  exactly 7 regular basics and 1 Thriving land — nothing a shared set can't
  stand in for. The `lands` column says `standard`, or what the pack runs
  instead (`6 basics, Thriving, Evolving Wilds`). Non-standard packs stay in
  the tracker but are never suggested unless you put one in with `pick = y`.

  ## The box and candidates

  The box is every `pick = y` row. For browsing what else could go in, each
  theme gets one suggested version: a `pick = y` row if it has one; otherwise
  the cheapest owned standard-land version; otherwise the cheapest
  standard-land version. Rows marked `pick = n` are never suggested.
  """

  require Logger

  alias DeckManager.{Collection, Scryfall}

  # Jumpstart releases with their own themes and new cards. Left out on purpose:
  # the set-booster "Jumpstart" packs (DMU, BRO, ONE, MOM, LTR, FDN's 10) that
  # are just draft cards from their set, and Clue Edition's guild halves (CLU),
  # which never came as packs. Historic Horizons was Arena-only.
  @sets [
    {"JMP", "Jumpstart (2020)"},
    {"J22", "Jumpstart 2022"},
    {"J25", "Foundations Jumpstart"},
    {"TLE", "Avatar: The Last Airbender Jumpstart"},
    {"MSH", "Marvel Super Heroes Jumpstart"}
  ]

  @deck_index "https://mtgjson.com/api/v5/DeckList.json"
  @deck_url "https://mtgjson.com/api/v5/decks/"
  @cache_dir "data/mtgjson"
  @prices_path "data/mtgjson/jumpstart_prices.json"

  @root "jumpstart"
  @csv_path "jumpstart/packs.csv"

  @headers [{"user-agent", "deck_manager/0.1 (mtg card analysis)"}]

  @basic_colors %{
    "Plains" => "W",
    "Island" => "U",
    "Swamp" => "B",
    "Mountain" => "R",
    "Forest" => "G",
    "Snow-Covered Plains" => "W",
    "Snow-Covered Island" => "U",
    "Snow-Covered Swamp" => "B",
    "Snow-Covered Mountain" => "R",
    "Snow-Covered Forest" => "G"
  }
  @basics ["Wastes" | Map.keys(@basic_colors)]
  @plain_basics ~w(Plains Island Swamp Mountain Forest)

  @user_columns ~w(theme tier owned pick notes)
  @columns ~w(set name theme color tier rares owned pick lands price usd top_card
              top_price unpriced collection versions list notes)

  def sets, do: @sets
  def csv_path, do: @csv_path

  # ── Fetching ──────────────────────────────────────────────────────────────

  @doc """
  Download every list for the tracked sets, price them on Scryfall, write the
  list files and merge the results into `packs.csv` (keeping your edits).
  Pass `refresh: true` to re-download lists already cached locally.
  """
  def fetch(opts \\ []) do
    refresh? = Keyword.get(opts, :refresh, false)
    codes = Enum.map(@sets, &elem(&1, 0))

    entries =
      fetch_index(refresh?)
      |> Enum.filter(&(&1["type"] == "Jumpstart" and &1["code"] in codes))

    Logger.info("#{length(entries)} Jumpstart lists across #{length(codes)} sets")

    decks =
      entries
      |> Task.async_stream(&fetch_deck(&1, refresh?), max_concurrency: 4, timeout: 60_000)
      |> Enum.map(fn {:ok, deck} -> deck end)

    Enum.each(decks, &write_list/1)

    prices = fetch_prices(decks)
    owned_names = MapSet.new(Collection.owned_names())
    lands = land_names()

    rows = Enum.map(decks, &summarize(&1, prices, owned_names, lands))
    existing = if File.exists?(@csv_path), do: read(), else: []

    rows |> merge(existing) |> write()
  end

  defp fetch_index(refresh?) do
    cached_json(Path.join(@cache_dir, "DeckList.json"), @deck_index, refresh?)
    |> Map.fetch!("data")
  end

  defp fetch_deck(%{"fileName" => file, "code" => code}, refresh?) do
    path = Path.join([@cache_dir, "decks", file <> ".json"])
    deck = cached_json(path, @deck_url <> file <> ".json", refresh?) |> Map.fetch!("data")

    %{
      set: code,
      name: deck["name"],
      file: file,
      cards:
        Enum.map(deck["mainBoard"], fn c ->
          %{
            count: c["count"],
            name: c["name"],
            set: c["setCode"],
            number: c["number"],
            rarity: c["rarity"],
            land?: String.contains?(c["type"] || "", "Land")
          }
        end)
    }
  end

  defp cached_json(path, url, refresh?) do
    if not refresh? and File.exists?(path) do
      path |> File.read!() |> Jason.decode!()
    else
      body = Req.get!(url, headers: @headers, decode_body: false).body
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, body)
      Jason.decode!(body)
    end
  end

  # Prices are per exact printing — the card that's actually in the pack.
  defp fetch_prices(decks) do
    identifiers =
      decks
      |> Enum.flat_map(& &1.cards)
      |> Enum.reject(&(&1.name in @basics))
      |> Enum.map(&%{"set" => String.downcase(&1.set), "collector_number" => &1.number})
      |> Enum.uniq()

    Logger.info("Pricing #{length(identifiers)} printings on Scryfall")
    {cards, missing} = Scryfall.cards_by_identifiers(identifiers)

    if missing != [], do: Logger.warning("Scryfall had no match for #{length(missing)} printings")

    prices =
      Map.new(cards, fn c ->
        {printing_key(c["set"], c["collector_number"]),
         %{"eur" => to_float(c["prices"]["eur"]), "usd" => to_float(c["prices"]["usd"])}}
      end)

    File.mkdir_p!(Path.dirname(@prices_path))
    File.write!(@prices_path, Jason.encode!(prices))
    prices
  end

  defp printing_key(set, number), do: String.downcase(set) <> "/" <> to_string(number)

  defp to_float(nil), do: nil
  defp to_float(s) when is_binary(s), do: String.to_float(s)

  defp write_list(deck) do
    path = list_path(deck)
    File.mkdir_p!(Path.dirname(path))

    deck.cards
    |> Enum.map(&"#{&1.count} #{&1.name} (#{&1.set}) #{&1.number}")
    |> Enum.join("\n")
    |> Kernel.<>("\n")
    |> then(&File.write!(path, &1))
  end

  defp list_path(%{set: set, file: file}),
    do: Path.join([@root, "lists", String.downcase(set), file <> ".txt"])

  # ── Summaries ─────────────────────────────────────────────────────────────

  # Every land's name, front faces of double-faced cards included, so a list's
  # lands can be told apart from its spells.
  defp land_names do
    Scryfall.oracle_cards()
    |> Enum.filter(&String.contains?(hd(String.split(&1.type_line || "", "//")), "Land"))
    |> Enum.flat_map(&[&1.name, hd(String.split(&1.name, " // "))])
    |> MapSet.new()
  end

  @doc false
  def summarize(deck, prices, owned_names, land_names) do
    spells = Enum.reject(deck.cards, &(&1.name in @basics))

    priced =
      Enum.map(spells, fn c ->
        p = Map.get(prices, printing_key(c.set, c.number), %{})
        # EUR (Cardmarket) first; USD fills in when Cardmarket has no price.
        each = p["eur"] || p["usd"]
        %{card: c, each: each, usd: p["usd"]}
      end)

    top = Enum.max_by(priced, &(&1.each || 0), fn -> nil end)
    names = spells |> Enum.map(& &1.name) |> Enum.uniq()

    %{
      "set" => deck.set,
      "name" => deck.name,
      "theme" => base_name(deck.name),
      "color" => color(deck.cards),
      "lands" => lands(deck.cards, land_names),
      "rares" => rare_count(deck.cards),
      "tier" => deck.cards |> rare_count() |> default_tier(),
      "price" => sum(priced, :each),
      "usd" => sum(priced, :usd),
      "top_card" => top && top.card.name,
      "top_price" => top && top.each,
      "unpriced" => Enum.count(priced, &is_nil(&1.each)),
      "collection" => "#{Enum.count(names, &MapSet.member?(owned_names, &1))}/#{length(names)}",
      "list" => list_path(deck)
    }
  end

  defp sum(priced, key) do
    priced
    |> Enum.map(fn p -> (Map.get(p, key) || 0) * p.card.count end)
    |> Enum.sum()
    |> Float.round(2)
  end

  @doc "A list's name without its version number: `\"Dragons 2\"` / `\"Adept (1)\"` → theme."
  def base_name(name) do
    name |> String.replace(~r/\s*\(\d+\)$/, "") |> String.replace(~r/\s+\d+$/, "")
  end

  @doc """
  `"standard"` when a list's lands are exactly 7 regular basics and 1 Thriving
  land; otherwise a description of what it runs, e.g.
  `"6 basics, Thriving, Evolving Wilds"`. Snow basics aren't standard — a
  shared set of regular basics can't replace them.
  """
  def lands(cards, land_names) do
    basics =
      cards |> Enum.filter(&(&1.name in @plain_basics)) |> Enum.map(& &1.count) |> Enum.sum()

    others =
      cards
      |> Enum.reject(&(&1.name in @plain_basics))
      |> Enum.filter(&(&1.name in @basics or MapSet.member?(land_names, &1.name)))

    {thriving, special} = Enum.split_with(others, &String.starts_with?(&1.name, "Thriving "))
    thriving = thriving |> Enum.map(& &1.count) |> Enum.sum()

    if basics == 7 and thriving == 1 and special == [] do
      "standard"
    else
      Enum.join(
        ["#{basics} basics"] ++
          List.duplicate("Thriving", thriving) ++
          Enum.map(special, &if(&1.count > 1, do: "#{&1.count} #{&1.name}", else: &1.name)),
        ", "
      )
    end
  end

  @doc "Whether a list works with shared land sets (see `lands/2`)."
  def standard_lands?(row), do: row["lands"] in [nil, "", "standard"]

  @doc "The pack's color, from whichever basic land type it runs most of."
  def color(cards) do
    cards
    |> Enum.filter(&Map.has_key?(@basic_colors, &1.name))
    |> Enum.group_by(&@basic_colors[&1.name], & &1.count)
    |> Enum.max_by(fn {_c, counts} -> Enum.sum(counts) end, fn -> {"C", []} end)
    |> elem(0)
  end

  @doc "Rares and mythics among a list's spells (lands don't count)."
  def rare_count(cards) do
    cards
    |> Enum.filter(&(&1[:rarity] in ["rare", "mythic"] and not &1[:land?]))
    |> Enum.map(& &1.count)
    |> Enum.sum()
  end

  @doc "Default tier: `rare` for the packs with two (or more) rares/mythics."
  def default_tier(rares) when rares >= 2, do: "rare"
  def default_tier(_rares), do: "common"

  # ── CSV ───────────────────────────────────────────────────────────────────

  @doc false
  def merge(fresh, existing) do
    old = Map.new(existing, &{{&1["set"], &1["name"]}, &1})

    fresh
    |> Enum.map(fn row ->
      kept =
        case old[{row["set"], row["name"]}] do
          nil -> %{"owned" => "", "pick" => "", "notes" => ""}
          prev -> Map.take(prev, @user_columns)
        end

      Map.merge(row, kept)
    end)
    |> with_versions()
  end

  @doc "Read the tracker. Numeric columns come back as numbers."
  def read(path \\ @csv_path) do
    path
    |> File.stream!()
    |> CSV.decode!(headers: true)
    |> Enum.map(fn row ->
      row
      |> Map.update("price", 0.0, &num/1)
      |> Map.update("usd", 0.0, &num/1)
      |> Map.update("top_price", nil, &num/1)
    end)
  end

  defp num(""), do: nil
  defp num(nil), do: nil
  defp num(n) when is_number(n), do: n

  defp num(s) do
    case Float.parse(s) do
      {f, _} -> f
      :error -> nil
    end
  end

  @doc "Write the tracker, ordered by the price of each theme's chosen version."
  def write(rows, path \\ @csv_path) do
    rows = rows |> with_versions() |> order()
    File.mkdir_p!(Path.dirname(path))

    [@columns | Enum.map(rows, fn r -> Enum.map(@columns, &cell(r[&1])) end)]
    |> CSV.encode()
    |> Enum.join()
    |> then(&File.write!(path, &1))

    rows
  end

  defp cell(nil), do: ""
  defp cell(f) when is_float(f), do: :erlang.float_to_binary(f, decimals: 2)
  defp cell(v), do: to_string(v)

  defp with_versions(rows) do
    counts = Enum.frequencies_by(rows, &theme_key/1)
    Enum.map(rows, &Map.put(&1, "versions", counts[theme_key(&1)]))
  end

  # The box first (by color, then price); then the candidates, cheapest theme
  # first with each theme's suggested version leading its group. Themes with no
  # eligible version go last rather than disappearing from the file.
  defp order(rows) do
    {box, rest} = Enum.split_with(rows, &in_box?/1)
    sort_box(box) ++ order_candidates(rest)
  end

  defp order_candidates(rows) do
    picked = themes(rows)
    placed = picked |> Enum.flat_map(&[&1.pick | &1.others]) |> MapSet.new(&row_id/1)
    {_placed, ruled_out} = Enum.split_with(rows, &MapSet.member?(placed, row_id(&1)))

    Enum.flat_map(picked, fn t -> [t.pick | Enum.sort_by(t.others, &price/1)] end) ++
      Enum.sort_by(ruled_out, &{&1["theme"], &1["name"]})
  end

  defp row_id(row), do: {row["set"], row["name"]}

  # ── The box ───────────────────────────────────────────────────────────────

  @color_order ~w(W U B R G C)

  @doc "Whether a row is in the battle box (`pick = y`)."
  def in_box?(row), do: flag?(row, "pick", "y")

  @doc "The battle box: every `pick = y` row, by color then price."
  def box(rows), do: rows |> Enum.filter(&in_box?/1) |> sort_box()

  defp sort_box(rows) do
    Enum.sort_by(rows, &{Enum.find_index(@color_order, fn c -> c == &1["color"] end), price(&1)})
  end

  @doc """
  Candidates for the box: themes with no pack in it yet, one suggested version
  each (see `themes/1`).
  """
  def candidates(rows) do
    in_box = rows |> Enum.filter(&in_box?/1) |> MapSet.new(&theme_key/1)
    rows |> themes() |> Enum.reject(&MapSet.member?(in_box, &1.key))
  end

  # ── Themes & picking ──────────────────────────────────────────────────────

  @doc "Lists that are versions of the same theme share this key."
  def theme_key(row), do: {String.downcase(row["theme"] || ""), row["color"]}

  @doc """
  Group rows into themes, choosing one version of each for the box. Returns
  maps of `%{key, pick, others}` ordered by the chosen version's price.
  Themes with no eligible version (all `pick = n` or non-standard lands) are
  dropped.
  """
  def themes(rows) do
    rows
    |> Enum.group_by(&theme_key/1)
    |> Enum.flat_map(fn {key, versions} ->
      case choose(versions) do
        nil -> []
        pick -> [%{key: key, pick: pick, others: List.delete(versions, pick)}]
      end
    end)
    |> Enum.sort_by(&{price(&1.pick), &1.pick["theme"]})
  end

  @doc false
  def choose(versions) do
    allowed = Enum.reject(versions, &flag?(&1, "pick", "n"))
    candidates = Enum.filter(allowed, &standard_lands?/1)
    cheapest = fn rows -> Enum.min_by(rows, &price/1, fn -> nil end) end

    Enum.find(allowed, &flag?(&1, "pick", "y")) ||
      cheapest.(Enum.filter(candidates, &owned?/1)) ||
      cheapest.(candidates)
  end

  def owned?(row), do: flag?(row, "owned", "y")

  defp flag?(row, col, val), do: String.downcase(String.trim(row[col] || "")) == val

  defp price(row), do: row["price"] || 0.0

  # ── Ownership ─────────────────────────────────────────────────────────────

  @doc """
  Mark lists owned (or not). `names` match the list name case-insensitively
  and ignore how the version is written, so `"Adept 1"` finds `"Adept (1)"`.
  Returns `{changed_rows, unmatched_names}`.
  """
  def set_owned(set, names, owned?) do
    rows = read()
    set = String.upcase(set)
    wanted = Map.new(names, &{normalize_name(&1), &1})

    {rows, hits} =
      Enum.map_reduce(rows, [], fn row, hits ->
        if row["set"] == set and Map.has_key?(wanted, normalize_name(row["name"])) do
          {Map.put(row, "owned", if(owned?, do: "y", else: "")), [row | hits]}
        else
          {row, hits}
        end
      end)

    write(rows)
    hit_names = MapSet.new(hits, &normalize_name(&1["name"]))
    unmatched = for {norm, given} <- wanted, not MapSet.member?(hit_names, norm), do: given
    {Enum.reverse(hits), unmatched}
  end

  @doc false
  def normalize_name(name) do
    name
    |> String.downcase()
    |> String.replace(~r/\((\d+)\)/, "\\1")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end
end
