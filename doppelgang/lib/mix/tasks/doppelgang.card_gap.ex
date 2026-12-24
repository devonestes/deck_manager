defmodule Mix.Tasks.Doppelgang.CardGap do
  @shortdoc "Compares how much each card helps its player in 17Lands games and in the bot's"

  @moduledoc """
  Where does the bot lose value card by card? For each card, its lift is its win rate in games
  where it was in hand minus its win rate in games where it was in the deck but not seen
  (`Doppelgang.CardGap`); this compares the bot's lift with top players'.

      mix doppelgang.card_gap human fdn
      mix doppelgang.card_gap play fdn --games 4000 --agent rules --dir data/card_gap/default
      mix doppelgang.card_gap report fdn --dir data/card_gap/default

    * `human`: reads `data/17lands/<set>_decks.etf` (see `mix doppelgang.seventeen_lands load`)
      and writes `<set>_card_lift.etf` next to it: tallies for top players' decks (win-rate
      bucket 0.6+ with 50+ games, `SeventeenLands.top?/3`) and for all decks.
    * `play`: `--games` games (default 4000) between two trophy decks (top players' decks with
      7 wins that the engine can play) drawn at random, each played by `--agent` (default
      `rules`; options as `rules:consider_worlds=2,play_or_draw=play`; `champion` or
      `champion:<dir>` is the rules agent with the play loop's champion, `Doppelgang.Champion.opts/2`), sides alternating, `--workers`
      games at once (default 4), appending each game to `<dir>/games.bin` (so a stopped run
      keeps its games; `--seed` sets the first seed). Games already in the file are kept and
      counted towards `--games`.
    * `trace`: `--card NAME` plays `--games` (default 4) games between trophy decks that
      play the card, printing every decision of the card's player that involves it: cast,
      targets, activations, and each priority pass with it in hand (`--agent` as for `play`).
    * `report`: the biggest shortfalls and overperformers (cards seen in at least `--min-games`,
      default 200, games in the bot's hands) and the card kinds that lose the most, to the
      terminal and `<dir>/report.txt`; `--human all` compares with all players instead of the
      top players.
    * `tiers`: `tiers fdn --dir data/card_gap/champion --baseline data/card_gap/fixed` compares
      the bots' lifts with player tiers by the deck's player win-rate bucket (50+ games: top
      0.60+, average 0.50 to 0.56, bad under 0.46; `human` tallies them): per tier the weighted
      mean lift, the mean absolute gap and the correlation of per-card lifts over the cards with
      `--min-games` (default 100) in hand in both bots' games; for the `--dir` bot which tier's
      lift is closest per card; its shortfalls and overperformances against top players with
      95% intervals, and the cards where it is below even bad players. Writes `<dir>/tiers.txt`.
      `--baseline` is optional (a second bot's `games.bin` directory).

  Data from 17lands.com, CC BY 4.0.
  """

  use Mix.Task

  alias Doppelgang.{Card, CardGap, Game, SeventeenLands}

  @switches [
    games: :integer,
    workers: :integer,
    seed: :integer,
    agent: :string,
    dir: :string,
    min_games: :integer,
    card: :string,
    human: :string,
    show: :integer,
    baseline: :string
  ]

  @impl Mix.Task
  def run(args) do
    {opts, [command, set], _} = OptionParser.parse(args, strict: @switches)
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    Doppelgang.MemoryWatchdog.ensure_started()
    {:ok, _} = Application.ensure_all_started(:exla)
    set = String.downcase(set)
    dir = Keyword.get(opts, :dir, "data/card_gap/#{set}")

    case command do
      "human" -> human(set)
      "play" -> play(set, dir, opts)
      "report" -> report(set, dir, opts)
      "tiers" -> tiers(set, dir, opts)
      "trace" -> trace(set, opts)
      other -> Mix.raise("unknown command #{inspect(other)}; human, play or report")
    end
  end

  ## Human baseline

  defp lands_file(set), do: "data/17lands/#{set}_decks.etf"
  defp lift_file(set), do: "data/17lands/#{set}_card_lift.etf"

  defp human(set) do
    blob = lands_file(set) |> File.read!() |> :erlang.binary_to_term()
    top = Enum.filter(blob.decks, &SeventeenLands.top?(&1, 0.6, 50.0))

    {tiers, tier_sizes} = CardGap.tier_tallies(blob.decks, blob.names)

    tallies = %{
      tiers: tiers,
      tier_sizes: tier_sizes,
      top: CardGap.human_tally(top, blob.names),
      all: CardGap.human_tally(blob.decks, blob.names),
      top_games: Enum.sum(Enum.map(top, & &1.games)),
      all_games: Enum.sum(Enum.map(blob.decks, & &1.games)),
      top_decks: length(top),
      all_decks: length(blob.decks)
    }

    File.write!(lift_file(set), :erlang.term_to_binary(tallies, compressed: 6))

    info(
      "top players #{tallies.top_decks} decks, #{tallies.top_games} games; " <>
        "all #{tallies.all_decks} decks, #{tallies.all_games} games; wrote #{lift_file(set)}"
    )

    for {t, s} <- tier_sizes, do: info("tier #{t}: #{s.decks} decks, #{s.games} games")
  end

  ## Games between trophy decks

  defp trophy_decks(set) do
    blob = lands_file(set) |> File.read!() |> :erlang.binary_to_term()
    names = List.to_tuple(blob.names)

    for d <- blob.decks,
        d.wins >= 7 and d.build == 0,
        deck = Enum.flat_map(d.cards, fn {i, k} -> List.duplicate(elem(names, i), k) end),
        length(deck) == 40 and Enum.all?(deck, &Card.card?/1),
        do: deck
  end

  defp play(set, dir, opts) do
    File.mkdir_p!(dir)
    games = Keyword.get(opts, :games, 4000)
    workers = Keyword.get(opts, :workers, Doppelgang.Workers.default())
    seed = Keyword.get(opts, :seed, 1)
    agent = agent(Keyword.get(opts, :agent, "rules"))
    path = Path.join(dir, "games.bin")
    done = if File.exists?(path), do: length(read_games(path)), else: 0
    decks = set |> trophy_decks() |> List.to_tuple()
    info("#{tuple_size(decks)} playable trophy decks; #{done} games already played")

    {micros, count} =
      :timer.tc(fn ->
        done..(games - 1)//1
        |> Task.async_stream(&play_one(decks, agent, seed + &1, &1),
          max_concurrency: workers,
          timeout: 120_000,
          on_timeout: :kill_task,
          ordered: false
        )
        |> Enum.reduce(0, fn
          {:ok, {:ok, game}}, n ->
            append(path, game)
            if rem(n + 1, 200) == 0, do: info("#{done + n + 1} games"), else: nil
            n + 1

          {:ok, {:crash, message}}, n ->
            info("crash: #{message}")
            n

          _, n ->
            info("timeout")
            n
        end)
      end)

    info("played #{count} games in #{div(micros, 1_000_000)} s into #{path}")
  end

  defp play_one(decks, {module, agent_opts}, seed, i) do
    :rand.seed(:exsss, {seed, i, 7})
    a = :rand.uniform(tuple_size(decks)) - 1
    b = :rand.uniform(tuple_size(decks)) - 1
    deck_a = elem(decks, a)
    deck_b = elem(decks, b)
    # Deck a sits in seat 0 in even games, seat 1 in odd ones.
    list = if rem(i, 2) == 0, do: [deck_a, deck_b], else: [deck_b, deck_a]

    agents = [
      {module, Keyword.put(agent_opts, :seed, seed * 2)},
      {module, Keyword.put(agent_opts, :seed, seed * 2 + 1)}
    ]

    try do
      %{result: result, state: state} =
        Game.play(list, agents, seed: seed, max_decisions: 20_000)

      {:ok,
       %{
         decks: list,
         seen: for(p <- 0..1, do: CardGap.seen(state, p, Enum.at(list, p))),
         winner: result.winner,
         turns: result.turn,
         first: hd(state.order)
       }}
    rescue
      e -> {:crash, Exception.message(e)}
    end
  end

  defp append(path, game) do
    bin = :erlang.term_to_binary(game)
    File.write!(path, <<byte_size(bin)::32, bin::binary>>, [:append])
  end

  defp read_games(path) do
    path |> File.read!() |> chunks([])
  end

  defp chunks(<<size::32, bin::binary-size(size), rest::binary>>, acc),
    do: chunks(rest, [:erlang.binary_to_term(bin) | acc])

  defp chunks(_, acc), do: Enum.reverse(acc)

  @doc false
  # `champion+key=value,key=value` adds options to the champion's (`tactics=wipe|alpha` is a
  # list; `tactics=all` every tactic of `Doppelgang.Agents.Tactics`).
  def agent("champion+" <> extra) do
    {module, opts} = agent("champion")
    {module, Keyword.merge(opts, extra_options(extra))}
  end

  def agent("champion"), do: {Doppelgang.Agents.Rules, Doppelgang.Champion.opts(:fdn)}

  def agent("champion:" <> dir),
    do: {Doppelgang.Agents.Rules, Doppelgang.Champion.opts(:fdn, dir)}

  def agent(spec) do
    [name | rest] = String.split(spec, ":", parts: 2)

    module =
      case name do
        "rules" -> Doppelgang.Agents.Rules
        "exchange" -> Doppelgang.Agents.Exchange
        "search" -> Doppelgang.Agents.Search
        other -> Module.concat([other])
      end

    Code.ensure_loaded!(module)

    opts =
      for pair <- rest |> Enum.join() |> String.split(",", trim: true) do
        [key, value] = String.split(pair, "=")
        {String.to_existing_atom(key), parse_value(value)}
      end

    {module, opts}
  end

  @doc false
  def extra_options(extra) do
    Code.ensure_loaded!(Doppelgang.Agents.Rules)

    for pair <- String.split(extra, ",", trim: true) do
      [key, value] = String.split(pair, "=")
      {String.to_existing_atom(key), parse_extra(key, value)}
    end
  end

  defp parse_extra("tactics", "all"), do: :all

  defp parse_extra("tactics", value),
    do: value |> String.split("|", trim: true) |> Enum.map(&String.to_existing_atom/1)

  defp parse_extra(_key, value), do: parse_value(value)

  defp parse_value(v) do
    case {Integer.parse(v), Float.parse(v)} do
      {{n, ""}, _} -> n
      {_, {x, ""}} -> x
      _ when v in ["true", "false"] -> v == "true"
      _ -> String.to_existing_atom(v)
    end
  end

  ## Trace

  defp trace(set, opts) do
    card = Keyword.fetch!(opts, :card)
    {module, agent_opts} = agent(Keyword.get(opts, :agent, "rules"))
    games = Keyword.get(opts, :games, 4)
    seed = Keyword.get(opts, :seed, 1)
    decks = set |> trophy_decks() |> Enum.filter(&(card in &1)) |> Enum.shuffle()
    all = trophy_decks(set)

    for {deck, i} <- decks |> Enum.take(games) |> Enum.with_index() do
      other = Enum.random(all)
      info("== game #{i + 1}, #{card} in seat 0")
      decks = [deck, other]
      state = Doppelgang.new(decks, seed: seed + i)

      seats =
        Map.new(0..1, fn p ->
          known = [deck: Enum.at(decks, p), opponent_deck: Enum.at(decks, 1 - p)]
          {p, {module, module.init(p, Keyword.merge(known, [seed: seed + i] ++ agent_opts))}}
        end)

      try do
        trace_loop(state, seats, card, nil)
      rescue
        e -> info("   crash: #{Exception.message(e)}")
      end
    end

    :ok
  end

  defp trace_loop(state, seats, card, last) do
    case Doppelgang.decision(state) do
      nil ->
        info("   result #{inspect(Doppelgang.result(state))}")

      decision ->
        {module, agent} = Map.fetch!(seats, decision.player)
        {action, agent} = module.choose(Doppelgang.view(state, decision.player), decision, agent)
        last = note(state, decision, action, card, last)
        {:ok, state} = Doppelgang.act(state, action)
        trace_loop(state, Map.put(seats, decision.player, {module, agent}), card, last)
    end
  end

  # Prints a decision of seat 0 that involves the card. Passes with it in hand and the mana to
  # cast it print once per turn.
  defp note(state, %{player: 0, kind: kind} = decision, action, card, last) do
    me = state.players[0]
    in_hand = Enum.find(me.hand, &(&1.card.name == card))
    where = "T#{state.turn} #{state.step}"

    lands =
      Enum.count(
        state.battlefield,
        &(&1.controller == 0 and Card.land?(&1.card) and not &1.tapped)
      )

    named = fn id -> id && (find(state, id) || %{card: %{name: "?"}}).card.name end

    cond do
      kind == :priority and action == :pass and in_hand != nil and
          lands >= Card.mana_value(in_hand.card) ->
        if last == state.turn do
          last
        else
          info(
            "   #{where} pass holding #{card}, #{lands} untapped lands, hand #{hand(me)}; #{board(state)}"
          )

          state.turn
        end

      kind == :priority and match?({tag, _} when tag in [:cast, :activate, :play_land], action) and
          named.(elem(action, 1)) == card ->
        info("   #{where} #{inspect(action)} #{card}, #{lands} untapped lands, #{board(state)}")

        last

      kind == :priority and tuple_size_at_least(action, 2) and named.(elem(action, 1)) == card ->
        info("   #{where} #{inspect(action)} (#{card})")
        last

      kind == :target and state.pending != nil and match?({:casting, 0, _, _, _}, state.pending) and
          named.(elem(state.pending, 2)) == card ->
        info(
          "   #{where} target #{describe(state, action)} of #{inspect(Enum.map(decision.options, &describe(state, &1)))}"
        )

        last

      true ->
        last
    end
  end

  defp note(_, _, _, _, last), do: last

  # Life totals and the creatures on each side, as name power/toughness (t = tapped).
  defp board(state) do
    side = fn p ->
      state.battlefield
      |> Enum.filter(&(&1.controller == p and Card.creature?(&1.card)))
      |> Enum.map_join(" ", fn o ->
        "#{o.card.name} #{Doppelgang.Characteristics.power(state, o)}/#{Doppelgang.Characteristics.toughness(state, o)}#{if o.tapped, do: "t"}"
      end)
    end

    "life #{state.players[0].life}-#{state.players[1].life}; mine [#{side.(0)}] theirs [#{side.(1)}]"
  end

  defp tuple_size_at_least(t, n), do: is_tuple(t) and tuple_size(t) >= n

  defp hand(player), do: player.hand |> Enum.map(& &1.card.name) |> Enum.join(", ")

  defp find(state, id) do
    Enum.find(state.battlefield, &(&1.id == id)) ||
      Enum.find(state.stack, &(&1.id == id)) ||
      Enum.find_value(state.players, fn {_, p} ->
        Enum.find(p.hand ++ p.graveyard ++ p.exile, &(&1.id == id))
      end)
  end

  defp describe(state, {:target, {:permanent, id}}),
    do:
      "#{(find(state, id) && find(state, id).card.name) || "?"} (#{find(state, id) && find(state, id).controller})"

  defp describe(_, {:target, {:player, p}}), do: "player #{p}"

  defp describe(state, {:target, {:spell, id}}),
    do: "spell #{(find(state, id) && find(state, id).card.name) || "?"}"

  defp describe(_, other), do: inspect(other)

  ## Report

  defp report(set, dir, opts) do
    human = lift_file(set) |> File.read!() |> :erlang.binary_to_term()
    which = if Keyword.get(opts, :human, "top") == "all", do: :all, else: :top
    games = read_games(Path.join(dir, "games.bin"))
    min = Keyword.get(opts, :min_games, 200)
    show = Keyword.get(opts, :show, 15)
    engine = CardGap.engine_tally(games)
    gaps = CardGap.gaps(human[which], engine, min)
    kinds = CardGap.by_kind(gaps)
    mean = CardGap.mean_gap(gaps)

    wins = Enum.count(games, &(&1.winner != nil))

    header =
      "#{length(games)} games (#{wins} decided), #{length(gaps)} cards with #{min}+ games in hand; " <>
        "human baseline: #{which} players, #{if which == :all, do: human.all_games, else: human.top_games} games"

    text =
      [
        header,
        "",
        "Biggest shortfalls (engine lift minus human lift, percentage points, 95% interval):",
        rows(Enum.take(gaps, show)),
        "",
        "Biggest overperformers:",
        rows(gaps |> Enum.reverse() |> Enum.take(show)),
        "",
        "Mean gap over all cards #{pp(mean)}; card kinds below, gap and gap relative to that mean " <>
          "(weighted by games in hand):",
        kind_rows(kinds, mean)
      ]
      |> Enum.join("\n")

    File.write!(Path.join(dir, "report.txt"), text <> "\n")
    info(text)
  end

  ## Tiers

  @tiers [:top, :average, :bad]

  defp tiers(set, dir, opts) do
    human = lift_file(set) |> File.read!() |> :erlang.binary_to_term()

    unless Map.has_key?(human, :tiers),
      do: Mix.raise("run `human #{set}` first (no tier tallies)")

    min = Keyword.get(opts, :min_games, 100)
    show = Keyword.get(opts, :show, 8)

    bots =
      [{"champion (#{dir})", dir}] ++
        if(opts[:baseline], do: [{"baseline (#{opts[:baseline]})", opts[:baseline]}], else: [])

    tallies =
      for {label, d} <- bots do
        games = read_games(Path.join(d, "games.bin"))
        {label, length(games), CardGap.engine_tally(games)}
      end

    common =
      tallies
      |> Enum.map(fn {_, _, t} -> for({c, e} <- t, e.gih_n >= min, do: c) |> MapSet.new() end)
      |> Enum.reduce(&MapSet.intersection/2)

    sizes =
      Enum.map_join(@tiers, "; ", fn t ->
        "#{t} #{human.tier_sizes[t].decks} decks/#{human.tier_sizes[t].games} games"
      end)

    head = [
      "Lift = win rate in hand minus win rate not seen. Cards with #{min}+ games in hand for every bot: #{MapSet.size(common)}.",
      "Tiers by player win-rate bucket: #{sizes}.",
      "Data from 17lands.com, CC BY 4.0.",
      ""
    ]

    sections =
      for {{label, n, engine}, i} <- Enum.with_index(tallies) do
        {per_tier, rows} = CardGap.tier_compare(human.tiers, engine, min, common)

        if i == 0,
          do: primary(label, n, per_tier, rows, human, engine, min, show),
          else: summary(label, n, per_tier)
      end

    text = Enum.join(head ++ List.flatten(sections), "\n")
    File.write!(Path.join(dir, "tiers.txt"), text <> "\n")
    info(text)
  end

  defp summary(label, n, per_tier) do
    ["#{label}: #{n} games", tier_table(per_tier), ""]
  end

  defp tier_table(per_tier) do
    for t <- @tiers do
      p = per_tier[t]

      "  vs #{String.pad_trailing(Atom.to_string(t), 8)} bot lift #{pp(p.bot)} tier lift #{pp(p.human)} " <>
        "mean |gap| #{pp(p.mean_abs, false)} correlation #{if p.corr, do: Float.round(p.corr, 2), else: "n/a"} (#{p.cards} cards)"
    end
  end

  defp primary(label, n, per_tier, rows, human, engine, min, show) do
    closest = Enum.frequencies_by(rows, & &1.closest)

    gaps =
      CardGap.gaps(human.tiers.top, engine, min)
      |> Enum.filter(&(&1.card in Enum.map(rows, fn r -> r.card end)))

    bad_gaps =
      CardGap.gaps(human.tiers.bad, engine, min)
      |> Enum.filter(&(&1.card in Enum.map(rows, fn r -> r.card end)))

    below_bad = Enum.filter(bad_gaps, &(&1.gap < 0))
    sure_below = Enum.filter(below_bad, &(&1.gap + &1.ci < 0))

    [
      "#{label}: #{n} games",
      tier_table(per_tier),
      "",
      "Closest tier per card (#{length(rows)} cards): " <>
        Enum.map_join(@tiers, ", ", fn t -> "#{t} #{Map.get(closest, t, 0)}" end),
      "",
      "Biggest shortfalls vs top players (percentage points, 95% interval):",
      rows(Enum.take(gaps, show)),
      "",
      "Biggest overperformers vs top players:",
      rows(gaps |> Enum.reverse() |> Enum.take(show)),
      "",
      "Cards below even bad players: #{length(below_bad)} of #{length(bad_gaps)} by point estimate, " <>
        "#{length(sure_below)} clearly (95% interval below zero; listed):",
      Enum.map_join(sure_below, "\n", fn g ->
        "  #{String.pad_trailing(g.card, 28)} bot #{pp(g.engine.lift)} bad #{pp(g.human.lift)} gap #{pp(g.gap)} +-#{pp(g.ci, false)}"
      end),
      ""
    ]
  end

  defp rows(gaps) do
    Enum.map_join(gaps, "\n", fn g ->
      "  #{String.pad_trailing(g.card, 28)} human #{pp(g.human.lift)} (#{g.human.gih_n}) " <>
        "engine #{pp(g.engine.lift)} (#{g.engine.gih_n}) gap #{pp(g.gap)} +-#{pp(g.ci, false)}"
    end)
  end

  defp kind_rows(kinds, mean) do
    kinds
    |> Enum.filter(fn {_, k} -> k.cards >= 4 end)
    |> Enum.sort_by(fn {_, k} -> k.gap end)
    |> Enum.map_join("\n", fn {kind, k} ->
      "  #{String.pad_trailing(kind, 20)} #{String.pad_leading(Integer.to_string(k.cards), 3)} cards " <>
        "#{pp(k.gap)} +-#{pp(k.ci, false)}  relative #{pp(k.gap - mean)}"
    end)
  end

  defp pp(x, sign? \\ true) do
    v = Float.round(100 * x, 1)
    s = if sign? and v >= 0, do: "+", else: ""
    "#{s}#{v}"
  end

  defp info(text), do: Mix.shell().info(text)
end
