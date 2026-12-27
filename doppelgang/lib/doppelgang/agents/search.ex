defmodule Doppelgang.Agents.Search do
  @moduledoc """
  Looks ahead before choosing (flat Monte Carlo search over guessed hidden
  information). For a decision worth searching, it:

    1. guesses the hidden cards `samples:` times by card counting
       (`Doppelgang.Determinize`), giving full game states. How many lands
       the opponent's guessed hand holds follows what the public log says,
       assuming they play a land whenever they can (`land_tracking:`,
       default true; see `Doppelgang.Knowledge.lands_in_hand/3`);
    2. for each option, plays it in every guessed state, then plays on with
       the rule-based agent for both players, to the end of the game or for
       `horizon:` more turns;
    3. picks the option that scored best: 1 for a win, 0 for a loss, and at
       the horizon 0.5 plus the life difference over 40.

  Every option is tried on the same guesses, so differences between options
  aren't down to luck of the deal. Options that differ only in which of two
  identical cards is used count as one, and tapping lands at priority isn't
  considered (nothing yet uses floating mana). Ties go to the rule-based
  agent's choice.

  It searches `kinds:` of decision (default priority and targets) and
  leaves the rest, and every decision when it lacks the opponent's
  decklist, to the rule-based agent.

  Options: `samples:` (default 16), `horizon:` (turns; default nil, to the
  end), `kinds:`, `seed:`, plus any `Doppelgang.Agents.Rules` options.
  """

  @behaviour Doppelgang.Agent

  alias Doppelgang.{Decision, Determinize, Game, Knowledge, State}
  alias Doppelgang.Agents.Rules

  @impl true
  def init(player, opts) do
    opts = Doppelgang.Companion.agent_options(opts)
    seed = Keyword.get_lazy(opts, :seed, fn -> :erlang.unique_integer([:positive]) end)

    %{
      deck: Keyword.get(opts, :deck),
      opponent_deck: Keyword.get(opts, :opponent_deck),
      samples: Keyword.get(opts, :samples, 16),
      horizon: Keyword.get(opts, :horizon),
      kinds: Keyword.get(opts, :kinds, [:priority, :target]),
      land_tracking: Keyword.get(opts, :land_tracking, true),
      rules: Rules.init(player, opts),
      rng: :rand.seed_s(:exsss, {seed, player + 1, 11})
    }
  end

  @impl true
  # 723.1: for a player it controls (`Doppelgang.Agents.Controlling`).
  def choose(view, %Decision{by: by} = decision, agent) when by != nil,
    do: {Doppelgang.Agents.Controlling.choose(view, decision), agent}

  def choose(view, %Decision{} = decision, agent) do
    {rules_choice, rules} = Rules.choose(view, decision, agent.rules)
    agent = %{agent | rules: rules}

    searchable? = agent.deck && agent.opponent_deck && decision.kind in agent.kinds

    case if(searchable?, do: candidates(view, decision), else: []) do
      [only] -> {only, agent}
      [] -> {rules_choice, agent}
      options -> search(view, rules_choice, options, agent)
    end
  end

  defp search(view, rules_choice, options, agent) do
    me = view.player
    decks = %{me => agent.deck, opponent(view) => agent.opponent_deck}

    lands_in_hand =
      if agent.land_tracking,
        do: %{
          opponent(view) => Knowledge.lands_in_hand(view, opponent(view), agent.opponent_deck)
        },
        else: %{}

    {states, rng} =
      Enum.map_reduce(1..agent.samples, agent.rng, fn _, rng ->
        Determinize.sample(view, decks, rng, lands_in_hand: lands_in_hand)
      end)

    # The rule-based choice first, so it wins ties.
    options = Enum.sort_by(options, &(&1 != rules_choice))

    best =
      Enum.max_by(options, fn option ->
        Enum.sum(for s <- states, do: playout(s, option, me, decks, view.turn, agent.horizon))
      end)

    {best, %{agent | rng: rng}}
  end

  defp playout(state, option, me, decks, turn, horizon) do
    {:ok, state} = Doppelgang.act(state, option)

    seats =
      Map.new(state.order, fn p ->
        other = Enum.find(state.order, &(&1 != p))
        {p, {Rules, Rules.init(p, deck: decks[p], opponent_deck: decks[other])}}
      end)

    until = if horizon, do: &(&1.turn >= turn + horizon)
    %{result: result, state: final} = Game.run(state, seats, until: until)
    score(result, final, me)
  end

  defp score(%{winner: winner}, _state, me),
    do: if(winner == me, do: 1.0, else: if(winner == nil, do: 0.5, else: 0.0))

  defp score(nil, state, me) do
    them = Enum.find(state.order, &(&1 != me))
    diff = State.player(state, me).life - State.player(state, them).life
    0.5 + max(min(diff / 40, 0.5), -0.5)
  end

  # Options worth comparing: one per distinct card for casts and land plays,
  # and no tapping at priority.
  defp candidates(view, %Decision{kind: :priority, options: options}) do
    options
    |> Enum.reject(&match?({:activate, _, _}, &1))
    |> Enum.uniq_by(fn
      {kind, id} when kind in [:cast, :play_land] ->
        {kind, Enum.find(view.hand, &(&1.id == id)).card.name}

      option ->
        option
    end)
  end

  defp candidates(_view, %Decision{options: options}), do: options

  defp opponent(view), do: Enum.find(view.order, &(&1 != view.player))
end
