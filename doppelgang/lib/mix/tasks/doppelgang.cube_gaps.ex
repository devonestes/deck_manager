defmodule Mix.Tasks.Doppelgang.CubeGaps do
  @shortdoc "Which cards of a cube the parser can't read yet, ranked by phrase"
  @moduledoc """
      mix doppelgang.cube_gaps priv/pending/on_a_stick.txt
      mix doppelgang.cube_gaps priv/pending/on_a_stick.txt --only names.txt --list

  Parses each card of a file laid out like `priv/cards.txt` (a cube's cards
  from Scryfall, still waiting to be added) and prints how many are read and
  the phrases that stop the rest, ranked by how many cards each stops (card
  names and numbers normalised). The parser stops at a card's first unknown
  phrase, so a card can have more. `--only` limits it to the card names in a
  file (one a line); `--list` prints every unreadable card with its phrase;
  `--readable` prints the names of the cards it reads that `priv/cards.txt`
  doesn't have yet.
  """

  use Mix.Task

  @impl true
  def run(args) do
    {opts, [path], _} =
      OptionParser.parse(args, strict: [only: :string, list: :boolean, readable: :boolean])

    Mix.Task.run("compile")

    only =
      if file = opts[:only],
        do: file |> File.read!() |> String.split("\n", trim: true) |> MapSet.new(),
        else: nil

    blocks =
      path
      |> File.read!()
      |> String.split(~r/\n\s*\n/, trim: true)
      |> Enum.map(&{name(&1), &1})
      |> Enum.filter(fn {n, _} -> only == nil or MapSet.member?(only, n) end)

    results = for {n, b} <- blocks, do: {n, phrase(n, b)}
    bad = for {n, p} <- results, p != nil, do: {n, p}

    known =
      Enum.count(results, fn {n, _} ->
        try do
          Doppelgang.Card.get(n)
          true
        rescue
          _ -> false
        end
      end)

    cond do
      opts[:readable] ->
        for {n, nil} <- results,
            not match?(%{}, safe_get(n)),
            do: Mix.shell().info(n)

      opts[:list] ->
        for {n, p} <- bad, do: Mix.shell().info("#{n}: #{p}")

      true ->
        groups =
          bad
          |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
          |> Enum.sort_by(&(-length(elem(&1, 1))))

        Mix.shell().info(
          "#{length(results)} cards: #{length(results) - length(bad)} read (#{known} in priv/cards.txt), " <>
            "#{length(bad)} not; #{length(groups)} distinct phrases"
        )

        for {p, ns} <- Enum.take(groups, 30), do: Mix.shell().info("  #{length(ns)}× #{p}")
    end
  end

  defp safe_get(n) do
    Doppelgang.Card.get(n)
  rescue
    _ -> nil
  end

  defp name(block), do: block |> String.split("\n") |> hd() |> String.replace(~r/ \{.*$/, "")

  defp phrase(name, block) do
    result =
      try do
        Doppelgang.Oracle.parse(block)
      rescue
        e -> {:error, name, "crash: " <> Exception.message(e)}
      end

    case result do
      {:error, _, text} ->
        short = name |> String.split(",") |> hd()

        text
        |> String.replace(name, "~")
        |> String.replace(short, "~")
        |> String.replace(~r/\{[^}]+\}/, "{M}")
        |> String.replace(~r/\b\d+\b/, "N")

      _ ->
        nil
    end
  end
end
