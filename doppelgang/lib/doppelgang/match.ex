defmodule Doppelgang.Match do
  @moduledoc """
  Plays one agent against another over many games and reports how often the
  first one wins. The agents swap seats every game, so whatever depends on
  the seat (the coin flip for play or draw) is shared out evenly. Game `i`
  uses seed `seed + i`, so a match is repeatable and two matches with the
  same seed deal the same shuffles.

      Doppelgang.Match.run({Doppelgang.Agents.Rules, []}, {Doppelgang.Agents.Random, []},
        decks: [deck, deck], games: 1000)
  """

  alias Doppelgang.Game

  @type agent :: {module, keyword}

  @doc """
  Options: `decks:` (one per agent, required), `games:` (default 1000),
  `seed:` (default 1), `workers:` (games played at once, default 4).
  """
  @spec run(agent, agent, keyword) :: map
  def run({_, _} = a, {_, _} = b, opts) do
    [deck_a, deck_b] = Keyword.fetch!(opts, :decks)
    games = Keyword.get(opts, :games, 1000)
    seed = Keyword.get(opts, :seed, 1)

    {micros, results} =
      :timer.tc(fn ->
        0..(games - 1)//1
        |> Task.async_stream(&play(a, b, deck_a, deck_b, seed + &1, rem(&1, 2)),
          max_concurrency: Keyword.get(opts, :workers, Doppelgang.Workers.default()),
          timeout: :infinity
        )
        |> Enum.map(fn {:ok, result} -> result end)
      end)

    summarize(results, micros)
  end

  defp play(a, b, deck_a, deck_b, seed, a_seat) do
    {agents, decks} =
      if a_seat == 0,
        do: {[seeded(a, seed, 0), seeded(b, seed, 1)], [deck_a, deck_b]},
        else: {[seeded(b, seed, 0), seeded(a, seed, 1)], [deck_b, deck_a]}

    case Doppelgang.GameGuard.run(fn -> Game.play(decks, agents, seed: seed) end) do
      {:ok, game} ->
        finished(game, a_seat)

      failure ->
        kind =
          if failure == :timeout,
            do: :timeout,
            else: if(failure == :memory, do: :memory, else: :crash)

        Doppelgang.CrashLog.record(kind, nil, [], %{
          deck_a: deck_a,
          deck_b: deck_b,
          agents: agents,
          seed: seed,
          first: a_seat,
          where: :match
        })

        %{outcome: :draw, first?: a_seat == 0, turns: 0, decisions: 0}
    end
  end

  defp finished(%{result: result, state: state, decisions: decisions}, a_seat) do
    outcome =
      case result.winner do
        nil -> :draw
        ^a_seat -> :win
        _ -> :loss
      end

    %{
      outcome: outcome,
      first?: hd(state.order) == a_seat,
      turns: result.turn,
      decisions: decisions
    }
  end

  # Each agent gets its own seed for every game.
  defp seeded({module, opts}, seed, seat), do: {module, Keyword.put(opts, :seed, seed * 2 + seat)}

  defp summarize(results, micros) do
    n = length(results)
    count = fn rs, outcome -> Enum.count(rs, &(&1.outcome == outcome)) end
    {first, second} = Enum.split_with(results, & &1.first?)

    %{
      games: n,
      wins: count.(results, :win),
      losses: count.(results, :loss),
      draws: count.(results, :draw),
      score: score(results),
      first: %{games: length(first), wins: count.(first, :win), score: score(first)},
      second: %{games: length(second), wins: count.(second, :win), score: score(second)},
      mean_turns: mean(results, & &1.turns),
      mean_decisions: mean(results, & &1.decisions),
      ms_per_game: micros / 1000 / max(n, 1)
    }
  end

  @doc """
  The first agent's share of points (a draw is half a point) with a 95%
  Wilson interval, `{rate, low, high}`. Unlike the plain ± formula, it stays
  honest near 0% and 100%.
  """
  def score([]), do: {0.0, 0.0, 1.0}

  def score(results) do
    n = length(results)
    p = Enum.sum(for r <- results, do: %{win: 1.0, draw: 0.5, loss: 0.0}[r.outcome]) / n
    z = 1.96
    centre = (p + z * z / (2 * n)) / (1 + z * z / n)
    margin = z * :math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / (1 + z * z / n)
    {p, max(centre - margin, 0.0), min(centre + margin, 1.0)}
  end

  defp mean(results, f), do: Enum.sum(Enum.map(results, f)) / max(length(results), 1)
end
