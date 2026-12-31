defmodule Mix.Tasks.Doppelgang.Audit do
  @shortdoc "Looks for engine faults in a cube's or a set's cards by random play"
  @moduledoc """
  Plays games of random choices with a cube's or a set's cards, checks after every action what must
  always hold (`Doppelgang.Audit`), and notes which parts of the cards have done something
  (`Doppelgang.Audit.Coverage`). Decks lean towards the cards with parts not yet used.

      mix doppelgang.audit vintage --minutes 10 --workers 2 --out DIR [--seed N] [--cards "A|B"]

  With `--list FILE` in place of the environment's name, the cards named in it, one a line. `--quick`
  only asks that every card be cast or played once, for lists of thousands.

  In `DIR`: `faults.txt`, each kind of fault with an example and how often it happened,
  `unused.txt`, the parts never used, `idle.txt`, the instructions followed that never changed
  anything, `coverage.etf`, taken up again by the next run, and a
  state and action for each fault (`fault_N.etf`, `{state, action}`), to play it again.
  """
  use Mix.Task

  alias Doppelgang.Audit.{Coverage, Play}
  alias Doppelgang.{Card, Environment, GameGuard}

  @impl true
  def run(args) do
    {opts, name, _} =
      OptionParser.parse(args,
        strict: [
          minutes: :float,
          workers: :integer,
          out: :string,
          seed: :integer,
          cards: :string,
          list: :string,
          quick: :boolean
        ]
      )

    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    Doppelgang.MemoryWatchdog.ensure_started()
    out = Keyword.get(opts, :out, "audit")
    File.mkdir_p!(out)
    Coverage.trace_patterns()

    # Every card of a cube, or of a set's boosters.
    names = names(opts[:list], name)

    parts =
      if opts[:quick],
        do: Enum.map(names, &{:cast, &1}),
        else: names |> Enum.flat_map(&faces/1) |> Enum.flat_map(&Coverage.parts/1) |> Enum.uniq()

    {used, did} = load(out)
    used = MapSet.intersection(used, MapSet.new(parts))

    state = %{
      names: names,
      parts: parts,
      used: used,
      did: did,
      faults: %{},
      games: 0,
      actions: 0,
      out: out,
      only: opts[:cards] && String.split(opts[:cards], "|")
    }

    stop = System.monotonic_time(:millisecond) + round(Keyword.get(opts, :minutes, 5.0) * 60_000)
    workers = Keyword.get(opts, :workers, Doppelgang.Workers.default())
    first = Keyword.get_lazy(opts, :seed, fn -> :rand.uniform(1_000_000_000) end)
    state = rounds(state, first, workers, stop)
    report(state)
  end

  defp names(nil, [env]) do
    source = env |> Environment.parse!() |> Environment.source()
    source |> Environment.cards() |> Enum.map(& &1.name) |> Enum.uniq()
  end

  defp names(file, []), do: file |> File.read!() |> String.split("\n", trim: true) |> Enum.uniq()

  defp faces(name) do
    card = Card.get(name)
    others = [card.back, card.modal_face, card.spell_face && elem(card.spell_face, 1)]
    [card | for(f <- others, f != nil, do: Card.get_any(f))]
  end

  defp rounds(state, seed, workers, stop) do
    if System.monotonic_time(:millisecond) > stop do
      state
    else
      unused = MapSet.difference(MapSet.new(state.parts), state.used)

      state =
        seed..(seed + workers - 1)
        |> Task.async_stream(
          fn seed ->
            {seed,
             GameGuard.run(fn -> Play.game(state.names, unused, state.did, seed, state.only) end,
               timeout: 180_000
             )}
          end,
          max_concurrency: workers,
          timeout: :infinity
        )
        |> Enum.reduce(state, fn {:ok, {seed, result}}, state -> add(state, seed, result) end)

      if rem(state.games, 20) < workers, do: report(state)
      rounds(state, seed + workers, workers, stop)
    end
  end

  defp add(state, _seed, {:ok, game}) do
    state = %{
      state
      | games: state.games + 1,
        actions: state.actions + game.actions,
        used: MapSet.union(state.used, game.used),
        did: MapSet.union(state.did, game.did)
    }

    Enum.reduce(game.faults, state, fn {kind, detail, where}, state ->
      fault(state, kind, detail, where)
    end)
  end

  defp add(state, seed, other), do: fault(state, {:game, seed}, other, nil)

  # Faults that differ only by numbers are one.
  defp fault(state, kind, detail, where) do
    key = {kind, signature(detail)}

    {n, first} =
      Map.get_lazy(state.faults, key, fn ->
        i = map_size(state.faults)

        if where,
          do: File.write!(Path.join(state.out, "fault_#{i}.etf"), :erlang.term_to_binary(where))

        {0, {i, detail}}
      end)

    %{state | faults: Map.put(state.faults, key, {n + 1, first})}
  end

  # (What was raised, whatever the action.)
  defp signature({_action, message}) when is_binary(message),
    do: message |> String.replace(~r/\d+/, "N") |> String.split("\n  about") |> hd()

  defp signature(detail),
    do: detail |> inspect(limit: 50) |> String.replace(~r/\d+/, "N") |> String.slice(0, 200)

  defp load(out) do
    case File.read(Path.join(out, "coverage.etf")) do
      {:ok, binary} -> :erlang.binary_to_term(binary)
      _ -> {MapSet.new(), MapSet.new()}
    end
  end

  defp report(state) do
    unused = Enum.reject(state.parts, &MapSet.member?(state.used, &1))

    File.write!(
      Path.join(state.out, "coverage.etf"),
      :erlang.term_to_binary({state.used, state.did})
    )

    write(state, "unused.txt", unused)

    idle =
      for {:step, name, e} = step <- state.parts,
          MapSet.member?(state.used, step),
          not MapSet.member?(state.did, {:did, name, e}),
          do: step

    write(state, "idle.txt", idle)

    faults =
      for {{kind, _}, {n, {i, detail}}} <- Enum.sort_by(state.faults, &(-elem(elem(&1, 1), 0))),
          do: "#{n}x fault_#{i} #{inspect(kind)}: #{text(detail)}\n"

    File.write!(Path.join(state.out, "faults.txt"), faults)

    Mix.shell().info(
      "games #{state.games}, actions #{state.actions}, parts used #{length(state.parts) - length(unused)} of #{length(state.parts)}, idle #{length(idle)}, kinds of fault #{map_size(state.faults)}"
    )
  end

  defp write(state, file, parts) do
    lines = Enum.map_join(Enum.sort(parts), "\n", &inspect(&1, limit: :infinity, width: 100_000))
    File.write!(Path.join(state.out, file), lines)
  end

  defp text({option, message}) when is_binary(message), do: "#{inspect(option)}\n#{message}"
  defp text(detail), do: inspect(detail, limit: 60)
end
