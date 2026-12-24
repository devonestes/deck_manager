defmodule Mix.Tasks.Doppelgang.TuneDecks do
  @shortdoc "Improve the constructed decks one playset at a time against the field"

  @moduledoc """
      mix doppelgang.tune_decks --rounds 3 --out decks.exs
      mix doppelgang.tune_decks --decks WU,UR --screen 40 --confirm 200

  Hill-climbs each constructed deck (`Doppelgang.Decks`) against the other
  nine, one change at a time, with rule-based agents on both sides. A
  deck's score is its win rate against the field (draws count half), seats
  alternating.

  A deck's neighbours are every list one change away: one spell's four
  copies swapped for four of another card of its colours; four copies cut
  for four more basics (more lands) or added in place of four basics
  (fewer); a second fetch land in place of four basics, or not. Every
  neighbour is screened with `--screen` games against each opponent (60);
  the `--top` best (6) and the current list then play `--confirm` games
  against each (300), with fresh shuffles that all of them share. The best
  replaces the current list if it scores at least `--margin` (0.01)
  higher. Decks are tuned in turn, each against the others' latest lists,
  for `--rounds` rounds (3) or until a round changes nothing.

  The lists are written to `--out` after every change, as an Elixir term
  `%{name => [{card, copies}]}`. `--workers` (one for each core) games run at once.
  """

  use Mix.Task

  alias Doppelgang.{Card, Decks, Game}
  alias Doppelgang.Agents.Rules

  @switches [
    rounds: :integer,
    screen: :integer,
    confirm: :integer,
    top: :integer,
    margin: :float,
    workers: :integer,
    decks: :string,
    out: :string,
    seed: :integer
  ]

  @impl Mix.Task
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: @switches)
    Mix.Task.run("app.start")

    config = %{
      rounds: Keyword.get(opts, :rounds, 3),
      screen: Keyword.get(opts, :screen, 60),
      confirm: Keyword.get(opts, :confirm, 300),
      top: Keyword.get(opts, :top, 6),
      margin: Keyword.get(opts, :margin, 0.01),
      workers: Keyword.get(opts, :workers, Doppelgang.Workers.default()),
      out: opts[:out],
      seed: Keyword.get(opts, :seed, 1)
    }

    tuned = opts |> Keyword.get(:decks, Enum.join(Decks.names(), ",")) |> String.split(",")
    lists = Map.new(Decks.names(), &{&1, from_list(&1, Decks.list(&1))})

    Enum.reduce_while(1..config.rounds, lists, fn round, lists ->
      info("\n== Round #{round}")

      {lists, changed} =
        Enum.reduce(tuned, {lists, 0}, fn name, {lists, changed} ->
          seed =
            config.seed + 1_000_000 * round +
              10_000 * Enum.find_index(Decks.names(), &(&1 == name))

          case tune(name, lists, config, seed) do
            nil ->
              {lists, changed}

            better ->
              lists = Map.put(lists, name, better)
              save(lists, config)
              {lists, changed + 1}
          end
        end)

      info("Round #{round}: #{changed} decks changed")
      if changed == 0, do: {:halt, lists}, else: {:cont, lists}
    end)
    |> report()
  end

  # A deck as the tuner sees it: its spells (four of each) and whether it plays a second fetch.
  defp from_list(name, list) do
    spells = for {card, _} <- list, not Card.land?(Card.get(card)), do: card

    %{
      spells: spells,
      extra_fetch: Enum.any?(list, fn {card, _} -> card == Decks.extra_fetch(name) end)
    }
  end

  defp deck(name, %{spells: spells, extra_fetch: extra}),
    do: name |> Decks.build(spells, extra_fetch: extra) |> Decks.expand()

  defp tune(name, lists, config, seed) do
    current = lists[name]
    field = for {other, l} <- lists, other != name, do: deck(other, l)
    candidates = neighbours(name, current)

    screened =
      score(name, [current | candidates], field, config.screen, seed, config.workers)
      |> Enum.zip([current | candidates])

    [{base_screen, _} | rest] = screened
    top = rest |> Enum.sort_by(&elem(&1, 0), :desc) |> Enum.take(config.top)

    confirmed =
      score(
        name,
        [current | Enum.map(top, &elem(&1, 1))],
        field,
        config.confirm,
        seed + 5_000,
        config.workers
      )

    [base | scores] = confirmed

    {best_score, best} =
      scores |> Enum.zip(Enum.map(top, &elem(&1, 1))) |> Enum.max_by(&elem(&1, 0))

    info(
      "#{name}: #{length(candidates)} neighbours; now #{pct(base)} (screen #{pct(base_screen)}); " <>
        "best #{pct(best_score)}: #{describe(current, best)}"
    )

    if best_score >= base + config.margin, do: best
  end

  @doc false
  def neighbours(name, %{spells: spells} = current) do
    colours = Decks.colours(name)

    pool =
      for card <- Card.known(),
          c = Card.get(card),
          not Card.land?(c),
          Card.castable_with?(c, colours),
          card not in spells,
          do: card

    swaps =
      for out <- spells,
          into <- pool,
          do: %{
            current
            | spells: List.replace_at(spells, Enum.find_index(spells, &(&1 == out)), into)
          }

    cuts =
      if length(spells) > 8,
        do: for(out <- spells, do: %{current | spells: List.delete(spells, out)}),
        else: []

    adds =
      if length(spells) < 10,
        do: for(into <- pool, do: %{current | spells: spells ++ [into]}),
        else: []

    [%{current | extra_fetch: not current.extra_fetch} | swaps ++ cuts ++ adds]
  end

  # Each candidate's win rate against the field, every candidate on the same shuffles.
  defp score(name, candidates, field, games, seed, workers) do
    jobs =
      for {candidate, c} <- Enum.with_index(candidates),
          mine = deck(name, candidate),
          {theirs, o} <- Enum.with_index(field),
          i <- 0..(games - 1),
          do: {c, mine, theirs, seed + 1_000 * o + i, rem(i, 2)}

    jobs
    |> Task.async_stream(&play/1, max_concurrency: workers, timeout: :infinity, ordered: false)
    |> Enum.reduce(%{}, fn {:ok, {c, points}}, acc ->
      Map.update(acc, c, [points], &[points | &1])
    end)
    |> then(fn by_candidate ->
      for c <- 0..(length(candidates) - 1),
          do: Enum.sum(by_candidate[c]) / length(by_candidate[c])
    end)
  end

  defp play({c, mine, theirs, seed, seat}) do
    decks = if seat == 0, do: [mine, theirs], else: [theirs, mine]
    %{result: result} = Game.play(decks, [{Rules, []}, {Rules, []}], seed: seed)

    points =
      case result.winner do
        nil -> 0.5
        ^seat -> 1.0
        _ -> 0.0
      end

    {c, points}
  end

  defp describe(current, best) do
    out = current.spells -- best.spells
    into = best.spells -- current.spells

    fetch =
      if current.extra_fetch != best.extra_fetch,
        do: [if(best.extra_fetch, do: "+second fetch", else: "-second fetch")],
        else: []

    lands =
      cond do
        into == [] and out != [] -> ["+4 basics"]
        out == [] and into != [] -> ["-4 basics"]
        true -> []
      end

    (Enum.map(out, &"-#{&1}") ++ Enum.map(into, &"+#{&1}") ++ lands ++ fetch) |> Enum.join(" ")
  end

  defp save(_lists, %{out: nil}), do: :ok

  defp save(lists, %{out: out}) do
    decks =
      Map.new(lists, fn {name, l} ->
        {name, Decks.build(name, l.spells, extra_fetch: l.extra_fetch)}
      end)

    File.write!(out, inspect(decks, pretty: true, limit: :infinity) <> "\n")
  end

  defp report(lists) do
    info("\n== Final lists")

    for name <- Decks.names() do
      l = lists[name]
      lands = 60 - 4 * length(l.spells)

      info(
        "#{name} (#{lands} lands#{if l.extra_fetch, do: ", two fetches", else: ""}): #{Enum.join(l.spells, ", ")}"
      )
    end
  end

  defp pct(x), do: "#{Float.round(100 * x, 1)}%"
  defp info(msg), do: Mix.shell().info(msg)
end
