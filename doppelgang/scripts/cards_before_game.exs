# How long the networks before the game take, and that a turn's fits go through, without playing: drafts of an environment's bots, decks by their
# builders, and results made up from what the decks hold (so that there is something to find).
#
#     nice mix run scripts/cards_before_game.exs trk 20 3      # environment, practice drafts, workers
#
# Nothing is saved.
alias Doppelgang.{
  Builder,
  CardNet,
  DeckImprove,
  DeckNets,
  Environment,
  HandModel,
  Judgement,
  Pod,
  PlayFit,
  TrainEnv,
  Value,
  WholeDeck
}

[name, pods, workers | _] = System.argv() ++ Enum.drop(["trk", "20", "3"], length(System.argv()))
env = Environment.parse!(name)
{pods, workers} = {String.to_integer(pods), String.to_integer(workers)}
home = Path.join(System.tmp_dir!(), "cards_before_game")

cfg = %{
  DeckImprove.config(env, workers: workers, dir: home)
  | dirs: %{
      draft: TrainEnv.dir(env, :draft),
      build: TrainEnv.dir(env, :build),
      play: Doppelgang.Champion.dir(env)
    },
    identify: TrainEnv.dir(env, :identify),
    router_pods: max(div(pods, 5), 2)
}

ms = fn what, n, fun ->
  {us, x} = :timer.tc(fun)
  IO.puts("#{String.pad_trailing(what, 46)} #{Float.round(us / 1000 / n, 2)} ms")
  x
end

# A draft with its decks, and games between them nobody played.
lesson = fn bots, seed ->
  seats = DeckImprove.seats(bots, seed)
  drafters = Map.new(seats, fn {i, id} -> {i, DeckImprove.steered(bots, id)} end)
  drafts = Pod.draft(bots.ctx, seed, drafters)
  builders = Map.new(seats, fn {i, id} -> {i, DeckImprove.own(bots.builder, id)} end)
  decks = Pod.decks(bots.ctx, drafts, builders)
  # (Decks with more cards of an even number are the better ones.)
  strength = fn deck -> Enum.count(deck, &(rem(:erlang.phash2(&1), 2) == 0)) / 4 end

  games =
    for a <- 0..7, b <- (a + 1)..7//1, seats[a] != seats[b] do
      game = seed * 100 + a * 8 + b
      sides = [{a, seats[a], decks[a]}, {b, seats[b], decks[b]}]

      options =
        for {_, id, _} <- sides, do: DeckImprove.player(bots.shared, bots.play.entries[id])

      chance = 1 / (1 + :math.exp(strength.(decks[b]) - strength.(decks[a])))
      winner = if rem(:erlang.phash2({game, :won}), 1000) / 1000 < chance, do: 0, else: 1

      hand = fn p ->
        sides
        |> Enum.at(p)
        |> elem(2)
        |> Enum.sort_by(&:erlang.phash2({game, p, &1}))
        |> Enum.take(7)
      end

      seen = %{
        winner: winner,
        shown: %{},
        hands: %{
          0 => %{cards: hand.(0), back: [], their_mulligans: 0},
          1 => %{cards: tl(hand.(1)), back: [hd(hand.(1))], their_mulligans: 0}
        },
        positions: %{0 => PlayFit.thinned(Value.pack([])), 1 => PlayFit.thinned(Value.pack([]))}
      }

      WholeDeck.game_lesson(sides, options, game, to_string(env), seen)
    end

  WholeDeck.lesson(bots, seed, seats, drafts, decks, games)
end

timed = fn bots, label ->
  IO.puts("\n#{label}")
  id = hd(bots.ids)
  seats = DeckImprove.seats(bots, 5)
  steered = Map.new(seats, fn {i, id} -> {i, DeckImprove.steered(bots, id)} end)
  n = 8 * 3 * bots.ctx.pack_size
  drafts = ms.("a pick, heading for a deck", n, fn -> Pod.draft(bots.ctx, 5, steered) end)

  ms.("a pick, free (router and choice asked)", n, fn ->
    Pod.draft(bots.ctx, 5, Map.new(0..7, &{&1, bots.drafter}))
  end)

  builders = Map.new(seats, fn {i, id} -> {i, DeckImprove.own(bots.builder, id)} end)
  decks = ms.("building a deck", 8, fn -> Pod.decks(bots.ctx, drafts, builders) end)
  judge = bots.builder.deck_nets.entries[id].deck_value

  ms.("the judge's word on a deck, mana included", 20, fn ->
    for _ <- 1..20, do: Judgement.strength(judge, decks[0])
  end)

  entry = bots.play.entries[id]

  hand =
    HandModel.deck(decks[0],
      ratings: entry.ratings,
      against: decks[1],
      environment: to_string(env)
    )

  offer = %{hand: Enum.take(Enum.sort_by(decks[0], &:erlang.phash2/1), 7), size: 7, on_play: true}

  ms.("keep or mulligan", 3, fn ->
    for _ <- 1..3, do: HandModel.mulligan?(entry.hand_value, hand, offer)
  end)

  {drafts, decks}
end

bots = DeckImprove.bots(cfg)
IO.puts("#{env}: #{length(bots.ids)} types")
timed.(bots, "As they are")

{us, made} =
  :timer.tc(fn ->
    1..pods
    |> Task.async_stream(&lesson.(bots, 100_000_000 + &1),
      max_concurrency: workers,
      timeout: :infinity
    )
    |> Enum.map(&elem(&1, 1))
  end)

IO.puts("\n#{pods} drafts with made-up results: #{div(us, 1_000_000)} s")
Doppelgang.Agents.Lessons.init_table()
# (How much of it the parts take that read single cards, all workers' time together.)
counter =
  spawn(fn ->
    loop = fn loop, open, total ->
      receive do
        {:trace_ts, pid, :call, _, t} ->
          loop.(loop, Map.put(open, pid, t), total)

        {:trace_ts, pid, :return_from, _, _, t} ->
          loop.(loop, open, total + t - Map.get(open, pid, t))

        {:total, to} ->
          send(to, {:total, total})
      end
    end

    loop.(loop, %{}, 0)
  end)

:erlang.trace(:all, true, [:call, :monotonic_timestamp, tracer: counter])
:erlang.trace_pattern({CardNet, :learn, 6}, [{:_, [], [{:return_trace}]}], [:global])
{us, learned} = :timer.tc(fn -> WholeDeck.learn(cfg, bots, made, 1) end)
IO.puts("a turn's fits (no positions): #{div(us, 1_000_000)} s")
send(counter, {:total, self()})

receive do: ({:total, t} ->
               IO.puts(
                 "  of it card by card, in all workers: #{:erlang.convert_time_unit(t, :native, :second)} s"
               ))

for {_, note} <- learned.notes, do: IO.puts("- " <> note)
IO.puts("- router #{learned.router_note}\n- choice #{learned.choice_note}")
now = WholeDeck.with_decks(bots, learned.decks, learned.router)
now = put_in(now.drafter.deck_nets[:choice], learned.choice)
timed.(now, "After a turn")

# The most it can take: every part has something to say.
part = CardNet.fresh()

loud = %{
  part
  | w2:
      for(
        i <- 1..div(byte_size(part.w2), 4),
        into: <<>>,
        do: <<(rem(i, 7) - 3) / 500::float-32-native>>
      )
}

speak = &if(&1, do: Map.put(&1, :cards, loud))

loudly = fn nets ->
  Map.update!(nets, :entries, fn entries ->
    Map.new(entries, fn {id, e} ->
      {id,
       Map.new(e, fn {k, v} ->
         {k,
          if(k in [:pick, :timing, :student, :hand_value, :card_value], do: speak.(v), else: v)}
       end)}
    end)
  end)
end

judge = fn nets ->
  Map.update!(nets, :entries, fn entries ->
    Map.new(entries, fn {id, e} ->
      {id, Map.update!(e, :deck_value, &(&1 && Map.update(speak.(&1), :mana, nil, speak)))}
    end)
  end)
end

all =
  bots
  |> Map.update!(:play, loudly)
  |> update_in([:builder, :deck_nets], &(&1 |> loudly.() |> judge.()))
  |> update_in(
    [:drafter, :deck_nets],
    &(&1 |> loudly.() |> Map.update!(:router, speak) |> Map.update!(:choice, speak))
  )

timed.(all, "With every part speaking")
file = Path.join(home, "size.etf")
{_, parts} = hd(Enum.to_list(learned.decks))

size = fn net ->
  Doppelgang.Net.write(file, CardNet.bare(net))
  div(File.stat!(file).size, 1024)
end

IO.puts(
  "\nparts of one type, kB: " <>
    Enum.map_join(
      [
        pick: parts.draft.pick,
        timing: parts.draft.timing,
        student: parts.build.student,
        judge: parts.build.deck_value,
        hands: parts.play.hand_value,
        cards: parts.draft.card_value
      ],
      ", ",
      fn {k, n} -> "#{k} #{if CardNet.on?(n), do: size.(n.cards), else: "none"}" end
    )
)

File.rm_rf!(home)
_ = {Builder, DeckNets}
