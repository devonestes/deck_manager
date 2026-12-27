defmodule Doppelgang.Entity.Agent do
  @moduledoc """
  A `Doppelgang.Agent` that plays with the entity network (`Doppelgang.Entity.Net`): every
  decision with more than one legal option is encoded (`Doppelgang.Entity.Encode`), the
  belief about the opponent's hand is added (`Doppelgang.Entity.Belief`), and the network's
  policy over the legal options decides, the best one, or after exploring: each option's
  probability is perturbed by up to `perturb:` (default 0.0), so only close calls change.

  Options: `entity:` the `Doppelgang.Entity.Net`; the rest are the rules agent's
  (`Doppelgang.Agents.Rules`), which runs alongside to give each option the hint "the rules
  would choose this" (off with `entity_hint: false`, which skips its cost).
  Anything that goes wrong in the network (a position too large for it, a failed call)
  falls back to the rules' choice, so the agent never crashes a game.
  """

  @behaviour Doppelgang.Agent

  alias Doppelgang.Agents.Rules
  alias Doppelgang.Entity.{Belief, Encode, Memory, Net, Server}

  @impl true
  def init(player, opts) do
    net = Keyword.fetch!(opts, :entity)

    rules_opts =
      opts |> Keyword.drop([:entity, :entity_hint, :entity_teacher]) |> Keyword.put(:perturb, 0.0)

    %{
      player: player,
      net: net,
      rules: Rules.init(player, rules_opts),
      mem: Memory.new(),
      perturb: Keyword.get(opts, :perturb, 0.0),
      seed: Keyword.get(opts, :perturb_seed, 0),
      hint: Keyword.get(opts, :entity_hint, true),
      fallbacks: 0
    }
  end

  @impl true
  def choose(view, decision, state) do
    {action, state, _info} = decide(view, decision, state)
    {action, state}
  end

  @doc """
  As `choose/3`, with what the network saw and said: `{action, state, info}`, `info` nil when
  there was nothing to choose or the rules decided; else `%{position:, belief:, probs:, value:,
  index:, rules:}` where `position` is the public encoding with the belief's inputs and the
  rules' hint, without the hidden rows.
  """
  # 723.1: for a player it controls.
  def decide(view, %{by: by} = decision, state) when by != nil,
    do: {Doppelgang.Agents.Controlling.choose(view, decision), state, nil}

  def decide(view, decision, state) do
    state = %{state | mem: Memory.update(state.mem, view)}

    case decision.options do
      [only] ->
        {only, state, nil}

      options ->
        {rules_choice, rules} =
          if state.hint,
            do: Rules.choose(view, decision, state.rules),
            else: {nil, state.rules}

        state = %{state | rules: rules}

        try do
          {index, info} = network(view, decision, options, rules_choice, state)
          {Enum.at(options, index), state, info}
        rescue
          _ -> fallback(view, decision, state, rules_choice)
        catch
          _, _ -> fallback(view, decision, state, rules_choice)
        end
    end
  end

  defp fallback(view, decision, state, rules_choice) do
    state = %{state | fallbacks: state.fallbacks + 1}

    case rules_choice do
      nil ->
        {action, rules} = Rules.choose(view, decision, state.rules)
        {action, %{state | rules: rules}, nil}

      action ->
        {action, state, nil}
    end
  end

  defp network(view, decision, options, rules_choice, state) do
    net = state.net
    pos = Encode.position(view, decision, rules_choice)
    unless Net.fits?(pos), do: raise("position too large")
    opp = Enum.find(view.order, &(&1 != view.player))

    {pos, belief, shown} =
      if net.belief do
        prior = Belief.prior(net.pool || Belief.pool([]), Belief.seen(view, opp))
        pos = Map.merge(pos, %{hist: Memory.vector(state.mem, view), prior: prior})
        [belief] = Server.call(net, :belief, [pos])
        {pos, belief, Encode.add_hidden(pos, belief)}
      else
        {pos, nil, pos}
      end

    [{value, probs}] = Server.call(net, :policy, [shown])
    index = pick(probs, state, view)

    {index,
     %{
       position: pos,
       belief: belief,
       probs: probs,
       value: value,
       index: index,
       rules: rules_choice,
       hidden: shown.n - pos.n,
       options: length(options)
     }}
  end

  defp pick(probs, %{perturb: eps} = state, view) when eps > 0 do
    rng = :rand.seed_s(:exsss, {state.seed, view.turn, view.next_id})

    {scaled, _} =
      Enum.map_reduce(probs, rng, fn p, rng ->
        {u, rng} = :rand.uniform_s(rng)
        {p * (1 + eps * (2 * u - 1)), rng}
      end)

    argmax(scaled)
  end

  defp pick(probs, _, _), do: argmax(probs)

  defp argmax(list), do: list |> Enum.with_index() |> Enum.max_by(&elem(&1, 0)) |> elem(1)
end
