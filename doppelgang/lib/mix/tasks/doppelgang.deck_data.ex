defmodule Mix.Tasks.Doppelgang.DeckData do
  @shortdoc "Drafts, builds and plays decks against each other: data for a deck model"
  @moduledoc """
      mix doppelgang.deck_data --drafts 500 --out priv/deck_data
      mix doppelgang.deck_data --drafts 500 --start 1000 --workers 10
      mix doppelgang.deck_data --cube on_a_stick --out priv/deck_data_on_a_stick

  Data for learning what makes a deck strong. Each draft (seeds `--start`
  onwards, default 1) is eight bots drafting the pauper cube (or `--cube`,
  as for `mix doppelgang.draft`); each pool is
  built twice: by `Doppelgang.Deckbuilder` with the ratings, and with the
  ratings randomly scaled (`--noise`, default 0.5, the spread of a
  log-normal factor per card), so the data holds other colours, splashes and
  card choices than the builder's. The sixteen decks then play each other
  `--games` times a pair (default 2, seats alternating) with the rule-based
  agent.

  `--card-model PATH` drafts and builds with that card-value network's
  ratings (`Doppelgang.CardModel.values/3`, at `--scale`, default 2.5) in
  place of `Doppelgang.Rating.values/1`: the data for its next round.

  Each draft is saved as it finishes, `<out>/draft-<seed>.etf`
  (`--out`, default `priv/deck_data`), holding `%{seed, pools, decks,
  games}`: every seat's picks in order (names), each deck (`%{seat, built?,
  colours, cards}` with its 40 names), and each game as `{first, second,
  winner}` (deck indexes; `winner` the deck that won, or nil for a draw or a
  game the engine couldn't finish, whose error is printed).
  Drafts already saved are skipped, so a stopped run can be started again
  with the same options. `--workers` games at once (default all cores).
  """

  use Mix.Task

  alias Doppelgang.{CardModel, Cube, Deckbuilder, Draft, Game, Rating}
  alias Doppelgang.Agents.Rules

  @switches [
    drafts: :integer,
    start: :integer,
    games: :integer,
    noise: :float,
    out: :string,
    workers: :integer,
    cube: :string,
    card_model: :string,
    scale: :float
  ]

  @impl true
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: @switches)
    Mix.Task.run("app.start")

    out = Keyword.get(opts, :out, "priv/deck_data")
    File.mkdir_p!(out)
    start = Keyword.get(opts, :start, 1)
    drafts = Keyword.get(opts, :drafts, 100)
    cards = opts |> Keyword.get(:cube, "pauper") |> Cube.parse!() |> Cube.pool()

    values =
      case opts[:card_model] do
        nil -> Rating.values(cards)
        path -> CardModel.values(CardModel.load(path), cards, scale: opts[:scale] || 2.5)
      end

    config = %{
      games: Keyword.get(opts, :games, 2),
      noise: Keyword.get(opts, :noise, 0.5),
      workers: Keyword.get(opts, :workers, System.schedulers_online())
    }

    for seed <- start..(start + drafts - 1) do
      path = Path.join(out, "draft-#{seed}.etf")

      unless File.exists?(path) do
        {micros, data} = :timer.tc(fn -> draft(seed, cards, values, config) end)
        # Written whole, then renamed, so a stopped run never leaves half a file.
        File.write!(path <> ".tmp", :erlang.term_to_binary(data, [:compressed]))
        File.rename!(path <> ".tmp", path)

        Mix.shell().info(
          "draft #{seed}: #{length(data.games)} games in #{round(micros / 1_000_000)} s"
        )
      end
    end
  end

  defp draft(seed, cards, values, config) do
    seats = Draft.run(cards, seed: seed, values: values)
    rng = :rand.seed_s(:exsss, {seed, 17, 29})

    {noisy, _} =
      Enum.map_reduce(seats, rng, fn _, rng -> scaled(values, config.noise, rng) end)

    builds =
      Enum.flat_map(Enum.zip(seats, noisy), fn {seat, noisy_values} ->
        [
          {seat.seat, true, Deckbuilder.build(seat.picks, values)},
          {seat.seat, false, Deckbuilder.build(seat.picks, noisy_values)}
        ]
      end)

    decks =
      for {seat, built?, deck} <- builds,
          do: %{
            seat: seat,
            built?: built?,
            colours: deck.colours,
            cards: Deckbuilder.decklist(deck)
          }

    lists = decks |> Enum.map(& &1.cards) |> List.to_tuple()
    n = tuple_size(lists)

    plays =
      for a <- 0..(n - 1), b <- (a + 1)..(n - 1)//1, g <- 1..config.games do
        game_seed = seed * 1_000_000 + a * 10_000 + b * 100 + g
        if rem(g, 2) == 1, do: {a, b, game_seed}, else: {b, a, game_seed}
      end

    games =
      plays
      |> Task.async_stream(
        fn {first, second, game_seed} ->
          {first, second,
           winner([elem(lists, first), elem(lists, second)], game_seed, first, second)}
        end,
        max_concurrency: config.workers,
        timeout: :infinity,
        ordered: false
      )
      |> Enum.map(fn {:ok, r} -> r end)

    %{
      seed: seed,
      pools: Enum.map(seats, fn s -> Enum.map(s.picks, & &1.name) end),
      decks: decks,
      games: games
    }
  end

  # The deck that won, or nil for a draw. A game the engine can't finish (it raises) counts
  # as neither's win, and says why, so one bug doesn't stop a long run.
  defp winner(decks, game_seed, first, second) do
    %{result: result} =
      Game.play(decks, [{Rules, []}, {Rules, []}], seed: game_seed, max_decisions: 20_000)

    case result && result[:winner] do
      0 -> first
      1 -> second
      _ -> nil
    end
  rescue
    e ->
      Mix.shell().error(
        "game #{game_seed} raised: #{Exception.message(e) |> String.slice(0, 300)}"
      )

      nil
  end

  # Each card's rating times a log-normal factor.
  defp scaled(values, spread, rng) do
    Enum.map_reduce(values, rng, fn {name, v}, rng ->
      {z, rng} = :rand.normal_s(rng)
      {{name, v * :math.exp(spread * z)}, rng}
    end)
    |> then(fn {pairs, rng} -> {Map.new(pairs), rng} end)
  end
end
