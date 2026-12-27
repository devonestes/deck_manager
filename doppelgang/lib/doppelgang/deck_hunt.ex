defmodule Doppelgang.DeckHunt do
  @moduledoc """
  Looks for decks nobody drafts yet, in any environment, with the bots as they are trained now: the identify stage
  (`Doppelgang.IdentifyLoop`) ran once with bots that knew nothing, and bots that are steered into the known decks only
  ever show those again.

  A deck to try (`candidates/2`) is a known deck of its colours whose cards are worth something else: more for those that
  share an idea, which comes from what the cards say (`ideas/1`: themes with payoffs and enablers, kinds of creature or
  card there are many of, cheap decks and big ones). Such a deck has all the networks of the deck it comes from, so it
  drafts, builds and plays as a trained deck does from the first draft on; only what it wants is new. (Pairs of
  cards that were in winning decks together more than their worth promises were tried as ideas too: in 12,000 games
  of a deck they said nothing of the games they weren't found in.)

  `probe/5` lets them draft against the known decks: each pair of colours has at most one seat of a draft, which
  goes to the deck of these colours that sat least; all decks of a draft play each other. After each round the
  weaker half of a pair's new decks goes; the last judges the few best. What a deck wins is counted with who it played (`rates/2`).

  A new deck is worth having (`worth_adding?/3`) when it can be told from the known deck of its colours by its cards
  (`apart/2`: if it can't, the router couldn't either) and wins about as much, though nothing it has learned was
  learned for it. `add/4` gives it a place of its own with all its networks. A deck that doesn't earn its place in later
  turns, beside another of the same colours, loses it again (`weed/3`).
  """

  alias Doppelgang.{Card, Cube, DeckImprove, DeckNets, DeckSearch, DeckSet, Environment}
  alias Doppelgang.{Identify, Pod, StageLoop, Trophy, TypeTable, WholeDeck}

  # How much more a card of the idea is worth to a new deck: in standard deviations of what its cards are worth.
  @pull 2.0
  @enabler 0.6
  # Told apart less often than this two decks are the same one.
  @same 0.6
  # So much less than the known deck of its colours a new one may win, as none of its networks has learned from its own
  # games yet.
  @behind 0.02
  # Ideas with fewer cards than this can't fill a deck, and ideas this alike are one.
  @cards 9
  @alike 0.75
  @most 9

  ## Decks to try

  @doc """
  The ideas for decks of `spells` (cards): `%{name => %{card name => 0..1}}`, how much each card is a part of it. Those
  of `Doppelgang.DeckSearch.ideas/1`, each creature or card type and ability word that enough of the cards share, and
  artifacts and enchantments.
  """
  def ideas(spells) do
    themes =
      for {name, {payoffs, enablers}} <- DeckSearch.ideas(spells), name != "free", into: %{} do
        {name, Map.merge(Map.new(enablers, &{&1, @enabler}), Map.new(payoffs, &{&1, 1.0}))}
      end

    kinds =
      for card <- spells, kind <- kinds(card), reduce: %{} do
        acc -> Map.update(acc, kind, %{card.name => 1.0}, &Map.put(&1, card.name, 1.0))
      end

    for {name, cards} <- Map.merge(kinds, themes),
        map_size(cards) >= @cards,
        # What nearly every card is says nothing.
        map_size(cards) <= length(spells) * 0.6,
        into: %{},
        do: {name, cards}
  end

  defp kinds(card) do
    for(s <- card.subtypes, do: s |> to_string() |> String.downcase()) ++
      for(t <- card.types, t in [:artifact, :enchantment], do: "#{t}s") ++
      for k <- card.keywords, is_atom(k), do: "with #{k}"
  end

  @doc """
  The decks to try beside those of `bots` (`Doppelgang.DeckImprove`): `[%{id:, label:, colours:, parent:, tilt:}]`, at
  most #{@most} for each pair of colours, those with the most cards first. `tilt` is the idea's cards. Of ideas that are
  alike one is tried, and none that is among `made`, the labels of decks there are or were.
  """
  def candidates(env, bots, made \\ []) do
    # How many of a card there are says how much of the idea a table opens.
    supply = env |> Environment.source() |> Environment.cards() |> Enum.frequencies_by(& &1.name)

    for id <- first_of_each(bots), colours = bots.play.entries[id].meta.colours do
      {spells, _} = DeckSearch.cards(env, colours)
      names = Enum.map(spells, & &1.name)
      size = fn tilt -> Enum.sum(for {n, x} <- tilt, do: x * Map.get(supply, n, 0)) end

      spells
      |> ideas()
      |> Enum.sort_by(fn {name, tilt} -> {-size.(tilt), name} end)
      |> Enum.reduce([], fn {_, tilt} = idea, kept ->
        if Enum.any?(kept, fn {_, other} -> alike(tilt, other, names) > @alike end),
          do: kept,
          else: [idea | kept]
      end)
      |> Enum.reverse()
      |> Enum.take(@most)
      |> Enum.map(fn {name, tilt} ->
        label = "#{Enum.join(colours)} #{name}"
        %{id: DeckNets.id(label), label: label, colours: colours, parent: id, tilt: tilt}
      end)
      |> Enum.reject(&(&1.label in made))
    end
    |> List.flatten()
  end

  # Of several decks of the same colours new ones come from the first.
  defp first_of_each(bots) do
    bots.ids
    |> Enum.group_by(&Enum.sort(bots.play.entries[&1].meta.colours))
    |> Enum.map(fn {_, ids} ->
      Enum.min_by(ids, &{bots.play.entries[&1].meta[:found] || 0, &1})
    end)
    |> Enum.sort()
  end

  defp alike(a, b, names) do
    list = fn t -> Enum.map(names, &Map.get(t, &1, 0.0)) end
    Identify.cosine(list.(a), list.(b))
  end

  @doc "All networks of candidate `c` as `bots` would have them: its parent's, with the cards of its idea worth more."
  def parts(bots, c) do
    parts = WholeDeck.parts(bots, c.parent)
    cards = parts.draft.card_value

    spells =
      for {n, _} <- cards.offsets,
          Card.card?(n),
          card = Card.get(n),
          not Cube.land?(card),
          do: card

    worths = cards |> Doppelgang.CardModel.predict(spells) |> Nx.to_flat_list()
    by = Map.get(c, :pull, @pull) * spread(worths)

    offsets =
      Map.new(cards.offsets, fn {n, x} -> {n, x + by * Map.get(c.tilt, n, 0.0)} end)

    cards = %{cards | offsets: offsets}
    Map.new(parts, fn {stage, nets} -> {stage, %{nets | card_value: cards}} end)
  end

  defp spread(xs) do
    m = mean(xs)
    :math.sqrt(mean(Enum.map(xs, &((&1 - m) ** 2))))
  end

  @doc "`bots` that know the candidates `new` as decks beside their own (in memory only)."
  def with_candidates(bots, new) do
    bots =
      Enum.reduce(new, bots, fn c, bots ->
        copy = fn nets, more ->
          entry = nets.entries[c.parent]
          # Earlier versions are the parent's.
          meta = Map.merge(entry.meta, %{colours: c.colours, label: c.label, parent: c.parent})
          entry = Map.merge(entry, Map.merge(%{meta: meta}, more))

          %{
            nets
            | entries: Map.put(nets.entries, c.id, entry),
              labels: Map.put(nets.labels, c.id, c.label)
          }
        end

        %{
          bots
          | drafter: Map.update!(bots.drafter, :deck_nets, &copy.(&1, %{versions: []})),
            builder: Map.update!(bots.builder, :deck_nets, &copy.(&1, %{})),
            play: copy.(bots.play, %{})
        }
      end)

    bots
    |> WholeDeck.with_decks(Map.new(new, &{&1.id, parts(bots, &1)}))
    |> Map.put(:ids, Enum.uniq(bots.ids ++ Enum.map(new, & &1.id)))
  end

  ## Trying them

  @doc """
  Which deck sits where in each of `pods` drafts: `[%{seat => id}]`. No two decks of a draft have the same colours; of a
  pair's decks (`arms`: `[%{id:, colours:}]`) the one that sat least so far (`sat`: `%{id => seats}`) goes next.
  """
  def seating(arms, pods, seed, sat \\ %{}) do
    :rand.seed(:exsss, {seed, 11, 13})
    pairs = arms |> Enum.group_by(&Enum.sort(&1.colours), & &1.id) |> Map.values()

    {plans, _} =
      Enum.map_reduce(1..pods//1, sat, fn _, sat ->
        # With fewer pairs than seats some come twice.
        {ids, sat} =
          fn -> Enum.shuffle(pairs) end
          |> Stream.repeatedly()
          |> Stream.concat()
          |> Enum.take(8)
          |> Enum.map_reduce(sat, fn ids, sat ->
            id = Enum.min_by(ids, &{Map.get(sat, &1, 0), :rand.uniform()})
            {id, Map.update(sat, id, 1, fn n -> n + 1 end)}
          end)

        {ids |> Enum.shuffle() |> Enum.with_index() |> Map.new(fn {id, i} -> {i, id} end), sat}
      end)

    plans
  end

  @doc """
  Drafts seated as `plans` say, seeds from `base`, each deck against each other: `[%{seats: [%{id:, deck:}],
  games: [{seat, seat, points of the first}]}]`.
  """
  def drafts(cfg, bots, plans, base) do
    key = {__MODULE__, :bots}
    :persistent_term.put(key, bots)

    plans
    |> Enum.with_index(1)
    |> StageLoop.pmap(cfg.workers, nil, %{stage: :hunt}, fn {seats, k} ->
      bots = :persistent_term.get(key)
      seed = base + k
      drafters = Map.new(seats, fn {i, id} -> {i, DeckImprove.steered(bots, id)} end)
      drafts = Pod.draft(bots.ctx, seed, drafters)
      builders = Map.new(seats, fn {i, id} -> {i, DeckImprove.builder(bots, id)} end)
      decks = Pod.decks(bots.ctx, drafts, builders)
      player = &DeckImprove.player(bots.shared, bots.play.entries[seats[&1]])

      games =
        for a <- 0..7, b <- (a + 1)..7//1 do
          game = seed * 100 + a * 8 + b
          first = rem(:erlang.phash2(game), 2)
          result = Trophy.play(decks[a], player.(a), decks[b], player.(b), game, first)
          {a, b, Trophy.points(result)}
        end

      %{seats: for(i <- 0..7, do: %{id: seats[i], deck: decks[i]}), games: games}
    end)
    |> Enum.reject(&is_nil/1)
  after
    :persistent_term.erase({__MODULE__, :bots})
  end

  @doc """
  What each deck wins in `pods` (`drafts/4`) against the decks `field` (ids) on average, whoever it happened to play:
  `%{id => %{rate:, half:, drafts:}}` (`half`: 95%, a draft counting as one). A game's result is taken as half and the
  difference of both decks' strength.
  """
  def rates(pods, field) do
    seats =
      for p <- pods, {%{id: id}, i} <- Enum.with_index(p.seats) do
        {id,
         for {a, b, x} <- p.games, i in [a, b] do
           if i == a, do: {Enum.at(p.seats, b).id, x}, else: {Enum.at(p.seats, a).id, 1.0 - x}
         end}
      end
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    of = fn strength ->
      Map.new(seats, fn {id, drafts} ->
        {id,
         for(games <- drafts, do: mean(for {other, x} <- games, do: x - 0.5 + strength[other]))}
      end)
    end

    strength =
      Enum.reduce(1..50, Map.new(seats, fn {id, _} -> {id, 0.0} end), fn _, strength ->
        # A few drafts' worth of doubt, or two decks met once would push each other apart without end.
        now = Map.new(of.(strength), fn {id, xs} -> {id, Enum.sum(xs) / (length(xs) + 2)} end)
        level = mean(for id <- field, s = now[id], do: s)
        Map.new(now, fn {id, s} -> {id, 0.5 * strength[id] + 0.5 * (s - level)} end)
      end)

    Map.new(of.(strength), fn {id, xs} ->
      {id, %{rate: 0.5 + mean(xs), half: half(xs), drafts: length(xs)}}
    end)
  end

  @doc """
  Rounds of drafts (`rounds`: how many each) in which the candidates `new` sit beside the decks of `bots`. After each the
  weaker half of a pair's new decks goes (`next/5`), and into the last come only the few best that differ from the known
  deck, one for a pair, so that each has enough drafts to be judged by. `%{left: [candidate], pods:, last:}`: `last`
  is what the decks won in the last round alone, which had no part in choosing who is in it. Option `:drafts`: what plays them (`drafts/4`).
  """
  def probe(cfg, bots, new, rounds, base, opts \\ []) do
    all = with_candidates(bots, new)
    known = for id <- bots.ids, do: %{id: id, colours: bots.play.entries[id].meta.colours}
    play = Keyword.get(opts, :drafts, &drafts/4)
    count = length(rounds)

    rounds
    |> Enum.with_index(1)
    |> Enum.reduce(%{left: new, pods: [], last: %{}}, fn {n, round}, acc ->
      last? = round == count
      sat = acc.pods |> Enum.flat_map(& &1.seats) |> Enum.frequencies_by(& &1.id)
      plans = seating(known ++ acc.left, n, base + round, if(last?, do: %{}, else: sat))
      these = play.(cfg, all, plans, base + round * 10_000)
      pods = acc.pods ++ these

      if last? do
        %{acc | pods: pods, last: rates(these, bots.ids)}
      else
        left = next(acc.left, pods, bots.ids, round == count - 1)

        say(
          cfg,
          "round #{round}, #{n} drafts: #{length(acc.left)} new decks, #{length(left)} go on"
        )

        %{acc | pods: pods, left: left}
      end
    end)
  end

  # How many new decks the last round of a hunt judges.
  @finalists 6

  @doc "The candidates of `new` that go on after `pods`: the better half of each pair's, or (`final?`) those for the last round."
  def next(new, pods, field, final?) do
    rates = rates(pods, field)

    better = fn c ->
      case {rates[c.id], rates[c.parent]} do
        {%{rate: new}, %{rate: known}} -> new - known
        # One of them never sat down: nothing is known of the two.
        _ -> -1.0
      end
    end

    ranked = new |> Enum.sort_by(&{-better.(&1), &1.id}) |> Enum.group_by(& &1.parent)

    if final? do
      decks = pods |> Enum.flat_map(& &1.seats) |> Enum.group_by(& &1.id, & &1.deck)

      ranked
      |> Enum.flat_map(fn {_, list} ->
        list
        |> Enum.filter(&(apart(decks[&1.parent] || [], decks[&1.id] || []) >= @same))
        |> Enum.take(1)
      end)
      |> Enum.sort_by(&{-better.(&1), &1.id})
      |> Enum.take(@finalists)
    else
      Enum.flat_map(ranked, fn {_, list} ->
        Enum.take(list, max(div(length(list) + 1, 2), 1))
      end)
    end
  end

  ## Judging them

  @doc """
  How often a deck of `a` or `b` (lists of decks) is known for what it is by its cards alone, from a table made of other
  such decks (`Doppelgang.TypeTable`): 0.5 when they are the same deck, 1.0 when they never look alike.
  """
  def apart(a, b) when length(a) < 4 or length(b) < 4, do: 0.5

  def apart(a, b) do
    names = Enum.uniq(List.flatten(a ++ b))
    types = [%{id: "a", colours: []}, %{id: "b", colours: []}]

    halves = fn list ->
      list |> Enum.with_index() |> Enum.split_with(fn {_, i} -> rem(i, 2) == 0 end)
    end

    {{a1, a2}, {b1, b2}} = {halves.(a), halves.(b)}

    right = fn {fa, fb}, {ta, tb} ->
      table =
        TypeTable.table(
          types,
          TypeTable.add(nil, for({d, _} <- fa, do: {"a", d}) ++ for({d, _} <- fb, do: {"b", d})),
          names
        )

      first = fn d -> hd(DeckNets.mixture(%{table: table}, d)) > 0.5 end

      (Enum.count(ta, fn {d, _} -> first.(d) end) / length(ta) +
         Enum.count(tb, fn {d, _} -> not first.(d) end) / length(tb)) / 2
    end

    (right.({a1, b1}, {a2, b2}) + right.({a2, b2}, {a1, b1})) / 2
  end

  @doc """
  Whether a new deck deserves a place: `new` and `parent` are its and the known deck's `rates/2`, `apart` how often they
  are told apart. It is judged against the known deck of its colours: it must win about as much, or more. That it can be
  told apart only guards against having the same deck twice.
  """
  def worth_adding?(new, parent, apart),
    do: apart >= @same and new.rate >= parent.rate - @behind

  # Drafts of each round, for a whole hunt, and how many new decks one hunt may add: each makes a turn longer.
  @rounds [100, 80, 120]
  @new 2
  # And how many decks an environment has at most.
  @places 16

  @doc """
  A whole hunt from the seed `base`: `[%{deck: candidate, new:, parent:, apart:, decks:, add?:}]`, best first, of the new
  decks that came to the last round. Options: `scale` (1.0, of the drafts), `rounds`.
  """
  def run(cfg, bots, base, opts \\ []) do
    scale = Keyword.get(opts, :scale, 1.0)
    rounds = opts |> Keyword.get(:rounds, @rounds) |> Enum.map(&max(round(&1 * scale), 2))
    base_dir = DeckNets.dir(cfg.dirs.play)
    made = for id <- DeckSet.ids(cfg.dirs.play), do: DeckNets.meta(base_dir, id)[:label]
    result = probe(cfg, bots, candidates(cfg.env, bots, made), rounds, base, opts)
    decks = result.pods |> Enum.flat_map(& &1.seats) |> Enum.group_by(& &1.id, & &1.deck)

    rows =
      for c <- result.left, new = result.last[c.id], parent = result.last[c.parent] do
        apart = apart(decks[c.parent] || [], decks[c.id] || [])
        good? = worth_adding?(new, parent, apart)
        %{deck: c, new: new, parent: parent, apart: apart, decks: decks[c.id], good?: good?}
      end
      |> Enum.sort_by(&{&1.parent.rate - &1.new.rate, &1.deck.id})

    # One new deck for a pair at a time.
    chosen =
      rows
      |> Enum.filter(& &1.good?)
      |> Enum.uniq_by(& &1.deck.parent)
      |> Enum.take(max(min(@new, @places - length(bots.ids)), 0))
      |> Enum.map(& &1.deck.id)

    Enum.map(rows, &Map.put(&1, :add?, &1.deck.id in chosen))
  end

  @doc "`run/4`'s decks as a table, each with the cards of its idea it plays most."
  def describe(rows, bots) do
    "| New deck | Beside | Wins | The known deck wins | Told apart | Drafts | Cards of the idea it plays most | |\n|---|---|---|---|---|---|---|---|\n" <>
      Enum.map_join(rows, "\n", fn r ->
        "| #{r.deck.label} | #{DeckImprove.label(bots, r.deck.parent)} | #{pc(r.new.rate)} +-#{pc(r.new.half)} | " <>
          "#{pc(r.parent.rate)} +-#{pc(r.parent.half)} | #{round(100 * r.apart)}% | #{r.new.drafts} | " <>
          "#{Enum.join(core(r.deck, r.decks), ", ")} | #{if r.add?, do: "added"} |"
      end) <> "\n"
  end

  @doc "The cards of its idea that candidate `c`'s `decks` play most, at most eight."
  def core(c, decks) do
    decks
    |> Enum.flat_map(&Enum.uniq/1)
    |> Enum.filter(&(Map.get(c.tilt, &1, 0.0) > 0))
    |> Enum.frequencies()
    |> Enum.sort_by(fn {n, k} -> {-k, n} end)
    |> Enum.take(8)
    |> Enum.map(&elem(&1, 0))
  end

  defp pc(x), do: "#{Float.round(100.0 * x, 1)}%"

  ## Their place

  @doc "Those of `rows` (`run/4`) that are worth it get their place (`add/4`), and the index knows them by the decks they drafted here."
  def settle(cfg, bots, rows, turn) do
    chosen = Enum.filter(rows, & &1.add?)
    for r <- chosen, do: add(cfg.dirs, bots, r.deck, turn)

    if chosen != [],
      do: TypeTable.refresh(cfg.env, cfg.dirs, for(r <- chosen, d <- r.decks, do: {r.deck.id, d}))

    Enum.map(chosen, & &1.deck)
  end

  @doc "Gives candidate `c` a place beside the decks in the folders `dirs`, with all its networks (`parts/2`); `turn` is when."
  def add(dirs, bots, c, turn) do
    parts = parts(bots, c)

    for {stage, dir} <- dirs do
      base = DeckNets.dir(dir)

      DeckNets.put_entry(
        base,
        c.id,
        Map.merge(parts[stage], %{
          params: DeckNets.entry(base, c.parent).params,
          meta: %{
            # What it starts from has learned something, so later decks may start from it too.
            gen: 1,
            promotions: [],
            parent: c.parent,
            label: c.label,
            colours: c.colours,
            stays: true,
            found: turn
          }
        })
      )
    end

    :ok
  end

  @doc """
  The decks that don't earn their place: of several of the same colours, one that is clearly behind another of them and
  below half, or that has become the same deck (the weaker of the two). `standing` is `%{id => %{rate:, half:, drafts:,
  since:}}` over some turns, `apart` a function of two ids. Every pair keeps a deck, and none goes before it had
  `grace` drafts.
  """
  def weed(bots, standing, apart, grace \\ 200) do
    bots.ids
    |> Enum.group_by(&Enum.sort(bots.play.entries[&1].meta.colours))
    |> Enum.flat_map(fn {_, ids} ->
      seen =
        ids
        |> Enum.filter(&match?(%{drafts: n} when n >= grace, standing[&1]))
        |> Enum.sort_by(&{-standing[&1].rate, &1})

      case seen do
        [best | others] ->
          Enum.filter(others, fn id ->
            {s, b} = {standing[id], standing[best]}
            clearly? = b.rate - s.rate > :math.sqrt(b.half ** 2 + s.half ** 2)
            (clearly? and s.rate < 0.5) or apart.(best, id) < @same
          end)

        [] ->
          []
      end
    end)
  end

  defp say(cfg, text), do: if(cfg[:say], do: cfg.say.(text))

  defp mean([]), do: 0.0
  defp mean(xs), do: Enum.sum(xs) / length(xs)

  defp half(xs) when length(xs) < 2, do: 1.0

  defp half(xs) do
    m = mean(xs)
    1.96 * :math.sqrt(Enum.sum(Enum.map(xs, &((&1 - m) ** 2))) / (length(xs) - 1) / length(xs))
  end
end
