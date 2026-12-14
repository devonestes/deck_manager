defmodule Mix.Tasks.Doppelgang.Match do
  @shortdoc "Play one agent against another and report the win rate"

  @moduledoc """
      mix doppelgang.match rules random --games 1000
      mix doppelgang.match rules:play_or_draw=draw rules --games 2000
      mix doppelgang.match rules random --deck "Forest:60"

  Agents are `random`, `rules`, `search`, `exchange`, or a module name, optionally followed by
  `:key=value,...` options. Both get the same deck, by default 12 Islands,
  10 Mountains, 19 Counterspells and 19 Lightning Bolts. Seats alternate
  every game; `--seed` makes a match repeatable.
  """

  use Mix.Task

  @switches [games: :integer, seed: :integer, deck: :string, workers: :integer]
  @default_deck "Island:12,Mountain:10,Counterspell:19,Lightning Bolt:19"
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
    deck = opts |> Keyword.get(:deck, @default_deck) |> parse_deck()
    match_opts = [decks: [deck, deck]] ++ Keyword.take(opts, [:games, :seed, :workers])
    r = Doppelgang.Match.run(agent(a), agent(b), match_opts)

    Mix.shell().info("""
    #{a} vs #{b}, #{r.games} games, seats alternating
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
    for entry <- String.split(spec, ","),
        [name, count] = entry |> String.trim() |> String.split(":"),
        card <- List.duplicate(String.trim(name), String.to_integer(count)),
        do: card
  end
end
