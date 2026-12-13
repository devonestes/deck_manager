defmodule Mix.Tasks.Mtg.Play.Paired do
  @shortdoc "Measure a play policy against Forge's AI with paired games"
  @moduledoc """
  Plays real 17Lands decks (a calibration set's `decks.jsonl`) through the
  game runner with paired games: each game twice from the same seed, once
  with Forge's AI deciding everything and once with the policy set for one
  seat. The games are identical until a decision differs, so the change in
  that seat's results measures the policy alone.

      mix mtg.play.paired BLB --policy mulligan --pods 20 --games 4 --workers 6 --probe-turns 1

  Decks are taken in the calibration's fixed shuffled order, in pods of 8;
  every pairing in a pod plays `--games` seeds with the policy on each seat.
  `--probe-turns N` first plays both games only to Forge turn N and skips
  the rest when they haven't diverged (for policies that only act early).
  Rows append to `data/play/paired/<experiment>.<SET>.jsonl` (resumable by
  pod); the summary covers every row in that file.
  """
  use Mix.Task

  alias DeckManager.Play
  alias DeckManager.Sim.Calibration

  @switches [
    policy: :string,
    experiment: :string,
    pods: :integer,
    games: :integer,
    workers: :integer,
    probe_turns: :integer,
    seed: :integer
  ]

  @impl true
  def run(args) do
    case OptionParser.parse(args, strict: @switches) do
      {opts, [set], []} ->
        Mix.Task.run("app.start")
        policy = Keyword.get(opts, :policy, "mulligan")
        experiment = Keyword.get(opts, :experiment, policy)
        path = Path.join(["data", "play", "paired", "#{experiment}.#{set}.jsonl"])
        File.mkdir_p!(Path.dirname(path))

        done =
          if File.exists?(path), do: path |> rows() |> MapSet.new(& &1["pod"]), else: MapSet.new()

        {decks, _} = Calibration.decks(set, Keyword.get(opts, :seed, 0))
        started = System.monotonic_time(:second)

        decks
        |> Enum.chunk_every(8, 8, :discard)
        |> Enum.with_index()
        |> Enum.take(Keyword.get(opts, :pods, 10))
        |> Enum.reject(fn {_, pod} -> pod in done end)
        |> Enum.each(fn {pod_decks, pod} ->
          named = Enum.map(pod_decks, fn {id, d} -> {"d#{id}", d} end)

          {:ok, rows} =
            Play.paired(named, Play.policies(policy),
              games: Keyword.get(opts, :games, 2),
              workers: Keyword.get(opts, :workers, 4),
              probe_turns: opts[:probe_turns],
              seed: 1 + 100_000 * pod
            )

          lines = Enum.map(rows, &(Jason.encode!(Map.put(&1, :pod, pod)) <> "\n"))
          File.write!(path, lines, [:append])
          diverged = Enum.count(rows, & &1.diverged)
          elapsed = div(System.monotonic_time(:second) - started, 60)

          Mix.shell().info(
            "pod #{pod}: #{length(rows)} pairs, #{diverged} diverged (#{elapsed}m)"
          )
        end)

        summary(rows(path))

      _ ->
        Mix.raise(
          "usage: mix mtg.play.paired <SET> [--policy NAME] [--experiment NAME] [--pods N] [--games N] [--workers N] [--probe-turns N]"
        )
    end
  end

  defp rows(path), do: path |> File.stream!() |> Enum.map(&Jason.decode!/1)

  defp summary(rows) do
    played = Enum.filter(rows, & &1["diverged"])
    n = length(played)
    Mix.shell().info("\n#{length(rows)} pairs; the policy changed the game in #{n}")

    if n > 0 do
      d = Enum.map(played, &(win(&1["test"], &1["seat"]) - win(&1["base"], &1["seat"])))
      mean = Enum.sum(d) / n
      var = Enum.sum(Enum.map(d, &((&1 - mean) ** 2))) / max(n - 1, 1)
      se = :math.sqrt(var / n)
      base = Enum.count(played, &(&1["base"] == &1["seat"]))
      test = Enum.count(played, &(&1["test"] == &1["seat"]))

      Mix.shell().info(
        "in those games the policy's seat won #{pct(test, n)} with the policy vs #{pct(base, n)} with Forge: " <>
          "#{signed(100 * mean)} points ±#{Float.round(200 * se, 1)} (2 s.e.)"
      )

      flips =
        Enum.frequencies_by(played, &{win(&1["base"], &1["seat"]), win(&1["test"], &1["seat"])})

      Mix.shell().info(
        "  loss->win #{flips[{0, 1}] || 0}, win->loss #{flips[{1, 0}] || 0}, " <>
          "same result #{(flips[{1, 1}] || 0) + (flips[{0, 0}] || 0)}"
      )

      Mix.shell().info(
        "  per game overall: #{signed(100 * Enum.sum(d) / length(rows))} points of win rate"
      )
    end
  end

  defp win(winner, seat), do: if(winner == seat, do: 1, else: 0)
  defp pct(a, n), do: "#{Float.round(100 * a / n, 1)}%"
  defp signed(x), do: if(x >= 0, do: "+#{Float.round(x, 2)}", else: "#{Float.round(x, 2)}")
end
