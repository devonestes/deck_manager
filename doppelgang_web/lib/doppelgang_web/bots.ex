defmodule DoppelgangWeb.Bots do
  @moduledoc """
  The learned models the bots use in an environment, where it has them (Foundations today):

    * drafting: the archetype drafter (`Doppelgang.ArchetypePick.Selector` with the
      conditioned pick model and the direction model; its table model off),
    * building: the archetype builder (`Doppelgang.BuildModel`),
    * playing: the play loop's champion (`Doppelgang.Champion`, exploration off), or else the
      per-archetype play model (`Doppelgang.PlayModel`). `CHAMPION_DIR_<ENV>` (`CHAMPION_DIR` for
      Foundations) names another champion's folder to play instead.

  An environment without them keeps the rules bots. Each model is loaded once.
  """

  alias Doppelgang.{
    ArchetypeModel,
    ArchetypePick,
    BuildModel,
    Champion,
    Direction,
    Environment,
    PlayModel
  }
  alias Doppelgang.ArchetypePick.Selector

  @doc "The archetype drafter for `env`, ready for its cards, or nil."
  def selector(env) do
    cached({:selector, env}, fn ->
      name = to_string(env)

      if name == "fdn" and File.exists?(ArchetypeModel.path(name)) do
        model = ArchetypePick.load()
        opts = Map.merge(model.info[:selector] || %{}, %{direction: Direction.load(), mu: 0.0})

        model
        |> Selector.system(ArchetypeModel.load(name), opts)
        |> Selector.prepare(env |> Environment.source() |> Environment.cards())
      end
    end)
  end

  @doc "Options for `Doppelgang.Deckbuilder.build/3` in `env`."
  def build_opts(env) do
    case cached({:build, env}, fn ->
           load_if(BuildModel.path(to_string(env)), &BuildModel.load/1)
         end) do
      nil -> []
      model -> [archetype_model: model]
    end
  end

  @doc "Options for the bot's play agent (`Doppelgang.Agents.Rules`) in `env`."
  def play_opts(env) do
    name = to_string(env)

    cond do
      dir = champion_dir(name) ->
        cached({:champion, dir}, fn -> Champion.opts(name, dir) end)

      Champion.exists?(name) ->
        cached({:champion, name}, fn -> Champion.opts(name) end)

      File.exists?(PlayModel.path(name)) ->
        [play_model: name]

      true ->
        []
    end
  end

  # `CHAMPION_DIR_<ENV>` (`CHAMPION_DIR` for Foundations) names another champion's folder.
  defp champion_dir(name) do
    System.get_env("CHAMPION_DIR_#{String.upcase(name)}") ||
      (name == "fdn" && System.get_env("CHAMPION_DIR")) || nil
  end

  defp load_if(path, load), do: if(File.exists?(path), do: load.(path))

  defp cached(key, make) do
    key = {__MODULE__, key}

    case :persistent_term.get(key, :none) do
      :none ->
        value = make.()
        :persistent_term.put(key, value)
        value

      value ->
        value
    end
  end
end
