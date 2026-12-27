defmodule Doppelgang.JudgementTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Builder, Card, DeckFit, DeckModel, DeckSearch, Judgement, ManaFit, Widen}

  # A judge that wants lands, whatever for.
  defp judge(ratings) do
    names = DeckModel.names()
    u = Enum.map(names, &if(&1 == "total land", do: 0.2, else: 0.0))

    Widen.fresh(names, DeckModel.units())
    |> Map.merge(%{names: names, u: u, play: 0.0, ratings: ratings, environment: nil})
  end

  defp lands(deck), do: Enum.count(deck, &Card.land?(Card.get(&1)))

  setup_all do
    {spells, _} = DeckSearch.cards(:fdn, [:W, :U])
    spells = Enum.filter(spells, &(length(Card.colours(&1)) == 1))
    ratings = Map.new(spells, &{&1.name, 1.0 + rem(:erlang.phash2(&1.name), 100) / 50})
    :rand.seed(:exsss, {7, 8, 9})
    %{spells: spells, ratings: ratings, pools: for(_ <- 1..5, do: Enum.take_random(spells, 42))}
  end

  test "weighs the judge's word against what mana and cards show" do
    :rand.seed(:exsss, {4, 5, 6})

    games = fn trust ->
      for _ <- 1..4000 do
        [cards, mana, said] = for _ <- 1..3, do: :rand.normal()
        x = trust * said + (1 - trust) * (0.3 * mana + 0.5 * cards)
        won = if :rand.uniform() < 1 / (1 + :math.exp(-x)), do: 0, else: 1
        %{levels: {"a", "b"}, said: said, mana: 0.3 * mana, cards: cards, won: won}
      end
    end

    blend = Judgement.blend(nil, games.(0.0))
    assert_in_delta blend.trust, 0.05, 0.06
    assert_in_delta blend.weight, 0.5, 0.12
    assert Judgement.blend(nil, games.(0.6)).trust > 0.4
    # What was learned goes on; too few games say nothing.
    assert Judgement.blend(blend, games.(0.6)).trust < Judgement.blend(nil, games.(0.6)).trust
    assert Judgement.blend(blend, []) == blend
    assert Judgement.blend(nil, []) == nil
  end

  test "a judge that wants lands for their own sake is held against what they do", c do
    # Mana that is spent wins games, lands beyond that lose them.
    mana = %{ManaFit.new() | all: [0.5, 0.0, -0.2, -0.1, -0.3, 0.0, -0.1]}
    blend = %{trust: 0.05, weight: 0.5, known: {0.0, 0.0}}
    alone = Map.put(judge(c.ratings), :seen, %{lands: [15, 16, 17, 18], splash: true})
    knows = Map.merge(judge(c.ratings), %{mana: mana, blend: blend})

    mean = fn judge ->
      builder = Builder.new([], value: judge) |> Map.put(:ratings, c.ratings)
      decks = for p <- c.pools, do: Builder.build(builder, p, %{})
      assert Enum.all?(decks, &(length(&1) == 40))
      Enum.sum(Enum.map(decks, &lands/1)) / length(decks)
    end

    assert mean.(alone) == 18
    assert mean.(knows) < 17.5
  end

  test "practice games say how much each word counts; without a blend the judge's is all", c do
    judges = %{"a" => judge(c.ratings), "b" => judge(c.ratings)}
    mana = %{"a" => ManaFit.new(), "b" => ManaFit.new()}
    names = c.spells |> Enum.map(& &1.name) |> Enum.sort()
    :rand.seed(:exsss, {3, 1, 2})
    decks = for _ <- 1..12, do: Enum.take_random(names, 23) ++ List.duplicate("Plains", 17)

    games =
      for _ <- 1..240,
          do: %{ids: ["a", "b"], decks: Enum.take_random(decks, 2), won: Enum.random([0, 1])}

    assert %{trust: trust, weight: weight} = Judgement.weigh(nil, judges, mana, games, workers: 2)
    assert trust >= 0.05 and trust <= 1.0 and weight >= 0.0
    assert Judgement.weigh(nil, judges, mana, Enum.take(games, 9)) == nil
    judge = Map.merge(judges["a"], %{mana: mana["a"], blend: nil})
    refute Judgement.knows_mana?(judge)
    assert Judgement.strength(judge, hd(decks)) == DeckModel.strength(judges["a"], hd(decks))
  end

  test "a card of another colour is worth what types that play it make of it" do
    ratings = %{"a" => %{"x" => 1.0, "y" => 3.0}, "b" => %{"y" => 4.0, "z" => 2.0}}
    # The middling card is worth 2 to a and 3 to b; z is one less than that to b, x one less to a.
    assert Judgement.abroad(ratings) == %{"a" => %{"z" => 1.0}, "b" => %{"x" => 2.0}}
    judge = DeckModel.with_ratings(%{abroad: %{"z" => 1.0}}, %{"x" => 5.0})
    assert judge.ratings == %{"x" => 5.0, "z" => 1.0}
  end

  test "all types' games teach every judge", c do
    judge = judge(c.ratings)
    :rand.seed(:exsss, {1, 1, 2})
    names = c.spells |> Enum.map(& &1.name) |> Enum.sort()
    deck = fn n -> Enum.take_random(names, 40 - n) ++ List.duplicate("Plains", n) end

    # Lands lose, and only games between two others say so.
    games =
      for i <- 1..400 do
        {n, m} = Enum.random([{14, 20}, {20, 14}])
        won = if(n < m == :rand.uniform() < 0.9, do: 0, else: 1)
        %{ids: ["b", "c"], decks: [deck.(n), deck.(m)], won: won, pod: div(i, 8)}
      end

    judges = %{"a" => judge, "b" => judge, "c" => judge}
    learned = DeckFit.deck_values(judges, games)
    assert learned |> Map.keys() |> Enum.sort() == ["a", "b", "c"]
    {now, note} = learned["a"]
    assert note =~ "->"
    assert now.ratings == judge.ratings
    gap = fn j -> DeckModel.strength(j, deck.(20)) - DeckModel.strength(j, deck.(14)) end
    assert gap.(now) < gap.(judge)
    assert {^judge, _} = DeckFit.deck_values(judges, Enum.take(games, 5))["a"]
  end
end
