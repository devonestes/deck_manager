defmodule Mix.Tasks.Doppelgang.Timing do
  @shortdoc "Teaches an environment's decks when in a draft to take which card"

  @moduledoc """
      mix doppelgang.timing ornithopters
      mix doppelgang.timing neo --rounds 4 --pods 60 --no-publish

  Each deck type learns, from drafts in which every seat times its picks its own way, what a card is worth
  more or less depending on the pick, its pool and the packs it has seen (`Doppelgang.TimingLoop`). The deck
  types need their networks first: `mix doppelgang.train <env> --bootstrap`.

  Options: `--rounds` (6), `--pods` (100, practice drafts a round), `--check-pods` (0, drafts against the old networks, only to be told), `--spread` (0.6),
  `--workers` (one for each core), `--dir` (default `data/train/<env>`), `--no-publish`.
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    {opts, names, _} =
      OptionParser.parse(args,
        strict: [
          rounds: :integer,
          pods: :integer,
          check_pods: :integer,
          spread: :float,
          workers: :integer,
          dir: :string,
          publish: :boolean
        ]
      )

    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    Doppelgang.MemoryWatchdog.ensure_started()
    {:ok, _} = Application.ensure_all_started(:exla)

    case names do
      [name] -> name |> Doppelgang.Environment.parse!() |> Doppelgang.TimingLoop.run(opts)
      _ -> Mix.raise("usage: mix doppelgang.timing <environment> [--rounds 6]")
    end
  end
end
