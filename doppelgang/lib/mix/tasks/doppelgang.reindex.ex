defmodule Mix.Tasks.Doppelgang.Reindex do
  @shortdoc "Has the draft router know the deck types an environment has now"

  @moduledoc """
      mix doppelgang.reindex neo fdn
      mix doppelgang.reindex neo --dir data/train/neo

  The index of an environment's deck types says what each of them drafts, and the router chooses among them by it.
  Training keeps it up to date (`Doppelgang.TypeTable`); this does it for networks from before that, without training them:
  drafts of every type are counted and the router learns from drafts in which nobody is steered. It changes the
  networks the table uses (`priv/`), or with `--dir` those of a training folder: do both, or the next training publishes
  the old index again. Without a name every environment that has deck types.

  Options: `--pods` (40 drafts to count, 60 for the router), `--workers` (one for each core), `--dir` (one environment).
  """

  use Mix.Task

  alias Doppelgang.{Champion, DeckImprove, DeckSet, Environment, TrainEnv}

  @impl Mix.Task
  def run(args), do: Doppelgang.Roomy.run(["doppelgang.reindex" | args], fn -> reindex(args) end)

  defp reindex(args) do
    {opts, names, _} =
      OptionParser.parse(args, strict: [pods: :integer, workers: :integer, dir: :string])

    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    Doppelgang.MemoryWatchdog.ensure_started()
    {:ok, _} = Application.ensure_all_started(:exla)
    if opts[:dir] && length(names) != 1, do: Mix.raise("--dir is one environment's folder")
    envs = if names == [], do: Environment.all(), else: Enum.map(names, &Environment.parse!/1)
    for env <- envs, do: one(env, opts)
  end

  defp one(env, opts) do
    pods = Keyword.get(opts, :pods, 40)

    cfg =
      DeckImprove.config(
        env,
        Keyword.take(opts, [:dir, :workers]) ++ [router_pods: ceil(pods * 1.5)]
      )

    cfg =
      if opts[:dir],
        do: cfg,
        else:
          Map.merge(cfg, %{
            dirs: %{
              draft: TrainEnv.dir(env, :draft),
              build: TrainEnv.dir(env, :build),
              play: Champion.dir(env)
            },
            identify: TrainEnv.dir(env, :identify)
          })

    if Enum.all?(cfg.dirs, fn {_, dir} -> DeckSet.ids(dir) != [] end),
      do: Mix.shell().info("#{env}: router #{DeckImprove.reindex(cfg, pods)}"),
      else: Mix.shell().info("#{env}: no deck types yet")
  end
end
