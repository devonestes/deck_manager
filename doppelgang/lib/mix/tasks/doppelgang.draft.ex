defmodule Mix.Tasks.Doppelgang.Draft do
  @shortdoc "Draft the pauper cube with bots, build decks, and play them off"

  @moduledoc """
      mix doppelgang.draft
      mix doppelgang.draft --seed 7 --games 4
      mix doppelgang.draft --games 0 --lists
      mix doppelgang.draft --heuristic
      mix doppelgang.draft --cube on_a_stick

  Eight bots draft the pauper cube (`Doppelgang.Cube`, three packs of 15,
  picking by `Doppelgang.Rating.values/1`: the heuristic with what drafts
  have taught added; `--heuristic` for the heuristic alone), each builds a 40-card deck
  (`Doppelgang.Deckbuilder`), and the decks play a round robin with the
  rule-based agent: `--games` games for each pair of decks (default 2,
  seats alternating; 0 to only draft and build). `--seed` makes it
  repeatable; `--lists` prints each deck's cards. `--cube` drafts another
  cube (`Doppelgang.Cube.cubes/0`, e.g. `on_a_stick`); one the engine plays
  fewer than 360 cards of has them repeated to fill the packs
  (`Doppelgang.Cube.pool/2`).
  """

  use Mix.Task

  alias Doppelgang.{Cube, Deckbuilder, Draft, Game, Rating}
  alias Doppelgang.Agents.Rules

  @switches [
    seed: :integer,
    games: :integer,
    lists: :boolean,
    heuristic: :boolean,
    cube: :string
  ]

  @impl Mix.Task
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: @switches)
    Mix.Task.run("app.start")

    seed = Keyword.get(opts, :seed, 1)
    games = Keyword.get(opts, :games, 2)
    cards = opts |> Keyword.get(:cube, "pauper") |> Cube.parse!() |> Cube.pool()
    values = if opts[:heuristic], do: Rating.heuristic(cards), else: Rating.values(cards)

    decks =
      for seat <- Draft.run(cards, seed: seed, values: values),
          do: Deckbuilder.build(seat.picks, values)

    info("Draft #{seed}: eight decks\n")

    for {deck, i} <- Enum.with_index(decks) do
      info("  #{i}  #{colours(deck)}  #{summary(deck)}")
      if opts[:lists], do: info(list(deck))
    end

    if games > 0, do: round_robin(decks, games, seed)
  end

  defp round_robin(decks, games, seed) do
    lists = decks |> Enum.map(&Deckbuilder.decklist/1) |> List.to_tuple()

    plays =
      for a <- 0..7, b <- (a + 1)..7//1, g <- 1..games do
        # Seats alternate; each game has its own seed.
        if rem(g, 2) == 1,
          do: {a, b, seed * 100_000 + a * 1000 + b * 10 + g},
          else: {b, a, seed * 100_000 + a * 1000 + b * 10 + g}
      end

    results =
      plays
      |> Task.async_stream(
        fn {first, second, game_seed} ->
          %{result: result} =
            Game.play([elem(lists, first), elem(lists, second)], [{Rules, []}, {Rules, []}],
              seed: game_seed
            )

          case result[:winner] do
            0 -> {first, second}
            1 -> {second, first}
            nil -> {:draw, first, second}
          end
        end,
        timeout: :infinity,
        ordered: false
      )
      |> Enum.map(fn {:ok, r} -> r end)

    records =
      Enum.reduce(results, Map.new(0..7, &{&1, {0, 0, 0}}), fn
        {:draw, a, b}, acc ->
          acc
          |> Map.update!(a, fn {w, l, d} -> {w, l, d + 1} end)
          |> Map.update!(b, fn {w, l, d} -> {w, l, d + 1} end)

        {winner, loser}, acc ->
          acc
          |> Map.update!(winner, fn {w, l, d} -> {w + 1, l, d} end)
          |> Map.update!(loser, fn {w, l, d} -> {w, l + 1, d} end)
      end)

    info("\nRound robin, #{games} games a pair (rule-based agents):\n")

    records
    |> Enum.sort_by(fn {_, {w, _, d}} -> -(w + d / 2) end)
    |> Enum.each(fn {i, {w, l, d}} ->
      info("  #{i}  #{colours(Enum.at(decks, i))}  #{w}-#{l}#{if d > 0, do: "-#{d}", else: ""}")
    end)
  end

  defp colours(deck),
    do: deck.colours |> Enum.map_join(&Atom.to_string/1) |> String.pad_trailing(5)

  defp summary(deck) do
    creatures = Enum.count(deck.spells, &Cube.creature?/1)

    "#{creatures} creatures, #{length(deck.spells) - creatures} other spells, #{length(deck.lands) + Enum.sum(Map.values(deck.basics))} lands"
  end

  defp list(deck) do
    deck
    |> Deckbuilder.decklist()
    |> Enum.frequencies()
    |> Enum.sort()
    |> Enum.map_join("\n", fn {name, n} -> "       #{n} #{name}" end)
  end

  defp info(text), do: Mix.shell().info(text)
end
