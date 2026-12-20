defmodule Doppelgang.EntityCase do
  @moduledoc false
  alias Doppelgang.Agents.Rules

  def decks do
    key = {__MODULE__, :decks}

    case :persistent_term.get(key, nil) do
      nil ->
        d = Doppelgang.Trophy.decks("fdn").trophy.train |> Enum.map(& &1.cards)
        :persistent_term.put(key, d)
        d

      d ->
        d
    end
  end

  def champion do
    key = {__MODULE__, :champion}

    case :persistent_term.get(key, nil) do
      nil ->
        c = Doppelgang.Champion.opts(:fdn)
        :persistent_term.put(key, c)
        c

      c ->
        c
    end
  end

  @doc "Plays with the rules agent for `n` decisions; returns snapshots `%{state, view, decision, hint}` of decisions with several options."
  def snapshots(seed, n, a \\ 0, b \\ 1) do
    ds = decks()
    deck_a = Enum.at(ds, rem(seed * 3 + a, length(ds)))
    deck_b = Enum.at(ds, rem(seed * 5 + b + 1, length(ds)))
    state = Doppelgang.new([deck_a, deck_b], seed: seed)

    agents =
      Map.new([0, 1], fn p ->
        {p,
         Rules.init(
           p,
           Keyword.merge(champion(), deck: Enum.at([deck_a, deck_b], p), perturb_seed: seed + p)
         )}
      end)

    walk(state, agents, n, [])
  end

  defp walk(state, _agents, 0, acc), do: Enum.reverse(acc)

  defp walk(state, agents, n, acc) do
    case Doppelgang.decision(state) do
      nil ->
        Enum.reverse(acc)

      d ->
        view = Doppelgang.view(state, d.player)
        {action, ag} = Rules.choose(view, d, agents[d.player])

        acc =
          if length(d.options) > 1,
            do: [%{state: state, view: view, decision: d, hint: action} | acc],
            else: acc

        {:ok, s2} = Doppelgang.act(state, action)
        walk(s2, Map.put(agents, d.player, ag), n - 1, acc)
    end
  end
end
