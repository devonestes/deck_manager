# OURS: drafts with every seat steered into another pair deck, all pairs of a draft play, and what each game showed,
# in 17lands' terms. mix run ours.exs <env> <nets folder> <drafts> <workers> <out folder> [first draft]
# Beside that each draft is kept for later training in data/saved_drafts/<env>/<run>/ (Doppelgang.SavedDrafts; another root:
# SAVED=<folder>; SAVE=no: not kept). Each run has seeds of its own, noted in <out folder>/seeds.json; SEEDS=<n> takes n + 1, n + 2, ...
{:ok, _} = Application.ensure_all_started(:doppelgang)
Doppelgang.MemoryWatchdog.ensure_started()
{:ok, _} = Application.ensure_all_started(:exla)
Code.ensure_loaded?(Doppelgang.SavedDrafts) || raise "this needs the branch save-checks; without it use ours.exs.before"
alias Doppelgang.{CardModel, DeckImprove, DeckSearch, Game, GameGuard, Pod, SavedDrafts, State, Traits, Trophy, Worth}

defmodule C17 do
alias Doppelgang.{DeckImprove, Game, GameGuard, Pod, SavedDrafts, State, Trophy, WholeDeck, Worth}
alias Doppelgang.Agents.Student
@fields ~w(n mana mana_opp_turn land_drop cre_cast noncre_cast is_cast is_cast_opp_turn att att_blocked att_unblocked opp_att
  blockers opp_att_blocked abil abil_opp_turn own_died_combat opp_died_combat own_died_other opp_died_other dmg_dealt dmg_taken
  drawn elig_turn elig_cre att_turn_elig att_elig opp_elig_turn opp_elig_cre n_e lands mana_e own_cre opp_cre hand opp_hand life
  opp_life act act_opp_turn trig trig_opp_turn)a
@fi @fields |> Enum.with_index() |> Map.new()
@turns 12
def fields, do: @fields
def kind_of(name), do: Map.get(:persistent_term.get(:c17_kinds), name, :unknown)

# What the state shows at the first decision of a turn: the creatures its player begins with, and the end of the turn before.
def snapshot(s) do
  for p <- [0, 1] do
    pl = s.players[p]
    {pl.life, length(pl.hand), length(State.creatures(s, p)),
     Enum.count(s.battlefield, &(&1.controller == p and :land in &1.card.types))}
  end
end

# For the training: one position in eight, as in practice.
def watch(s) do
  Process.put(:moments, Trophy.moment(Process.get(:moments, {0, []}), s, 8))
  look(s)
end

def look(s) do
  if s.turn > 0 do
    r = Process.get(:rec) || %{opening: nil, seen: MapSet.new(), drawn: %{0 => [], 1 => []}, snaps: %{}}
    hands = for p <- [0, 1], do: s.players[p].hand
    r =
      if r.opening == nil do
        %{r | opening: Map.new([0, 1], fn p -> {p, Enum.map(Enum.at(hands, p), & &1.card.name)} end),
              seen: MapSet.new(for h <- hands, o <- h, do: o.id)}
      else
        Enum.reduce([0, 1], r, fn p, r ->
          new = for o <- Enum.at(hands, p), not MapSet.member?(r.seen, o.id), do: o
          if new == [] do
            r
          else
            from_library = for o <- new, o.moved_from in [:library, nil], do: o.card.name
            %{r | seen: Enum.reduce(new, r.seen, &MapSet.put(&2, &1.id)), drawn: Map.update!(r.drawn, p, &(from_library ++ &1))}
          end
        end)
      end
    r =
      if Map.has_key?(r.snaps, s.turn) do
        r
      else
        drew = Enum.count(State.this_turn(s), &(&1 == {:draw, s.active}))
        %{r | snaps: Map.put(r.snaps, s.turn, {snapshot(s), s.active, drew})}
      end
    Process.put(:rec, r)
  end
  false
end

# The game's events as the numbers of each player's own turns 1 to 12.
def per_turn(events, snaps, last) do
  fields = @fields
  fi = @fi
  turns = @turns
  nt = div(last + 1, 2)
  zero = fn -> :array.new(length(fields) * (turns + 1), default: 0) end
  add = fn acc, p, i, f, x ->
    if i >= 1 and i <= turns and x != 0 do
      k = i * length(fields) + fi[f]
      Map.update!(acc, p, &:array.set(k, :array.get(k, &1) + x, &1))
    else
      acc
    end
  end
  start = %{acc: %{0 => zero.(), 1 => zero.()}, g: 0, a: nil, i: 0, step: nil, own: %{0 => 0, 1 => 0}, index: %{}}
  st =
    Enum.reduce(events, start, fn ev, st ->
      a = st.a; i = st.i; o = a && 1 - a
      case ev do
        {:turn, g, p} ->
          own = Map.update!(st.own, p, &(&1 + 1))
          %{st | g: g, a: p, i: own[p], own: own, step: nil, index: Map.put(st.index, g, {p, own[p]})}
        {:step, step} -> %{st | step: step}
        _ when a == nil -> st
        {:pay, p, _} -> %{st | acc: add.(st.acc, p, i, if(p == a, do: :mana, else: :mana_opp_turn), 1)}
        {:play_land, p, _, _} -> %{st | acc: add.(st.acc, p, i, :land_drop, 1)}
        {:cast, p, name, _} ->
          f = case {kind_of(name), p == a} do
            {:creature, true} -> :cre_cast
            {:spell, true} -> :is_cast
            {:spell, false} -> :is_cast_opp_turn
            {_, true} -> :noncre_cast
            _ -> nil
          end
          if f, do: %{st | acc: add.(st.acc, p, i, f, 1)}, else: st
        {:attack, p, list} ->
          n = length(list)
          %{st | acc: st.acc |> add.(p, i, :att, n) |> add.(1 - p, i, :opp_att, n)}
        {:block, p, pairs} ->
          blockers = pairs |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> length()
          blocked = pairs |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> length()
          %{st | acc: st.acc |> add.(p, i, :blockers, blockers) |> add.(p, i, :opp_att_blocked, blocked) |> add.(1 - p, i, :att_blocked, blocked)}
        {:activate, p, _, _} ->
          {f, g} = if p == a, do: {:abil, :act}, else: {:abil_opp_turn, :act_opp_turn}
          %{st | acc: st.acc |> add.(p, i, f, 1) |> add.(p, i, g, 1)}
        {:trigger, p, _, _} ->
          {f, g} = if p == a, do: {:abil, :trig}, else: {:abil_opp_turn, :trig_opp_turn}
          %{st | acc: st.acc |> add.(p, i, f, 1) |> add.(p, i, g, 1)}
        {:dies, p, name, _} ->
          if kind_of(name) in [:creature, :unknown] do
            combat = st.step != nil and String.contains?(to_string(st.step), "damage")
            {mine, theirs} = if combat, do: {:own_died_combat, :opp_died_combat}, else: {:own_died_other, :opp_died_other}
            %{st | acc: st.acc |> add.(p, i, mine, 1) |> add.(1 - p, i, theirs, 1)}
          else
            st
          end
        {:combat_damage_to_player, c, _, target, n} when is_integer(n) ->
          %{st | acc: st.acc |> add.(c, i, :dmg_dealt, n) |> add.(target, i, :dmg_taken, n)}
        {:draw, p} -> if p == a, do: %{st | acc: add.(st.acc, p, i, :drawn, 1)}, else: st
        _ -> st
      end
    end)
  acc =
    Enum.reduce(st.index, st.acc, fn {g, {p, i}}, acc ->
      # the creatures the player began the turn with: those at the end of the turn before
      acc =
        case snaps[g] do
          nil -> acc
          {before, _, _} ->
            {_, _, el, _} = Enum.at(before, p)
            k = i * length(fields)
            att = if i <= turns, do: :array.get(k + fi[:att], acc[p]), else: 0
            if el > 0 do
              acc |> add.(p, i, :elig_turn, 1) |> add.(p, i, :elig_cre, el) |> add.(p, i, :att_elig, att) |> add.(p, i, :att_turn_elig, if(att > 0, do: 1, else: 0))
            else
              acc
            end
        end
      # the end of the turn: what the next turn begins with, less what its player has drawn by then
      case snaps[g + 1] do
        {now, next, drew} when i < nt ->
          {life, hand, cre, lands} = Enum.at(now, p)
          {olife, ohand, ocre, _} = Enum.at(now, 1 - p)
          {hand, ohand} = if next == p, do: {hand - drew, ohand}, else: {hand, ohand - drew}
          mana = if i <= turns, do: :array.get(i * length(fields) + fi[:mana], acc[p]), else: 0
          acc |> add.(p, i, :n_e, 1) |> add.(p, i, :lands, lands) |> add.(p, i, :mana_e, mana) |> add.(p, i, :own_cre, cre) |> add.(p, i, :opp_cre, ocre)
          |> add.(p, i, :hand, hand) |> add.(p, i, :opp_hand, ohand) |> add.(p, i, :life, life) |> add.(p, i, :opp_life, olife)
        _ -> acc
      end
    end)
  Map.new([0, 1], fn p ->
    acc = Enum.reduce(1..min(nt, turns)//1, acc, fn i, acc -> add.(acc, p, i, :n, 1) end)
    arr = acc[p]
    rows = for i <- 1..turns do
      row = for k <- 0..(length(fields) - 1), do: :array.get(i * length(fields) + k, arr)
      att = Enum.at(row, fi[:att]); blocked = Enum.at(row, fi[:att_blocked])
      List.replace_at(row, fi[:att_unblocked], max(att - blocked, 0))
    end
    {p, rows}
  end)
end

def game({seat_a, deck_a, id_a}, {seat_b, deck_b, id_b}, seed) do
  bots = :persistent_term.get(:c17_bots)
  sides = [{deck_a, id_a}, {deck_b, id_b}]
  swap = rem(:erlang.phash2(seed), 2) == 1
  sides = if swap, do: Enum.reverse(sides), else: sides
  decks = Enum.map(sides, &elem(&1, 0))
  own = for {_, id} <- sides, do: DeckImprove.player(bots.shared, bots.play.entries[id])
  # (A deeper look at some options, for the training to learn from: it changes no choice.)
  teach = if :persistent_term.get(:c17_saved), do: [teach_rate: 0.03], else: []
  [o0, o1] = for {{deck, id}, o} <- Enum.zip(sides, own), do: Worth.settle(o, deck) ++ if(teach == [], do: [], else: teach ++ [teach_as: {id, div(seed, 100)}])
  agents = [{Trophy.module(o0), o0}, {Trophy.module(o1), o1}]
  run = GameGuard.run(fn -> played(decks, agents, seed) end, timeout: 180_000)
  case run do
    {:ok, {[x, y], seen}} ->
      seats = if swap, do: [seat_b, seat_a], else: [seat_a, seat_b]
      lesson =
        if seen && id_a != id_b do
          sides = Enum.zip_with(seats, sides, fn seat, {deck, id} -> {seat, id, deck} end)
          WholeDeck.game_lesson(sides, own, seed, to_string(bots.ctx.name), seen)
        end
      if swap, do: {y, x, lesson}, else: {x, y, lesson}
    bad -> {:bad, inspect(bad) |> String.slice(0, 300)}
  end
end

def played(decks, agents, seed) do
    r = Game.play(decks, agents, seed: seed, first: 0, max_decisions: 20_000, until: if(:persistent_term.get(:c17_saved), do: &__MODULE__.watch/1, else: &__MODULE__.look/1))
    rec = Process.get(:rec)
    events = Doppelgang.events(r.state)
    last = r.result.turn
    tutored = for {:search_to_hand, p, name} <- events, reduce: %{0 => [], 1 => []} do m -> Map.update!(m, p, &[name | &1]) end
    rows = per_turn(events, rec.snaps, last)
    seen =
      if :persistent_term.get(:c17_saved) do
        opening = Map.new([0, 1], &{&1, %{kept: rec.opening[&1], sent: r.state.players[&1].mulligans + 1}})
        {_, moments} = Process.get(:moments)
        Trophy.teaches(r.state, moments, decks, opening, to_string(:persistent_term.get(:c17_bots).ctx.name))
      end
    sides = for p <- [0, 1] do
      %{won: (case r.result.winner do nil -> 0.5; ^p -> 1; _ -> 0 end), on_play: p == 0, turns: div(last + 1, 2), game_turns: last,
        mull: r.state.players[p].mulligans, oh: rec.opening[p], drawn: rec.drawn[p] -- tutored[p], tutored: tutored[p], t: rows[p]}
    end
    {sides, seen}
end

# The type whose networks play a deck, by its spells: of those that have networks.
def played_as(bots, deck) do
  nets = %{bots.play | entries: Map.take(bots.play.entries, bots.ids)}
  {id, _} = Doppelgang.DeckNets.route(nets, deck)
  id
end

# How many of the deck's spells need each colour.
def colours_of(deck) do
  n = deck |> Enum.map(&Doppelgang.Card.get/1) |> Enum.reject(&Doppelgang.Card.land?/1) |> Enum.flat_map(&(Doppelgang.Card.colours(&1) || [])) |> Enum.frequencies()
  for c <- [:W, :U, :B, :R, :G], x = n[c] || 0, x > 0, do: [c, x]
end

def pod(k) do
  bots = :persistent_term.get(:c17_bots)
  saved = :persistent_term.get(:c17_saved)
  seed = :persistent_term.get(:c17_base) + k
  free = :persistent_term.get(:c17_free)
  steered = if free, do: %{}, else: DeckImprove.seats(bots, seed)
  drafts = Pod.draft(bots.ctx, seed, Map.new(0..7, fn i -> {i, if(free, do: bots.drafter, else: DeckImprove.steered(bots, steered[i]))} end))
  decks = Pod.decks(bots.ctx, drafts, Map.new(0..7, &{&1, bots.builder}))
  seats = if free, do: Map.new(decks, fn {i, deck} -> {i, played_as(bots, deck)} end), else: steered
  size = bots.ctx.pack_size
  picks = Map.new(drafts, fn d ->
    names = Enum.map(d.picks, & &1.name)
    last =
      d.packs |> Enum.with_index() |> Enum.chunk_every(size)
      |> Enum.flat_map(fn round ->
        round |> Enum.reduce(%{}, fn {pack, n}, m -> Enum.reduce(pack, m, &Map.put(&2, &1.name, rem(n, size) + 1)) end) |> Enum.map(&Tuple.to_list/1)
      end)
    {d.seat, %{pool: names, pick_no: Enum.map(0..(length(names) - 1)//1, &(rem(&1, size) + 1)), last_seen: last,
       pack_sizes: Enum.map(d.packs, &length/1) |> Enum.take(3)}}
  end)
  played =
    for a <- 0..7, b <- (a + 1)..7//1 do
      case game({a, decks[a], seats[a]}, {b, decks[b], seats[b]}, seed * 100 + a * 8 + b) do
        {:bad, why} -> {%{bad: why, a: a, b: b}, nil}
        {x, y, lesson} -> {%{a: a, b: b, sides: [x, y]}, lesson}
      end
    end
  {games, lessons} = Enum.unzip(played)
  if saved do
    lesson = WholeDeck.lesson(bots, seed, seats, drafts, decks, Enum.reject(lessons, &is_nil/1))
    SavedDrafts.write(saved, bots.ctx.name, lesson, Student.drain(seed))
  end
  %{pod: k, seed: seed, seats: seats, free: free, colours: Map.new(decks, fn {i, deck} -> {i, colours_of(deck)} end), decks: decks, picks: picks, games: games}
end

end

[env, root, pods, workers, out | rest] = System.argv()
env = Doppelgang.Environment.parse!(env)
[pods, workers] = Enum.map([pods, workers], &String.to_integer/1)
from = case rest do [f] -> String.to_integer(f); _ -> 1 end
networks_at = Path.wildcard(Path.join(root, "{draft,build,play}_models/#{env}_champion/**")) |> Enum.map(&File.stat!(&1, time: :posix).mtime) |> Enum.max()
run = SavedDrafts.start(System.get_env("SAVED", "data/saved_drafts"), env, out,
  drafts: pods, networks_at: networks_at, base: (if b = System.get_env("SEEDS"), do: String.to_integer(b)))
:persistent_term.put(:c17_base, run.base)
:persistent_term.put(:c17_free, System.get_env("FREE") == "yes")
:persistent_term.put(:c17_saved, System.get_env("SAVE") != "no" && run)
Doppelgang.Agents.Student.init_table()
log = fn text -> IO.puts("#{DateTime.utc_now() |> DateTime.truncate(:second)} #{env} #{text}") end

cfg =
  DeckImprove.config(env, [])
  |> Map.merge(%{
    dirs: Map.new([:draft, :build, :play], &{&1, Path.join([root, "#{&1}_models", "#{env}_champion"])}),
    identify: Path.join([root, "archetype_models", "#{env}_champion"])
  })

bots = DeckImprove.bots(cfg)
up = fn colours -> colours |> Enum.map(&(&1 |> to_string() |> String.upcase())) |> Enum.join() end
colours = Map.new(bots.ids, &{&1, up.(bots.play.entries[&1].meta.colours)})
cards = Map.new(bots.ctx.cards, &{&1.name, &1})
kind = fn name ->
  case cards[name] || Enum.find_value(cards, fn {n, c} -> if String.starts_with?(n, name <> " //"), do: c end) do
    nil -> :unknown
    c -> cond do
      :creature in c.types -> :creature
      :instant in c.types or :sorcery in c.types -> :spell
      :land in c.types -> :land
      true -> :other
    end
  end
end
kinds = for {n, _} <- cards, front = n |> String.split(" // ") |> hd(), key <- [n, front], into: %{}, do: {key, kind.(n)}
:persistent_term.put(:c17_kinds, kinds)
:persistent_term.put(:c17_bots, bots)
fields = ~w(n mana mana_opp_turn land_drop cre_cast noncre_cast is_cast is_cast_opp_turn att att_blocked att_unblocked opp_att
  blockers opp_att_blocked abil abil_opp_turn own_died_combat opp_died_combat own_died_other opp_died_other dmg_dealt dmg_taken
  drawn elig_turn elig_cre att_turn_elig att_elig opp_elig_turn opp_elig_cre n_e lands mana_e own_cre opp_cre hand opp_hand life
  opp_life act act_opp_turn trig trig_opp_turn)a

# The bots' belief: what each deck's networks think a card is worth in that deck.
belief = fn nets, id ->
  {spells, _} = DeckSearch.cards(env, bots.play.entries[id].meta.colours)
  case nets.entries[id][:card_value] do
    nil -> %{}
    model -> spells |> Enum.map(& &1.name) |> Enum.zip(model |> CardModel.predict(spells) |> Nx.to_flat_list()) |> Map.new()
  end
end

meta = %{
  env: env, colours: colours, labels: Map.new(bots.ids, &{&1, DeckImprove.label(bots, &1)}), turn_fields: fields,
  beliefs: Map.new(bots.ids, &{&1, belief.(bots.builder.deck_nets, &1)}),
  trait_names: Traits.names(),
  cards: Map.new(bots.ctx.cards, fn c ->
    {c.name, %{mv: Doppelgang.Card.mana_value(c), colours: up.(Doppelgang.Card.colours(c) || []), types: Enum.map(c.types, &to_string/1),
       subtypes: Enum.map(c.subtypes || [], &to_string/1),
       keywords: Enum.map(c.keywords || [], fn k -> if is_tuple(k), do: to_string(elem(k, 0)), else: to_string(k) end) |> Enum.uniq(),
       traits: Traits.vector(c)}}
  end)
}
json = fn term -> term |> :json.encode() |> IO.iodata_to_binary() end
File.write!(Path.join(out, "meta.json"), json.(meta))
log.("seeds from #{run.base + 1}, saved in #{run.dir}")
log.("types #{inspect(colours)}; #{map_size(meta.cards)} cards")

done = :counters.new(2, [])
t0 = System.monotonic_time(:second)
for chunk <- Enum.chunk_every(from..pods//1, 50), file = Path.join(out, "pods_#{String.pad_leading(to_string(hd(chunk)), 4, "0")}.jsonl"), not File.exists?(file) do
  lines =
    chunk
    |> Task.async_stream(fn k ->
      r = try do C17.pod(k) rescue e -> %{pod: k, error: Exception.message(e) |> String.slice(0, 500)} end
      :counters.add(done, 1, 1)
      :counters.add(done, 2, Enum.count(Map.get(r, :games, []), &Map.has_key?(&1, :bad)))
      n = :counters.get(done, 1)
      if rem(n, 5) == 0 or pods <= 10, do: log.("drafts #{n}/#{pods - from + 1}, bad games #{:counters.get(done, 2)}, #{System.monotonic_time(:second) - t0} s")
      json.(r)
    end, max_concurrency: workers, ordered: false, timeout: :infinity)
    |> Enum.map(fn {:ok, line} -> [line, "\n"] end)
  File.write!(file <> ".tmp", lines)
  File.rename!(file <> ".tmp", file)
  log.("saved #{file}")
end
log.("done")
