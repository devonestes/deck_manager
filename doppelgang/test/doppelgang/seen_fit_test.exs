defmodule Doppelgang.SeenFitTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, CardModel, DeckSearch, SeenFit}

  @moduletag timeout: 300_000

  # Two types of white and blue cards, and games decided by which cards showed up: `strong` wins, `weak` loses.
  setup_all do
    {spells, _} = DeckSearch.cards(:fdn, [:W, :U])
    names = spells |> Enum.map(& &1.name) |> Enum.sort() |> Enum.take(40)
    base = CardModel.saved(:fdn) || CardModel.load()
    model = Map.put(base, :offsets, Map.new(names ++ ["Plains", "Island"], &{&1, 0.0}))
    [strong, weak, unseen | rest] = names
    :rand.seed(:exsss, {3, 1, 4})
    lands = List.duplicate("Plains", 9) ++ List.duplicate("Island", 8)

    games =
      for k <- 1..900 do
        decks = for _ <- 0..1, do: Enum.take_random(rest, 21) ++ [strong, weak] ++ lands

        shown =
          for {deck, s} <- Enum.with_index(decks),
              into: %{},
              do: {s, %{seen: Enum.frequencies(Enum.take_random(deck, 14 + rem(k, 7)))}}

        lift = fn s -> Map.get(shown[s].seen, strong, 0) - Map.get(shown[s].seen, weak, 0) end
        chance = 1 / (1 + :math.exp(-1.5 * (lift.(0) - lift.(1))))

        %{
          ids: ["a", "b"],
          decks: decks,
          shown: shown,
          won: if(:rand.uniform() < chance, do: 0, else: 1)
        }
      end

    {held, train} = Enum.split(games, 180)

    %{
      model: model,
      train: train,
      held: held,
      strong: strong,
      weak: weak,
      unseen: unseen,
      rest: rest
    }
  end

  test "a card is worth what the games did in which it was seen", c do
    models = %{"a" => c.model, "b" => c.model}
    assert {:ok, now, info} = SeenFit.fit(models, c.train, c.held)
    assert info.after < info.before and info.train == 720 and info.held == 180

    for id <- ["a", "b"] do
      worth = fn model, name -> CardModel.value(model, Card.get(name)) end
      assert worth.(now[id], c.strong) > worth.(c.model, c.strong) + 0.05
      assert worth.(now[id], c.weak) < worth.(c.model, c.weak) - 0.05
      # Lands keep what was known of them, and every card of the type is still there.
      assert now[id].offsets["Plains"] == 0.0
      assert Map.keys(now[id].offsets) == Map.keys(c.model.offsets)
    end
  end

  test "a belief that rests on many games moves less than one that rests on few", c do
    counted = fn n -> Map.put(c.model, :known, %{c.strong => n}) end

    moved = fn model ->
      {:ok, now, _} = SeenFit.fit(%{"a" => model, "b" => model}, c.train, c.held)
      CardModel.value(now["a"], Card.get(c.strong)) - CardModel.value(model, Card.get(c.strong))
    end

    assert moved.(counted.(10.0)) > 1.3 * moved.(counted.(3000.0))
  end

  test "how much a card was seen is counted, older turns fading", c do
    models = %{"a" => c.model, "b" => c.model}
    {:ok, now, _} = SeenFit.fit(models, c.train, c.held)

    # A type that hasn't counted takes its share of the games the card was drawn in by anybody (a card of one colour is
    # four pairs' card), and where nobody counted a correction is taken to rest on some games.
    drawn = Doppelgang.CardStats.games(:fdn, c.unseen)
    assert drawn > 0
    assert_in_delta SeenFit.known(c.model, c.unseen), drawn / 4, 1.0e-9
    assert SeenFit.known(Map.delete(c.model, :place), c.unseen) == 20.0
    assert_in_delta SeenFit.known(now["a"], c.unseen), 0.7 * drawn / 4, 1.0e-6
    assert SeenFit.known(now["a"], c.strong) > 300 + 0.7 * SeenFit.known(c.model, c.strong)
    counted = Map.put(c.model, :known, %{c.unseen => 10.0, c.strong => 10.0})
    {:ok, later, _} = SeenFit.fit(%{"a" => counted, "b" => c.model}, c.train, c.held)
    assert_in_delta SeenFit.known(later["a"], c.unseen), 7.0, 1.0e-6

    seen = SeenFit.known(now["a"], c.strong) - 0.7 * SeenFit.known(c.model, c.strong)
    assert_in_delta SeenFit.known(later["a"], c.strong), seen + 7.0, 1.0e-6
    # A type that counts knows nothing of a card it hasn't counted.
    assert SeenFit.known(later["a"], "Plains") == 0.0
  end

  test "what a sort of card is worth that few cards are goes to those nobody saw too, and to no land",
       c do
    {spells, _} = DeckSearch.cards(:fdn, [:W, :U])
    walkers = for x <- spells, :planeswalker in x.types, do: x.name
    [seen | unseen] = Enum.sort(walkers)
    assert unseen != []
    offsets = Map.merge(c.model.offsets, Map.new(walkers, &{&1, 0.0}))
    model = %{c.model | offsets: offsets}

    # The walker takes the place of the strong card in every deck and wins as it did.
    swap = fn names -> Enum.map(names, &if(&1 == c.strong, do: seen, else: &1)) end

    games = fn games ->
      for g <- games do
        shown =
          Map.new(g.shown, fn {s, x} ->
            {s, %{seen: Map.new(x.seen, fn {n, k} -> {hd(swap.([n])), k} end)}}
          end)

        %{g | decks: Enum.map(g.decks, swap), shown: shown}
      end
    end

    models = %{"a" => model, "b" => model}
    {:ok, now, _} = SeenFit.fit(models, games.(c.train), games.(c.held))
    # (Beside the average spell: a network's level says nothing.)
    over = fn model, name ->
      all = model |> CardModel.predict(Enum.map(c.rest, &Card.get/1)) |> Nx.to_flat_list()
      CardModel.value(model, Card.get(name)) - Enum.sum(all) / length(all)
    end

    gain = &(over.(now["a"], &1) - CardModel.unit(now["a"]) * over.(model, &1))
    assert gain.(seen) > 0.05
    for name <- unseen, do: assert(gain.(name) > 0.02)
  end

  test "a few lost games drag down neither a card of a sort few cards are nor its sort", c do
    {spells, _} = DeckSearch.cards(:fdn, [:W, :U])
    [seen | unseen] = for(x <- spells, :planeswalker in x.types, do: x.name) |> Enum.sort()
    offsets = Map.merge(c.model.offsets, Map.new([seen | unseen], &{&1, 0.0}))
    model = %{c.model | offsets: offsets}

    # In a dozen games the first player has the walker in the strong card's place, sees it and loses.
    lost =
      c.train
      |> Enum.filter(&Map.has_key?(&1.shown[0].seen, c.strong))
      |> Enum.take(12)
      |> Enum.map(fn g ->
        swap = fn n -> if n == c.strong, do: seen, else: n end

        shown =
          Map.update!(g.shown, 0, &%{seen: Map.new(&1.seen, fn {n, k} -> {swap.(n), k} end)})

        %{g | won: 1, shown: shown, decks: List.update_at(g.decks, 0, &Enum.map(&1, swap))}
      end)

    fit = fn train ->
      {:ok, now, _} = SeenFit.fit(%{"a" => model, "b" => model}, train, c.held)
      now["a"]
    end

    {with_them, without} = {fit.(c.train ++ lost), fit.(c.train)}

    for name <- [seen | unseen] do
      worth = &CardModel.value(&1, Card.get(name))
      assert worth.(with_them) > worth.(without) - 0.04
    end
  end

  test "a card nobody has seen isn't given up for three lost games", c do
    {spells, _} = DeckSearch.cards(:fdn, [:W, :U])
    [walker | _] = for(x <- spells, :planeswalker in x.types, do: x.name) |> Enum.sort()

    model =
      Map.merge(c.model, %{
        offsets: Map.put(c.model.offsets, walker, 0.0),
        known: %{walker => 0.0}
      })

    lost =
      for {g, k} <- c.train |> Enum.take(3) |> Enum.with_index() do
        [first | _] = for n <- Map.keys(g.shown[0].seen), n in c.rest, do: n
        swap = fn n -> if n == first, do: walker, else: n end
        seen = Map.new(g.shown[0].seen, fn {n, k} -> {swap.(n), k} end)

        %{
          g
          | won: 1,
            shown: %{g.shown | 0 => %{seen: seen}},
            decks: List.update_at(g.decks, 0, &Enum.map(&1, swap))
        }
        |> Map.put(:seed, 100 * k)
      end

    fit = fn train ->
      {:ok, now, _} = SeenFit.fit(%{"a" => model, "b" => model}, train, c.held)
      CardModel.value(now["a"], Card.get(walker))
    end

    # (About three points of win rate in the games it is seen in.)
    assert fit.(c.train ++ lost) > fit.(c.train) - 0.05
  end

  test "what quick games said of cards counts as far as it holds in the proper ones, within their kind",
       c do
    model = %{c.model | offsets: Map.merge(c.model.offsets, %{c.strong => 0.0, c.weak => 0.0})}
    models = %{"a" => model, "b" => model}
    # Told right of the cards that decide the games, and of one that no proper game showed.
    kind =
      &{Card.creature?(Card.get(&1)), Card.instant?(Card.get(&1)) or Card.sorcery?(Card.get(&1))}

    told =
      Map.new([c.unseen | c.rest], &{&1, 0.0}) |> Map.merge(%{c.strong => 0.5, c.weak => -0.5})

    told = Map.put(told, c.unseen, 0.5)
    {:ok, now, info} = SeenFit.fit(models, c.train, c.held, quick: told)
    {:ok, without, plain} = SeenFit.fit(models, c.train, c.held)
    assert info.quick > 0.1 and plain.quick == 0.0
    assert info.after < plain.after

    alike = Enum.filter(c.rest, &(kind.(&1) == kind.(c.unseen)))

    beside = fn model ->
      all = model |> CardModel.predict(Enum.map(alike, &Card.get/1)) |> Nx.to_flat_list()
      CardModel.value(model, Card.get(c.unseen)) - Enum.sum(all) / length(all)
    end

    assert beside.(now["a"]) > beside.(without["a"]) + 0.05
  end

  test "beliefs that promised too much are worth less, and the ratings keep their spread", c do
    # Games decided by half of what the cards were believed to be worth, and beliefs far apart.
    strong = Map.new(c.model.offsets, fn {n, _} -> {n, rem(:erlang.phash2(n), 9) / 10 - 0.4} end)

    offsets =
      for {n, x} <- strong, into: %{}, do: {n, if(n in ["Plains", "Island"], do: 0.0, else: x)}

    model = %{c.model | offsets: offsets, params: silent(c.model.params)}
    :rand.seed(:exsss, {5, 5, 5})

    decided = fn games ->
      for g <- games do
        [a, b] =
          for s <- [0, 1] do
            seen = g.shown[s].seen
            Enum.sum(for {n, k} <- seen, do: k * offsets[n]) * 40 / Enum.sum(Map.values(seen))
          end

        chance = 1 / (1 + :math.exp((b - a) / 2))
        %{g | won: if(:rand.uniform() < chance, do: 0, else: 1)}
      end
    end

    {:ok, now, _} =
      SeenFit.fit(%{"a" => model, "b" => model}, decided.(c.train), decided.(c.held))

    pairs = for n <- c.rest, do: {offsets[n], CardModel.value(now["a"], Card.get(n))}
    assert_in_delta slope(pairs), 0.5, 0.2
  end

  test "turn after turn the ratings stay as far apart as they were, whatever the fits find", c do
    spread = fn model ->
      ratings =
        model
        |> Doppelgang.DeckNets.ratings()
        |> Map.take([c.strong, c.weak, c.unseen | c.rest])
        |> Map.values()

      mean = Enum.sum(ratings) / length(ratings)
      :math.sqrt(Enum.sum(Enum.map(ratings, &((&1 - mean) ** 2))) / length(ratings))
    end

    told = Map.new([c.strong, c.weak | c.rest], &{&1, rem(:erlang.phash2(&1), 9) / 20})
    start = %{"a" => c.model, "b" => c.model}

    {_, units} =
      Enum.reduce(1..3, {start, []}, fn turn, {models, units} ->
        games = Enum.drop(c.train ++ c.train, turn * 50) |> Enum.take(720)

        case SeenFit.fit(models, games, c.held, quick: told, worse: 1.0) do
          {:ok, now, _} -> {now, [spread.(now["a"]) | units]}
        end
      end)

    was = spread.(c.model)
    for x <- units, do: assert_in_delta(x, was, 0.15 * was)
  end

  test "a network times a number with something more for an input is just that, and its ratings the same as before",
       c do
    cards = Enum.map(c.rest, &Card.get/1)
    values = fn model -> model |> CardModel.predict(cards) |> Nx.to_flat_list() end
    model = %{c.model | offsets: %{}}
    creature = Enum.find_index(model.names, &(&1 == "trait: creature"))
    now = CardModel.more(model, %{creature => 0.3}, 0.5, cards)

    for {card, was, is} <- Enum.zip([cards, values.(model), values.(now)]) do
      more = if Card.creature?(card), do: 0.3, else: 0.0
      assert_in_delta is, 0.5 * was + more, 1.0e-4
    end

    half = CardModel.more(c.model, %{}, 0.5, cards)
    half = %{half | offsets: Map.new(half.offsets, fn {n, x} -> {n, x / 2} end)}
    half = CardModel.spread_as(half, c.model, cards)
    assert_in_delta CardModel.unit(half), 0.5, 1.0e-4
    before = Doppelgang.DeckNets.ratings(c.model)
    for {n, r} <- Doppelgang.DeckNets.ratings(half), do: assert_in_delta(r, before[n], 1.0e-3)
  end

  defp silent({w1, b1, w2, u, play}),
    do: {w1, b1, Nx.multiply(w2, 0.0), Nx.multiply(u, 0.0), play}

  defp slope(pairs) do
    n = length(pairs)

    {mx, my} =
      {Enum.sum(Enum.map(pairs, &elem(&1, 0))) / n, Enum.sum(Enum.map(pairs, &elem(&1, 1))) / n}

    Enum.sum(for {x, y} <- pairs, do: (x - mx) * (y - my)) /
      Enum.sum(for {x, _} <- pairs, do: (x - mx) ** 2)
  end

  test "games that go as the cards seen were believed to be worth change nothing", c do
    :rand.seed(:exsss, {1, 2, 3})

    promised = fn g, s ->
      seen = g.shown[s].seen
      scale = 40 / Enum.sum(Map.values(seen))

      Enum.sum(
        for {n, k} <- seen,
            not Card.land?(Card.get(n)),
            do: k * scale * CardModel.value(c.model, Card.get(n))
      )
    end

    believed = fn games ->
      for g <- games do
        chance = 1 / (1 + :math.exp(promised.(g, 1) - promised.(g, 0)))
        %{g | won: if(:rand.uniform() < chance, do: 0, else: 1)}
      end
    end

    # Chance may look like a little: then every card stays near where it was.
    case SeenFit.fit(%{"a" => c.model, "b" => c.model}, believed.(c.train), believed.(c.held)) do
      {:skip, why} ->
        assert why =~ "is worse than"

      {:ok, now, info} ->
        assert info.before - info.after < 0.01
        cards = Enum.map([c.strong, c.weak | c.rest], &Card.get/1)
        values = fn model -> model |> CardModel.predict(cards) |> Nx.to_flat_list() end
        for {a, b} <- Enum.zip(values.(c.model), values.(now["a"])), do: assert(abs(a - b) < 0.1)
    end

    assert {:skip, few} =
             SeenFit.fit(%{"a" => c.model, "b" => c.model}, Enum.take(c.train, 50), c.held)

    assert few =~ "too few"
  end

  test "games of types without networks, without a winner or from before cards seen were recorded are left out",
       c do
    odd = [
      %{hd(c.train) | ids: ["a", "nobody"]},
      %{hd(c.train) | won: nil},
      %{hd(c.train) | shown: %{0 => %{cards: []}, 1 => %{cards: []}}}
    ]

    assert {:ok, _, %{train: 720}} =
             SeenFit.fit(%{"a" => c.model, "b" => c.model}, c.train ++ odd, c.held)
  end

  test "the network over what cards are learns what its cards turned out to be worth", c do
    cards = Enum.map([c.strong, c.weak | c.rest], &Card.get/1)
    was = c.model |> CardModel.predict(cards) |> Nx.to_flat_list()
    # Every creature is worth more than was thought, everything else as much as before.
    targets =
      for {card, v} <- Enum.zip(cards, was), do: if(Card.creature?(card), do: v + 0.3, else: v)

    now = CardModel.toward(c.model, cards, targets, List.duplicate(1.0, length(cards)))
    assert now.offsets == c.model.offsets

    gain = fn kind? ->
      moved =
        for {card, a, b} <-
              Enum.zip([cards, was, Nx.to_flat_list(CardModel.predict(now, cards))]),
            kind?.(card),
            do: b - a

      Enum.sum(moved) / length(moved)
    end

    assert gain.(&Card.creature?/1) > gain.(&(not Card.creature?(&1))) + 0.1
    # Too few cards to say anything of kinds.
    assert CardModel.toward(c.model, Enum.take(cards, 5), Enum.take(targets, 5), [
             1.0,
             1.0,
             1.0,
             1.0,
             1.0
           ]) == c.model
  end
end
