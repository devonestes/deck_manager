defmodule Mix.Tasks.Doppelgang.Match do
  @shortdoc "Play one agent against another and report the win rate"

  @moduledoc """
      mix doppelgang.match rules random --games 1000
      mix doppelgang.match rules:play_or_draw=play rules --deck WG
      mix doppelgang.match rules rules --decks UR,WG
      mix doppelgang.match rules random --deck "Forest:60"

  Agents are `random`, `rules`, `search`, `exchange`, or a module name,
  optionally followed by `:key=value,...` options.

  `--deck` gives both agents the same deck: a two-colour deck's name (see
  `Doppelgang.Decks`, default "UR"; "starter:UR" for a starter deck, "cube:UR" for a pauper cube deck) or a
  list like "Island:30,Counterspell:30".
  `--decks A,B` gives the first agent deck A and the second deck B. Seats
  alternate every game; `--seed` makes a match repeatable.
  """

  use Mix.Task

  @switches [games: :integer, seed: :integer, deck: :string, decks: :string, workers: :integer]
  @default_deck "UR"
  @agents %{
    "random" => Doppelgang.Agents.Random,
    "rules" => Doppelgang.Agents.Rules,
    "search" => Doppelgang.Agents.Search,
    "exchange" => Doppelgang.Agents.Exchange
  }

  @impl Mix.Task
  def run(args) do
    {opts, specs, _} = OptionParser.parse(args, strict: @switches)

    [a, b] =
      case specs do
        [a, b] -> [a, b]
        _ -> Mix.raise("give two agents, e.g. mix doppelgang.match rules random")
      end

    Mix.Task.run("app.start")

    {decks, label} =
      case opts[:decks] do
        nil ->
          spec = Keyword.get(opts, :deck, @default_deck)
          deck = parse_deck(spec)
          {[deck, deck], spec}

        both ->
          [x, y] = String.split(both, ",")
          {[parse_deck(x), parse_deck(y)], "#{x} vs #{y}"}
      end

    match_opts = [decks: decks] ++ Keyword.take(opts, [:games, :seed, :workers])
    r = Doppelgang.Match.run(agent(a), agent(b), match_opts)

    Mix.shell().info("""
    #{a} vs #{b} (#{label}), #{r.games} games, seats alternating
    #{a} won #{r.wins}, lost #{r.losses}, drew #{r.draws}: #{pct(r.score)}
      going first:  #{r.first.wins}/#{r.first.games} (#{pct(r.first.score)})
      going second: #{r.second.wins}/#{r.second.games} (#{pct(r.second.score)})
    mean #{Float.round(r.mean_turns, 1)} turns, #{round(r.mean_decisions)} decisions, #{Float.round(r.ms_per_game, 1)} ms per game
    """)
  end

  defp pct({p, low, high}),
    do: "#{round1(p)}%, 95% interval #{round1(low)}–#{round1(high)}%"

  defp round1(x), do: Float.round(100 * x, 1)

  defp agent(spec) do
    [name | rest] = String.split(spec, ":", parts: 2)
    module = Map.get_lazy(@agents, name, fn -> Module.concat([name]) end)
    Code.ensure_loaded!(module)

    opts =
      for pair <- rest |> Enum.join() |> String.split(",", trim: true) do
        [key, value] = String.split(pair, "=")
        {String.to_atom(key), parse_value(value)}
      end

    {module, opts}
  end

  defp parse_value(value) do
    case {Integer.parse(value), Float.parse(value)} do
      {{n, ""}, _} -> n
      {_, {x, ""}} -> x
      _ -> String.to_atom(value)
    end
  end

  defp parse_deck(spec) do
    case spec do
      "starter:" <> name ->
        Doppelgang.Decks.starter(name)

      "cube:" <> name ->
        Doppelgang.Decks.cube(name)

      _ ->
        if spec in Doppelgang.Decks.names(),
          do: Doppelgang.Decks.get(spec),
          else: parse_list(spec)
    end
  end

  # "Mikaeus, the Lunarch:4,Plains:20": a name may have a comma in it, or a colon
  # ("Summon: Fenrir:4").
  defp parse_list(spec) do
    for [_, name, count] <- Regex.scan(~r/\s*(.+?):(\d+)\s*(?:,|$)/, spec),
        card <- List.duplicate(name, String.to_integer(count)),
        do: card
  end
end
