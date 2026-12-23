defmodule Doppelgang.Game do
  @moduledoc """
  Plays a whole game between agents: asks whichever agent the engine is
  waiting on, applies its choice, repeats until there's a result.

  Each agent's `init/2` options get `deck:` (its own decklist) and, unless
  `open_decklists: false`, `opponent_deck:`.

      Doppelgang.Game.play(
        [List.duplicate("Forest", 60), List.duplicate("Forest", 60)],
        [{Doppelgang.Agents.Random, seed: 1}, {Doppelgang.Agents.Random, seed: 2}],
        seed: 42
      )
  """

  @most_turns 300

  @spec play([[String.t()]], [{module, keyword}], keyword) :: %{
          result: map,
          state: Doppelgang.State.t(),
          decisions: non_neg_integer
        }
  def play(decks, agents, opts \\ []) do
    state = Doppelgang.new(decks, opts)

    open? = Keyword.get(opts, :open_decklists, true)

    seats =
      agents
      |> Enum.with_index()
      |> Map.new(fn {{module, agent_opts}, p} ->
        decks_known =
          [deck: Enum.at(decks, p)] ++
            if(open?, do: [opponent_deck: Enum.at(decks, 1 - p)], else: [])

        {p, {module, module.init(p, Keyword.merge(decks_known, agent_opts))}}
      end)

    run(state, seats, opts)
  end

  @doc """
  Plays on from `state` with already initialised agents, `%{player =>
  {module, agent_state}}`, until the game ends or `until:` (a function of
  the state) says to stop. The result is `nil` if it stopped early.
  """
  def run(state, seats, opts \\ []) do
    loop(state, seats, 0, Keyword.get(opts, :max_decisions, 20_000), Keyword.get(opts, :until))
  end

  defp loop(state, seats, n, max, until) do
    if rem(n, 25) == 0, do: Doppelgang.GameGuard.check_self()

    case Doppelgang.decision(state) do
      nil ->
        %{result: Doppelgang.result(state), state: state, decisions: n}

      # Neither can win any more ("you can't lose the game and your opponents can't win the
      # game" on both sides, with empty libraries): the players agree on a draw, as they
      # may in a tournament.
      _ when state.turn > @most_turns ->
        %{result: %{winner: nil, losers: %{}, turn: state.turn}, state: state, decisions: n}

      _ when n >= max ->
        raise "no result after #{max} decisions"

      decision ->
        if until && until.(state) do
          %{result: nil, state: state, decisions: n}
        else
          step(state, seats, n, max, until, decision)
        end
    end
  end

  defp step(state, seats, n, max, until, decision) do
    {module, agent} = Map.fetch!(seats, decision.player)
    {action, agent} = module.choose(Doppelgang.view(state, decision.player), decision, agent)

    case Doppelgang.act(state, action) do
      {:ok, state} ->
        loop(state, Map.put(seats, decision.player, {module, agent}), n + 1, max, until)

      {:error, reason} ->
        raise ArgumentError, "#{inspect(module)} chose #{inspect(action)}: #{inspect(reason)}"
    end
  end
end
