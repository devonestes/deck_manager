defmodule Mix.Tasks.Doppelgang.OracleSnapshot do
  @shortdoc "Saves or checks what every card's oracle text parses to"
  @moduledoc """
      mix doppelgang.oracle_snapshot save [--to PATH]
      mix doppelgang.oracle_snapshot check [--from PATH] [--show N]

  A safety net for changing `Doppelgang.Oracle`. `save` parses every card
  file (`priv/cards.txt`, `priv/cards/*.txt`) and the cards still waiting in
  `priv/pending/*.txt`, and writes the results to a file (default
  `tmp/oracle_snapshot.etf` under the app, not committed). `check` parses
  them again and lists every card whose result differs from the snapshot:
  rules that changed, cards that became readable (`+`) or unreadable (`-`),
  and a different first unreadable phrase (`~`, which is fine). It prints a
  diff of the first `--show` (3) changed cards' rules and exits non-zero if
  any card's rules changed or a card stopped reading.
  """

  use Mix.Task

  @default "tmp/oracle_snapshot.etf"

  @impl true
  def run(args) do
    {opts, [command], _} =
      OptionParser.parse(args, strict: [to: :string, from: :string, show: :integer])

    Mix.Task.run("compile")

    case command do
      "save" ->
        path = opts[:to] || @default
        File.mkdir_p!(Path.dirname(path))
        snapshot = snapshot()
        File.write!(path, :erlang.term_to_binary(snapshot, [:compressed]))
        readable = Enum.count(snapshot, fn {_, r} -> match?({:ok, _}, r) end)
        Mix.shell().info("saved #{map_size(snapshot)} cards (#{readable} readable) to #{path}")

      "check" ->
        path = opts[:from] || @default
        check(:erlang.binary_to_term(File.read!(path)), snapshot(), opts[:show] || 3)
    end
  end

  defp check(old, new, show) do
    keys = Enum.sort(Enum.uniq(Map.keys(old) ++ Map.keys(new)))

    diffs =
      for key <- keys,
          old[key] != new[key],
          do: {key, kind(old[key], new[key]), old[key], new[key]}

    groups = Enum.group_by(diffs, &elem(&1, 1))

    Mix.shell().info(
      "#{length(keys)} cards: #{length(diffs)} differ — " <>
        Enum.map_join([:changed, :lost, :gained, :phrase, :added, :removed], ", ", fn k ->
          "#{k} #{length(Map.get(groups, k, []))}"
        end)
    )

    for k <- [:changed, :lost, :gained, :phrase, :added, :removed],
        {key, _, o, n} <- Map.get(groups, k, []),
        do: Mix.shell().info("  #{mark(k)} #{elem(key, 1)} (#{elem(key, 0)})#{detail(k, o, n)}")

    for {key, :changed, {:ok, o}, {:ok, n}} <- Enum.take(Map.get(groups, :changed, []), show) do
      Mix.shell().info("\n#{elem(key, 1)}:")
      Mix.shell().info("  was: " <> inspect(o, limit: :infinity, printable_limit: 500))
      Mix.shell().info("  now: " <> inspect(n, limit: :infinity, printable_limit: 500))
    end

    if Map.has_key?(groups, :changed) or Map.has_key?(groups, :lost), do: exit({:shutdown, 1})
  end

  defp kind(nil, _), do: :added
  defp kind(_, nil), do: :removed
  defp kind({:ok, _}, {:ok, _}), do: :changed
  defp kind({:ok, _}, _), do: :lost
  defp kind(_, {:ok, _}), do: :gained
  defp kind(_, _), do: :phrase

  defp mark(:changed), do: "!"
  defp mark(:lost), do: "-"
  defp mark(:gained), do: "+"
  defp mark(:phrase), do: "~"
  defp mark(_), do: " "

  defp detail(:lost, _, {:error, text}), do: ": #{text}"
  defp detail(:phrase, {:error, a}, {:error, b}), do: ": #{a} -> #{b}"
  defp detail(_, _, _), do: ""

  # {file, card name} => {:ok, {card, tokens}} | {:error, phrase}
  defp snapshot do
    files =
      ["priv/cards.txt" | Path.wildcard("priv/cards/*.txt")] ++
        Path.wildcard("priv/pending/*.txt")

    for file <- Enum.sort(files),
        block <- blocks(file),
        into: %{} do
      name = block |> String.split("\n") |> hd() |> String.replace(~r/ \{.*$/, "")

      result =
        try do
          case Doppelgang.Oracle.parse(block) do
            {:ok, card, tokens} -> {:ok, {card, tokens}}
            {:error, _, text} -> {:error, text}
          end
        rescue
          e -> {:error, "crash: " <> Exception.message(e)}
        end

      {{Path.basename(file), name}, result}
    end
  end

  defp blocks(file) do
    file
    |> File.read!()
    |> String.split("\n")
    |> Enum.reject(&String.starts_with?(&1, "#"))
    |> Enum.join("\n")
    |> String.split(~r/\n\s*\n/, trim: true)
  end
end
