defmodule Mix.Tasks.Doppelgang.Entity do
  @shortdoc "Trains the entity network for an environment (resumable)"

  @moduledoc """
  Trains the entity network and its belief about the opponent's hand by behaviour cloning of
  the environment's champion, then by self-play with look-ahead labels (expert iteration), and
  tests it against the champion after every iteration. See `Doppelgang.Entity.Trainer`.

      mix doppelgang.entity fdn --hours 4
      mix doppelgang.entity on_a_stick --hours 168 --workers 6

  Options: `--hours`, `--workers` (at most 6), `--dir` (default `data/entity/<env>`),
  `--bc-games`, `--games` (self-play games an iteration), `--epochs`, `--belief-epochs`,
  `--batch`, `--keep` (share of decisions kept as examples), `--teach` (share of decisions the
  look-ahead labels), `--eval-pairs` (mirror pairs against the champion after an iteration),
  `--pool` (iterations of positions kept), `--iterations`. Run it under `nice`. Rerun with the
  same `--dir` to resume. `Doppelgang.PlayLoop` offers the saved network (`latest.etf`) as a
  challenger when run with `--entity`.
  """

  use Mix.Task

  @switches [
    hours: :float,
    workers: :integer,
    dir: :string,
    bc_games: :integer,
    games: :integer,
    epochs: :integer,
    belief_epochs: :integer,
    batch: :integer,
    keep: :float,
    teach: :float,
    eval_pairs: :integer,
    pool: :integer,
    iterations: :integer
  ]

  @impl Mix.Task
  def run(args) do
    {opts, rest, _} = OptionParser.parse(args, strict: @switches)
    Mix.Task.run("app.config")
    # The network's calls are small: one thread per call is much faster than waiting for a pool
    # on a busy machine.
    if System.get_env("XLA_FLAGS") == nil,
      do: System.put_env("XLA_FLAGS", "--xla_cpu_multi_thread_eigen=false")

    {:ok, _} = Application.ensure_all_started(:doppelgang)

    Doppelgang.MemoryWatchdog.ensure_started()
    {:ok, _} = Application.ensure_all_started(:exla)
    env = Doppelgang.Environment.parse!(List.first(rest) || "fdn")
    Doppelgang.Entity.Trainer.run([env: env] ++ opts)
  end
end
