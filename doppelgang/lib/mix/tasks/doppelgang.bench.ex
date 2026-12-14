defmodule Mix.Tasks.Doppelgang.Bench do
  @shortdoc "Measure how many games per second the engine plays"

  @moduledoc """
      mix doppelgang.bench
      mix doppelgang.bench --games 20000 --at-once 1,4,10,100

  Plays rule-based mirror matches with the default deck (12 Islands, 10
  Mountains, 19 Counterspells, 19 Lightning Bolts) with different numbers
  of games running at once, and reports games per second, the time a game
  takes, and peak memory. The target while developing is 1,000 games per
  second or more on the whole machine.

  Run it at full priority, with nothing else heavy running, for a true
  number.
  """

  use Mix.Task

  alias Doppelgang.Agents.Rules

  @target 1000
  @deck List.duplicate("Island", 12) ++
          List.duplicate("Mountain", 10) ++
          List.duplicate("Counterspell", 19) ++ List.duplicate("Lightning Bolt", 19)

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")
    {opts, _, _} = OptionParser.parse(args, strict: [games: :integer, at_once: :string])
    games = Keyword.get(opts, :games, 10_000)
    schedulers = System.schedulers_online()

    levels =
      case opts[:at_once] do
        nil -> Enum.uniq([1, 4, schedulers, 100, 1000])
        list -> list |> String.split(",") |> Enum.map(&String.to_integer(String.trim(&1)))
      end

    Enum.each(1..50, &play/1)

    info("#{schedulers} schedulers, #{games} games per row\n")
    info("at once   games/s   mean ms/game   slowest ms   peak MB")

    best =
      for at_once <- levels do
        {rate, mean, slowest, peak} = measure(games, at_once)

        info(
          "#{pad(at_once, 7)} #{pad(round(rate), 9)} #{pad(Float.round(mean, 1), 14)} " <>
            "#{pad(round(slowest), 12)} #{pad(round(peak / 1_048_576), 9)}"
        )

        rate
      end
      |> Enum.max()

    verdict = if best >= @target, do: "meets", else: "BELOW"
    info("\nbest #{round(best)} games/s: #{verdict} the target of #{@target}")
  end

  defp measure(games, at_once) do
    :erlang.garbage_collect()
    watcher = start_watcher(self())

    {wall, times} =
      :timer.tc(fn ->
        1..games
        |> Task.async_stream(&play/1,
          max_concurrency: at_once,
          timeout: :infinity,
          ordered: false
        )
        |> Enum.map(fn {:ok, us} -> us end)
      end)

    send(watcher, :stop)
    peak = receive do: ({:peak, peak} -> peak)

    {games / (wall / 1.0e6), Enum.sum(times) / games / 1000, Enum.max(times) / 1000, peak}
  end

  # Samples the VM's total memory every 20 ms and reports the highest.
  defp start_watcher(parent) do
    spawn(fn -> watch(parent, 0) end)
  end

  defp watch(parent, peak) do
    receive do
      :stop -> send(parent, {:peak, peak})
    after
      20 -> watch(parent, max(peak, :erlang.memory(:total)))
    end
  end

  defp play(seed) do
    agents = [{Rules, []}, {Rules, []}]
    {us, _} = :timer.tc(fn -> Doppelgang.Game.play([@deck, @deck], agents, seed: seed) end)
    us
  end

  defp info(text), do: Mix.shell().info(text)
  defp pad(x, n), do: x |> to_string() |> String.pad_leading(n)
end
