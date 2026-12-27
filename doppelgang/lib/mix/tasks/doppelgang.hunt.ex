defmodule Mix.Tasks.Doppelgang.Hunt do
  @shortdoc "Looks for decks of an environment nobody drafts yet, and says what they win"

  @moduledoc """
      mix doppelgang.hunt neo
      mix doppelgang.hunt neo --add

  Drafts in which new decks sit beside the known ones (`Doppelgang.DeckHunt`), then a table of the best: their cards, what
  they win against the known decks and how often they are told apart from the known deck of their colours. `--add` gives
  those worth it a place, with all networks of the deck they come from, for `mix doppelgang.improve <env>` to train; without
  it nothing changes. `mix doppelgang.improve --hunt 5` does the same by itself every five turns.

  Options: `--add`, `--scale` (1.0: 300 drafts), `--workers` (one for each core), `--dir` (default `data/train/<env>`),
  `--seed` (1; another one, other drafts).
  """

  use Mix.Task

  alias Doppelgang.{DeckHunt, DeckImprove}

  @impl Mix.Task
  def run(args), do: Doppelgang.Roomy.run(["doppelgang.hunt" | args], fn -> hunt(args) end)

  defp hunt(args) do
    {opts, names, _} =
      OptionParser.parse(args,
        strict: [add: :boolean, scale: :float, workers: :integer, dir: :string, seed: :integer]
      )

    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    Doppelgang.MemoryWatchdog.ensure_started()
    {:ok, _} = Application.ensure_all_started(:exla)

    case names do
      [name] ->
        env = Doppelgang.Environment.parse!(name)
        cfg = DeckImprove.config(env, Keyword.take(opts, [:dir, :workers]))
        Application.put_env(:doppelgang, :crash_dir, Path.join(cfg.home, "crashes"))
        bots = DeckImprove.bots(cfg)
        base = 300_000_000 + Keyword.get(opts, :seed, 1) * 100_000
        rows = DeckHunt.run(cfg, bots, base, scale: Keyword.get(opts, :scale, 1.0))
        Mix.shell().info(DeckHunt.describe(rows, bots))

        if opts[:add] do
          for c <- DeckHunt.settle(cfg, bots, rows, 0), do: Mix.shell().info("added #{c.label}")
        end

      _ ->
        Mix.raise("usage: mix doppelgang.hunt <environment> [--add]")
    end
  end
end
