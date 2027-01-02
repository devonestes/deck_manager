defmodule Doppelgang.CardRows do
  @moduledoc """
  What there is to know at a decision before the game, card by card, as the networks read it (`Doppelgang.CardNet`): for a pick every card
  of the pack, every card taken and when, every card seen in earlier packs, how often, how late and whether it came back, what the packs of the
  set hold; for building every card of the pool; for a deck every card in it; for an opening hand every card in it, the whole deck and the
  opponent's.

  A row is a card, by the same encoding as in a game (`Doppelgang.Objects.card/1`), and facts about it here (`Doppelgang.Objects.told/1`):
  a key and a number, hashed to a place. Besides what can be seen at the decision these are only numbers that were counted or learned: what the
  card is worth to the deck type, how decks did that drew it (`Doppelgang.CardStats`), how many copies the packs hold. Nothing here says
  what is good, and nothing knows a card, a set or a mechanic by name. What isn't about one card is in a row without one (`seat`, `type`).

  Rows come as blobs (`Doppelgang.Objects.pack/1`); the groups of an example's blobs are never the same ones, and blobs that many
  examples share are to be the same binary.
  """

  alias Doppelgang.{Card, CardSet, CardStats, Companion, Environment, Objects, Worth}

  # To be raised when the same facts come to have other keys: what was learned of them then begins again.
  @version 1

  # The first few are also read by their most (`most/0`).
  @groups ~w(this here mine deck hand theirs left seen set seat type)a
  @most 6
  # What a row counts for in its group's sum: about one over how many there are.
  @scales [1.0, 0.15, 0.06, 0.05, 0.25, 0.05, 0.1, 0.02, 0.01, 1.0, 1.0]
  @numbers @groups |> Enum.with_index() |> Map.new()

  # Those who sit round a table: a pack comes back after so many picks.
  @seats 8
  @packs 24

  def version, do: @version
  def groups, do: @groups
  def most, do: @most
  def scales, do: @scales

  defp small(n), do: n / 5
  defp flag(true), do: 1
  defp flag(false), do: 0

  ## Rows

  defp row(group, card, now, times \\ 1)

  defp row(group, nil, now, times), do: {@numbers[group], times, 0, <<>>, now}

  defp row(group, %Card{} = card, now, times) do
    {hash, part} = Objects.card(card)
    {@numbers[group], min(times, 255), hash, part, now}
  end

  defp card(%Card{} = card), do: card
  defp card(name), do: if(Card.known?(name), do: Card.get_any(name))

  defp name(%{name: name}), do: name
  defp name(name), do: name

  ## What is known of cards wherever they are

  @doc """
  What was counted and learned of the cards at `place` (an environment, or `{environment, _}`; nil for none) for a deck type whose
  `ratings` say what they are worth to it (nil for nobody's): to be given to the functions below. Kept as long as both stay the same.
  """
  def about(place, ratings \\ nil) do
    environment = environment(place)
    stats = CardStats.get(environment)
    kept = Process.get(__MODULE__, [])

    case Enum.find(kept, fn {e, r, s, _} -> e == environment and r == ratings and s == stats end) do
      {_, _, _, about} ->
        about

      nil ->
        about = known(environment && source(environment), ratings, stats)
        Process.put(__MODULE__, Enum.take([{environment, ratings, stats, about} | kept], 64))
        about
    end
  end

  defp environment({environment, _}), do: environment(environment)
  defp environment(nil), do: nil
  defp environment(e) when is_atom(e), do: e

  defp environment(name) do
    case Environment.parse(name) do
      {:ok, e} -> e
      :error -> nil
    end
  end

  @doc "As `about/2`, of what the cards are drafted from (`Doppelgang.Environment.source/1`; nil for nothing) and `stats` (`Doppelgang.CardStats.get/1`) themselves."
  def known(source, ratings, stats) do
    worths = Worth.table(ratings)
    packs = packs(source)

    # (Basic lands too: no pack holds them, but decks do.)
    counted = for name <- Map.keys(stats), is_binary(name), do: name
    names = Enum.uniq(Map.keys(packs) ++ Map.keys(ratings || %{}) ++ counted)

    cards =
      for name <- names, into: %{} do
        {name, Objects.told(told_of(name, packs, worths, ratings, stats))}
      end

    set =
      for {name, _} <- Enum.sort(packs), c = card(name), do: row(:set, c, cards[name])

    %{cards: cards, set: Objects.pack(set), stats: stats}
  end

  defp told_of(name, packs, worths, ratings, stats) do
    {copies, balanced} = Map.get(packs, name, {0, []})

    shown =
      [{{:shown, :games}, :math.log10(1 + Map.get(stats[:games] || %{}, name, 0))}] ++
        for({what, x} <- Map.get(stats, name, %{}), do: {{:shown, what}, x}) ++
        for(colour <- balanced, do: {{:balanced, colour}, 1})

    [
      {{:copies, :in_packs}, small(copies)},
      {:worth, Worth.over(worths, name)},
      {:rated, flag(is_map_key(ratings || %{}, name))}
      | shown
    ]
  end

  defp source(environment) do
    key = {__MODULE__, :source, environment}

    with nil <- :persistent_term.get(key, nil) do
      source = Environment.source(environment)
      :persistent_term.put(key, source)
      source
    end
  end

  # How many of each card the packs of a whole draft hold on average, and as what colours packs are made to hold it.
  defp packs(nil), do: %{}

  defp packs(%CardSet{} = set) do
    balanced =
      for {_, names} <- set.balanced, {name, colour} <- names, reduce: %{} do
        acc -> Map.update(acc, name, [colour], &[colour | &1])
      end

    for {name, n} <- CardSet.expected(set, @packs),
        into: %{},
        do: {name, {n, Map.get(balanced, name, [])}}
  end

  defp packs(cards) do
    share = min(@packs * 15 / max(length(cards), 1), 1.0)
    for {name, n} <- Enum.frequencies_by(cards, & &1.name), into: %{}, do: {name, {n * share, []}}
  end

  @doc "All cards of the environment as `about/2` knows them: a blob."
  def set(about), do: about.set

  defp of(about, name), do: Map.get(about.cards, name, <<>>)

  ## A pick

  @doc """
  A seat before a pick: the packs it has `seen` before this one (oldest first), its `pool` (in the order it was taken), the `pack`
  and the cards a pack begins with. All cards or their names. The same for every network that is asked.
  """
  def sight(seen, pool, pack, pack_size) do
    key = {pack_size, pool, pack, seen}

    case Process.get({__MODULE__, :sight}) do
      {^key, sight} ->
        sight

      _ ->
        sight = looked(Enum.map(seen, &names/1), names(pool), names(pack), pack_size)
        Process.put({__MODULE__, :sight}, {key, sight})
        sight
    end
  end

  defp names(cards), do: Enum.map(cards, &name/1)

  defp looked(seen, pool, pack, pack_size) do
    now = max(length(seen), length(pool))
    packs = List.to_tuple(seen)

    # Of every card seen: how often, when last and how late in a pack, and what became of it on the pack's way round.
    met =
      seen
      |> Enum.zip(pool ++ List.duplicate(nil, max(now - length(pool), 0)))
      |> Enum.with_index()
      |> Enum.reduce(%{}, fn {{cards, took}, i}, met ->
        met =
          for n <- cards, reduce: met do
            met ->
              at = pack_size - length(cards)

              case met do
                %{^n => m} ->
                  %{
                    met
                    | n => %{m | times: m.times + 1, last: i, at: at, latest: max(m.latest, at)}
                  }

                _ ->
                  Map.put(met, n, %{
                    times: 1,
                    last: i,
                    at: at,
                    latest: at,
                    back: 0,
                    gone: 0,
                    taken: 0
                  })
              end
          end

        met
        |> round_trip(before(packs, i), cards)
        |> note(if(took, do: [took], else: []), :taken)
      end)
      |> round_trip(before(packs, now), pack)

    %{
      pack: pack,
      pool: pool,
      met: met,
      now: now,
      pack_size: pack_size,
      round: div(now, pack_size),
      here: Enum.frequencies(pack),
      held: Enum.frequencies(pool)
    }
    |> then(&Map.merge(&1, %{seen: seen_blob(&1), seat: seat_blob(&1)}))
  end

  # The same pack one time round the table before, if this one is what is left of it.
  defp before(packs, i) when i >= @seats and tuple_size(packs) > i - @seats,
    do: elem(packs, i - @seats)

  defp before(_packs, _i), do: []

  defp round_trip(met, before, pack) when length(before) == length(pack) + @seats do
    gone = before -- pack
    if length(gone) == @seats, do: met |> note(pack, :back) |> note(gone, :gone), else: met
  end

  defp round_trip(met, _before, _pack), do: met

  defp note(met, names, what) do
    for n <- names, reduce: met do
      met when is_map_key(met, n) -> update_in(met[n][what], &(&1 + 1))
      met -> met
    end
  end

  defp seen_blob(s) do
    for {name, m} <- Enum.sort(s.met), c = card(name) do
      row(:seen, c, name |> met_facts(s, m) |> Objects.told())
    end
    |> Objects.pack()
  end

  defp met_facts(name, s, m) do
    [
      {{:met, :times}, small(m.times)},
      {{:met, :ago}, small(s.now - m.last)},
      {{:met, :at}, small(m.at)},
      {{:met, :latest}, small(m.latest)},
      {{:met, :this_round}, flag(div(m.last, s.pack_size) == s.round)},
      {{:met, :back}, m.back},
      {{:met, :gone}, m.gone},
      {{:met, :taken}, small(m.taken)},
      {{:met, :here}, flag(is_map_key(s.here, name))}
    ]
  end

  defp seat_blob(s) do
    pick = rem(s.now, s.pack_size)

    facts = [
      {:seat, 1},
      {{:round, s.round}, 1},
      {:pick, small(pick)},
      {{:pick, pick}, 1},
      {:taken, small(length(s.pool))},
      {:in_pack, small(length(s.pack))},
      {:pack_size, small(s.pack_size)},
      {:to_come, small(3 * s.pack_size - s.now)}
    ]

    Objects.pack([row(:seat, nil, Objects.told(facts))])
  end

  @doc """
  The examples of a pick (`sight/4`), a card of the pack each, for a network of the type whose cards `about/2` tells of: `{shared, own}`,
  blobs all of them read and the blobs of each.
  """
  def pick(s, about) do
    # (Every card of the pack is in it for all; the one asked about once more by itself.)
    told = Map.new(s.here, fn {name, n} -> {name, of(about, name) <> here_facts(s, name, n)} end)
    here = for n <- s.pack, c = card(n), do: row(:here, c, told[n])
    own = for n <- s.pack, do: [Objects.pack([row(:this, card(n), told[n])])]
    {[Objects.pack(here), mine(s, about, []), s.seen, s.seat, about.set], own}
  end

  defp here_facts(s, name, n) do
    facts = [{:here, small(n)}, {:held, small(Map.get(s.held, name, 0))}]

    Objects.told(
      if m = s.met[name], do: facts ++ met_facts(name, s, m), else: [{:new, 1} | facts]
    )
  end

  # Every card taken, one by one, with when that was.
  defp mine(s, about, colours) do
    for {n, i} <- Enum.with_index(s.pool), c = card(n) do
      facts = [
        {{:taken, :ago}, small(s.now - i)},
        {{:taken, :at}, small(rem(i, s.pack_size))},
        {{:taken, :round, div(i, s.pack_size)}, 1},
        {:held, small(s.held[n])}
      ]

      row(:mine, c, of(about, n) <> Objects.told(outside(c, colours) ++ facts))
    end
    |> Objects.pack()
  end

  # How many of a card's colours a deck of `colours` hasn't.
  defp outside(_card, []), do: []
  defp outside(card, colours), do: [{:off, length(Card.colours(card) -- colours)}]

  @doc """
  The examples of the question which deck a seat (`sight/4`) is heading for or should: `{shared, own}`, a deck type each. Of a type `types`
  says its colours, how strong it is, how common (`prior:`), and by its card worths (`about:`, `about/2`) what every card of the
  environment is to it.
  """
  def types(s, types, here_about) do
    here =
      for n <- s.pack,
          c = card(n),
          do: row(:here, c, of(here_about, n) <> here_facts(s, n, s.here[n]))

    own =
      for t <- types do
        facts =
          [
            {:type, 1},
            {:strength, t.strength * 1.0},
            {:prior, t.prior * 1.0},
            {:types, small(length(types))}
          ] ++
            for c <- t.colours, do: {{:plays, c}, 1}

        [
          mine(s, t.about, t.colours),
          t.about.set,
          Objects.pack([row(:type, nil, Objects.told(facts))])
        ]
      end

    {[Objects.pack(here), s.seen, s.seat], own}
  end

  ## Decks, pools and hands

  @doc "Every card of a deck (names, with its companion) as a blob, and how decks with as many lands did."
  def deck(names, about) do
    lands = Enum.count(Companion.starting(names), &Card.land?(Card.get_any(&1)))
    shown = [{:type, 1}, {{:shown, :lands}, Map.get(about.stats, {:lands, lands}, 0.0)}]
    Objects.pack([row(:type, nil, Objects.told(shown)) | cards(names, :deck, about)])
  end

  @doc "The opponent's decklist, as `about/2` says what its cards are worth to them: a blob."
  def theirs(names, about), do: names |> cards(:theirs, about) |> Objects.pack()

  defp cards(names, group, about) do
    companion = Companion.chosen(names)
    size = length(names)

    for {n, k} <- names |> Enum.frequencies() |> Enum.sort(), c = card(n) do
      facts = [{:copies, small(k)}, {:of, small(size / 10)}, {:companion, flag(n == companion)}]
      row(group, c, of(about, n) <> Objects.told(facts), k)
    end
  end

  @doc "The examples of building from `pool` (names): `{shared, own}`, a card of `asked` (names) each."
  def pool(pool, asked, about) do
    held = Enum.frequencies(pool)
    told = fn n -> of(about, n) <> Objects.told([{:held, small(Map.get(held, n, 0))}]) end
    mine = for {n, k} <- Enum.sort(held), c = card(n), do: row(:mine, c, told.(n), k)
    seat = row(:seat, nil, Objects.told([{:pool, 1}, {:taken, small(length(pool))}]))
    own = for n <- asked, do: [Objects.pack([row(:this, card(n), told.(n))])]
    {[Objects.pack(mine), Objects.pack([seat])], own}
  end

  @doc """
  An opening hand (names), as it would be kept: a blob for its cards and one for what isn't a card. `about/2` is its deck's; `there`
  `%{first:, deck:, back:, mulligans:, kept:, like:}`: who begins, how many cards the deck has, the cards put back, how often the opponent went down a
  card and whether they have kept (nil: not known), and what makes hands alike (`Doppelgang.CardStats.like/1`).
  """
  def hand(names, about, there) do
    rows = fn names, group ->
      held = Enum.frequencies(names)

      for {n, k} <- Enum.sort(held), c = card(n) do
        row(group, c, of(about, n) <> Objects.told([{:copies, small(k)}]), k)
      end
    end

    kept = length(names)

    facts = [
      {:hand, 1},
      {:first, flag(there.first)},
      {:kept, small(kept)},
      {{:kept, kept}, 1},
      {:deck, small(there.deck / 10)},
      {:their_mulligans, there.mulligans},
      {{:they_kept, there.kept}, flag(there.kept != nil)},
      {{:shown, :hand}, Map.get(about.stats, {:hand, there.like}, 0.0)}
    ]

    [
      Objects.pack(rows.(names, :hand)),
      Objects.pack([row(:seat, nil, Objects.told(facts)) | rows.(there.back, :left)])
    ]
  end

  @doc "A card by itself, among those a deck of `colours` at the place of `about/2` could play: `{shared, own}`, a card of `cards` each."
  def worth(cards, about, colours) do
    plays = [{:type, 1} | for(c <- colours, do: {{:plays, c}, 1})]

    own =
      for c <- cards do
        facts = outside(c, colours)
        [Objects.pack([row(:this, c, of(about, c.name) <> Objects.told(facts))])]
      end

    {[about.set, Objects.pack([row(:type, nil, Objects.told(plays))])], own}
  end

  # The cards of a game that are looked at: an opening hand and what most games still see.
  @drawn 20

  @doc "A deck as it came off the shuffle (`order`, names), `first?` if its player begins: the opening hand and the draws one by one, a list of blobs."
  def shuffle(order, first?) do
    rows =
      for {n, i} <- order |> Enum.take(@drawn) |> Enum.with_index(), c = card(n) do
        if i < 7, do: row(:hand, c, <<>>), else: row(:mine, c, drawn(i - 6))
      end

    [Objects.pack([row(:seat, nil, if(first?, do: first(), else: <<>>)) | rows])]
  end

  defp drawn(i), do: Objects.told([{:draw, small(i)}, {{:draw, i}, 1}])
  defp first, do: Objects.told([{:shuffled, 1}, {:first, 1}])
end
