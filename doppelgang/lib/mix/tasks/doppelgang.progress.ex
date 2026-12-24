defmodule Mix.Tasks.Doppelgang.Progress do
  @shortdoc "Prints a training run's progress against its baseline; can run a skipped evaluation"

  @moduledoc """
  Prints `progress.md` of a run (`Doppelgang.Progress`): the win rate of each cycle's champions
  against the run's frozen starting point, overall, per stage and per archetype.

      mix doppelgang.progress ornithopters
      mix doppelgang.progress ornithopters --dir data/train/ornithopters
      mix doppelgang.progress ornithopters --eval 3 --minutes 10 --workers 4
      mix doppelgang.progress ornithopters --eval 5 --current --minutes 10

  `--eval N` (re)runs cycle N's evaluation from its snapshot (for a cycle whose evaluation was
  skipped for lack of time) in `--minutes` (default 5), then reprints; `--current` first
  snapshots the stages' current champions as cycle N (to measure a run that was stopped
  mid-cycle). The baseline (cycle 0) is evaluated first if it has not been.
  """

  use Mix.Task

  @switches [dir: :string, eval: :integer, minutes: :float, workers: :integer, current: :boolean]

  @impl Mix.Task
  def run(args) do
    {opts, rest, _} = OptionParser.parse(args, strict: @switches)
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    {:ok, _} = Application.ensure_all_started(:exla)

    env =
      case rest do
        [name] -> Doppelgang.Environment.parse!(name)
        _ -> Mix.raise("usage: mix doppelgang.progress <environment> [--dir D] [--eval N]")
      end

    dir = Keyword.get(opts, :dir, Path.join(["data", "train", Atom.to_string(env)]))

    if cycle = opts[:eval] do
      Doppelgang.Progress.freeze(dir, true)
      File.mkdir_p!(Doppelgang.Progress.folder(dir))

      if opts[:current] do
        state = dir |> Path.join("cycle.etf") |> File.read!() |> :erlang.binary_to_term()
        champions = Map.new(state.seen, fn {stage, {_gen, champ}} -> {stage, champ} end)
        Doppelgang.Progress.snapshot(dir, cycle, champions)
      end

      budget = round(Keyword.get(opts, :minutes, 5.0) * 60)

      Doppelgang.Progress.after_cycle(env, dir, cycle, snapshot_champions(dir, cycle),
        workers: Keyword.get(opts, :workers, Doppelgang.Workers.default()),
        budget_s: budget,
        snapshot: false
      )
    end

    Mix.shell().info(Doppelgang.Progress.render(env, dir))
  end

  defp snapshot_champions(dir, cycle) do
    file = Path.join([Doppelgang.Progress.folder(dir), "snap", "#{cycle}", "meta.etf"])

    case File.exists?(file) do
      true -> file |> File.read!() |> :erlang.binary_to_term() |> Map.get(:champions, %{})
      false -> %{}
    end
  end
end
