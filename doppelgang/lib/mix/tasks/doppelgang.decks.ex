defmodule Mix.Tasks.Doppelgang.Decks do
  @shortdoc "Whether every deck type of an environment has its own networks; --fill gives it what it lacks"

  @moduledoc """
      mix doppelgang.decks pauper
      mix doppelgang.decks pauper --fill

  Says for the networks the table uses (`priv/`) what each deck type has of its own for
  drafting, building and playing (`Doppelgang.DeckSet`). `--fill` gives a type a copy of the shared
  network where it has none. An environment without deck types needs
  `mix doppelgang.train <env> --bootstrap` first.
  """

  use Mix.Task

  alias Doppelgang.{Champion, DeckSet, Environment, TrainEnv}

  @impl Mix.Task
  def run(args) do
    {opts, names, _} = OptionParser.parse(args, strict: [fill: :boolean])
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    {:ok, _} = Application.ensure_all_started(:exla)
    envs = if names == [], do: Environment.all(), else: Enum.map(names, &Environment.parse!/1)
    for env <- envs, do: report(env, opts[:fill])
  end

  defp report(env, fill?) do
    if fill? do
      dirs = [
        draft: TrainEnv.dir(env, :draft),
        build: TrainEnv.dir(env, :build),
        play: Champion.dir(env)
      ]

      ids = for {_, dir} <- dirs, id <- DeckSet.ids(dir), uniq: true, do: id

      for {stage, dir} <- dirs,
          added = DeckSet.complete(env, stage, dir, ids: ids),
          added != %{},
          do:
            Mix.shell().info(
              "#{env} #{stage}: #{map_size(added)} types were given what they lacked"
            )

      # A deck's cards are worth the same at every stage.
      for stage <- [:draft, :play], do: DeckSet.share_cards(dirs[:build], dirs[stage])
    end

    {_complete?, text} = DeckSet.describe(env)
    Mix.shell().info(text <> "\n")
  end
end
