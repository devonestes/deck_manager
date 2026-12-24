defmodule DoppelgangWeb.Bots do
  @moduledoc """
  The learned models the bots use in an environment, where it has them (Foundations today):

    * drafting: the archetype drafter (`Doppelgang.ArchetypePick.Selector` with the
      conditioned pick model and the direction model; its table model off),
    * building: the archetype builder (`Doppelgang.BuildModel`),
    * playing: the play loop's champion (`Doppelgang.Champion`, exploration off), or else the
      per-archetype play model (`Doppelgang.PlayModel`). `CHAMPION_DIR_<ENV>` (`CHAMPION_DIR` for
      Foundations) names another champion's folder to play instead.

  Any environment's draft and build loops (`mix doppelgang.train <env> --stage draft|build`)
  save the champions they promote in `priv/draft_models/` and `priv/build_models/`
  (`Doppelgang.TrainEnv.dir/2`); they take the place of the drafter and builder above.
  An environment without any keeps the rules bots. Each model is loaded once.
  """

  alias Doppelgang.{
    ArchetypeModel,
    ArchetypePick,
    BuildModel,
    Builder,
    Champion,
    Direction,
    Drafter,
    PickModel,
    Environment,
    Personality,
    PlayModel,
    TrainEnv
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

  @doc """
  The draft loop's champion drafter for `env` (`Doppelgang.Drafter`), its pick network ready
  for the environment's cards, or nil.
  """
  def drafter(env) do
    cached({:drafter, env}, fn ->
      dir = TrainEnv.dir(env, :draft)

      if File.exists?(Path.join(dir, "params.etf")) do
        drafter = dir |> Drafter.load() |> Drafter.leaning_env(env)

        case drafter.net do
          nil ->
            drafter

          net ->
            cards = env |> Environment.source() |> Environment.cards()
            %{drafter | net: net |> PickModel.with_cards(cards) |> PickModel.ready()}
        end
      end
    end)
  end

  @doc """
  Who sits in `seat` of the draft of `seed`: `drafter/1` as somebody (`Doppelgang.Personality`), the same person for the
  whole draft; nil without a drafter. Worked out once in the process of the draft.
  """
  def person(env, seed, seat) do
    key = {__MODULE__, :person, seat}

    case Process.get(key) do
      {{^env, ^seed}, person} ->
        person

      _ ->
        person = if drafter = drafter(env), do: Personality.give(drafter, {seed, seat})
        Process.put(key, {{env, seed}, person})
        person
    end
  end

  @doc "The build loop's champion builder for `env` (`Doppelgang.Builder`), or nil."
  def builder(env) do
    cached({:builder, env}, fn ->
      dir = TrainEnv.dir(env, :build)
      if File.exists?(Path.join(dir, "params.etf")), do: Builder.load(dir)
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
