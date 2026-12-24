# Random-play audit of a list of cards (one name per line), as `mix doppelgang.audit` does for a
# cube: mix run scripts/audit_cards.exs NAMES_FILE OUT_DIR [MINUTES] [WORKERS]
alias Doppelgang.Audit.{Coverage, Play}
alias Doppelgang.{Card, GameGuard}

[names_file, out | rest] = System.argv()
minutes = rest |> Enum.at(0, "3") |> String.to_float()
workers = rest |> Enum.at(1, "2") |> String.to_integer()
File.mkdir_p!(out)
Coverage.trace_patterns()
Logger.configure(level: :critical)

only = System.get_env("ONLY") && String.split(System.get_env("ONLY"), "|")
names = names_file |> File.read!() |> String.split("\n", trim: true) |> Enum.uniq()

faces = fn name ->
  card = Card.get(name)
  others = [card.back, card.modal_face, card.spell_face && elem(card.spell_face, 1)]
  [card | for(f <- others, f != nil, do: Card.get_any(f))]
end

parts = names |> Enum.flat_map(faces) |> Enum.flat_map(&Coverage.parts/1) |> Enum.uniq()
stop = System.monotonic_time(:millisecond) + round(minutes * 60_000)

loop = fn loop, seed, used, did, faults, games ->
  if System.monotonic_time(:millisecond) > stop do
    {used, faults, games}
  else
    unused = MapSet.difference(MapSet.new(parts), used)

    results =
      seed..(seed + workers - 1)
      |> Task.async_stream(
        fn seed ->
          {seed,
           GameGuard.run(fn -> Play.game(names, unused, did, seed, only) end, timeout: 180_000)}
        end,
        max_concurrency: workers,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, r} -> r end)

    {used, did, faults, games} =
      Enum.reduce(results, {used, did, faults, games}, fn
        {_seed, {:ok, g}}, {u, d, f, n} ->
          f =
            Enum.reduce(g.faults, f, fn {kind, detail, where}, f ->
              key =
                {kind,
                 detail
                 |> inspect(limit: 50)
                 |> String.replace(~r/\d+/, "N")
                 |> String.slice(0, 200)}

              Map.update(f, key, {1, detail, where}, fn {c, d, w} -> {c + 1, d, w} end)
            end)

          {MapSet.union(u, g.used), MapSet.union(d, g.did), f, n + 1}

        {seed, other}, {u, d, f, n} ->
          {u, d, Map.put_new(f, {:game, seed}, {1, other, nil}), n + 1}
      end)

    loop.(loop, seed + workers, used, did, faults, games)
  end
end

{used, faults, games} =
  loop.(loop, :rand.uniform(1_000_000_000), MapSet.new(), MapSet.new(), %{}, 0)

unused = Enum.reject(parts, &MapSet.member?(used, &1))

File.write!(
  Path.join(out, "unused.txt"),
  Enum.map_join(Enum.sort(unused), "\n", &inspect(&1, limit: :infinity, width: 100_000))
)

sorted = Enum.sort_by(faults, fn {_, {c, _, _}} -> -c end)

lines =
  for {{{kind, _}, {c, detail, where}}, i} <- Enum.with_index(sorted) do
    if where, do: File.write!(Path.join(out, "fault_#{i}.etf"), :erlang.term_to_binary(where))
    "#{c}x fault_#{i} #{inspect(kind)}: #{inspect(detail, limit: 60, printable_limit: 2000)}"
  end

File.write!(Path.join(out, "faults.txt"), Enum.join(lines, "\n"))

IO.puts(
  "games #{games}, parts used #{length(parts) - length(unused)} of #{length(parts)}, kinds of fault #{map_size(faults)}"
)
