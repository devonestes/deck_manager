defmodule Mix.Tasks.Doppelgang.Generalise do
  @shortdoc "How well the learned models do on a cube: deck net, value net, bot play"

  @moduledoc """
      mix doppelgang.generalise --cube on_a_stick --drafts 40 --workers 4 --out DIR
      mix doppelgang.generalise --cube on_a_stick --drafts 40 --out DIR --summary
      mix doppelgang.generalise --report DIR/REPORT.txt --out DIR

  Measures how well the learned models do on a cube (`--cube`, default
  `pauper`, where they were all trained; see `Doppelgang.Cube.cubes/0`), from
  `--drafts` bot drafts (seeds `--start` onwards, default 1,000,001, clear of
  the deck data's). Each draft is eight bots drafting the cube
  (`Doppelgang.Cube.pool/2`: a cube the engine plays too few cards of has them
  repeated to fill the packs) and building with `Doppelgang.Deckbuilder.build/2`.
  Then:

    * Deck games: the eight decks play a round robin, `--games` a pair
      (default 2, seats alternating; `--pairs` plays only the first so many
      pairs), with the rule-based agent as `mix doppelgang.deck_data` plays
      them. At every `--every`th point where an exchange has finished
      (default 4) the position's features (`Doppelgang.Value.features/2`, the
      whole state, hidden cards included) are recorded from both sides, as
      `mix doppelgang.value` records them.
    * Table-bot games: `--table-games` a draft (default 8) between the web
      table's bot (the rule-based agent with its value-model lookahead and 30
      replays of attacks, blocks and plays) and the plain rule-based agent
      (`consider: false`: no value model, no replays), on pairs of the
      drafted decks, each pair four times (each side with each deck, going
      first and second).
    * Net-bot games: `--net-games` a draft (default 16), the same between the
      rule-based agent as the deck games play it (judging plays with the value
      model) and the plain one.

  Each draft is saved as it finishes, `DIR/<cube>/draft-<seed>.etf` (`--out`,
  default `generalise`): the decks, every game, and the deck games' positions
  packed as `Doppelgang.Value.pack/1` packs them (one pack a game, so a later
  training run can reuse them). Drafts already saved are skipped, so a
  stopped run picks up where it was. A game that raises, or runs past
  `--timeout` seconds (default 900), is recorded as such and the run goes on.
  `--workers` games at once (default 4).

  Then (or with `--summary`, only this) it writes `DIR/summary-<cube>.txt`
  (and the same numbers as `DIR/summary-<cube>.etf`):

    * Deck net (`priv/deck_model.etf`, or `--deck-model`): each deck game's
      predicted chance for player 0's deck against what happened: log
      loss, accuracy and calibration, against the seat alone (its learned edge).
    * Value net (`priv/value_model.etf`, or `--value-model`): log loss and
      accuracy on the recorded positions, against always 50%; and against a
      network fitted the same way on a quarter of these drafts (every fourth),
      both judged on the other three quarters, which tells a model that
      doesn't carry over from a cube that's just harder to predict.
    * Play: the table bot's and the net bot's score against the plain agent,
      with 95% intervals.
    * The drafts and decks: colours, curve, lands, crashes and timeouts.

  `--report FILE` instead puts the summaries in `--out` side by side.
  """

  use Mix.Task

  alias Doppelgang.{Cube, DeckModel, Deckbuilder, Draft, Game, Match, Rating, Value}
  alias Doppelgang.Agents.Rules
  alias Doppelgang.Value.{Logistic, MLP}

  @switches [
    cube: :string,
    drafts: :integer,
    start: :integer,
    workers: :integer,
    out: :string,
    games: :integer,
    pairs: :integer,
    every: :integer,
    table_games: :integer,
    net_games: :integer,
    timeout: :integer,
    summary: :boolean,
    report: :string,
    deck_model: :string,
    value_model: :string
  ]

  # The web table's bot (`DoppelgangWeb.GameSession`).
  @table_bot [replay_attacks: true, replay_blocks: true, replay_plays: true, replays: 30]
  @net_bot []
  @plain [consider: false]
  @max_decisions 20_000
  @bins 5

  @impl Mix.Task
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: @switches)
    Mix.Task.run("app.start")
    # Fitting and judging the value model run on EXLA's backend (config/config.exs).
    {:ok, _} = Application.ensure_all_started(:exla)
    out = Keyword.get(opts, :out, "generalise")

    case opts[:report] do
      nil -> measure(opts, out)
      path -> report(out, path)
    end
  end

  defp measure(opts, out) do
    cube = Cube.parse!(Keyword.get(opts, :cube, "pauper"))
    start = Keyword.get(opts, :start, 1_000_001)
    seeds = start..(start + Keyword.get(opts, :drafts, 10) - 1)//1
    dir = Path.join(out, Atom.to_string(cube))
    File.mkdir_p!(dir)

    config = %{
      games: Keyword.get(opts, :games, 2),
      pairs: Keyword.get(opts, :pairs, 28),
      every: Keyword.get(opts, :every, 4),
      table_games: Keyword.get(opts, :table_games, 8),
      net_games: Keyword.get(opts, :net_games, 16),
      workers: Keyword.get(opts, :workers, Doppelgang.Workers.default()),
      timeout: Keyword.get(opts, :timeout, 900) * 1000
    }

    unless opts[:summary] do
      cards = Cube.pool(cube)
      values = Rating.values(cards)

      for seed <- seeds do
        path = draft_path(dir, seed)

        unless File.exists?(path) do
          {micros, data} = :timer.tc(fn -> draft(seed, cards, values, config) end)
          data = Map.merge(data, %{cube: cube, seconds: micros / 1_000_000})
          # Written whole, then renamed, so a stopped run never leaves half a file.
          File.write!(path <> ".tmp", :erlang.term_to_binary(data, [:compressed]))
          File.rename!(path <> ".tmp", path)
          info("#{cube} draft #{seed}: #{status(data)} in #{round(micros / 1_000_000)} s")
        end
      end
    end

    models = %{
      deck: DeckModel.load(opts[:deck_model]),
      value: Value.load(opts[:value_model])
    }

    rows = summarise(cube, Enum.map(seeds, &draft_path(dir, &1)), models)
    text = format(cube, rows)
    File.write!(Path.join(out, "summary-#{cube}.txt"), text)
    File.write!(Path.join(out, "summary-#{cube}.etf"), :erlang.term_to_binary(rows))
    info(text)
  end

  defp draft_path(dir, seed), do: Path.join(dir, "draft-#{seed}.etf")

  defp status(%{error: error}) when is_binary(error), do: "draft failed: #{error}"

  defp status(data) do
    failed = Enum.count(all_games(data), &Map.has_key?(&1, :error))
    "#{length(all_games(data))} games (#{failed} failed)"
  end

  defp all_games(data), do: data.games ++ data.table ++ data.net

  ## One draft

  defp draft(seed, cards, values, config) do
    case attempt(fn -> build(seed, cards, values) end) do
      %{error: error} ->
        %{seed: seed, error: error}

      %{decks: decks} ->
        lists = decks |> Enum.map(& &1.cards) |> List.to_tuple()

        # One stream for all of them, the slow table-bot games first, so no worker idles
        # waiting on the last long game.
        jobs =
          Enum.map(matches(seed, config.table_games, 900_000), &{:table, &1}) ++
            Enum.map(matches(seed, config.net_games, 800_000), &{:net, &1}) ++
            Enum.map(deck_games(seed, config), &{:games, &1})

        played =
          jobs
          |> run_all(config, fn
            {:table, play} ->
              match_game(lists, play, @table_bot)

            {:net, play} ->
              match_game(lists, play, @net_bot)

            {:games, {first, second, game_seed}} ->
              recorded(lists, first, second, game_seed, config.every)
          end)
          |> Enum.zip_with(jobs, fn result, {kind, play} ->
            {kind, Map.merge(described(play), result)}
          end)
          |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

        %{
          seed: seed,
          error: nil,
          distinct: cards |> Enum.uniq_by(& &1.name) |> length(),
          pool: length(cards),
          decks: decks,
          games: Map.get(played, :games, []),
          table: Map.get(played, :table, []),
          net: Map.get(played, :net, [])
        }
    end
  end

  defp build(seed, cards, values) do
    decks =
      for seat <- Draft.run(cards, seed: seed, values: values) do
        deck = Deckbuilder.build(seat.picks, values)
        spells = deck.spells

        %{
          seat: seat.seat,
          colours: deck.colours,
          cards: Deckbuilder.decklist(deck),
          creatures: Enum.count(spells, &Cube.creature?/1),
          spells: length(spells),
          lands: length(deck.lands) + Enum.sum(Map.values(deck.basics)),
          curve: Enum.frequencies_by(spells, &min(Doppelgang.Card.mana_value(&1), 6))
        }
      end

    %{decks: decks}
  end

  # The round robin, played with positions recorded: `{first, second, seed}`.
  defp deck_games(seed, config) do
    pairs = for a <- 0..7, b <- (a + 1)..7//1, do: {a, b}

    for {a, b} <- Enum.take(pairs, config.pairs), g <- 1..config.games//1 do
      game_seed = seed * 1_000_000 + a * 10_000 + b * 100 + g
      if rem(g, 2) == 1, do: {a, b, game_seed}, else: {b, a, game_seed}
    end
  end

  defp described({first, second, game_seed}),
    do: %{first: first, second: second, seed: game_seed}

  defp described({mine, theirs, seat, game_seed}),
    do: %{bot_deck: mine, other_deck: theirs, bot_seat: seat, seed: game_seed}

  defp recorded(lists, first, second, game_seed, every) do
    decks = [elem(lists, first), elem(lists, second)]
    state = Doppelgang.new(decks, seed: game_seed)

    agents =
      Map.new(
        [0, 1],
        &{&1, Rules.init(&1, deck: Enum.at(decks, &1), opponent_deck: Enum.at(decks, 1 - &1))}
      )

    {final, rows, decisions} = record(state, agents, every, 0, 0, [])
    rows = Enum.reverse(rows)

    {winner, positions} =
      case Doppelgang.result(final).winner do
        # Drawn games are left out of the positions: neither side won.
        nil ->
          {nil, %{x: <<>>, y: <<>>, n: 0}}

        w ->
          {Enum.at([first, second], w),
           %{
             x: IO.iodata_to_binary(Enum.map(rows, &elem(&1, 0))),
             y:
               for(
                 {_, p} <- rows,
                 into: <<>>,
                 do: <<if(p == w, do: 1.0, else: 0.0)::float-32-native>>
               ),
             n: length(rows)
           }}
      end

    %{winner: winner, decisions: decisions, positions: positions}
  end

  # Plays a game out as `Doppelgang.Game` does, recording each `every`th settled position's
  # features from both sides, packed as they're taken.
  defp record(state, agents, every, settled, decisions, rows) do
    case Doppelgang.decision(state) do
      nil ->
        {state, rows, decisions}

      _ when decisions >= @max_decisions ->
        raise "no result after #{@max_decisions} decisions"

      decision ->
        settled? = state.stack == [] and state.pending == nil and state.priority != nil
        settled = if settled?, do: settled + 1, else: settled

        rows =
          if settled? and rem(settled, every) == 0,
            do: [{packed(state, 1), 1}, {packed(state, 0), 0} | rows],
            else: rows

        player = decision.player
        {action, agent} = Rules.choose(Doppelgang.view(state, player), decision, agents[player])

        case Doppelgang.act(state, action) do
          {:ok, state} ->
            record(state, Map.put(agents, player, agent), every, settled, decisions + 1, rows)

          {:error, reason} ->
            raise ArgumentError, "Rules chose #{inspect(action)}: #{inspect(reason)}"
        end
    end
  end

  defp packed(state, player),
    do: for(f <- Value.features(state, player), into: <<>>, do: <<f * 1.0::float-32-native>>)

  # `n` games of a bot against the plain agent, `{bot's deck, other deck, bot's seat, seed}`:
  # pairs of decks, each played four times (the bot with each deck, as player 0 and 1).
  defp matches(_seed, 0, _offset), do: []

  defp matches(seed, n, offset) do
    rng = :rand.seed_s(:exsss, {seed, offset, 5})
    pairs = for a <- 0..7, b <- (a + 1)..7//1, do: {a, b}

    {keyed, _} =
      Enum.map_reduce(pairs, rng, fn pair, rng ->
        {r, rng} = :rand.uniform_s(rng)
        {{r, pair}, rng}
      end)

    order = keyed |> Enum.sort() |> Enum.map(&elem(&1, 1))

    for i <- 0..(n - 1) do
      {a, b} = Enum.at(order, rem(div(i, 4), length(order)))
      {mine, theirs} = if rem(i, 4) < 2, do: {a, b}, else: {b, a}
      {mine, theirs, rem(i, 2), seed * 1_000_000 + offset + i}
    end
  end

  defp match_game(lists, {mine, theirs, seat, game_seed}, bot) do
    sides = [{elem(lists, mine), {Rules, bot}}, {elem(lists, theirs), {Rules, @plain}}]
    sides = if seat == 0, do: sides, else: Enum.reverse(sides)

    %{result: result, decisions: decisions} =
      Game.play(Enum.map(sides, &elem(&1, 0)), Enum.map(sides, &elem(&1, 1)),
        seed: game_seed,
        max_decisions: @max_decisions
      )

    outcome =
      case result[:winner] do
        nil -> :draw
        ^seat -> :win
        _ -> :loss
      end

    %{outcome: outcome, decisions: decisions}
  end

  # Runs `fun` on each item, `workers` at once, each its own process (killed after `timeout`);
  # a crash or timeout becomes `%{error: reason}`.
  defp run_all(items, config, fun) do
    items
    |> Task.async_stream(fn item -> attempt(fn -> fun.(item) end) end,
      max_concurrency: config.workers,
      timeout: config.timeout,
      on_timeout: :kill_task
    )
    |> Enum.map(fn
      {:ok, result} -> result
      {:exit, :timeout} -> %{error: "timeout"}
      {:exit, reason} -> %{error: short(inspect(reason))}
    end)
  end

  defp attempt(fun) do
    {micros, result} = :timer.tc(fun)
    Map.put(result, :ms, div(micros, 1000))
  rescue
    e -> %{error: short(Exception.message(e))}
  catch
    kind, reason -> %{error: short("#{kind}: #{inspect(reason)}")}
  end

  defp short(text), do: String.slice(text, 0, 300)

  ## Summary

  # Rows of `{section, label, value}` (value a string), in order.
  defp summarise(cube, paths, models) do
    # The positions stay on disk until the value model is judged, a draft at a time.
    drafts =
      for path <- paths, File.exists?(path) do
        data = path |> File.read!() |> :erlang.binary_to_term()
        games = for g <- Map.get(data, :games, []), do: Map.delete(g, :positions)
        Map.merge(data, %{path: path, games: games})
      end

    {ok, failed} = Enum.split_with(drafts, &is_nil(&1.error))
    # The value model is refitted on every fourth draft and both are judged on the rest.
    quarter = ok |> Enum.take_every(4) |> MapSet.new(& &1.seed)

    general(cube, drafts, ok, failed) ++
      deck_net(ok, models.deck) ++
      value_net(ok, quarter, models.value) ++
      play("table bot", Enum.flat_map(ok, & &1.table)) ++
      play("net bot", Enum.flat_map(ok, & &1.net)) ++
      decks(ok)
  end

  defp general(cube, drafts, ok, failed) do
    hours = Enum.sum(Enum.map(drafts, & &1.seconds)) / 3600
    distinct = Enum.map(ok, & &1.distinct) |> Enum.uniq() |> Enum.map_join(", ", &to_string/1)

    [
      {"run", "cube", Cube.title(cube)},
      {"run", "cards the engine plays (distinct)", distinct},
      {"run", "drafts", "#{length(drafts)} (#{length(failed)} failed to draft or build)"},
      {"run", "hours", f(hours, 2)}
    ] ++
      for d <- Enum.take(failed, 3), do: {"run", "draft #{d.seed} failed", d.error}
  end

  defp deck_net(drafts, model) do
    # Strengths of every deck, then each decided game's chance for player 0's deck.
    scored =
      for d <- drafts,
          strengths =
            Map.new(Enum.with_index(d.decks), fn {deck, i} ->
              {i, DeckModel.strength(model, deck.cards)}
            end),
          g <- d.games,
          not Map.has_key?(g, :error),
          g.winner != nil do
        p = DeckModel.chance(model, strengths[g.first], strengths[g.second])
        {p, if(g.winner == g.first, do: 1.0, else: 0.0)}
      end

    games = Enum.flat_map(drafts, & &1.games)
    first = DeckModel.chance(model, 0.0, 0.0)

    played = [
      {"deck games", "games", "#{length(games)}"},
      {"deck games", "draws", "#{Enum.count(games, &(Map.get(&1, :winner, :x) == nil))}"},
      {"deck games", "crashed / timed out", failures(games)},
      {"deck games", "mean decisions",
       f(mean(for(g <- games, g[:decisions], do: g.decisions)), 0)},
      {"deck games", "player 0 wins", pct(mean(Enum.map(scored, &elem(&1, 1))))}
    ]

    case scored do
      [] ->
        played

      _ ->
        net = score(scored)
        seat = score(for {_, y} <- scored, do: {first, y})

        played ++
          [
            {"deck net", "games judged", "#{net.n}"},
            {"deck net", "log loss", f(net.log_loss)},
            {"deck net", "log loss, seat alone", f(seat.log_loss)},
            {"deck net", "picks the winner", pct(net.accuracy)}
          ] ++ calibration("deck net", net)
    end
  end

  defp value_net(drafts, quarter, model) do
    if Map.has_key?(model, :columns) do
      [{"value net", "skipped", "the saved model wasn't fitted on Value.features/2"}]
    else
      # One pass: the saved model on every draft's positions, keeping the quarter to refit on.
      {all, rest, train, held} =
        Enum.reduce(drafts, {tally(), tally(), [], []}, fn d, {all, rest, train, held} ->
          packs = positions(d)
          scored = predictions(model, Value.join(packs))
          all = tally(all, scored)

          if MapSet.member?(quarter, d.seed) do
            {h, t} =
              packs |> Enum.with_index() |> Enum.split_with(fn {_, i} -> rem(i, 10) == 0 end)

            {all, rest, Enum.map(t, &elem(&1, 0)) ++ train, Enum.map(h, &elem(&1, 0)) ++ held}
          else
            {all, tally(rest, scored), train, held}
          end
        end)

      saved = finish(all)
      rows = [{"value net", "positions", "#{saved.n}"}]

      if saved.n == 0 do
        rows
      else
        rows ++
          [
            {"value net", "log loss, all positions", f(saved.log_loss)},
            {"value net", "log loss, always 50%", f(:math.log(2))},
            {"value net", "picks the winner", pct(saved.accuracy)}
          ] ++
          calibration("value net", saved) ++
          refit(finish(rest), Value.join(train), Value.join(held), drafts, quarter)
      end
    end
  end

  # A network fitted as the saved one was, on the quarter's positions; it and the saved one
  # judged on the rest.
  defp refit(saved, train, held, drafts, quarter) do
    if train.n == 0 or saved.n == 0 do
      [{"value refit", "skipped", "too few drafts"}]
    else
      opts = [model: :mlp, seed: 1] ++ if(held.n > 0, do: [validation: held], else: [])
      refitted = Value.train(train, opts)

      fresh =
        for d <- drafts, not MapSet.member?(quarter, d.seed), reduce: tally() do
          acc -> tally(acc, predictions(refitted, Value.join(positions(d))))
        end
        |> finish()

      [
        {"value refit", "fitted on (positions)", "#{train.n} (#{MapSet.size(quarter)} drafts)"},
        {"value refit", "judged on (positions)", "#{saved.n}"},
        {"value refit", "saved model log loss", f(saved.log_loss)},
        {"value refit", "refitted model log loss", f(fresh.log_loss)},
        {"value refit", "saved model picks the winner", pct(saved.accuracy)},
        {"value refit", "refitted model picks the winner", pct(fresh.accuracy)}
      ]
    end
  end

  defp positions(d) do
    d.path
    |> File.read!()
    |> :erlang.binary_to_term()
    |> Map.fetch!(:games)
    |> Enum.flat_map(fn
      %{positions: %{n: n} = p} when n > 0 -> [p]
      _ -> []
    end)
  end

  # `{predicted, outcome}` for each packed position.
  defp predictions(_model, %{n: 0}), do: []

  defp predictions(model, %{x: x, y: y, n: n}) do
    t = x |> Nx.from_binary(:f32) |> Nx.reshape({n, div(byte_size(x), 4 * n)})
    t = Value.for_model(model, t)

    p =
      case model do
        %{kind: :mlp} -> MLP.predict_all(model, t)
        _ -> Logistic.predict(model, t)
      end

    Enum.zip(Nx.to_flat_list(p), for(<<v::float-32-native <- y>>, do: v))
  end

  defp play(label, games) do
    {done, failed} = Enum.split_with(games, &Map.has_key?(&1, :outcome))

    if games == [] do
      []
    else
      by_seat = fn seat -> Enum.filter(done, &(&1.bot_seat == seat)) end

      [
        {label, "games", "#{length(done)} (#{failures(failed)} crashed / timed out)"},
        {label, "score vs plain agent", wilson(done)},
        {label, "  as player 0", wilson(by_seat.(0))},
        {label, "  as player 1", wilson(by_seat.(1))},
        {label, "seconds a game", f(mean(Enum.map(done, & &1.ms)) / 1000, 1)}
      ]
    end
  end

  defp wilson([]), do: "-"

  defp wilson(games) do
    {p, low, high} = Match.score(games)
    "#{pct(p)} (95% #{pct(low)}–#{pct(high)}, #{length(games)} games)"
  end

  defp decks(drafts) do
    decks = Enum.flat_map(drafts, & &1.decks)

    if decks == [] do
      []
    else
      colours = Enum.frequencies_by(decks, &length(&1.colours))

      curve =
        for mv <- 0..6 do
          n = mean(Enum.map(decks, &Map.get(&1.curve, mv, 0)))
          "#{if mv == 6, do: "6+", else: mv}: #{f(n, 1)}"
        end

      [
        {"decks", "decks", "#{length(decks)}"},
        {"decks", "colours (1/2/3/4+)",
         Enum.map_join([1, 2, 3], "/", &Map.get(colours, &1, 0)) <>
           "/#{Enum.sum(for {k, v} <- colours, k >= 4, do: v)}"},
        {"decks", "mean creatures", f(mean(Enum.map(decks, & &1.creatures)), 1)},
        {"decks", "mean other spells", f(mean(Enum.map(decks, &(&1.spells - &1.creatures))), 1)},
        {"decks", "mean lands", f(mean(Enum.map(decks, & &1.lands)), 1)},
        {"decks", "curve (spells by mana value)", Enum.join(curve, "  ")},
        {"decks", "under 40 cards",
         "#{Enum.count(decks, &(length(Doppelgang.Companion.starting(&1.cards)) < 40))}"}
      ]
    end
  end

  defp failures(games) do
    errors = Enum.filter(games, &Map.has_key?(&1, :error))
    timeouts = Enum.count(errors, &(&1.error == "timeout"))
    "#{length(errors) - timeouts} / #{timeouts}"
  end

  # Log loss, accuracy and calibration (by fifths of the predicted chance) of `{p, y}` pairs,
  # added up as they come (`tally/2`) and then averaged (`finish/1`).
  defp score(scored), do: tally() |> tally(scored) |> finish()

  defp tally, do: %{n: 0, loss: 0.0, right: 0, bins: %{}}

  defp tally(acc, scored) do
    Enum.reduce(scored, acc, fn {p, y}, %{n: n, loss: loss, right: right, bins: bins} ->
      q = min(max(p, 1.0e-6), 1 - 1.0e-6)
      bin = min(trunc(p * @bins), @bins - 1)

      %{
        n: n + 1,
        loss: loss - (y * :math.log(q) + (1 - y) * :math.log(1 - q)),
        right: right + if((p >= 0.5 and y == 1.0) or (p < 0.5 and y == 0.0), do: 1, else: 0),
        bins: Map.update(bins, bin, {p, y, 1}, fn {sp, sy, k} -> {sp + p, sy + y, k + 1} end)
      }
    end)
  end

  defp finish(%{n: n} = acc) do
    %{
      n: n,
      log_loss: acc.loss / max(n, 1),
      accuracy: acc.right / max(n, 1),
      calibration: for({_, {sp, sy, k}} <- Enum.sort(acc.bins), do: {sp / k, sy / k, k})
    }
  end

  defp calibration(section, %{calibration: bins}) do
    for {{p, y, k}, i} <- Enum.with_index(bins) do
      {section, "calibration #{i + 1}: predicted → won", "#{pct(p)} → #{pct(y)} (#{k})"}
    end
  end

  ## Text

  defp format(cube, rows) do
    body =
      rows
      |> Enum.chunk_by(&elem(&1, 0))
      |> Enum.map_join("\n\n", fn [{section, _, _} | _] = group ->
        section <>
          "\n" <>
          Enum.map_join(group, "\n", fn {_, label, value} ->
            "  #{String.pad_trailing(label, 40)} #{value}"
          end)
      end)

    "#{Cube.title(cube)}: how the learned models do\n\n#{body}\n"
  end

  # Every cube's summary in `out`, side by side.
  defp report(out, path) do
    summaries =
      for cube <- Cube.cubes(),
          file = Path.join(out, "summary-#{cube}.etf"),
          File.exists?(file),
          do: {cube, file |> File.read!() |> :erlang.binary_to_term()}

    # The pauper cube (the control) first.
    summaries = Enum.sort_by(summaries, fn {cube, _} -> cube != :pauper end)
    keys = summaries |> Enum.flat_map(fn {_, rows} -> Enum.map(rows, &Tuple.delete_at(&1, 2)) end)
    keys = Enum.uniq(keys)

    values =
      Map.new(summaries, fn {cube, rows} ->
        {cube, Map.new(rows, &{Tuple.delete_at(&1, 2), elem(&1, 2)})}
      end)

    width = 34

    header =
      String.pad_trailing("", 48) <>
        Enum.map_join(summaries, "", fn {cube, _} ->
          String.pad_trailing(Cube.title(cube), width)
        end)

    lines =
      for {section, label} = key <- keys do
        String.pad_trailing("#{section}: #{label}", 48) <>
          Enum.map_join(summaries, "", fn {cube, _} ->
            String.pad_trailing(Map.get(values[cube], key, "-"), width)
          end)
      end

    text =
      Enum.join(["How the learned models do, cube by cube", "", header | lines], "\n") <> "\n"

    File.mkdir_p!(Path.dirname(path))
    File.write!(path, text)
    info(text)
  end

  defp mean([]), do: 0.0
  defp mean(xs), do: Enum.sum(xs) / length(xs)

  defp f(x, decimals \\ 3), do: :erlang.float_to_binary(x * 1.0, decimals: decimals)
  defp pct(x), do: "#{f(100 * x, 1)}%"
  defp info(text), do: Mix.shell().info(text)
end
