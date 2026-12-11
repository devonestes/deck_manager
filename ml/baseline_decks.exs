# Build decks for 17Lands pools with the simulator's heuristic deckbuilder.
#   mix run ml/baseline_decks.exs pools.json decks.json
# pools.json: [{"id": .., "pool": [name, ...]}]; writes
# [{"id": .., "nonbasics": [name, ...], "basics": {"Island": n, ...}}].
alias DeckManager.Sim.{Deckbuilder, Rating}

[input, output] = System.argv()
index = DeckManager.Scryfall.by_name()
pools = input |> File.read!() |> Jason.decode!()
cards = fn names -> Enum.flat_map(names, &List.wrap(index[&1])) end
values = pools |> Enum.flat_map(& &1["pool"]) |> Enum.uniq() |> cards.() |> Rating.heuristic()

results =
  pools
  |> Task.async_stream(
    fn p ->
      deck = Deckbuilder.build(cards.(p["pool"]), values)
      %{id: p["id"], nonbasics: Enum.map(deck.spells ++ deck.lands, & &1.name), basics: deck.basics}
    end,
    max_concurrency: 2,
    timeout: :infinity
  )
  |> Enum.map(fn {:ok, r} -> r end)

File.write!(output, Jason.encode!(results))
