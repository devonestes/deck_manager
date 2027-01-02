defmodule Doppelgang.InputAudit.Before do
  @moduledoc """
  As `Doppelgang.InputAudit`, for the networks before the game: which of what is known at a decision changes what they read.

  A decision (`decisions/2`) is what there is to know at it, as the engine has it (a seat as `Doppelgang.Draft.run/2` tells it, the
  `Doppelgang.CardSet`, the numbers of `Doppelgang.CardStats`, the types as `Doppelgang.DeckNets` describes them, a player's
  `Doppelgang.View` at a mulligan), and how the rows of single cards (`Doppelgang.CardRows`) come of it. `facts/2` changes every number, name,
  card, list and flag in it, wherever it stands, and sees whether a row changes. Nothing here lists what there is: a field added to any of
  these is changed from the day it exists. What no row reads needs a reason in the decision's `unread:`.

  Every term of a card is the same for all of them (`Doppelgang.Objects.card/1`); `terms/1` says which of them each network read before.
  """

  alias Doppelgang.{
    BuildStudent,
    Card,
    CardModel,
    CardRows,
    CardStats,
    DeckModel,
    DeckNets,
    Draft,
    DraftRouter,
    Environment,
    HandModel,
    InputAudit,
    Objects,
    PickModel,
    PickTiming,
    Synergy,
    Terms,
    TrainEnv,
    Traits
  }

  alias Doppelgang.Agents.Rules

  @networks [:picks, :timing, :worths, :building, :judge, :hands, :mana, :router, :choice]

  ## Changing everything

  # Of a long list or map so many things are changed.
  @each 8

  @doc """
  What `decision` (`decisions/2`) reads: `[%{path:, read: boolean, why: nil | text}]`, a path for each kind of fact (`[:seat, :packs, :each,
  :each]`; `:order`, `:fewer` and `:more` are a list's). Options: `:rows`, another way to make rows of the facts, to see what would be missed.
  """
  def facts(%{facts: all} = decision, opts \\ []) do
    rows = Keyword.get(opts, :rows, decision.rows)
    # What is the same whenever the decision comes up is no news to anybody.
    values =
      for facts <- all, {path, value, _} <- leaves(facts), reduce: %{} do
        acc -> Map.update(acc, path, MapSet.new([value]), &MapSet.put(&1, value))
      end

    always? = fn path -> length(all) > 1 and MapSet.size(values[path]) == 1 end

    # (Of many of a kind, each has to be noticed: the packs a seat has seen as well as the one before it.)
    for facts <- all,
        was = rows.(facts),
        {path, _, other} <- leaves(facts),
        not always?.(path),
        reduce: %{} do
      acc ->
        case acc do
          %{^path => false} ->
            acc

          _ ->
            case tried(fn -> rows.(other) end) do
              # (What can't be is no fact.)
              :failed -> Map.put_new(acc, path, nil)
              now -> Map.put(acc, path, was != now)
            end
        end
    end
    |> Map.new(fn {path, read} -> {path, read == true} end)
    |> Enum.sort()
    |> Enum.map(fn {path, read} ->
      %{path: path, read: read, why: if(not read, do: why(decision.unread, path))}
    end)
  end

  defp tried(fun) do
    fun.()
  rescue
    _ -> :failed
  catch
    _, _ -> :failed
  end

  @doc "The reason in `unread` (`%{path => why}`) that covers `path`: its own or that of something it is part of."
  def why(unread, path) do
    path
    |> length()
    |> Range.new(1, -1)
    |> Enum.find_value(&unread[Enum.take(path, &1)])
  end

  # `[{path, what is there, everything with that changed}]`.
  defp leaves(facts), do: leaves(facts, [], & &1)

  defp leaves(%Card{} = card, path, put),
    do: [{Enum.reverse(path), card.name, put.(another(card))}]

  defp leaves(%MapSet{} = set, path, put),
    do: [{Enum.reverse(path), set, put.(MapSet.put(set, :audited))}]

  defp leaves(%{} = map, path, put) do
    {named, others} = map |> plain() |> Map.to_list() |> Enum.split_with(&is_atom(elem(&1, 0)))
    others = spread(Enum.sort(others))

    for({k, v} <- named, leaf <- leaves(v, [k | path], &put.(Map.put(map, k, &1))), do: leaf) ++
      for(
        {k, v} <- others,
        leaf <- leaves(v, [:each | path], &put.(Map.put(map, k, &1))),
        do: leaf
      )
  end

  defp leaves([], path, put), do: [{Enum.reverse([:more | path]), [], put.([:audited])}]

  defp leaves(list, path, put) when is_list(list) do
    if List.improper?(list) do
      []
    else
      each =
        for {v, i} <- spread(Enum.with_index(list)),
            leaf <- leaves(v, [:each | path], &put.(List.replace_at(list, i, &1))),
            do: leaf

      turned =
        for i <- spread(Enum.to_list(0..(length(list) - 2)//1)),
            other = turned(list, i),
            other != list,
            do: {Enum.reverse([:order | path]), list, put.(other)}

      fewer = {Enum.reverse([:fewer | path]), list, put.(Enum.drop(list, -1))}

      each ++ turned ++ [fewer]
    end
  end

  defp leaves(tuple, path, put) when is_tuple(tuple) do
    for i <- 0..(tuple_size(tuple) - 1)//1,
        leaf <- leaves(elem(tuple, i), [i | path], &put.(put_elem(tuple, i, &1))),
        do: leaf
  end

  defp leaves(value, path, put) do
    for other <- others(value), do: {Enum.reverse(path), value, put.(other)}
  end

  # Two next to each other the other way round.
  defp turned(list, i) do
    {before, [a, b | rest]} = Enum.split(list, i)
    before ++ [b, a | rest]
  end

  # (By enough to be seen in 16 bits.)
  defp others(n) when is_integer(n), do: [n + max(div(n, 2), 1)]
  defp others(n) when is_number(n), do: [n + max(n / 2, 1.0)]
  defp others(b) when is_boolean(b), do: [not b]
  defp others(nil), do: [1, true, :audited]
  defp others(a) when is_atom(a), do: [:audited, nil]

  defp others(name) when is_binary(name),
    do: [if(Card.card?(name), do: another(Card.get(name)).name, else: name <> "!")]

  defp others(_), do: []

  defp plain(%_{} = struct), do: Map.from_struct(struct)
  defp plain(map), do: map

  defp spread(list), do: Enum.take_every(list, max(div(length(list), @each), 1))

  # Another card that does other things.
  defp another(card),
    do: Enum.find([Card.get("Shivan Dragon"), Card.get("Grizzly Bears")], &(&1.name != card.name))

  ## The decisions

  @doc "What is asked before the first turn and no network answers, `%{kind => why}`."
  def by_rule do
    %{
      play_or_draw:
        "`Doppelgang.Agents.Rules` always plays first when asked (the owner's decision, 2 January 2027), and in every game bots learn from " <>
          "the first deck begins; `Doppelgang.HandModel.mulligan_value/5` of seven cards, first or second, is what a network would say"
    }
  end

  @cache "worked out from the rest"

  @doc """
  The decisions before a game in `env`, as they come up in a draft of its own and its games: `[%{what:, networks:, facts: [facts], rows: fn facts -> rows end,
  unread: %{path => why}}]`. Options: `:seed`.
  """
  def decisions(env, opts \\ []) do
    source = Environment.source(env)
    cards = Environment.cards(source)
    seed = Keyword.get(opts, :seed, 1)
    values = Environment.values(env, cards)
    seats = Draft.run(source, seed: 840_000 + seed, values: values)

    decks =
      for s <- seats,
          do: s.picks |> Doppelgang.Deckbuilder.build(values) |> Doppelgang.Deckbuilder.decklist()

    there = %{
      env: env,
      source: source,
      stats: CardStats.get(env),
      values: values,
      # (What no pack holds nobody can take.)
      names: cards |> Enum.map(& &1.name) |> Enum.uniq(),
      seats: seats,
      decks: decks
    }

    [
      pick(there),
      which_deck(there),
      building(there),
      deck(there),
      lands(there),
      worths(there),
      hand(there)
    ]
  end

  # As `Doppelgang.CardRows.known/3`, kept for the next change: most of them change something else.
  defp known(source, ratings, stats) do
    key = {source, ratings, stats}
    kept = Process.get(__MODULE__, [])

    case List.keyfind(kept, key, 0) do
      {_, about} ->
        about

      nil ->
        about = CardRows.known(source, ratings, stats)
        Process.put(__MODULE__, Enum.take([{key, about} | kept], 8))
        about
    end
  end

  # A seat before its pick number `k`, as it was then.
  defp at(seat, k),
    do: %{seat | picks: Enum.take(seat.picks, k), packs: Enum.take(seat.packs, k + 1), timing: []}

  defp sight(%{seat: seat}) do
    {seen, [pack]} = Enum.split(seat.packs, length(seat.packs) - 1)
    CardRows.sight(seen, seat.picks, pack, length(hd(seat.packs)))
  end

  @seat_unread %{
    [:seat, :seat] =>
      "a number without meaning: who sits beside whom is read from what comes round",
    [:seat, :openness] => "worked out from the packs seen, which are read",
    [:seat, :archetype] => "only the drafters made from people's drafts have it",
    [:seat, :packs, :each, :order] => "the cards of a pack lie in no order",
    [:seat, :timing] => "what the picks teach, not what a seat knows"
  }

  @source_unread %{
    [:source, :id] => "the set's name",
    [:source, :title] => "the set's name",
    [:source, :booster] => "the kind of booster, by name: what it holds is read",
    [:source, :total] => "how many cards the set has, those the engine can't play too",
    [:source, :skipped] => "how many cards the engine can't play",
    [:source, :sheets, :each, :order] => "a list in the order of the file",
    [:source, :variants, :order] => "a list in the order of the file"
  }

  defp pick(there) do
    ratings = there.values

    %{
      what: "pick",
      networks: [:picks, :timing],
      facts: [
        %{
          seat: at(hd(there.seats), 24),
          source: there.source,
          stats: of_cards(there.stats, there.names),
          ratings: ratings
        }
      ],
      rows: fn f ->
        f |> sight() |> CardRows.pick(known(f.source, f.ratings, f.stats))
      end,
      unread: @seat_unread |> Map.merge(@source_unread)
    }
  end

  defp which_deck(there) do
    nets = there.env |> TrainEnv.dir(:draft) |> DeckNets.load() |> DeckNets.get()

    %{
      what: "which deck",
      networks: [:router, :choice],
      facts: [
        %{
          seat: at(hd(there.seats), 24),
          source: there.source,
          stats: of_cards(there.stats, there.names),
          # (A few of its types are as good as all.)
          table:
            Map.merge(nets.table, %{
              types: Enum.take(nets.table.types, 3),
              prior: Enum.take(nets.table.prior, 3)
            })
        }
      ],
      rows: fn f ->
        {seen, [pack]} = Enum.split(f.seat.packs, length(f.seat.packs) - 1)
        names = &Enum.map(&1, fn c -> c.name end)
        about = &known(f.source, &1, f.stats)

        DraftRouter.examples(
          f.table,
          Enum.map(seen, names),
          names.(f.seat.picks),
          names.(pack),
          length(hd(f.seat.packs)),
          about
        )
      end,
      unread:
        @seat_unread
        |> Map.merge(@source_unread)
        |> Map.merge(%{
          [:table, :k] => "how many types there are: read as their number",
          [:table, :base] => @cache,
          [:table, :fit] =>
            "how well cards, by name, go with the decks the identify stage described: read by the router's other inputs",
          [:table, :lift] => "as fit",
          [:table, :strength] =>
            "how strong the types were when they were found: how strong they are now is read",
          [:table, :place] => "the set's name",
          [:table, :types, :each, :worth] => "the ratings, which are read, with their mean"
        })
    }
  end

  defp building(there) do
    pool = Enum.map(hd(there.seats).picks, & &1.name)

    %{
      what: "build",
      networks: [:building],
      facts: [
        %{pool: pool, ratings: Map.take(there.values, pool), stats: of_cards(there.stats, pool)}
      ],
      rows: fn f ->
        CardRows.pool(
          f.pool,
          f.pool |> Enum.uniq() |> Enum.sort(),
          known(nil, f.ratings, f.stats)
        )
      end,
      unread: %{[:pool, :order] => "when a card was taken changes no deck"}
    }
  end

  defp deck(there) do
    deck = hd(there.decks)
    lands = Enum.count(deck, &Card.land?(Card.get(&1)))

    %{
      what: "how good a deck is",
      networks: [:judge],
      facts: [
        %{
          deck: deck,
          ratings: Map.take(there.values, deck),
          stats:
            Map.merge(of_cards(there.stats, deck), %{
              {:lands, lands} => Map.get(there.stats, {:lands, lands}, 0.0)
            })
        }
      ],
      rows: fn f -> CardRows.deck(f.deck, known(nil, f.ratings, f.stats)) end,
      unread: %{[:deck, :order] => "a deck is shuffled"}
    }
  end

  defp lands(there) do
    %{
      what: "lands",
      networks: [:mana],
      facts: [
        %{
          order: there.decks |> hd() |> Enum.sort_by(&:erlang.phash2/1) |> Enum.take(20),
          first: true
        }
      ],
      rows: fn f -> CardRows.shuffle(f.order, f.first) end,
      unread: %{}
    }
  end

  defp worths(there) do
    card = Enum.find(hd(there.seats).picks, &(Card.colours(&1) != []))

    %{
      what: "what a card is worth",
      networks: [:worths],
      facts: [
        %{
          card: card,
          source: there.source,
          stats: of_cards(there.stats, there.names),
          colours: [:W, :U]
        }
      ],
      rows: fn f ->
        CardRows.worth([f.card], known(f.source, nil, f.stats), f.colours)
      end,
      unread: @source_unread
    }
  end

  # Every decision about an opening hand in a few games in which hands are sent back.
  defp hand(there) do
    [a, b | _] = there.decks

    facts =
      for seed <- 1..6,
          {view, config} <- openings([a, b], there.env, there.values, seed),
          do: %{view: view, decks: Map.take(config, [:deck, :opponent_deck])}

    %{
      what: "mulligan",
      networks: [:hands],
      facts: facts,
      rows: fn f ->
        {deck, offer} = Rules.opening_hand(f.view, Map.merge(%{hand_model: nil}, f.decks))
        left = Enum.take(offer.hand, offer.size)
        HandModel.seen(deck, [{left, offer.hand -- left}], offer.on_play)
      end,
      unread: hand_unread()
    }
  end

  # (Player 0 begins: what is asked of the other is another question.)
  defp openings(decks, env, values, seed) do
    state =
      decks
      |> Doppelgang.new(seed: seed, first: rem(seed, 2))
      |> Doppelgang.Worth.put(
        for {deck, p} <- Enum.with_index(decks),
            do: {p, [deck: deck, card_worth: values, environment: to_string(env)]}
      )

    state
    |> Stream.unfold(fn s ->
      case Doppelgang.decision(s) do
        %{kind: kind, options: options, player: p} when kind in [:mulligan, :bottom] ->
          # (By lot, more often than anybody would.)
          i =
            rem(
              :erlang.phash2({seed, p, kind, Map.get(s.players[p], :mulligans)}),
              length(options)
            )

          {:ok, next} = Doppelgang.act(s, Enum.at(options, i))
          config = %{deck: Enum.at(decks, p), opponent_deck: Enum.at(decks, 1 - p)}
          {{Doppelgang.view(s, p), config}, next}

        _ ->
          nil
      end
    end)
    |> Enum.to_list()
  end

  defp hand_unread do
    fields =
      for {field, why} <- Objects.unread()[Doppelgang.State],
          field != :order,
          into: %{},
          do: {[:view, field], why}

    object =
      for {field, why} <- Objects.unread()[Doppelgang.Object],
          field != :card,
          into: %{},
          do: {[:view, :hand, :each, field], why}

    fields
    |> Map.drop([[:view, :worths]])
    |> Map.merge(object)
    |> Map.merge(%{
      [:view, :events] =>
        "who took a mulligan, kept and put cards back: read as how often and whether they have kept",
      [:view, :hand, :order] => "a hand has no order",
      [:view, :order, :each] => "the first of them begins: read when they change places",
      [:view, :order, :fewer] => "both always play",
      [:view, :pending, 1] => "who is asked: the hand is theirs",
      [:view, :pending, 1, :order] => "two players at most, and who is asked is known",
      [:view, :worths, :each, :deck] => "the decklist, which is read",
      [:view, :players, :each, :hand] => "seven less the mulligans, which are read",
      [:view, :players, :each, :library] => "the deck less the hand, which are read",
      [:decks, :deck, :order] => "a deck is shuffled",
      [:decks, :opponent_deck, :order] => "a deck is shuffled"
    })
  end

  defp of_cards(stats, names) do
    games = Map.take(stats[:games] || %{}, names)
    stats |> Map.take(names) |> Map.put(:games, games)
  end

  ## Cards, as they were read before

  # What each network's own inputs are made of for a card. (Those that take decks and hands by name look their cards up; these are what
  # they look at.)
  defp plain(:picks, c, keys), do: {PickModel.row(c, keys, nil), PickModel.colour_flags(c)}
  defp plain(:timing, c, _), do: PickTiming.rows([c], [c], %{}, [], 15)
  defp plain(:worths, c, _), do: CardModel.model_features(c)
  defp plain(:building, c, _), do: for({_, x} <- BuildStudent.rows([c, c], %{}), do: x)

  defp plain(:judge, c, _),
    do: {DeckModel.card_vector(c), Traits.vector(c), Synergy.group([c, c]), mana(c)}

  defp plain(:hands, c, _), do: {Traits.vector(c), Card.does(c), Synergy.group([c, c]), mana(c)}
  defp plain(:mana, c, _), do: mana(c)

  # (Of a card only how well it goes with the decks found, by its name, its colours and a few of its traits.)
  defp plain(n, c, _) when n in [:router, :choice],
    do:
      {Synergy.group([c, c]), mana(c),
       c |> Traits.of() |> Map.take([:land, :colours, :removal, :creature, :cheap])}

  defp mana(c) do
    {Card.land?(c), Card.mana_value(c), Card.coloured_symbols(c),
     Card.land?(c) && Card.land_colours(c), Enum.any?(c.abilities, &(&1.kind == :mana))}
  end

  @doc "Every term `cards` are made of: `[%{what:, name:, cards: read since cards are read one by one?, plain: [networks that read it before]}]`."
  def terms(cards) do
    users =
      for card <- cards, {class, term} <- Terms.of(card), class != :field, reduce: %{} do
        acc ->
          Map.update(acc, {class, term}, [card], &if(length(&1) < 3, do: [card | &1], else: &1))
      end

    keys = PickModel.feature_keys(Enum.take(cards, 300))

    for {{class, term}, cards} <- Enum.sort_by(users, fn {k, _} -> inspect(k) end) do
      pairs = for card <- cards, do: named(card, InputAudit.renamed(card, term))

      reads = fn of ->
        Enum.any?(pairs, fn {card, other} ->
          {x, y} = {tried(fn -> of.(card) end), tried(fn -> of.(other) end)}
          x != :failed and y != :failed and x != y
        end)
      end

      %{
        what: class,
        name: term,
        plain: for(n <- @networks, reads.(&plain(n, &1, keys)), do: n),
        cards: reads.(&(&1 |> Objects.card_facts() |> Enum.sort()))
      }
    end
  end

  # (What is kept is kept by name.)
  defp named(card, other),
    do: {%{card | name: card.name <> " (before)"}, %{other | name: card.name <> " (changed)"}}

  ## Of an environment, as text

  @doc "`%{terms:, decisions: [{decision, facts}]}` of an environment. Options: `cards:` (`:known`: every card of the engine), `:seed`."
  def of(env, opts \\ []) do
    cards =
      if opts[:cards] == :known,
        do: Enum.map(Card.known(), &Card.get/1),
        else: env |> Environment.source() |> Environment.cards()

    %{terms: terms(cards), decisions: for(d <- decisions(env, opts), do: {d, facts(d)})}
  end

  def text(%{terms: terms, decisions: decisions}) do
    counts =
      for {what, own} <- terms |> Enum.group_by(&to_string(&1.what)) |> Enum.sort() do
        nets = for n <- @networks, do: pad(Enum.count(own, &(n in &1.plain)), 9)
        "#{pad(what, 12)} #{pad(length(own), 6)} #{pad(Enum.count(own, & &1.cards), 6)} #{nets}"
      end

    situation =
      for {d, facts} <- decisions do
        ["", "#{d.what} (#{Enum.join(d.networks, ", ")})"] ++
          for f <- facts do
            mark = if f.read, do: "read", else: "----"

            "  #{mark}  #{Enum.map_join(f.path, ".", &to_string/1)}#{if not f.read, do: "  (#{f.why || "NO REASON"})"}"
          end
      end

    line = fn t ->
      "#{pad(t.what, 12)} #{pad(inspect(t.name), 36)} #{if t.cards, do: "cards", else: "-----"} #{Enum.join(t.plain, " ")}"
    end

    [
      "What the networks before the game read of a card: how many of the terms cards are made of, by single cards (the same for all) and",
      "by what each network read before.",
      "",
      "#{pad("kind", 12)} #{pad("there", 6)} #{pad("cards", 6)} #{for n <- @networks, do: pad(n, 9)}",
      counts,
      "",
      "What their rows read of each decision, everything that is known at it changed in turn",
      situation,
      "",
      "Terms read by nothing",
      for(t <- terms, not t.cards and t.plain == [], do: line.(t)),
      "",
      "Every term: read by single cards, and by which networks before",
      Enum.map(terms, line)
    ]
    |> List.flatten()
    |> Enum.map_join("\n", &String.trim_trailing/1)
  end

  defp pad(x, n), do: x |> to_string() |> String.pad_trailing(n)
end
