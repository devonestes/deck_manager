defmodule Doppelgang.TrainEnv do
  @moduledoc """
  What the draft and build loops need to know of an environment (`Doppelgang.Environment`), the
  same for a set and a cube: the cards drafted, their ratings, the pack size, the agent that
  plays the decks (the environment's play champion, `Doppelgang.Champion`, else today's agent),
  and the models saved for the table to use (`dir/2`).
  """

  alias Doppelgang.{
    ArchetypeLean,
    ArchetypeModel,
    ArchetypePick,
    BuildModel,
    CardSet,
    Champion,
    Direction
  }

  alias Doppelgang.{Environment, Value}
  alias Doppelgang.ArchetypePick.Selector

  @doc """
  The context of `env` (an environment id). `champions:` is `%{stage => dir}` where another
  stage's current champion is read from (the cycle driver, `Doppelgang.TrainCycle`, points it at
  the stages' working folders, so the hand-off works without publishing); a stage without a
  champion there falls back to the one saved for the table, then to today's bot.
  """
  def new(env, opts \\ []) do
    source = Environment.source(env)
    cards = Environment.cards(source)
    name = Atom.to_string(env)

    %{
      env: env,
      name: name,
      source: source,
      cards: cards,
      values: Environment.values(env, cards),
      pack_size: if(match?(%CardSet{}, source), do: CardSet.pack_size(source), else: 15),
      champions: Keyword.get(opts, :champions, %{}),
      play: play_opts(name, Keyword.get(opts, :champions, %{})[:play]),
      base_builder: base_builder(name),
      archetypes: archetypes(name, Keyword.get(opts, :champions, %{})[:identify])
    }
  end

  # The environment's archetype set (the identification stage's champion in `dir`, else the
  # one saved for the table), or nil.
  defp archetypes(name, dir) do
    file =
      [dir && Path.join(dir, "model.etf"), ArchetypeModel.path(name)]
      |> Enum.find(&(&1 && File.exists?(&1)))

    if file, do: ArchetypeModel.load(file)
  end

  @doc """
  The `Doppelgang.ArchetypeLean` spec of the environment's archetype set for `params` (`:lean`,
  `:strength`, `:strength_fade`), or nil without a set. The set's card table is built once.
  """
  def lean(%{archetypes: nil}, _params), do: nil

  def lean(%{archetypes: model} = ctx, params) do
    key =
      {:lean_table, ctx.name,
       :erlang.phash2({model.prior, model.k, Enum.map(model.archetypes, &Map.get(&1, :strength))})}

    table =
      case :persistent_term.get(key, nil) do
        nil ->
          t = ArchetypeLean.table(model, Enum.map(ctx.cards, & &1.name))
          :persistent_term.put(key, t)
          t

        t ->
          t
      end

    ArchetypeLean.spec(table, params)
  end

  @doc """
  The folder of `stage`'s (`:draft` or `:build`) champion to hand off to another stage, or nil
  when none is saved: the cycle's own folder first, then the one for the table.
  """
  def champion_dir(ctx, stage) do
    [ctx.champions[stage], dir(ctx.env, stage)]
    |> Enum.find(fn d -> d && File.exists?(Path.join(d, "params.etf")) end)
  end

  @doc "The agent options that play decks in `name`: its champion (in `dir` if it has one), else today's agent."
  def play_opts(name, dir \\ nil) do
    cond do
      dir && File.exists?(Path.join(dir, "params.etf")) -> Champion.opts(name, dir)
      Champion.exists?(name) -> Champion.opts(name)
      true -> [consider_model: Value.load()]
    end
  end

  # A set with 17Lands data has an archetype builder the table uses; it is the builder to beat.
  defp base_builder(name) do
    if File.exists?(BuildModel.path(name)),
      do: [archetype_model: BuildModel.load(name)],
      else: []
  end

  @doc """
  Drafters the table already has, to keep in the league as outside rivals: the archetype
  drafter of a set with 17Lands data. `[{name, drafter}]`, usually empty.
  """
  def external_drafters(ctx) do
    if ctx.name == "fdn" and File.exists?(ArchetypeModel.path(ctx.name)) and
         File.exists?(
           Path.join([:code.priv_dir(:doppelgang), "pick_models", "fdn_archetypes.etf"])
         ) do
      model = ArchetypePick.load()
      opts = Map.merge(model.info[:selector] || %{}, %{direction: Direction.load(), mu: 0.0})

      [
        {"table's archetype drafter",
         %{
           kind: :archetype,
           system: Selector.system(model, ArchetypeModel.load(ctx.name), opts)
         }}
      ]
    else
      []
    end
  end

  @doc "Where a stage's champion is kept for the table: `priv/draft_models/<env>_champion/` (`build_models`, `archetype_models` for the others)."
  def dir(env, stage) when stage in [:draft, :build] do
    Path.join([:code.priv_dir(:doppelgang), "#{stage}_models", "#{env}_champion"])
  end

  def dir(env, :identify),
    do: Path.join([:code.priv_dir(:doppelgang), "archetype_models", "#{env}_champion"])
end
