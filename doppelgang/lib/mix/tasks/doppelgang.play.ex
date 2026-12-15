defmodule Mix.Tasks.Doppelgang.Play do
  @shortdoc "Play games between random agents"

  @moduledoc """
      mix doppelgang.play --games 100 --seed 1
      mix doppelgang.play --deck WG --games 1 --log
      mix doppelgang.play --deck "Mountain:24,Lightning Bolt:36"

  Both players get the same deck: a two-colour deck's name (see
  `Doppelgang.Decks`, default "UR"; "starter:UR" for a starter deck, "cube:UR" for a pauper cube deck) or a
  list of cards and counts. Prints
  who won (the player who went first or second), how the loser lost, on
  which turn, and how many decisions a game took. `--log` prints the first
  game's events.
  """

  use Mix.Task

  alias Doppelgang.Agents.Random

  @switches [games: :integer, seed: :integer, deck: :string, log: :boolean]

  @impl Mix.Task
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: @switches)
    games = Keyword.get(opts, :games, 100)
    seed = Keyword.get(opts, :seed, 1)

    deck =
      opts
      |> Keyword.get(:deck, "UR")
      |> parse_deck()

    {micros, played} =
      :timer.tc(fn ->
        for g <- seed..(seed + games - 1)//1 do
          Doppelgang.Game.play([deck, deck], [{Random, seed: g}, {Random, seed: g + 1_000_000}],
            seed: g
          )
        end
      end)

    if opts[:log], do: played |> hd() |> Map.fetch!(:state) |> print_log()

    first_wins = Enum.count(played, &(&1.result.winner == hd(&1.state.order)))
    draws = Enum.count(played, &(&1.result.winner == nil))
    mean = fn f -> Float.round(Enum.sum(Enum.map(played, f)) / games, 1) end

    losses =
      played
      |> Enum.flat_map(&Map.values(&1.result.losers))
      |> Enum.frequencies()
      |> Enum.map_join(", ", fn {reason, n} -> "#{reason} #{n}" end)

    Mix.shell().info("""
    #{games} games, #{Float.round(micros / 1000 / games, 1)} ms each
    went first won #{first_wins}, went second won #{games - first_wins - draws}, draws #{draws}
    lost by: #{losses}
    mean turns #{mean.(& &1.result.turn)}, mean decisions #{mean.(& &1.decisions)}
    """)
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

  defp parse_list(spec) do
    for entry <- String.split(spec, ","),
        [name, count] = entry |> String.trim() |> String.split(":"),
        card <- List.duplicate(String.trim(name), String.to_integer(count)),
        do: card
  end

  defp print_log(state) do
    state
    |> Doppelgang.events()
    |> Enum.reject(&match?({:draw, _}, &1))
    |> Enum.each(fn
      {:turn, turn, player} -> Mix.shell().info("\nTurn #{turn}, player #{player}")
      {:step, step} -> Mix.shell().info("  #{step}")
      event -> Mix.shell().info("    #{inspect(event)}")
    end)
  end
end
