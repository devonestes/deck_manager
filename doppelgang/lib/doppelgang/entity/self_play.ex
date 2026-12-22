defmodule Doppelgang.Entity.SelfPlay do
  @moduledoc """
  Games that make training examples for the entity network. An example is one decision with
  more than one legal option: the public position as `Doppelgang.Entity.Encode` makes it (with
  the belief's inputs), who decided, the label for the policy (`pi`, a distribution over the
  options, or nil), the game's outcome for the decider (`v`) and the label for the belief
  (`target`, the opponent's real hand, read from the full state after the fact and never an
  input).

  Two kinds of game: `:rules` games, where the champion's rules agent plays and its choice is
  the policy label (behaviour cloning), and `:net` games, where the network plays itself (or
  the champion, `rival:`), and a share of decisions (`teach:`) is labelled by the deeper
  look-ahead of `Doppelgang.Entity.Teacher` (expert iteration).
  """

  alias Doppelgang.{State, Value}
  alias Doppelgang.Agents.Rules
  alias Doppelgang.Entity.{Agent, Belief, Encode, Memory, Teacher}

  @max_decisions 20_000

  @doc """
  Plays one game of `deck_a` (seat 0) against `deck_b` and returns its examples. `cfg`:
  `mode:` (`:rules` or `:net`), `champion:` (the rules agent's options), `net:`, `pool:`,
  `perturb:` (exploration, default 0.15), `keep:` (share of decisions kept, default 1.0),
  `teach:` (share labelled by the teacher in `:net` games, default 0), `vmodel:` (a value
  model whose chance of winning is recorded at settled positions as `vbase`, to compare with), `rival:`
  (rules options for seat 1 in `:net` games, default the network itself).
  """
  def game(deck_a, deck_b, seed, cfg) do
    state = Doppelgang.new([deck_a, deck_b], seed: seed)
    decks = Enum.map([deck_a, deck_b], &Doppelgang.Companion.starting/1)
    rng = :rand.seed_s(:exsss, {seed, 3, 5})

    seats =
      Map.new([0, 1], fn p ->
        own = Enum.at(decks, p)
        other = Enum.at(decks, 1 - p)
        base = [deck: own, opponent_deck: other, perturb_seed: seed * 2 + p]
        {p, seat(cfg, p, base, own, other)}
      end)

    {final, rows} = walk(state, seats, cfg, rng, [], 0)

    case Doppelgang.result(final).winner do
      nil ->
        []

      winner ->
        for r <- rows, do: Map.put(r, :v, if(r.player == winner, do: 1.0, else: 0.0))
    end
  end

  defp seat(%{mode: :rules} = cfg, p, base, own, other) do
    perturb = Map.get(cfg, :perturb, 0.15)

    %{
      kind: :rules,
      state: Rules.init(p, Keyword.put(Keyword.merge(cfg.champion, base), :perturb, perturb)),
      mem: Memory.new(),
      own: own,
      other: other
    }
  end

  defp seat(%{mode: :net} = cfg, p, base, own, other) do
    rival = Map.get(cfg, :rival)

    if p == 1 and rival != nil do
      %{
        kind: :rules,
        state: Rules.init(p, Keyword.merge(rival, base) |> Keyword.put(:perturb, 0.0)),
        mem: Memory.new(),
        own: own,
        other: other,
        rival: true
      }
    else
      opts =
        Keyword.merge(cfg.champion, base) ++
          [entity: cfg.net, perturb: Map.get(cfg, :perturb, 0.15)]

      %{kind: :net, state: Agent.init(p, opts), own: own, other: other}
    end
  end

  defp walk(state, seats, cfg, rng, rows, n) do
    case Doppelgang.decision(state) do
      nil ->
        {state, rows}

      _ when n > @max_decisions ->
        {state, []}

      decision ->
        p = decision.player
        view = Doppelgang.view(state, p)
        seat = seats[p]
        {roll, rng} = :rand.uniform_s(rng)
        keep? = roll < Map.get(cfg, :keep, 1.0)
        {action, seat, row} = decide(seat, view, decision, state, cfg, keep?, rng)
        {:ok, state2} = Doppelgang.act(state, action)
        rows = if row, do: [row | rows], else: rows
        walk(state2, Map.put(seats, p, seat), cfg, rng, rows, n + 1)
    end
  end

  # Rules play: the rules' choice is the label.
  defp decide(%{kind: :rules} = seat, view, decision, state, cfg, keep?, _rng) do
    mem = Memory.update(seat.mem, view)
    {action, rules} = Rules.choose(view, decision, seat.state)
    seat = %{seat | state: rules, mem: mem}

    row =
      if keep? and length(decision.options) > 1 and not Map.get(seat, :rival, false) do
        pos = Encode.position(view, decision, action)
        i = Enum.find_index(decision.options, &(&1 == action))
        pi = for j <- 0..(length(decision.options) - 1), do: if(j == i, do: 1.0, else: 0.0)
        record(pos, view, decision, state, seat, cfg, pi)
      end

    {action, seat, row}
  end

  defp decide(%{kind: :net} = seat, view, decision, state, cfg, keep?, _rng) do
    {action, agent, info} = Agent.decide(view, decision, seat.state)
    seat = %{seat | state: agent}

    row =
      if keep? and info != nil do
        pi =
          if Teacher.teach?(view, cfg), do: teach(view, decision, info, seat, cfg)

        record(info.position, view, decision, state, %{mem: agent.mem}, cfg, pi)
      end

    {action, seat, row}
  end

  # A look-ahead that fails labels nothing; the game goes on.
  defp teach(view, decision, info, seat, cfg) do
    Teacher.label(view, decision, info, seat, cfg)
  rescue
    _ -> nil
  end

  # An example from the position: the belief's inputs and label, and the value network's
  # inputs at settled positions when asked for.
  defp record(pos, view, decision, state, seat, cfg, pi) do
    me = view.player
    opp = Enum.find(view.order, &(&1 != me))
    pool = Map.get(cfg, :pool) || Belief.pool([])

    pos =
      Map.merge(pos, %{
        hist: Memory.vector(seat.mem, view),
        prior: Belief.prior(pool, Belief.seen(view, opp))
      })

    {target, weight} = Belief.target(State.player(state, opp).hand)

    settled? = state.stack == [] and state.pending == nil and state.priority != nil

    vbase =
      if Map.get(cfg, :vmodel) != nil and settled? and decision.kind == :priority,
        do: Value.chance(cfg.vmodel, state, me)

    Map.merge(pos, %{
      player: me,
      turn: view.turn,
      pi: pi,
      target: target,
      weight: weight,
      vbase: vbase
    })
  end
end
