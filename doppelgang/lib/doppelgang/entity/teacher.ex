defmodule Doppelgang.Entity.Teacher do
  @moduledoc """
  The deeper search that labels positions for expert iteration. For a decision it takes the
  policy's top options (and the rules' choice), imagines each in several worlds, plays the rest
  of the turn out with the fast rules agent, and judges where that leaves the player with the
  network's value head. The opponent's hidden hand in each world is dealt from the belief
  (`Doppelgang.Entity.Belief.sample_hand/5`), never uniformly and never the real hand, so a
  play that loses to likely removal or a trick scores worse and the label teaches playing
  around it. The label is a distribution over the options (a softmax of the values at
  `temperature:`), for the policy to learn.
  """

  alias Doppelgang.Agents.Rules
  alias Doppelgang.{Determinize, Knowledge}
  alias Doppelgang.Entity.{Belief, Encode, Memory, Server}

  @top 3
  @worlds 3
  @horizon 60

  @doc "Whether this decision is one the teacher labels (a share `cfg.teach` of them, fixed by the position)."
  def teach?(view, cfg) do
    rate = Map.get(cfg, :teach, 0.0)

    rate > 0 and
      :erlang.phash2({view.turn, view.next_id, view.player, :teach}, 10_000) < rate * 10_000
  end

  @doc """
  The label for a decision as `view` shows it: a list of probabilities over `decision.options`,
  or nil if no option could be judged. `info` is `Doppelgang.Entity.Agent.decide/3`'s, `seat` the
  acting seat (its decks and memory), `cfg` the game's.
  """
  def label(view, decision, info, seat, cfg) do
    options = decision.options
    probs = info.probs

    ranked =
      probs |> Enum.with_index() |> Enum.sort_by(&elem(&1, 0), :desc) |> Enum.map(&elem(&1, 1))

    rules_i = info.rules && Enum.find_index(options, &(&1 == info.rules))
    top = Enum.uniq(Enum.take(ranked, @top) ++ List.wrap(rules_i))
    me = view.player
    opp = Enum.find(view.order, &(&1 != me))
    decks = %{me => seat.own, opp => seat.other}
    worlds = Map.get(cfg, :teach_worlds, @worlds)
    rng0 = :rand.seed_s(:exsss, {view.turn, view.next_id, me * 100 + 91})
    seen = Belief.seen(view, opp)

    {guesses, _} =
      Enum.map_reduce(1..worlds, rng0, fn _, rng ->
        deal(view, decks, opp, seen, info.belief, rng)
      end)

    guesses = Enum.reject(guesses, &is_nil/1)
    net = cfg.net

    scored =
      for i <- top do
        values =
          for state <- guesses,
              v = imagine(state, Enum.at(options, i), me, decks, net, view, cfg),
              do: v

        {i, if(values == [], do: nil, else: Enum.sum(values) / length(values))}
      end

    valid = for {i, v} <- scored, v != nil, do: {i, v}

    case valid do
      [] ->
        nil

      _ ->
        tau = Map.get(cfg, :temperature, 0.05)
        best = valid |> Enum.map(&elem(&1, 1)) |> Enum.max()
        weights = Map.new(valid, fn {i, v} -> {i, :math.exp((v - best) / tau)} end)
        total = weights |> Map.values() |> Enum.sum()
        for j <- 0..(length(options) - 1), do: Map.get(weights, j, 0.0) / total
    end
  end

  # A world: the opponent's hand dealt from the belief out of the cards of their deck not yet seen.
  defp deal(view, decks, opp, seen, belief, rng) do
    size = view.players[opp].hand
    candidates = Knowledge.cards(view, opp, decks[opp]) -- seen

    try do
      {hand, rng} =
        if belief, do: Belief.sample_hand(belief, candidates, size, rng), else: {nil, rng}

      opts = if hand, do: [hands: %{opp => hand}], else: []
      Determinize.sample(view, decks, rng, opts)
    rescue
      _ ->
        try do
          Determinize.sample(view, decks, rng)
        rescue
          _ -> {nil, rng}
        end
    end
  end

  # The player's chance of winning after the option, the rest of the turn played by the rules,
  # by the value head; nil if the option cannot be imagined.
  defp imagine(state, option, me, decks, net, view, _cfg) do
    {:ok, s} = Doppelgang.act(state, option)
    start = s.turn

    agents =
      Map.new([0, 1], fn p ->
        {p,
         Rules.init(p,
           deck: decks[p],
           opponent_deck: decks[1 - p],
           consider: false,
           perturb: 0.0,
           spells: true
         )}
      end)

    s = run(s, agents, start, 0)
    judge(s, me, net, view)
  rescue
    _ -> nil
  end

  defp run(s, agents, start, n) do
    case Doppelgang.decision(s) do
      nil ->
        s

      d ->
        if s.turn != start or n > @horizon do
          s
        else
          view = Doppelgang.view(s, d.player)
          {a, st} = Rules.choose(view, d, agents[d.player])
          {:ok, s2} = Doppelgang.act(s, a)
          run(s2, Map.put(agents, d.player, st), start, n + 1)
        end
    end
  end

  defp judge(s, me, net, _view) do
    case Doppelgang.result(s) do
      %{winner: ^me} ->
        1.0

      %{winner: nil} when s.result != nil ->
        0.5

      %{winner: _} when s.result != nil ->
        0.0

      _ ->
        case Doppelgang.decision(s) do
          nil ->
            nil

          d ->
            v = Doppelgang.view(s, d.player)
            pos = Encode.position(v, d, nil)
            opp = Enum.find(v.order, &(&1 != d.player))

            shown =
              if net.belief do
                prior = Belief.prior(net.pool || Belief.pool([]), Belief.seen(v, opp))
                pos = Map.merge(pos, %{hist: Memory.vector(Memory.new(), v), prior: prior})
                [b] = Server.call(net, :belief, [pos])
                Encode.add_hidden(pos, b)
              else
                pos
              end

            [{value, _}] = Server.call(net, :policy, [shown])
            if d.player == me, do: value, else: 1.0 - value
        end
    end
  end
end
