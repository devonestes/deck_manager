defmodule Doppelgang.Agents.Random do
  @moduledoc """
  Picks uniformly among the legal options. `seed:` makes it repeatable.

  732.4: a loop of optional actions (activating Crypt Rats for X = 0, which
  is free and does nothing) goes on only as many times as its player
  chooses. A random player would choose it again and again, so the game
  might never end: once it has activated the same ability 20 times in a
  turn, it chooses among the other options, if there are any.
  """

  @behaviour Doppelgang.Agent

  @repeats 20

  @impl true
  def init(player, opts) do
    seed = Keyword.get_lazy(opts, :seed, fn -> :erlang.unique_integer([:positive]) end)
    %{rng: :rand.seed_s(:exsss, {seed, player + 1, 7}), turn: nil, activated: %{}}
  end

  @impl true
  def choose(view, %Doppelgang.Decision{options: options}, state) do
    activated = if state.turn == view.turn, do: state.activated, else: %{}

    candidates =
      case Enum.reject(options, &(Map.get(activated, &1, 0) >= @repeats)) do
        [] -> options
        fresh -> fresh
      end

    {i, rng} = :rand.uniform_s(length(candidates), state.rng)
    choice = Enum.at(candidates, i - 1)

    activated =
      if activation?(choice), do: Map.update(activated, choice, 1, &(&1 + 1)), else: activated

    {choice, %{state | rng: rng, turn: view.turn, activated: activated}}
  end

  defp activation?(choice) when is_tuple(choice),
    do: elem(choice, 0) in [:activate, :activate_in_hand, :activate_in_graveyard]

  defp activation?(_choice), do: false
end
