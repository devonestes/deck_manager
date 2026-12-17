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

  `--table-games DIR` adds the games played at the web table
  (`../doppelgang_web/games`, recorded by `DoppelgangWeb.Recorder`): each
  saved position from both sides, labelled with who won, `--table-weight`
  times (default 1). They're all trained on; the held-out games stay the
  bots'.

  `--features all` measures every candidate feature (`Value.all_features/2`,
  #{length(Doppelgang.Value.all_names())}) rather than the chosen ones (`Value.features/2`,
  #{length(Doppelgang.Value.names())}); the model keeps which it was fitted on.

  `--agent-model PATH` has the bots playing the games judge with that model
  rather than the saved one.

  `--model mlp` fits a small neural network instead (`Doppelgang.Value.MLP`;
  `--hidden` units, default 16, `--epochs`, default 40, `--decay`, default
  0.001), and fits the
  logistic model on the same positions too, to compare them on the held-out
  games.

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
    out: :string,
    model: :string,
    hidden: :integer,
    epochs: :integer,
    decay: :float,
    table_games: :string,
    table_weight: :integer,
    features: :string,
    agent_model: :string
  ]

  @impl Mix.Task
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: @switches)
    # Fitting runs on EXLA's backend (config/config.exs).
    {:ok, _} = Application.ensure_all_started(:exla)
    games = Keyword.get(opts, :games, 3000)
    seed = Keyword.get(opts, :seed, 1)
    every = Keyword.get(opts, :every, 4)
    explore = Keyword.get(opts, :explore, 0.15)
    random = Keyword.get(opts, :random, 0.5)
    names = opts |> Keyword.get(:decks, Enum.join(Decks.names(), ",")) |> String.split(",")
    pairings = for {a, i} <- Enum.with_index(names), b <- Enum.drop(names, i), do: {a, b}
    out = Keyword.get(opts, :out, "priv/value_model.etf")
    all? = Keyword.get(opts, :features) == "all"
    measure = if all?, do: &Value.all_features/2, else: &Value.features/2
    agent_opts = if m = opts[:agent_model], do: [consider_model: m], else: []

    {micros, by_game} =
      :timer.tc(fn ->
        1..games
        |> Task.async_stream(
          &{&1, positions(pairings, seed + &1, every, explore, random, measure, agent_opts)},
          max_concurrency: Keyword.get(opts, :workers, 4),
          timeout: :infinity
        )
        |> Enum.map(fn {:ok, result} -> result end)
      end)

    # Games cycle through the pairings, so hold out whole rounds of them: every
    # pairing appears in both sets.
    rounds = length(pairings)
    {test, train} = Enum.split_with(by_game, fn {i, _} -> rem(div(i, rounds), 5) == 0 end)
    table = table_rows(opts[:table_games], Keyword.get(opts, :table_weight, 1), measure)
    train_rows = Value.join(Enum.map(train, &elem(&1, 1)) ++ [table])
    test_rows = Value.join(Enum.map(test, &elem(&1, 1)))

    info(
      "#{games} games in #{round(micros / 1_000_000)} s: #{train_rows.n} training positions, #{test_rows.n} held out"
    )

    lambda = Keyword.get(opts, :lambda, 1.0)

    {micros, model} =
      case Keyword.get(opts, :model, "logistic") do
        "mlp" ->
          # A tenth of the training games (whole games) chooses the network's epoch.
          {held, fit} = Enum.split_with(train, fn {i, _} -> rem(div(i, rounds), 10) == 1 end)
          held_rows = Value.join(Enum.map(held, &elem(&1, 1)))
          fit_rows = Value.join(Enum.map(fit, &elem(&1, 1)) ++ [table])

          mlp =
            [model: :mlp, log: &epoch/1, validation: held_rows] ++
              Keyword.take(opts, [:hidden, :epochs, :decay]) ++ [seed: seed]

          {micros, model} = :timer.tc(fn -> Value.train(fit_rows, mlp) end)
          linear = Value.train(train_rows, lambda: lambda, type: :f32)
          e = Value.evaluate(linear, test_rows)

          info(
            "logistic model on the same positions, held-out games: log loss #{r(e.log_loss)}, Brier #{r(e.brier)}, picks the winner #{round(100 * e.accuracy)}%"
          )

          {micros, model}

        "logistic" ->
          :timer.tc(fn -> Value.train(train_rows, lambda: lambda) end)
      end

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

    model =
      if all?,
        do:
          Map.merge(model, %{
            names: Value.all_names(),
            columns: Enum.to_list(0..(length(Value.all_names()) - 1))
          }),
        else: model

    Value.save(model, out)
    info("\nsaved #{out}")
  end

  # Features and outcome for both players at every `every`th finished exchange.
  defp positions(pairings, seed, every, explore, random, measure, agent_opts) do
    decks =
      if :erlang.phash2({seed, :random}, 1_000_000) < random * 1_000_000 do
        [elem(Decks.random(seed), 1), elem(Decks.random(seed + 1_000_000), 1)]
      else
        {a, b} = Enum.at(pairings, rem(seed, length(pairings)))
        [Decks.get(a), Decks.get(b)]
      end

    state = Doppelgang.new(decks, seed: seed)

    agents =
      Map.new(
        [0, 1],
        &{&1, Rules.init(&1, [opponent_deck: Enum.at(decks, 1 - &1)] ++ agent_opts)}
      )

    rng = :rand.seed_s(:exsss, {seed, 7, 11})

    {final, snapshots} = play(state, agents, {every, explore}, 0, rng, [])

    # Drawn games are left out: neither side won. Packed: lists of floats take six times
    # the memory.
    case Doppelgang.result(final).winner do
      nil ->
        Value.pack([])

      winner ->
        Value.pack(for {state, p} <- snapshots, do: {measure.(state, p), p == winner})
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

  defp land_action?(_state, {kind, _}) when kind in [:play_land, :play_land_back], do: true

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

  # Positions from the games played at the web table, both sides, by who won.
  defp table_rows(nil, _weight, _measure), do: Value.pack([])

  defp table_rows(dir, weight, measure) do
    games =
      for game <- File.ls!(dir),
          File.exists?(Path.join([dir, game, "result.etf"])),
          %{winner: winner} when winner != nil <- [read(Path.join([dir, game, "result.etf"]))],
          do: {Path.join(dir, game), winner}

    rows =
      for {folder, winner} <- games,
          file <- File.ls!(folder),
          file != "result.etf",
          state = read(Path.join(folder, file)),
          p <- [0, 1],
          _ <- 1..weight,
          do: {measure.(state, p), p == winner}

    info("#{length(games)} table games: #{length(rows)} positions")
    Value.pack(rows)
  end

  defp read(path), do: path |> File.read!() |> :erlang.binary_to_term()

  defp epoch({n, train, held}),
    do: info("  epoch #{n}: training loss #{r(train)}, held-back games #{r(held)}")

  defp info(text), do: Mix.shell().info(text)
  defp r(x), do: Float.round(x, 3)
  defp pct(x), do: "#{String.pad_leading(Integer.to_string(round(100 * x)), 3)}%"

  defp fmt(x),
    do: x |> Float.round(3) |> :erlang.float_to_binary(decimals: 3) |> String.pad_leading(7)
end
