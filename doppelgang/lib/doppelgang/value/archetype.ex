defmodule Doppelgang.Value.Archetype do
  @moduledoc """
  The archetype mixture of a player's deck as extra inputs of the value network: one network
  shared by every archetype, conditioned on what kind of deck the player has
  (`Doppelgang.ArchetypeModel.pool_mixture/2`, a list of `k` weights summing to 1).

  A model with `archetype: set` (`Doppelgang.Value.inputs/3`) takes `features/2` followed by
  this mixture of `me`'s deck, read from every card `me` owns in the state (library, hand,
  graveyard, exile, battlefield, stack), so it needs no decklist passed in. The mixtures come
  from a model of the set's archetypes (today the 17lands-derived one, shared by environments without their own); the weights are just
  a few inputs, so a clustering found in self-play could replace it.
  """

  alias Doppelgang.{ArchetypeModel, Object, State}

  @doc "The mixture (list of `k` numbers) of `me`'s whole deck in `state`, for `set`'s archetypes."
  def mixture(set, %State{} = state, me) do
    names = deck_names(state, me)
    key = {__MODULE__, set, :erlang.phash2(Enum.sort(names))}

    case :persistent_term.get(key, nil) do
      nil ->
        mix = ArchetypeModel.pool_mixture(model(set), names)
        :persistent_term.put(key, mix)
        mix

      mix ->
        mix
    end
  end

  @doc "How many archetypes `set` has: the number of columns `mixture/3` adds."
  def size(set), do: model(set).k

  defp deck_names(state, me) do
    player = state.players[me]

    zones =
      player.library ++
        player.hand ++
        player.graveyard ++
        player.exile ++
        Enum.filter(state.battlefield ++ state.stack, &(&1.owner == me))

    zones
    |> Enum.reject(&(&1.ability != nil or &1.copy))
    |> Enum.flat_map(&Object.card_names/1)
  end

  # An environment with no archetype model of its own reads its cards through the first
  # saved model (cards are read by their mechanics, so any set's model places any card).
  defp model(set) do
    key = {__MODULE__, :model, set}

    case :persistent_term.get(key, nil) do
      nil ->
        m = ArchetypeModel.load(if File.exists?(ArchetypeModel.path(set)), do: set, else: "fdn")
        :persistent_term.put(key, m)
        m

      m ->
        m
    end
  end
end
