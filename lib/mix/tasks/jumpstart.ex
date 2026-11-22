defmodule Mix.Tasks.Jumpstart do
  @shortdoc "Show the Jumpstart battle box, or candidates for it"

  @moduledoc """
  Shows the battle box — every `pick = y` pack in `jumpstart/packs.csv` — by
  color, cheapest first, with a count per color. With `--candidates` (or
  while the box is empty) it lists the themes not in the box instead, one
  suggested version each, cheapest first. Build the CSV with
  `mix jumpstart.fetch`.

      mix jumpstart                  # the box
      mix jumpstart --candidates     # themes that could still go in
      mix jumpstart --missing        # only packs you don't own
      mix jumpstart --owned          # only packs you own
      mix jumpstart --max-card 1.5   # only packs whose priciest card is ≤ €1.50
      mix jumpstart --set J22        # only packs from J22
      mix jumpstart --versions       # also list each theme's other versions

  Prices are EUR (Cardmarket) for the exact printing in the pack, falling back
  to USD where Cardmarket has none; basic lands aren't counted.
  `●` = owned, `○` = not owned.
  """

  use Mix.Task

  alias DeckManager.Jumpstart

  @switches [
    missing: :boolean,
    owned: :boolean,
    max_card: :float,
    set: :string,
    versions: :boolean,
    candidates: :boolean
  ]

  @impl Mix.Task
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: @switches)

    unless File.exists?(Jumpstart.csv_path()) do
      Mix.raise("No #{Jumpstart.csv_path()} yet — run `mix jumpstart.fetch` first")
    end

    rows = Jumpstart.read()
    box = rows |> Jumpstart.box() |> Enum.filter(&keep?(&1, opts))

    if opts[:candidates] || not Enum.any?(rows, &Jumpstart.in_box?/1) do
      show_candidates(rows, opts)
    else
      show_box(box, rows, opts)
    end
  end

  defp show_box(box, rows, opts) do
    versions = Enum.group_by(rows, &Jumpstart.theme_key/1)

    box
    |> Enum.chunk_by(& &1["color"])
    |> Enum.each(fn [%{"color" => color} | _] = packs ->
      Mix.shell().info("\n#{color} (#{length(packs)})")

      Enum.each(packs, fn row ->
        Mix.shell().info(line(row))

        if opts[:versions] do
          versions[Jumpstart.theme_key(row)]
          |> Enum.reject(&Jumpstart.in_box?/1)
          |> Enum.sort_by(& &1["price"])
          |> Enum.each(&Mix.shell().info("        └ " <> version(&1)))
        end
      end)
    end)

    counts =
      box |> Enum.frequencies_by(& &1["color"]) |> Enum.map_join(" ", fn {c, n} -> "#{c}#{n}" end)

    summary(box, "packs", counts)
  end

  defp show_candidates(rows, opts) do
    themes = rows |> Jumpstart.candidates() |> Enum.filter(&keep?(&1.pick, opts))

    Enum.each(themes, fn t ->
      Mix.shell().info(line(t.pick))

      if opts[:versions] do
        t.others
        |> Enum.sort_by(& &1["price"])
        |> Enum.each(&Mix.shell().info("        └ " <> version(&1)))
      end
    end)

    summary(Enum.map(themes, & &1.pick), "candidate themes", nil)
  end

  defp summary(packs, noun, extra) do
    owned = Enum.count(packs, &Jumpstart.owned?/1)
    total = packs |> Enum.map(& &1["price"]) |> Enum.sum()

    Mix.shell().info(
      "\n#{length(packs)} #{noun} · #{owned} owned · #{length(packs) - owned} to get · " <>
        "#{money(total)} total value" <> if(extra, do: " · #{extra}", else: "")
    )
  end

  defp keep?(p, opts) do
    (!opts[:missing] or not Jumpstart.owned?(p)) and
      (!opts[:owned] or Jumpstart.owned?(p)) and
      (is_nil(opts[:max_card]) or (p["top_price"] || 0) <= opts[:max_card]) and
      (is_nil(opts[:set]) or String.upcase(opts[:set]) == p["set"])
  end

  defp line(row) do
    [
      mark(row),
      pad(money(row["price"]), 7, :left),
      " ",
      row["color"],
      " ",
      pad(row["tier"], 7),
      pad(row["theme"], 26),
      pad("#{row["set"]} #{row["name"]}", 32),
      "top: #{row["top_card"]} #{money(row["top_price"])}",
      alts(row)
    ]
    |> IO.iodata_to_binary()
  end

  defp version(row),
    do:
      "#{mark(row)} #{money(row["price"])}  #{row["set"]} #{row["name"]}  (top: #{row["top_card"]} #{money(row["top_price"])})"

  defp alts(%{"versions" => v}) when v in [nil, "", "1", 1], do: ""
  defp alts(%{"versions" => v}), do: "  [#{v} versions]"

  defp mark(row), do: if(Jumpstart.owned?(row), do: "● ", else: "○ ")

  defp money(nil), do: "–"
  defp money(n), do: "€" <> :erlang.float_to_binary(n / 1, decimals: 2)

  defp pad(s, n, dir \\ :right) do
    s = to_string(s)
    if dir == :left, do: String.pad_leading(s, n), else: String.pad_trailing(s, n)
  end
end
