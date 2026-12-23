defmodule Mix.Tasks.Doppelgang.Improve do
  @shortdoc "Improves the worst deck of an environment, then the next worst, and so on (resumable)"

  @moduledoc """
      mix doppelgang.improve ornithopters --hours 3
      mix doppelgang.improve on_a_stick --decks 1 --scale 0.5

  Takes the environment's worst deck as measured in whole drafts, finds out by playing which cards win in
  it, teaches its player, keeps what does better in real drafts than the deck did before, and goes on
  with the next worst (`Doppelgang.DeckImprove`). The environment's deck types need their networks first:
  `mix doppelgang.train <env> --bootstrap`.

  Options: `--hours` (3), `--decks` (at most so many turns), `--workers` (4), `--scale` (1.0: all the
  numbers of games times this), `--dir` (default `data/train/<env>`), `--no-publish` (leave the table's
  networks as they are). `data/train/<env>/improve/log.md` tells what happened; running it again goes on.
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    {opts, names, _} =
      OptionParser.parse(args,
        strict: [
          hours: :float,
          decks: :integer,
          workers: :integer,
          scale: :float,
          dir: :string,
          publish: :boolean
        ]
      )

    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    Doppelgang.MemoryWatchdog.ensure_started()
    {:ok, _} = Application.ensure_all_started(:exla)

    case names do
      [name] -> name |> Doppelgang.Environment.parse!() |> Doppelgang.DeckImprove.run(opts)
      _ -> Mix.raise("usage: mix doppelgang.improve <environment> [--hours 3]")
    end
  end
end
