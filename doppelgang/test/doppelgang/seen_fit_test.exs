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
        assert why =~ "does not beat"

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
