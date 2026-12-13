defmodule DeckManager.Play.Player do
  @moduledoc """
  One seat in a game. Holds the seat's policies (one per decision kind) and
  its memory of the game, built only from its own views: it never sees the
  opponent's hand or library, so neither can its policies.

  Memory so far is every opposing card the player has seen (battlefield,
  graveyard, exile, stack); this is where reading the opponent will live.
  """

  use GenServer

  alias DeckManager.Play.Policy

  @doc """
  Options: `:name` (seat name), `:policies` (`%{kind => module | {module, opts}}`,
  default all Forge), `:seed`, `:deck` (the seat's own `%{card => count}`,
  given to every policy's `init/1`).
  """
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @doc "The decision kinds this player answers itself (handed off by the bridge)."
  def handoff(player), do: GenServer.call(player, :handoff)

  @doc "The player's answer to a decision: a choice, or `:forge`. Also returns the policy's name for the log."
  def decide(player, decision, view),
    do: GenServer.call(player, {:decide, decision, view}, 120_000)

  def memory(player), do: GenServer.call(player, :memory)

  @impl true
  def init(opts) do
    seed = Keyword.get(opts, :seed, 1)
    # Policies know their own decklist, as a player does; never the opponent's.
    base = [seed: seed, deck: Keyword.get(opts, :deck, %{})]

    policies =
      opts
      |> Keyword.get(:policies, %{})
      |> Map.new(fn
        {kind, {mod, popts}} ->
          {to_string(kind), {mod, mod.init(Keyword.merge(base, popts))}}

        {kind, mod} ->
          {to_string(kind), {mod, mod.init(base)}}
      end)

    {:ok, %{name: opts[:name], policies: policies, seen: MapSet.new()}}
  end

  @impl true
  def handle_call(:handoff, _from, state) do
    kinds = for {kind, {mod, _}} <- state.policies, not Policy.forge?(mod), do: kind
    {:reply, Enum.sort(kinds), state}
  end

  def handle_call({:decide, %{"kind" => kind} = d, view}, _from, state) do
    state = remember(state, view)

    case state.policies[kind] do
      nil ->
        {:reply, {:forge, Policy.Forge}, state}

      {mod, pstate} ->
        {choice, pstate} = mod.decide(d, view, pstate)
        {:reply, {choice, mod}, put_in(state.policies[kind], {mod, pstate})}
    end
  end

  def handle_call(:memory, _from, state), do: {:reply, %{seen: MapSet.to_list(state.seen)}, state}

  defp remember(state, %{"opponent" => opp} = view) do
    stack = for s <- view["stack"] || [], s["controller"] != state.name, do: s["card"]

    seen =
      for zone <- ["battlefield", "graveyard", "exile"],
          c <- opp[zone] || [],
          reduce: state.seen do
        acc -> MapSet.put(acc, c["name"])
      end

    %{state | seen: Enum.reduce(stack, seen, &MapSet.put(&2, &1))}
  end

  defp remember(state, _view), do: state
end
