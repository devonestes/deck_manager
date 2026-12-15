defmodule Mix.Tasks.Doppelgang.Value do
  @shortdoc "Train the win-chance model on games between rule-based agents"

  @moduledoc """
      mix doppelgang.value --games 3000

  Plays games between two rule-based agents, cycling through every pairing
  of the two-colour decks (`Doppelgang.Decks`), mirrors included, or only
  pairings among `--decks UR,WG,...`. At every
  `--every`th point where an exchange has finished (empty stack, a player
  has priority) it records the position's features from both sides, hidden
  cards included, and whether that player won.
  Fits `Doppelgang.Value` on four fifths of the games, reports how well it
  predicts the other fifth (whole rounds of pairings held out), and saves
  the model to `priv/value_model.etf` (or `--out`).

  `--random` (default 0.5) is the share of games played instead between
  random decks from the whole card pool (`Doppelgang.Decks.random/2`), so
  the model sees every card the engine knows, not just the ten decks'.

  So that the model learns what choices lead to, and not just what goes
  together when one fixed policy plays, the players choose at random between
  casting and passing at an `--explore` share of their priority decisions
  (default 0.15), and between attacking with each creature or not at the
  same share of their attack decisions. Land plays, blocks and paying are
  always the rule-based agent's.
  """

  use Mix.Task

  alias Doppelgang.Agents.Rules
  alias Doppelgang.{Decks, Value}

  @switches [
    games: :integer,
    seed: :integer,
    every: :integer,
    workers: :integer,
    lambda: :float,
    explore: :float,
    decks: :string,
    random: :float,
    out: :string
  ]

  @impl Mix.Task
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: @switches)
    games = Keyword.get(opts, :games, 3000)
    seed = Keyword.get(opts, :seed, 1)
    every = Keyword.get(opts, :every, 4)
    explore = Keyword.get(opts, :explore, 0.15)
    random = Keyword.get(opts, :random, 0.5)
    names = opts |> Keyword.get(:decks, Enum.join(Decks.names(), ",")) |> String.split(",")
    pairings = for {a, i} <- Enum.with_index(names), b <- Enum.drop(names, i), do: {a, b}
    out = Keyword.get(opts, :out, "priv/value_model.etf")

    {micros, by_game} =
      :timer.tc(fn ->
        1..games
        |> Task.async_stream(&{&1, positions(pairings, seed + &1, every, explore, random)},
          max_concurrency: Keyword.get(opts, :workers, 4),
          timeout: :infinity
        )
        |> Enum.map(fn {:ok, result} -> result end)
      end)

    # Games cycle through the pairings, so hold out whole rounds of them: every
    # pairing appears in both sets.
    rounds = length(pairings)
    {test, train} = Enum.split_with(by_game, fn {i, _} -> rem(div(i, rounds), 5) == 0 end)
    train_rows = Enum.flat_map(train, &elem(&1, 1))
    test_rows = Enum.flat_map(test, &elem(&1, 1))

    info(
      "#{games} games in #{round(micros / 1_000_000)} s: #{length(train_rows)} training positions, #{length(test_rows)} held out"
    )

    {micros, model} =
      :timer.tc(fn -> Value.train(train_rows, lambda: Keyword.get(opts, :lambda, 1.0)) end)

    info("fitted in #{round(micros / 1_000_000)} s\n")

    for {label, rows} <- [{"training games", train_rows}, {"held-out games", test_rows}] do
      e = Value.evaluate(model, rows)

      info("""
      #{label}: log loss #{r(e.log_loss)} (always guessing the average: #{r(e.baseline_log_loss)}), \
      Brier #{r(e.brier)}, picks the winner #{round(100 * e.accuracy)}% of the time\
      """)
    end

    info("\nCalibration on held-out games (predicted → actual, positions):")

    for {p, y, n} <- Value.evaluate(model, test_rows).calibration do
      info("  #{pct(p)} → #{pct(y)}  (#{n})")
    end

    info("\nEffect of one more of each (log-odds, and in life points):")

    for {name, w, life} <- Value.effects(model) do
      info("  #{String.pad_trailing(name, 58)} #{fmt(w)}  #{fmt(life)} life")
    end

    Value.save(model, out)
    info("\nsaved #{out}")
  end

  # Features and outcome for both players at every `every`th finished exchange.
  defp positions(pairings, seed, every, explore, random) do
    decks =
      if :erlang.phash2({seed, :random}, 1_000_000) < random * 1_000_000 do
        [elem(Decks.random(seed), 1), elem(Decks.random(seed + 1_000_000), 1)]
      else
        {a, b} = Enum.at(pairings, rem(seed, length(pairings)))
        [Decks.get(a), Decks.get(b)]
      end

    state = Doppelgang.new(decks, seed: seed)
    agents = Map.new([0, 1], &{&1, Rules.init(&1, opponent_deck: Enum.at(decks, 1 - &1))})
    rng = :rand.seed_s(:exsss, {seed, 7, 11})

    {final, snapshots} = play(state, agents, {every, explore}, 0, rng, [])

    # Drawn games are left out: neither side won.
    case Doppelgang.result(final).winner do
      nil -> []
      winner -> for {state, p} <- snapshots, do: {Value.features(state, p), p == winner}
    end
  end

  defp play(state, agents, {every, explore} = how, n, rng, acc) do
    case Doppelgang.decision(state) do
      nil ->
        {state, acc}

      decision ->
        settled? = state.stack == [] and state.pending == nil and state.priority != nil
        n = if settled?, do: n + 1, else: n

        acc =
          if settled? and rem(n, every) == 0,
            do: [{state, 0}, {state, 1} | acc],
            else: acc

        view = Doppelgang.view(state, decision.player)
        {action, _} = Rules.choose(view, decision, agents[decision.player])
        {roll, rng} = :rand.uniform_s(rng)

        {action, rng} =
          case explorable(decision, (land_action?(state, action) && :land) || action) do
            [_, _ | _] = options when roll < explore -> random(options, rng)
            _ -> {action, rng}
          end

        {:ok, state} = Doppelgang.act(state, action)
        play(state, agents, how, n, rng, acc)
    end
  end

  # Casting and passing at priority, unless the rule-based choice is a land play or
  # cracking a fetch land.
  defp explorable(%{kind: :priority}, :land), do: []

  defp explorable(%{kind: :priority, options: options}, _action),
    do: Enum.filter(options, &(&1 == :pass or match?({:cast, _}, &1)))

  # Attacking with a creature or not, so the model sees attacks the rule-based agent
  # wouldn't make, and what they lead to.
  defp explorable(%{kind: :attack, options: options}, _action), do: options

  defp explorable(_decision, _action), do: []

  defp land_action?(_state, {:play_land, _}), do: true

  defp land_action?(state, {:activate, id, _}) do
    case Doppelgang.State.permanent(state, id) do
      nil -> false
      o -> Doppelgang.Card.land?(o.card)
    end
  end

  defp land_action?(_state, _action), do: false

  defp random(options, rng) do
    {i, rng} = :rand.uniform_s(length(options), rng)
    {Enum.at(options, i - 1), rng}
  end

  defp info(text), do: Mix.shell().info(text)
  defp r(x), do: Float.round(x, 3)
  defp pct(x), do: "#{String.pad_leading(Integer.to_string(round(100 * x)), 3)}%"

  defp fmt(x),
    do: x |> Float.round(3) |> :erlang.float_to_binary(decimals: 3) |> String.pad_leading(7)
end
