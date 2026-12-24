defmodule Doppelgang.Progress.Eval do
  @moduledoc """
  The games of the progress evaluation (`Doppelgang.Progress`), all on a fixed evaluation set
  so cycles are comparable: pod `i` always has the same seed, a pod that is not reached in the
  time allowed is simply missing, and the pods that are reached are the same ones in every
  cycle.

    * `compare/4`: pipeline `a` against pipeline `b` in shared pods: the eight seats alternate
      between them (swapped on every other pod), each pipeline drafts and builds its own seats,
      and every `a` deck plays the two `b` decks next to it, on the play once and on the draw
      once, with its own play agent. A pod record keeps the decks, what each deck is (archetype
      label, colour pair) and the games, so tables can be recomputed.
    * `fixed_decks/3`: a set of decks drafted and built once by the baseline pipeline and kept.
    * `mirror/4`: the current play agent against the baseline play agent piloting the *same*
      deck, in both seats of every game, so only the pilot differs.

  Games go through `Doppelgang.Trophy.play/6` (the game guard's memory and time limits);
  what crashes is recorded and the game is left out of the counts.
  """

  alias Doppelgang.{Pod, Trophy}
  alias Doppelgang.Progress.{Identity, Pipeline}

  @seed0 5_000_000_000
  @deck_seed0 5_100_000_000

  @doc "The seed of evaluation pod `i`."
  def pod_seed(i), do: @seed0 + i

  @doc """
  One pod: pipeline `a` (`Pipeline.ready/2`'s map) against `b`; `swap` 0 puts `a` in the even
  seats. `classify` maps a deck (names) to `%{label:, pair:}`.
  """
  def pod(ctx, seed, swap, a, b, classify) do
    {a_seats, b_seats} =
      if swap == 0, do: {[0, 2, 4, 6], [1, 3, 5, 7]}, else: {[1, 3, 5, 7], [0, 2, 4, 6]}

    side = Map.merge(Map.new(a_seats, &{&1, :a}), Map.new(b_seats, &{&1, :b}))

    pick = fn seat, key ->
      if side[seat] == :a, do: Map.fetch!(a, key), else: Map.fetch!(b, key)
    end

    # Both are measured as they are.
    drafters = Map.new(0..7, &{&1, Doppelgang.Personality.exact(pick.(&1, :drafter))})
    drafts = Pod.draft(ctx, seed, drafters)
    decks = Pod.decks(ctx, drafts, Map.new(0..7, &{&1, pick.(&1, :builder)}))

    games =
      for c <- a_seats, k <- 0..1 do
        r = rem(c + if(k == 0, do: 1, else: 7), 8)
        first = rem(c + k + swap, 2)
        {c, r, play(a.play, decks[c], b.play, decks[r], seed * 100 + c * 10 + r, first)}
      end

    %{
      seed: seed,
      swap: swap,
      decks: decks,
      side: side,
      info: Map.new(decks, fn {seat, names} -> {seat, classify.(names)} end),
      games: games
    }
  end

  # The result for the first agent (`:win`, `:loss`, `:draw`, `:crash`, `:timeout`).
  defp play(opts_a, deck_a, opts_b, deck_b, seed, first) do
    Trophy.play(
      deck_a,
      Keyword.put(opts_a, :perturb_seed, seed * 4),
      deck_b,
      Keyword.put(opts_b, :perturb_seed, seed * 4 + 1),
      seed,
      first
    )
  end

  @doc """
  Pods `1..max_pods` of `a` against `b`, a batch at a time, until `clock.()` reaches `until`
  (seconds). `opts`: `workers`, `clock`, `until`, `max_pods`, `classify`. Returns the pod
  records in seed order (a pod whose worker crashed is left out).
  """
  def compare(ctx, a, b, opts) do
    workers = Keyword.fetch!(opts, :workers)
    batch = max(workers, 1)
    max_pods = Keyword.get(opts, :max_pods, 150)
    classify = Keyword.fetch!(opts, :classify)

    run_batches(1..max_pods |> Enum.chunk_every(batch), opts, fn chunk ->
      Doppelgang.StageLoop.pmap(chunk, workers, nil, %{stage: :progress, kind: :pod}, fn i ->
        pod(ctx, pod_seed(i), rem(i, 2), a, b, classify)
      end)
      |> Enum.reject(&is_nil/1)
    end)
  end

  defp run_batches(chunks, opts, fun) do
    clock = Keyword.fetch!(opts, :clock)
    until = Keyword.fetch!(opts, :until)

    chunks
    |> Enum.reduce_while([], fn chunk, acc ->
      if clock.() >= until, do: {:halt, acc}, else: {:cont, acc ++ fun.(chunk)}
    end)
  end

  @doc """
  The fixed deck set: `pods` pods of `base` (`Pipeline.ready/2`) in all eight seats, drafted
  and built, no games. `[%{id, cards, pair}]`, interleaved by colour pair so that a prefix of
  the list covers every pair.
  """
  def fixed_decks(ctx, base, opts) do
    pods = Keyword.get(opts, :pods, 16)
    workers = Keyword.fetch!(opts, :workers)

    1..pods
    |> Doppelgang.StageLoop.pmap(workers, [], %{stage: :progress, kind: :decks}, fn i ->
      seed = @deck_seed0 + i
      drafts = Pod.draft(ctx, seed, Map.new(0..7, &{&1, base.drafter}))
      built = Pod.decks(ctx, drafts, Map.new(0..7, &{&1, base.builder}))

      for {seat, cards} <- built,
          do: %{id: "#{seed}-#{seat}", cards: cards, pair: Identity.colour_pair(cards)}
    end)
    |> List.flatten()
    |> interleave()
  end

  @doc false
  def interleave(decks) do
    groups =
      decks
      |> Enum.group_by(& &1.pair)
      |> Enum.sort_by(fn {pair, list} -> {-length(list), pair} end)
      |> Enum.map(&elem(&1, 1))

    most = groups |> Enum.map(&length/1) |> Enum.max(fn -> 0 end)
    for i <- 0..(most - 1)//1, g <- groups, d = Enum.at(g, i), do: d
  end

  @doc """
  The mirror: for each of `decks` (round by round, `rounds` rounds), the current play agent
  `cur` against the baseline's `base` on the same deck, once on the play and once on the draw.
  Returns `[%{id, pair, label, results: [result for cur]}]`, in deck order. `opts`: `workers`,
  `clock`, `until`, `rounds`, `classify`.
  """
  def mirror(ctx, decks, cur, base, opts) do
    workers = Keyword.fetch!(opts, :workers)
    rounds = Keyword.get(opts, :rounds, 4)
    classify = Keyword.fetch!(opts, :classify)
    _ = ctx

    units = for r <- 0..(rounds - 1), {d, j} <- Enum.with_index(decks), do: {r, j, d}

    done =
      run_batches(Enum.chunk_every(units, max(workers * 8, 8)), opts, fn chunk ->
        Doppelgang.StageLoop.pmap(chunk, workers, nil, %{stage: :progress, kind: :mirror}, fn {r,
                                                                                               j,
                                                                                               d} ->
          seed = @seed0 + 2_000_000 + r * 100_000 + j

          for first <- [0, 1] do
            play(cur, d.cards, base, d.cards, seed * 2 + first, first)
          end
          |> then(&{j, d, &1})
        end)
        |> Enum.reject(&is_nil/1)
      end)

    done
    |> Enum.group_by(&elem(&1, 0))
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn {_, [{_, d, _} | _] = rows} ->
      info = classify.(d.cards)

      %{
        id: d.id,
        pair: d.pair,
        label: info.label,
        deck: Map.get(info, :deck),
        results: Enum.flat_map(rows, &elem(&1, 2))
      }
    end)
  end

  @doc """
  The per-deck nets against the field: for each of `decks` that a per-deck net claims (round by
  round), the current play agent `cur` pilots it against another deck of the set (every
  archetype comes up in turn) piloted by `opp`, on the play and on the draw.
  `[%{deck, opp, results}]`: the deck's net label and the opponent's archetype label.
  """
  def field(ctx, decks, cur, opp, opts) do
    workers = Keyword.fetch!(opts, :workers)
    rounds = Keyword.get(opts, :rounds, 4)
    classify = Keyword.fetch!(opts, :classify)
    _ = ctx
    n = length(decks)

    units =
      for r <- 0..(rounds - 1), {d, j} <- Enum.with_index(decks), n > 1 do
        {r, j, d, Enum.at(decks, rem(j * 7 + r * 13 + 1, n))}
      end

    run_batches(Enum.chunk_every(units, max(workers * 8, 8)), opts, fn chunk ->
      Doppelgang.StageLoop.pmap(chunk, workers, nil, %{stage: :progress, kind: :field}, fn {r, j,
                                                                                            d,
                                                                                            o} ->
        label = classify.(d.cards).deck
        seed = @seed0 + 3_000_000 + r * 100_000 + j

        if label do
          %{
            deck: label,
            opp: classify.(o.cards).label,
            results:
              for(first <- [0, 1], do: play(cur, d.cards, opp, o.cards, seed * 2 + first, first))
          }
        end
      end)
      |> Enum.reject(&is_nil/1)
    end)
  end

  @doc "Pipelines' ready maps for `ctx`: a convenience used by `Doppelgang.Progress`."
  def ready(ctx, pipeline), do: Pipeline.ready(ctx, pipeline)

  @doc "Points of a result for the first deck: win 1, draw half, loss 0; nil for a crash or timeout (not counted)."
  def points(:win), do: 1.0
  def points(:draw), do: 0.5
  def points(:loss), do: 0.0
  def points(_), do: nil
end
