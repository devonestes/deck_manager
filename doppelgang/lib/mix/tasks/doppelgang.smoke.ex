defmodule Mix.Tasks.Doppelgang.Smoke do
  @shortdoc "Smoke-tests drafting, deck building and play in an environment"
  @moduledoc """
  Drafts an environment with bots, builds their decks and plays every pairing of each
  pod once with the rules agents, then prints how many games were played, won, and
  drawn or timed out, and each crash's message and first stack line with its count.

      mix doppelgang.smoke <environment> [--drafts N] [--workers N] [--max-decisions N]

  The environments are those of `Doppelgang.Environment.all/0` (cubes and retail sets);
  a set's cards the engine can't play yet are skipped and counted.
  """
  use Mix.Task

  alias Doppelgang.{Deckbuilder, Draft, Environment, Game}
  alias Doppelgang.Agents.Rules

  @impl true
  def run(args) do
    {opts, [name], _} =
      OptionParser.parse(args,
        strict: [drafts: :integer, workers: :integer, max_decisions: :integer]
      )

    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    Doppelgang.MemoryWatchdog.ensure_started()

    env = Environment.parse!(name)
    drafts = Keyword.get(opts, :drafts, 1)
    workers = Keyword.get(opts, :workers, 2)
    max = Keyword.get(opts, :max_decisions, 20_000)

    {ready, total} = Environment.ready(env)
    Mix.shell().info("#{name}: #{ready} of #{total} cards playable, #{total - ready} skipped")

    source = Environment.source(env)
    values = Environment.values(env, Environment.cards(source))

    outcomes =
      1..drafts
      |> Enum.flat_map(fn i -> pod(source, values, 700_000 + i, max, workers) end)

    report(outcomes, drafts)
  end

  # One draft, then each of the 28 pairings of its decks once.
  defp pod(source, values, seed, max, workers) do
    case guard(fn -> decks(source, values, seed) end) do
      {:crash, crash} ->
        [crash]

      {:ok, decks} ->
        games = for a <- 0..6, b <- (a + 1)..7, do: {seed * 100 + a * 10 + b, decks[a], decks[b]}

        games
        |> Task.async_stream(
          fn {g, first, second} ->
            case Doppelgang.GameGuard.run(fn ->
                   Game.play([first, second], [{Rules, []}, {Rules, []}],
                     seed: g,
                     max_decisions: max
                   ).result
                 end) do
              {:ok, r} -> {:ok, r}
              :memory -> {:crash, {"game over the memory limit", "seed #{g}"}}
              :timeout -> {:crash, {"game over the time limit", "seed #{g}"}}
              {:exit, e} -> {:crash, {inspect(e) |> String.slice(0, 160), "seed #{g}"}}
            end
          end,
          max_concurrency: workers,
          timeout: :infinity
        )
        |> Enum.map(fn {:ok, r} -> classify(r) end)
    end
  end

  defp decks(source, values, seed) do
    source
    |> Draft.run(seed: seed, values: values)
    |> Map.new(fn s ->
      {s.seat, s.picks |> Deckbuilder.build(values) |> Deckbuilder.decklist()}
    end)
  end

  defp guard(fun) do
    {:ok, fun.()}
  rescue
    e -> {:crash, {Exception.message(e) |> String.slice(0, 160), first_line(__STACKTRACE__)}}
  end

  defp first_line([{m, f, a, loc} | _]) do
    arity = if is_list(a), do: length(a), else: a
    "#{inspect(m)}.#{f}/#{arity} #{loc[:file]}:#{loc[:line]}"
  end

  defp first_line([]), do: "(no stacktrace)"

  defp classify({:ok, %{winner: w}}) when w in [0, 1], do: :won
  defp classify({:ok, _}), do: :draw
  defp classify({:crash, _} = crash), do: crash
  defp classify(other), do: other

  defp report(outcomes, drafts) do
    {crashes, played} = Enum.split_with(outcomes, &match?({:crash, _}, &1))
    won = Enum.count(played, &(&1 == :won))

    Mix.shell().info(
      "drafts #{drafts}, games #{length(played)}, decided #{won}, drawn or timed out #{length(played) - won}, crashed #{length(crashes)}"
    )

    crashes
    |> Enum.frequencies_by(fn {:crash, c} -> c end)
    |> Enum.sort_by(&elem(&1, 1), :desc)
    |> Enum.each(fn {{msg, line}, n} -> Mix.shell().info("  #{n}x #{msg}\n      at #{line}") end)
  end
end
