defmodule Doppelgang.Versions do
  @moduledoc """
  Several lists of the same cube (`Doppelgang.Environment.other_versions/1`) are environments of
  their own, with their own networks. One that has none yet starts from another version's
  (`start/2`, called before the table loads its networks and before `mix doppelgang.improve`): most of their cards are the same, and the networks read what cards do.
  """

  alias Doppelgang.{ArchetypeModel, CardModel, DeckNets, DeckSet, Environment, TypeTable}

  @stages %{draft: "draft_models", build: "build_models", play: "play_models"}

  @doc """
  Copies of another version's networks for `env`, where it has none itself and another version
  has: `{:ok, the version they are from}`, or `:none` when there was nothing to do. In `priv`
  (the table's networks) unless told `:priv`. The card values are then those of `env`'s own cards,
  and the index of its deck types knows them.
  """
  def start(env, opts \\ []) do
    priv = Keyword.get(opts, :priv, :code.priv_dir(:doppelgang)) |> to_string()

    with false <- trained?(priv, env),
         other when other != nil <-
           Enum.find(Environment.other_versions(env), &trained?(priv, &1)) do
      copy(priv, other, env)
      {:ok, other}
    else
      _ -> :none
    end
  end

  @doc """
  The networks of `env` in `priv` put in the training folder `dir` (`data/train/<env>`) for every
  stage without a champion there, for a version that begins training with `start/2`'s.
  """
  def start_training(env, dir, opts \\ []) do
    priv = Keyword.get(opts, :priv, :code.priv_dir(:doppelgang)) |> to_string()

    for stage <- [:identify, :draft, :build, :play],
        from = folder(priv, stage, env),
        to = Path.join([dir, "#{stage}", "champion"]),
        File.exists?(Path.join(from, "params.etf")) and not File.exists?(to) do
      File.mkdir_p!(to)
      File.cp_r!(from, to)
      stage
    end
  end

  defp trained?(priv, env),
    do:
      Enum.any?(Map.keys(@stages), &File.exists?(Path.join(folder(priv, &1, env), "params.etf")))

  defp folder(priv, :identify, env), do: Path.join([priv, "archetype_models", "#{env}_champion"])
  defp folder(priv, stage, env), do: Path.join([priv, @stages[stage], "#{env}_champion"])

  defp copy(priv, other, env) do
    for name <- ["archetype_models", "card_models"],
        from = Path.join([priv, name, "#{other}.etf"]),
        to = Path.join([priv, name, "#{env}.etf"]),
        File.exists?(from) and not File.exists?(to) do
      if name == "archetype_models",
        do: ArchetypeModel.save(%{ArchetypeModel.load(from) | set: to_string(env)}, to),
        else: File.cp!(from, to)
    end

    # What was looked up before the files were there.
    :persistent_term.erase({CardModel, :saved, to_string(env)})

    dirs = Map.new(Map.keys(@stages), &{&1, folder(priv, &1, env)})

    for stage <- [:identify | Map.keys(@stages)],
        from = folder(priv, stage, other),
        to = folder(priv, stage, env),
        File.dir?(from) do
      File.rm_rf!(to)
      # Whole or not at all: another process may look for it meanwhile.
      partial = "#{to}.partial"
      File.rm_rf!(partial)
      File.cp_r!(from, partial)
      if stage != :identify, do: DeckSet.replace_cards(env, partial)
      File.rename!(partial, to)
      DeckNets.invalidate(DeckNets.dir(partial))
      DeckNets.invalidate(DeckNets.dir(to))
    end

    if Enum.all?(dirs, fn {_, dir} -> DeckSet.ids(dir) != [] end),
      do: TypeTable.refresh(env, dirs)

    :ok
  end
end
