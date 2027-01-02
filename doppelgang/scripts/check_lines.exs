# Every different line of the cards with how it reads by itself, for check_refs.py.
#
#     cd doppelgang
#     mix run --no-start scripts/check_lines.exs LINES.tsv    # a minute or two
#     python3 scripts/check_refs.py LINES.tsv [RULE]
#
# LINES.tsv: the line (`~` is the card's name), its terms, the cards that have it.
[out | _] = System.argv()

strip = fn strip, t ->
  cond do
    is_struct(t) ->
      inspect(t)

    is_map(t) ->
      for {k, v} <- t, v not in [nil, false, [], %{}], into: %{}, do: {k, strip.(strip, v)}

    is_list(t) and t != [] and not is_integer(hd(t)) ->
      Enum.map(t, &strip.(strip, &1))

    is_tuple(t) ->
      t |> Tuple.to_list() |> Enum.map(&strip.(strip, &1)) |> List.to_tuple()

    true ->
      t
  end
end

skip = [
  :name,
  :cost,
  :types,
  :subtypes,
  :supertypes,
  :colours,
  :colors,
  :cmc,
  :power,
  :toughness,
  :mv,
  :text,
  :mana_cost
]

parse = fn b ->
  try do
    Doppelgang.Oracle.parse(b)
  rescue
    _ -> :crash
  end
end

rows =
  for p <- Enum.uniq(["priv/cards.txt" | Path.wildcard("priv/cards/*.txt")]),
      b <- String.split(File.read!(p), ~r/\n\s*\n/, trim: true),
      b =
        b
        |> String.split("\n")
        |> Enum.reject(&String.starts_with?(&1, "#"))
        |> Enum.join("\n")
        |> String.trim(),
      b != "",
      face <- String.split(b, "\n//\n"),
      [head, type | lines] <- [String.split(face, "\n")],
      line <- lines do
    name = head |> String.replace(~r/ \{.*$/, "")
    plain = Regex.replace(~r/\s*\([^()]*\)/, line, "") |> String.replace(name, "~")

    {{plain, type |> String.replace(~r/ —.*$/, "")},
     {head, type, line, name, Path.basename(p, ".txt")}}
  end

f = File.open!(out, [:write, :utf8])
g = Enum.group_by(rows, fn {{p, _}, _} -> p end, fn {_, v} -> v end)

for {plain, [{h, t, l, _, _} | _] = all} <- g, String.contains?(plain, " ") do
  s =
    case parse.(Enum.join([h, t, l], "\n")) do
      {:ok, c, tok} ->
        inspect(strip.(strip, Map.drop(c, skip)),
          limit: :infinity,
          width: :infinity,
          printable_limit: :infinity
        ) <>
          " TOK " <>
          inspect(strip.(strip, tok),
            limit: :infinity,
            width: :infinity,
            printable_limit: :infinity
          )

      o ->
        ("ERR " <> inspect(o, width: :infinity)) |> String.slice(0, 200)
    end

  IO.puts(
    f,
    Enum.join(
      [
        plain,
        String.replace(s, ~r/\s+/, " "),
        Enum.map_join(all, "; ", fn {_, _, _, n, p} -> "#{n} [#{p}]" end)
      ],
      "\t"
    )
  )
end
