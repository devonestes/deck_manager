# Does reading every object (Doppelgang.Objects) help? Both networks learn from the very same games, one with their objects and one without.
#
#   mix run scripts/objects_trial.exs fit <env> <training folder> <out folder> [workers]
#     Fits every deck's play networks on the games the training kept (<training folder>/improve/play/*.etf, played with this code) and prints
#     how well each foretells drafts held out; writes <out>/objects.etf and <out>/plain.etf.
#   mix run scripts/objects_trial.exs match <env> <out folder> <games> [workers] [seed]
#     The two against each other: every pair of drafted decks plays twice from the same seed, the networks changing sides.
#
# The games, in a folder of its own that begins with the table's networks (trk; 100 practice drafts are about 2,800 games):
#   for s in draft build play; do mkdir -p data/train/trk_objects/$s; cp -R priv/${s}_models/trk_champion data/train/trk_objects/$s/champion; done
#   mix doppelgang.improve trk --dir data/train/trk_objects --decks 1 --practice-pods 100 --check-pods 2 --no-publish
alias Doppelgang.{
  Champion,
  Deckbuilder,
  DeckNets,
  Draft,
  Environment,
  Net,
  PlayFit,
  Trophy,
  Workers
}

alias Doppelgang.Agents.Lessons
{:ok, _} = Application.ensure_all_started(:doppelgang)
Doppelgang.MemoryWatchdog.ensure_started()

case System.argv() do
  ["fit", env, home, out | rest] ->
    workers = String.to_integer(List.first(rest) || "4")
    env = env |> Environment.parse!() |> to_string()
    files = [home, "improve", "play", "*.etf"] |> Path.join() |> Path.wildcard()

    turns =
      files
      |> Enum.sort_by(&(&1 |> Path.basename(".etf") |> String.to_integer()), :desc)
      |> Enum.map(&(&1 |> File.read!() |> :erlang.binary_to_term() |> PlayFit.known()))

    if turns == [], do: raise("no games in #{home}/improve/play")
    entries = DeckNets.get(DeckNets.load(Champion.dir(env))).entries
    olds = for {id, %{value: %{} = net}} <- entries, into: %{}, do: {id, net}
    common = DeckNets.position(Path.join(Champion.dir(env), "value.etf"))

    bare =
      for turn <- turns do
        Map.new(turn, fn {id, t} ->
          packs = for {pod, p} <- t.packs, do: {pod, Map.drop(p, [:objects, :facts])}

          {id,
           %{
             t
             | packs: packs,
               labels:
                 for({pod, piece, x, says} <- t.labels, do: {pod, piece, Lessons.plain(x), says})
           }}
        end)
      end

    for {name, games} <- [{"objects", turns}, {"plain", bare}] do
      {time, learned} = :timer.tc(fn -> PlayFit.learn(olds, common, games, workers) end)
      IO.puts("\n#{name}, #{div(time, 1_000_000)} s: #{learned.note}")
      for {id, note} <- Enum.sort(learned.notes), do: IO.puts("  #{id}: #{note}")
      Net.write(Path.join(out, name <> ".etf"), learned.nets)
    end

  ["match", env, out, games | rest] ->
    workers = String.to_integer(Enum.at(rest, 0) || "4")
    seed = String.to_integer(Enum.at(rest, 1) || "1")
    env = Environment.parse!(env)
    source = Environment.source(env)
    values = Environment.values(env, Environment.cards(source))
    nets = DeckNets.load(Champion.dir(to_string(env)))
    [new, old] = for name <- ["objects", "plain"], do: Net.read!(Path.join(out, name <> ".etf"))

    with_net = fn deck, own ->
      options = DeckNets.play_options(nets, deck)

      case DeckNets.route(nets, deck) do
        {id, _} when is_map_key(own, id) -> Keyword.put(options, :consider_model, own[id])
        _ -> options
      end
    end

    points =
      Workers.map(1..max(div(String.to_integer(games), 8), 1), workers, fn k ->
        decks =
          source
          |> Draft.run(seed: 840_000 + 10_000 * seed + k, values: values)
          |> Enum.map(&(&1.picks |> Deckbuilder.build(values) |> Deckbuilder.decklist()))

        for {[a, b], i} <- decks |> Enum.chunk_every(2, 2, :discard) |> Enum.with_index() do
          for new_at <- [0, 1] do
            options =
              for {deck, p} <- [{a, 0}, {b, 1}],
                  do: with_net.(deck, if(p == new_at, do: new, else: old))

            case Trophy.record([a, b], options, 100_000 * seed + 10 * k + i, to_string(env)) do
              %{winner: w} when w != nil -> if w == new_at, do: 1.0, else: 0.0
              _ -> 0.5
            end
          end
          |> then(&(Enum.sum(&1) / 2))
        end
      end)
      |> Enum.concat()

    n = length(points)
    mean = Enum.sum(points) / n
    sd = :math.sqrt(Enum.sum(for(p <- points, do: (p - mean) ** 2)) / max(n - 1, 1))

    IO.puts(
      "with objects #{Float.round(100 * mean, 1)}% +-#{Float.round(196 * sd / :math.sqrt(n), 1)} (95%) in #{2 * n} games"
    )
end
