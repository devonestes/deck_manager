defmodule Doppelgang.PlayModel do
  @moduledoc """
  How to play each of a format's archetypes (`Doppelgang.ArchetypeModel`): per archetype a
  value network (`Doppelgang.Value`, fine-tuned from the shared one on positions from games
  where that archetype's deck was played) and play-style parameters for
  `Doppelgang.Agents.Rules`, tuned by hill-climbing in self-play.

      Doppelgang.Agents.Rules.init(player, deck: deck, play_model: "fdn")

  The agent finds its deck's archetype (the dominant one of
  `ArchetypeModel.pool_mixture/2`) and plays with that archetype's value network and
  parameters; options given explicitly win over the model's. A deck matching no archetype
  well (dominant weight under `@min_weight`), or an archetype without an entry, plays with
  the defaults. `mix doppelgang.play_model` builds the model (`priv/play_models/<set>.etf`).
  """

  alias Doppelgang.ArchetypeModel

  @min_weight 0.4

  # {option, default, step, min, max}: the play-style parameters hill-climbing moves, those
  # that changed how games went in a scan (`mix doppelgang.play_model scan`). `race_margin:`
  # and `trade_slack:` (which only matter in rare combat spots), and `bolt_risk:`,
  # `end_step_risk:` and `counter_at:` (which only the older pauper decks' burn and counter
  # spells read) are agent options too, left out of the search.
  @space [
    {:consider_margin, 0.04, 0.03, -0.02, 0.2},
    {:attack_margin, 0.04, 0.03, -0.02, 0.2},
    {:block_slack, 0.0, 0.5, -1.0, 3.0},
    {:block_at, 12, 6, 2, 60},
    {:chump_reserve, 0, 3, -6, 8},
    {:home_margin, 0, 3, -10, 10}
  ]

  @doc "The play-style parameters: `[{option, default, step, min, max}]`."
  def space, do: @space

  @doc "The default value of every parameter, as options."
  def defaults, do: for({name, default, _, _, _} <- @space, do: {name, default})

  @doc "The path of a set's saved model (`\"fdn\"`)."
  def path(set), do: Path.join([:code.priv_dir(:doppelgang), "play_models", "#{set}.etf"])

  @doc """
  A model from `archetypes`, `%{archetype id => %{params: options, value: value network or
  nil}}` (more keys are kept).
  """
  def new(set, archetypes), do: %{set: set, archetypes: archetypes}

  @doc "Saves a model to `path` (default `path(model.set)`)."
  def save(%{set: set} = model, path \\ nil) do
    path = path || path(set)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, :erlang.term_to_binary(model))
    path
  end

  @doc "Loads a set's model by name (`\"fdn\"`) or path. Loaded once, then kept."
  def load(name_or_path) when is_binary(name_or_path) do
    case :persistent_term.get({__MODULE__, :model, name_or_path}, nil) do
      nil ->
        path = if String.contains?(name_or_path, "/"), do: name_or_path, else: path(name_or_path)
        model = path |> File.read!() |> :erlang.binary_to_term()
        :persistent_term.put({__MODULE__, :model, name_or_path}, model)
        model

      model ->
        model
    end
  end

  def load(%{archetypes: _} = model), do: model

  @doc """
  The archetype id of `deck` (card names, basics included) in `model`'s set, or nil if no
  archetype has `@min_weight` of it. Remembered per deck.
  """
  def archetype(%{set: set}, deck), do: archetype(set, deck)

  def archetype(set, deck) when is_binary(set) do
    key = {__MODULE__, :archetype, set, :erlang.phash2(Enum.sort(deck))}

    case :persistent_term.get(key, :none) do
      :none ->
        id = classify(set, deck)
        :persistent_term.put(key, id)
        id

      id ->
        id
    end
  end

  defp classify(set, deck) do
    mixture = set |> architecture() |> ArchetypeModel.pool_mixture(deck)
    {weight, id} = mixture |> Enum.with_index() |> Enum.max()
    if weight >= @min_weight, do: id
  end

  defp architecture(set) do
    case :persistent_term.get({__MODULE__, :archetypes, set}, nil) do
      nil ->
        model = ArchetypeModel.load(set)
        :persistent_term.put({__MODULE__, :archetypes, set}, model)
        model

      model ->
        model
    end
  end

  @doc """
  The agent options for `deck`'s archetype: its parameters, and `consider_model:` its value
  network if it has one. `[]` for a deck no archetype claims.
  """
  def options(model, deck) do
    model = load(model)

    with id when id != nil <- archetype(model, deck),
         %{} = entry <- Map.get(model.archetypes, id) do
      Map.get(entry, :params, []) ++ value_option(entry)
    else
      _ -> []
    end
  end

  # `deck_nets:` (`Doppelgang.DeckNets`): the deck's archetype's options replace the shared ones.
  defp deck_nets(opts) do
    with nets when nets != nil <- Keyword.get(opts, :deck_nets),
         deck when deck != nil <- Keyword.get(opts, :deck) do
      Keyword.merge(opts, Doppelgang.DeckNets.play_options(nets, deck))
    else
      _ -> opts
    end
  end

  defp value_option(%{value: %{} = value}), do: [consider_model: value]
  defp value_option(_), do: []

  @doc """
  `opts` (an agent's options, with `deck:`) with the play model's options for the deck
  underneath: `play_model:` a set name, a path or a loaded model. Without `play_model:` or
  a `deck:`, `opts` unchanged.
  """
  def apply_to(opts) do
    opts = deck_nets(opts)

    with model when model != nil <- Keyword.get(opts, :play_model),
         deck when deck != nil <- Keyword.get(opts, :deck) do
      Keyword.merge(options(model, deck), opts)
    else
      _ -> opts
    end
  end
end
