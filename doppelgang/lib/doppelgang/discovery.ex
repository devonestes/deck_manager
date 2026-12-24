defmodule Doppelgang.Discovery do
  @moduledoc """
  Finds an environment's good and bad decks by self-play, for environments with no human
  results (a cube, a set without 17lands data): the bots draft pods (`Doppelgang.Draft`) and
  build their decks (`Doppelgang.Deckbuilder`), then the decks play a Swiss tournament with
  an agent, every pairing a mirrored pair of games (decks and seats swapped). The top share
  by points are the environment's trophy decks and the bottom share its low decks, in the
  shape `Doppelgang.Trophy.decks/2` gives, split into train and eval by deck id.

  Nothing here names an environment: the draft source, the card ratings and the cards come
  from `Doppelgang.Environment`.
  """

  alias Doppelgang.{Companion, Deckbuilder, Draft, Environment, Trophy, Value}

  @doc """
  `%{trophy: %{train:, eval:}, low: %{...}}`, each deck `%{id:, cards: [names], wins:, games:}`
  (`wins` the points won in `games` games, a draw half).

  Options: `:pods` (drafts of 8, default 100), `:rounds` (Swiss rounds, default 7), `:share`
  (of the decks kept as trophy and as low, default 0.2), `:workers`, `:seed`, `:agent` (agent
  options that play the tournament; default today's agent), `:say` (progress function).
  """
  def decks(env, opts \\ []) do
    env = if is_atom(env), do: env, else: Environment.parse!(env)
    say = Keyword.get(opts, :say, fn _ -> :ok end)
    pods = Keyword.get(opts, :pods, 100)
    rounds = Keyword.get(opts, :rounds, 7)
    share = Keyword.get(opts, :share, 0.2)
    seed = Keyword.get(opts, :seed, 4242)
    workers = Keyword.get(opts, :workers, Doppelgang.Workers.default())

    agent =
      Keyword.get_lazy(opts, :agent, fn ->
        [consider_model: Value.load("priv/value_model.etf")]
      end)

    decks = drafted(env, pods, seed, workers)

    say.(
      "deck discovery (#{env}): #{length(decks)} decks from #{pods} pods; #{rounds} Swiss rounds"
    )

    scored = swiss(decks, agent, rounds, seed, workers)
    keep = max(round(share * length(scored)), 1)
    ranked = Enum.sort_by(scored, &{-points(&1), :erlang.phash2({&1.id, :rank})})
    trophy = Enum.take(ranked, keep)
    low = ranked |> Enum.take(-keep) |> Enum.reverse()

    say.(
      "deck discovery: trophy decks score #{avg(trophy)} of #{rounds * 2} games on average, " <>
        "low decks #{avg(low)}, #{length(scored)} decks overall #{avg(scored)}"
    )

    %{trophy: Trophy.split(trophy), low: Trophy.split(low)}
  end

  defp points(d), do: d.wins / max(d.games, 1)

  defp avg(decks),
    do: Float.round(Enum.sum(Enum.map(decks, & &1.wins)) / max(length(decks), 1), 2)

  # Every seat's deck of `pods` drafts that is a legal 40 cards.
  defp drafted(env, pods, seed, workers) do
    source = Environment.source(env)
    values = Environment.values(env, Environment.cards(source))

    1..pods
    |> Task.async_stream(
      fn p ->
        try do
          source
          |> Draft.run(seed: seed * 1000 + p, values: values)
          |> Enum.flat_map(fn s ->
            cards = s.picks |> Deckbuilder.build(values) |> Deckbuilder.decklist()

            if length(Companion.starting(cards)) >= 40,
              do: [%{id: "s#{p}-#{s.seat}", cards: cards}],
              else: []
          end)
        rescue
          e ->
            Doppelgang.CrashLog.record(:crash, e, __STACKTRACE__, %{where: {:discovery, p}})
            []
        end
      end,
      max_concurrency: workers,
      timeout: :infinity
    )
    |> Enum.flat_map(fn {:ok, decks} -> decks end)
  end

  # Round 1 pairs the decks at random; later rounds pair neighbours by points so far. A
  # pairing is two games, each deck first once.
  defp swiss(decks, agent, rounds, seed, workers) do
    start = Enum.map(decks, &Map.merge(&1, %{wins: 0.0, games: 0}))

    Enum.reduce(1..rounds, start, fn round, table ->
      ordered =
        Enum.sort_by(table, &{-points(&1), :erlang.phash2({&1.id, round, seed})})

      pairs = ordered |> Enum.chunk_every(2, 2, :discard)
      results = play_round(pairs, agent, seed * 100 + round, workers)

      gained =
        Enum.reduce(results, %{}, fn {a, b, pa, pb}, acc ->
          acc |> Map.update(a, pa, &(&1 + pa)) |> Map.update(b, pb, &(&1 + pb))
        end)

      Enum.map(table, fn d ->
        case Map.fetch(gained, d.id) do
          {:ok, pts} -> %{d | wins: d.wins + pts, games: d.games + 2}
          :error -> d
        end
      end)
    end)
  end

  defp play_round(pairs, agent, seed, workers) do
    pairs
    |> Enum.with_index()
    |> Task.async_stream(
      fn {[a, b], i} ->
        s = seed * 100_000 + i
        one = Trophy.play(a.cards, agent, b.cards, agent, s, 0)
        two = Trophy.play(b.cards, agent, a.cards, agent, s, 0)
        pa = Trophy.points(one) + (1.0 - Trophy.points(two))
        {a.id, b.id, pa, 2.0 - pa}
      end,
      max_concurrency: workers,
      timeout: :infinity
    )
    |> Enum.map(fn {:ok, r} -> r end)
  end
end
