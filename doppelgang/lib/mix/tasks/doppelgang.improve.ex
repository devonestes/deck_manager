defmodule Mix.Tasks.Doppelgang.Improve do
  @shortdoc "Improves all decks of an environment, every part of them, turn after turn (resumable)"

  @moduledoc """
      mix doppelgang.improve ornithopters --hours 3
      mix doppelgang.improve on_a_stick --decks 1 --scale 0.5
      mix doppelgang.improve neo --only WU,UR --hours 8

  Teaches every network of every deck of the environment from the same practice games, gives one deck after the other a
  search for its best cards besides, and keeps each deck as it is now, as a whole, unless it does clearly worse than
  before (`Doppelgang.DeckImprove`); then the next turn. The environment's deck types need their networks first:
  `mix doppelgang.train <env> --bootstrap`.

  Options: `--hours` (3), `--decks` (at most so many turns), `--only` (the search only for these
  colour pairs), `--try` (vehicle: a subtype, trait:removal: a trait. In every second practice draft the decks of `--only` are eager
  for such cards, and what earlier searches found of them is forgotten: for cards the bots have learned to play better
  since they learned what they are worth), `--practice-pods` (100: the drafts a turn learns from), `--check-pods` (200: the drafts that decide whether each deck stays as it is now), `--check-every` (1: every so many turns they are played, and always at the end), `--searches` (1: how many decks a turn get a search for their best cards, the worst first), `--worse-by` (1.0: a deck goes back when it is
  worse by its whole interval; 0.43 when it is by the odds of four to one), `--hunt` (0: never; 5: every five turns it looks for new decks and may add two, `mix doppelgang.hunt`), `--workers` (one for each core), `--memory-mb` (how much the
  VM may hold before games are stopped, `Doppelgang.MemoryWatchdog`: more on a machine with more cores), `--scale` (1.0: all the
  numbers of games times this), `--dir` (default `data/train/<env>`), `--no-publish` (leave the table's
  networks as they are), `--also` (a folder of saved drafts, `data/saved_drafts`: those that measured these bots, `Doppelgang.SavedDrafts`,
  which then teach them too, each once). `data/train/<env>/improve/log.md` tells what happened; running it again goes on.
  """

  use Mix.Task

  @impl Mix.Task
  def run(args), do: Doppelgang.Roomy.run(["doppelgang.improve" | args], fn -> improve(args) end)

  defp improve(args) do
    {opts, names, _} =
      OptionParser.parse(args,
        strict: [
          hours: :float,
          decks: :integer,
          only: :string,
          try: :string,
          practice_pods: :integer,
          check_pods: :integer,
          check_every: :integer,
          searches: :integer,
          worse_by: :float,
          quick_games: :integer,
          hunt: :integer,
          also: :string,
          workers: :integer,
          memory_mb: :integer,
          scale: :float,
          dir: :string,
          publish: :boolean
        ]
      )

    opts =
      if opts[:only],
        do: Keyword.update!(opts, :only, &String.split(&1, ",", trim: true)),
        else: opts

    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    if mb = opts[:memory_mb], do: Application.put_env(:doppelgang, :memory_limit_mb, mb)
    Doppelgang.MemoryWatchdog.ensure_started()
    {:ok, _} = Application.ensure_all_started(:exla)

    case names do
      [name] -> name |> Doppelgang.Environment.parse!() |> Doppelgang.DeckImprove.run(opts)
      _ -> Mix.raise("usage: mix doppelgang.improve <environment> [--hours 3]")
    end
  end
end
