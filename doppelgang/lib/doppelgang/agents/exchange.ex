defmodule Doppelgang.Agents.Exchange do
  @moduledoc """
  Decides the way a player thinks about an exchange: "if I do this, what
  could they do back with the mana they have open, and where does that
  leave me?" Where it leaves them is judged by the value function
  (`Doppelgang.Value`), a sense of how likely they are to win from there.
  It doesn't play games out to their end.

  It doesn't guess the opponent's whole hand either. What matters is what
  they could do now: how many Counterspells their open blue can pay for,
  and how many Bolts their open red can. Card counting and land tracking
  give the chance of each combination (`worlds/3`), and combinations that
  differ only in cards they couldn't cast now count as one. If they've just
  passed in this very position, combinations they wouldn't have passed
  with ("they'd have killed me already") are all but ruled out. The six
  likeliest are kept (`max_worlds:`).

  For each combination it plays the rest of the current step out in the
  engine, taking the best option for itself at its own choices and the
  worst for it at the opponent's; paying and targeting are left to the
  rule-based agent. Every line ends at the same moment, when the step
  ends, so casting now and passing are judged at the same point in the
  game. Its choice is the option with the best chance of winning, averaged
  over the combinations by how likely each is.

  Within a combination its later choices are made knowing the opponent's
  hand; only the first is made blind. Exchanges are short, so this rarely
  matters.

  Only priority decisions are searched, and land plays are left to the
  rule-based agent too: the value function never saw a player hold a land
  back, so it can't judge that. Options: `max_spells:` (spells cast in a
  step before both sides must pass, default 4), `max_worlds:` (default 6),
  `model:` (a value model; default the saved one, or the one saved at
  `model_path:`), plus any
  `Doppelgang.Agents.Rules` options.

  `playouts: n` (default 0) measures where each line ends instead of
  judging it: the game is played out `n` times from there by rule-based
  agents. That isn't how a player decides, and it's hundreds of times
  slower, but it's the ground truth to check the value function against
  and to learn its weights from.
  """

  @behaviour Doppelgang.Agent

  alias Doppelgang.{Card, Decision, Determinize, Game, Knowledge, State, Value}
  alias Doppelgang.Agents.Rules

  @impl true
  def init(player, opts) do
    seed = Keyword.get_lazy(opts, :seed, fn -> :erlang.unique_integer([:positive]) end)

    %{
      player: player,
      deck: Keyword.get(opts, :deck),
      opponent_deck: Keyword.get(opts, :opponent_deck),
      model:
        Keyword.get_lazy(opts, :model, fn ->
          Value.load(opts[:model_path] && to_string(opts[:model_path]))
        end),
      max_spells: Keyword.get(opts, :max_spells, 4),
      max_worlds: Keyword.get(opts, :max_worlds, 6),
      playouts: Keyword.get(opts, :playouts, 0),
      rules_opts: opts,
      rules: Rules.init(player, opts),
      rng: :rand.seed_s(:exsss, {seed, player + 1, 13})
    }
  end

  @impl true
  def choose(view, %Decision{} = decision, agent) do
    {rules_choice, rules} = Rules.choose(view, decision, agent.rules)
    agent = %{agent | rules: rules}
    # Land plays are left to the rule-based agent: with these decks it's always right to
    # make one, and the value function never saw a player hold a land back, so it can't judge it.
    searchable? =
      agent.deck && agent.opponent_deck && decision.kind == :priority and
        not match?({:play_land, _}, rules_choice)

    case if(searchable?, do: candidates(view.hand, decision.options), else: []) do
      options when length(options) >= 2 -> search(view, rules_choice, options, agent)
      [only] -> {only, agent}
      _ -> {rules_choice, agent}
    end
  end

  defp search(view, rules_choice, options, agent) do
    {scored, rng} = score(view, options, agent)

    # The rule-based choice first, so it wins ties.
    {best, _} =
      scored
      |> Enum.sort_by(fn {option, _} -> option != rules_choice end)
      |> Enum.max_by(fn {_, %{value: value}} -> value end)

    {best, %{agent | rng: rng}}
  end

  @doc """
  What each option is worth: `{[{option, %{value, worlds}}], rng}`, where
  `value` is the chance of winning averaged over the opponent's possible
  hands and `worlds` lists `{probability, their hand, chance of winning}`.
  """
  def score(view, options, agent, opts \\ []) do
    me = view.player
    them = opponent(view)
    decks = %{me => agent.deck, them => agent.opponent_deck}
    worlds = Keyword.get_lazy(opts, :worlds, fn -> worlds(view, them, agent.opponent_deck) end)

    {states, rng} =
      Enum.map_reduce(worlds, agent.rng, fn {p, hand}, rng ->
        {state, rng} = Determinize.sample(view, decks, rng, hands: %{them => hand})
        {{p, hand, state}, rng}
      end)

    {seed, rng} = :rand.uniform_s(1_000_000_000, rng)
    ctx = %{me: me, decks: decks, agent: agent, root: {view.turn, view.step}, seed: seed}

    states =
      states
      |> Enum.map(&consistent(&1, view, them, ctx))
      |> Enum.sort_by(fn {p, _, _} -> -p end)
      |> Enum.take(agent.max_worlds)
      |> renormalise()

    scored =
      for option <- options do
        worlds =
          for {p, hand, state} <- states, do: {p, hand, after_option(state, option, ctx, 0)}

        {option, %{value: Enum.sum(for {p, _, v} <- worlds, do: p * v), worlds: worlds}}
      end

    {scored, rng}
  end

  ## The exchange

  defp after_option(state, option, ctx, spells) do
    {next, spells} = step(state, option, spells)
    value(next, ctx, spells)
  end

  # Takes an option, counting spells cast.
  defp step(state, option, spells) do
    {:ok, next} = Doppelgang.act(state, option)
    {next, if(match?({:cast, _}, option), do: spells + 1, else: spells)}
  end

  defp value(state, ctx, spells) do
    decision = Doppelgang.decision(state)

    cond do
      decision == nil ->
        if Doppelgang.result(state).winner == ctx.me, do: 1.0, else: 0.0

      over?(state, ctx) ->
        leaf(state, ctx)

      decision.kind == :priority ->
        view = Doppelgang.view(state, decision.player)

        options =
          if spells >= ctx.agent.max_spells,
            do: [:pass],
            else: candidates(view.hand, decision.options)

        values =
          for option <- options do
            {next, spells} = step(state, option, spells)
            value(next, ctx, spells)
          end

        if decision.player == ctx.me, do: Enum.max(values), else: Enum.min(values)

      true ->
        # Paying, targeting and the like: the rule-based agent decides.
        rules = Rules.init(decision.player, rules_opts(ctx, decision.player))
        {action, _} = Rules.choose(Doppelgang.view(state, decision.player), decision, rules)
        {:ok, next} = Doppelgang.act(state, action)
        value(next, ctx, spells)
    end
  end

  defp leaf(state, %{agent: %{playouts: 0}} = ctx),
    do: Value.predict(ctx.agent.model, Value.features(state, ctx.me))

  # The chance of winning measured instead of judged: the game played out from here by
  # rule-based agents. The same random draws for every option, so options that lead to
  # the same game score the same.
  defp leaf(state, ctx) do
    seats = Map.new(Map.keys(ctx.decks), &{&1, {Rules, Rules.init(&1, rules_opts(ctx, &1))}})
    n = ctx.agent.playouts

    wins =
      Enum.count(1..n, fn i ->
        state = %{state | rng: :rand.seed_s(:exsss, {ctx.seed, i, 17})}
        state = Enum.reduce(Map.keys(ctx.decks), state, &State.shuffle_library(&2, &1))
        Game.run(state, seats, []).result.winner == ctx.me
      end)

    wins / n
  end

  # Over once the step the choice was made in has ended. Every line is played to the same
  # point, so passing and casting are judged at the same moment of the game.
  defp over?(state, ctx) do
    state.stack == [] and state.pending == nil and {state.turn, state.step} != ctx.root
  end

  defp rules_opts(ctx, p) do
    other = Enum.find(Map.keys(ctx.decks), &(&1 != p))
    [deck: ctx.decks[p], opponent_deck: ctx.decks[other]]
  end

  ## What the opponent might hold

  # If they've just passed in this very position, a hand they wouldn't have passed
  # with is unlikely: it keeps a little weight in case they don't play like the model.
  @surprise 0.05

  defp consistent({p, hand, state} = world, view, them, ctx) do
    if them in view.passed and view.stack == [] do
      as_them = %{state | priority: them, passed: MapSet.delete(state.passed, them)}
      decision = Doppelgang.decision(as_them)
      rules = Rules.init(them, rules_opts(ctx, them))
      {action, _} = Rules.choose(Doppelgang.view(as_them, them), decision, rules)
      if action == :pass, do: world, else: {p * @surprise, hand, state}
    else
      world
    end
  end

  defp renormalise(worlds) do
    total = Enum.sum(for {p, _, _} <- worlds, do: p)
    for {p, hand, state} <- worlds, do: {p / total, hand, state}
  end

  @doc """
  The opponent's possible hands for this exchange, as `{probability, hand}`
  pairs. A hand stands for every hand with the same number of counter and
  burn spells they could cast with their open mana: counts beyond what
  their untapped blue (two per counter spell) or red can pay for make no
  difference now. Hands are built from their unseen cards, so they're
  consistent with what has been seen.
  """
  def worlds(view, them, deck) do
    # Cards a reveal showed are in the hand for certain; the rest of it is unknown.
    known = Knowledge.known_in_hand(view, them)
    known_roles = known |> Enum.map(&Card.role(Card.get(&1))) |> Enum.frequencies()
    hand_size = view.players[them].hand - length(known)

    unseen =
      Enum.reduce(known, Knowledge.unseen(view, them, deck), fn name, unseen ->
        Map.update(unseen, name, 0, &max(&1 - 1, 0))
      end)

    by_role = Enum.group_by(unseen, fn {name, _} -> Card.role(Card.get(name)) end)
    count = fn role -> by_role |> Map.get(role, []) |> Enum.map(&elem(&1, 1)) |> Enum.sum() end
    counters = count.(:counter)
    burn = count.(:burn)
    others = Enum.sum(Map.values(unseen)) - counters - burn - count.(:land)

    untapped = fn colour ->
      Enum.count(view.battlefield, fn o ->
        o.controller == them and not o.tapped and colour in colours(o)
      end) + Map.get(view.players[them].mana, colour, 0)
    end

    cap_counters = div(untapped.(:U), 2)
    cap_burn = untapped.(:R)

    known_lands = Map.get(known_roles, :land, 0)
    known_counters = Map.get(known_roles, :counter, 0)
    known_burn = Map.get(known_roles, :burn, 0)

    for {all_lands, p_lands} <- Knowledge.lands_in_hand(view, them, deck),
        lands = all_lands - known_lands,
        lands >= 0,
        spells = hand_size - lands,
        spells >= 0,
        c <- 0..spells//1,
        b <- 0..(spells - c)//1,
        o = spells - c - b,
        p = p_lands * three_way(counters, burn, others, c, b, o),
        p > 0,
        reduce: %{} do
      acc ->
        key = {lands, min(c + known_counters, cap_counters), min(b + known_burn, cap_burn)}
        Map.update(acc, key, {p, p, {lands, c, b, o}}, &merge(&1, p, {lands, c, b, o}))
    end
    |> Map.values()
    |> Enum.map(fn {p, _, {lands, c, b, o}} -> {p, hand(by_role, lands, c, b, o)} end)
    |> Enum.reject(fn {_, hand} -> hand == nil end)
    |> Enum.map(fn {p, hand} -> {p, known ++ hand} end)
    |> normalise()
  end

  # Keeps the total probability, and the most likely hand as the representative.
  defp merge({total, best_p, best}, p, candidate) do
    if p > best_p, do: {total + p, p, candidate}, else: {total + p, best_p, best}
  end

  # P(c counter, b burn and o other spells among c + b + o spells drawn from the unseen spells).
  defp three_way(counters, burn, others, c, b, o) do
    total = counters + burn + others
    n = c + b + o

    if c > counters or b > burn or o > others or n > total,
      do: 0.0,
      else: binomial(counters, c) * binomial(burn, b) * binomial(others, o) / binomial(total, n)
  end

  defp binomial(n, k) when k < 0 or k > n, do: 0.0

  defp binomial(n, k),
    do: Enum.reduce(1..min(k, n - k)//1, 1.0, fn i, acc -> acc * (n - min(k, n - k) + i) / i end)

  # A concrete hand with these counts, taking names in proportion to what's unseen.
  defp hand(by_role, lands, c, b, o) do
    picks = [land: lands, counter: c, burn: b, other: o]

    Enum.reduce_while(picks, [], fn {role, n}, acc ->
      pool = for {name, k} <- Map.get(by_role, role, []), _ <- 1..k//1, do: name
      if length(pool) < n, do: {:halt, nil}, else: {:cont, acc ++ spread(pool, n)}
    end)
  end

  # `n` names spread evenly across the pool, so a hand's lands mix colours like the unseen ones do.
  defp spread(_pool, 0), do: []

  defp spread(pool, n) do
    step = length(pool) / n
    for i <- 0..(n - 1), do: Enum.at(pool, trunc(i * step))
  end

  defp normalise(worlds) do
    total = Enum.sum(for {p, _} <- worlds, do: p)
    for {p, hand} <- worlds, do: {p / total, hand}
  end

  ## Options

  # One option per distinct card, and no tapping mana or playing lands at priority.
  defp candidates(hand, options) do
    options
    |> Enum.reject(&(match?({:activate, _, _}, &1) or match?({:play_land, _}, &1)))
    |> Enum.uniq_by(fn
      {kind, id} when kind in [:cast, :play_land] ->
        {kind, Enum.find(hand, &(&1.id == id)).card.name}

      option ->
        option
    end)
  end

  defp colours(object),
    do: for(%{kind: :mana, add: add} <- Card.abilities(object.card), c <- Map.keys(add), do: c)

  defp opponent(view), do: Enum.find(view.order, &(&1 != view.player))
end
