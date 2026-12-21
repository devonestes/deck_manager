defmodule Doppelgang.Progress.Pipeline do
  @moduledoc """
  The four stage agents of an environment as one unit, for the progress evaluation
  (`Doppelgang.Progress`): the archetype set (`model`, identify), the drafter, the deck builder
  and the play agent's options. A pipeline is loaded from one folder per stage (the champion
  folders of `Doppelgang.TrainCycle`, a snapshot of them, or the frozen baseline); a stage with
  no folder is today's bot (no archetype set, the plain drafter and builder, the shipped value
  network). Stages can be taken from another pipeline (`with_stage/3`) to measure one stage's
  own contribution.

  `ready/2` gives the drafter and builder as the pods use them, each leaning by its own
  pipeline's archetype set (so two pipelines with different sets can share a pod).
  """

  alias Doppelgang.{ArchetypeModel, Builder, Champion, Drafter, TrainEnv, Value}

  @stages [:identify, :draft, :build, :play]

  @doc "The stage names, in cycle order."
  def stages, do: @stages

  @marker %{
    identify: "model.etf",
    draft: "params.etf",
    build: "params.etf",
    play: "params.etf"
  }

  @doc "`dir` if it holds `stage`'s files, else nil."
  def dir_for(stage, dir) do
    if dir && File.exists?(Path.join(dir, Map.fetch!(@marker, stage))), do: dir
  end

  @doc "The pipeline of `dirs` (`%{stage => folder | nil}`) in `ctx` (`Doppelgang.TrainEnv`)."
  def load(ctx, dirs) do
    dir = fn stage -> dir_for(stage, Map.get(dirs, stage)) end

    %{
      model: if(d = dir.(:identify), do: ArchetypeModel.load(Path.join(d, "model.etf"))),
      drafter: if(d = dir.(:draft), do: Drafter.load(d), else: Drafter.heuristic()),
      builder:
        if(d = dir.(:build), do: Builder.load(d), else: Builder.new([], base: ctx.base_builder)),
      play:
        if(d = dir.(:play),
          do: Champion.opts(ctx.name, d),
          else: [consider_model: Value.load()]
        ),
      source: Map.new(@stages, &{&1, dir.(&1)})
    }
  end

  @doc "The per-deck nets (`Doppelgang.DeckNets` handles) of a pipeline: `%{play:, draft:, build:}`, each nil without."
  def deck_nets(pipeline),
    do: %{
      play: Keyword.get(pipeline.play, :deck_nets),
      draft: Map.get(pipeline.drafter, :deck_nets),
      build: Map.get(pipeline.builder, :deck_nets)
    }

  @doc "Whether the pipeline has any per-deck nets."
  def deck_nets?(pipeline), do: Enum.any?(Map.values(deck_nets(pipeline)))

  @doc "`pipeline` with its drafter and play agent without their per-deck nets: the shared champions."
  def shared(pipeline) do
    %{
      pipeline
      | drafter: Drafter.with_deck_nets(pipeline.drafter, nil),
        builder: Builder.with_deck_nets(pipeline.builder, nil),
        play: Keyword.delete(pipeline.play, :deck_nets)
    }
  end

  @doc "`pipeline` with `stage` taken from `other`."
  def with_stage(pipeline, stage, other) do
    key = component(stage)

    pipeline
    |> Map.put(key, Map.fetch!(other, key))
    |> put_in([:source, stage], other.source[stage])
  end

  defp component(:identify), do: :model
  defp component(:draft), do: :drafter
  defp component(:build), do: :builder
  defp component(:play), do: :play

  @doc """
  What a pod needs of `pipeline` in `ctx`: `%{drafter, builder, play}`. The drafter and builder
  lean by the pipeline's own archetype set; `ctx` must have no archetype set of its own
  (`archetypes: nil`), so the pod adds nothing.
  """
  def ready(ctx, %{model: model} = pipeline) do
    with_set = %{ctx | archetypes: model}

    drafter =
      case pipeline.drafter do
        %{kind: :heuristic, params: p} = d when model != nil ->
          if (p[:lean] || 0.0) + (p[:strength] || 0.0) > 0,
            do: Drafter.leaning(d, TrainEnv.lean(with_set, p)),
            else: d

        d ->
          d
      end

    builder =
      case pipeline.builder do
        %{params: p} = b when model != nil ->
          if (p[:lean] || 0.0) > 0,
            do: %{b | lean: TrainEnv.lean(with_set, lean: p[:lean])},
            else: b

        b ->
          b
      end

    %{drafter: drafter, builder: builder, play: pipeline.play}
  end
end
