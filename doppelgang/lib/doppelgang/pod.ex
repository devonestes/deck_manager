defmodule Doppelgang.Pod do
  @moduledoc """
  One pod of a loop's evaluation or self-play: a draft with chosen drafters in the seats
  (`draft/4`), the decks their builders make (`decks/4`), and the decks' games (`play/5`,
  `round_robin/3`). Everything is seeded; the same seed and drafters give the same pod.
  """

  alias Doppelgang.{Builder, Draft, Drafter, Personality, Trophy}

  @doc "The draft of pod `seed`: `drafters` is `%{seat => drafter}` (`Doppelgang.Drafter`); `forced` as for `Draft.run/2`. Every seat is somebody (`Doppelgang.Personality`) but those that are `exact`."
  def draft(ctx, seed, drafters, forced \\ %{}) do
    drafters =
      Map.new(drafters, fn {seat, d} -> {seat, Personality.give(lean(ctx, d), {seed, seat})} end)

    Draft.run(
      ctx.source,
      [seed: seed, values: ctx.values, forced: forced] ++ Drafter.draft_opts(drafters)
    )
  end

  @doc "The 40-card deck (names) each seat's `builders[seat]` makes of its picks."
  def decks(ctx, drafts, builders, _opts \\ []) do
    Map.new(drafts, fn %{seat: seat, picks: picks} ->
      {seat,
       Builder.build(
         lean_builder(ctx, Builder.specialise(builders[seat], picks)),
         picks,
         ctx.values
       )}
    end)
  end

  # A drafter or builder whose options say to lean by the environment's archetype set
  # (`:lean`, `:strength`) does, with the set's table (`Doppelgang.TrainEnv.lean/2`), unless it
  # already carries a lean of its own.
  defp lean(ctx, %{kind: :heuristic, params: p} = d) do
    if ctx.archetypes != nil and not Map.has_key?(d, :lean) and
         (p[:lean] || 0.0) + (p[:strength] || 0.0) > 0,
       do: Drafter.leaning(d, Doppelgang.TrainEnv.lean(ctx, p)),
       else: d
  end

  defp lean(_ctx, d), do: d

  defp lean_builder(ctx, %{params: p, lean: nil} = b) do
    if ctx.archetypes != nil and (p[:lean] || 0.0) > 0,
      do: %{b | lean: Doppelgang.TrainEnv.lean(ctx, lean: p[:lean])},
      else: b
  end

  defp lean_builder(_ctx, b), do: b

  @doc "`a` (names) against `b`: `:win`, `:loss`, `:draw`, `:crash` or `:timeout` for `a`; `a` goes first when `first` is 0."
  def play(ctx, a, b, seed, first) do
    Trophy.play(
      a,
      Keyword.put(ctx.play, :perturb_seed, seed * 4),
      b,
      Keyword.put(ctx.play, :perturb_seed, seed * 4 + 1),
      seed,
      first
    )
  end

  @doc """
  Every pair of `decks` (`%{seat => names}`) once, who goes first alternating:
  `[{first_names, second_names, first_won?, result}]`, the two decks of a game in the order they
  played (draws and games that crashed or timed out have no winner and are left out of the
  rows the value network fits: `result` is the first listed deck's result).
  """
  def round_robin(ctx, decks, seed) do
    seats = decks |> Map.keys() |> Enum.sort()

    for {a, i} <- Enum.with_index(seats), b <- Enum.drop(seats, i + 1) do
      first = rem(a + b, 2)
      result = play(ctx, decks[a], decks[b], seed * 100 + a * 10 + b, first)

      {first_deck, second_deck, mine} =
        if first == 0, do: {a, b, result}, else: {b, a, flip(result)}

      {decks[first_deck], decks[second_deck], mine == :win, mine}
    end
  end

  defp flip(:win), do: :loss
  defp flip(:loss), do: :win
  defp flip(other), do: other
end
