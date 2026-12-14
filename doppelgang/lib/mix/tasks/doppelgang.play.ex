defmodule Mix.Tasks.Doppelgang.Play do
  @shortdoc "Play games of two 60-Forest decks between random agents"

  @moduledoc """
      mix doppelgang.play --games 100 --seed 1
      mix doppelgang.play --games 1 --log

  Prints who won (the player who went first or second), on which turn, and
  how many decisions a game took. `--log` prints the first game's events.
  """

  use Mix.Task

  alias Doppelgang.Agents.Random

  @switches [games: :integer, seed: :integer, log: :boolean]

  @impl Mix.Task
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: @switches)
    games = Keyword.get(opts, :games, 100)
    seed = Keyword.get(opts, :seed, 1)
    deck = List.duplicate("Forest", 60)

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

    Mix.shell().info("""
    #{games} games, #{Float.round(micros / 1000 / games, 1)} ms each
    went first won #{first_wins}, went second won #{games - first_wins - draws}, draws #{draws}
    mean turns #{mean.(& &1.result.turn)}, mean decisions #{mean.(& &1.decisions)}
    """)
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
