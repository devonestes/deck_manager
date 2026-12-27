defmodule Doppelgang.DeckHuntTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, CardModel, DeckHunt, DeckNets, DeckSearch, DraftRouter, TypeTable}

  # Two known decks of different colours and nothing but card values in them.
  defp bots do
    cards = CardModel.saved(:fdn) || CardModel.load()

    entry = fn colours ->
      {spells, _} = DeckSearch.cards(:fdn, colours)
      offsets = Map.new(spells, &{&1.name, 0.0})

      %{
        card_value: Map.put(cards, :offsets, offsets),
        params: [],
        meta: %{colours: colours, label: Enum.join(colours) <> " deck"}
      }
    end

    entries = %{"wb" => entry.([:W, :B]), "ug" => entry.([:U, :G])}

    nets = fn keys ->
      %{
        labels: %{"wb" => "WB deck", "ug" => "UG deck"},
        entries: Map.new(entries, fn {id, e} -> {id, Map.merge(Map.new(keys, &{&1, nil}), e)} end)
      }
    end

    %{
      ids: ["ug", "wb"],
      drafter: %{deck_nets: nets.([:pick, :timing])},
      builder: %{deck_nets: nets.([:student, :deck_value])},
      play: nets.([:value, :hand_value])
    }
  end

  describe "decks to try" do
    test "come from what the cards of a pair say, each of the colours of a known deck" do
      bots = bots()
      new = DeckHunt.candidates(:fdn, bots)
      assert Enum.frequencies_by(new, & &1.parent) |> Map.keys() == ["ug", "wb"]
      assert length(Enum.uniq_by(new, & &1.id)) == length(new)

      for c <- new do
        assert c.colours == bots.play.entries[c.parent].meta.colours
        assert map_size(c.tilt) >= 9

        for {name, x} <- c.tilt,
            do: assert(Card.colours(Card.get(name)) -- c.colours == [] and x > 0)
      end

      # What was a deck once isn't tried again.
      [first | _] = new
      refute first.label in Enum.map(DeckHunt.candidates(:fdn, bots, [first.label]), & &1.label)
    end

    test "have the known deck's networks and want the cards of their idea more" do
      bots = bots()
      c = :fdn |> DeckHunt.candidates(bots) |> Enum.find(&(&1.parent == "wb"))
      all = DeckHunt.with_candidates(bots, [c])
      assert c.id in all.ids and "wb" in all.ids

      for nets <- [all.drafter.deck_nets, all.builder.deck_nets, all.play] do
        {new, was} = {nets.entries[c.id], nets.entries["wb"]}
        assert new.meta.colours == [:W, :B] and new.meta.label == c.label
        moved = for {n, r} <- new.ratings, r - DeckNets.ratings(was.card_value)[n] > 1.0e-6, do: n
        assert Enum.sort(moved) == Enum.sort(Map.keys(c.tilt))
      end

      assert bots.play.entries |> Map.keys() == ["ug", "wb"]
    end
  end

  test "no two decks of a draft share their colours, and each of a pair's decks gets its turn" do
    pairs =
      for {a, i} <- Enum.with_index(~w(W U B R G)),
          b <- Enum.drop(~w(W U B R G), i + 1),
          do: [a, b]

    arms = for [a, b] <- pairs, k <- 1..3, do: %{id: "#{a}#{b}#{k}", colours: [a, b]}
    plans = DeckHunt.seating(arms, 30, 1)
    assert length(plans) == 30

    for seats <- plans do
      assert Enum.sort(Map.keys(seats)) == Enum.to_list(0..7)
      assert seats |> Map.values() |> Enum.uniq_by(&String.slice(&1, 0, 2)) |> length() == 8
    end

    sat = plans |> Enum.flat_map(&Map.values/1) |> Enum.frequencies()
    assert map_size(sat) == 30 and sat |> Map.values() |> Enum.min() >= 6
  end

  test "what a deck wins counts whom it played" do
    # "strong" beats "middle" as often as "middle" beats "weak"; "new" only ever meets "strong", and draws.
    wins = %{
      {"strong", "middle"} => 0.7,
      {"middle", "weak"} => 0.7,
      {"strong", "weak"} => 0.9,
      {"new", "strong"} => 0.5
    }

    pods =
      for k <- 1..200, {{a, b}, p} <- wins do
        won = if rem(k * 7, 10) < round(p * 10), do: 1.0, else: 0.0
        %{seats: [%{id: a, deck: []}, %{id: b, deck: []}], games: [{0, 1, won}]}
      end

    rates = DeckHunt.rates(pods, ["strong", "middle", "weak"])
    assert_in_delta rates["middle"].rate, 0.5, 0.02
    assert_in_delta rates["strong"].rate, 0.7, 0.02
    assert_in_delta rates["new"].rate, 0.7, 0.03
    assert rates["new"].drafts == 200 and rates["new"].half > 0.03
  end

  test "into the last round comes one deck of a pair, the best of those that are another deck" do
    {spells, _} = DeckSearch.cards(:fdn, [:W, :B])
    {mine, others} = spells |> Enum.map(& &1.name) |> Enum.split(40)
    :rand.seed(:exsss, {1, 5, 9})
    known = fn -> Enum.take_random(mine, 23) end
    other = fn -> Enum.take_random(others, 23) end
    wins = %{"same" => {0.9, known}, "good" => {0.6, other}, "bad" => {0.2, other}}

    pods =
      for k <- 1..60, {id, {rate, deck}} <- wins do
        won = if rem(k, 10) < rate * 10, do: 1.0, else: 0.0
        %{seats: [%{id: id, deck: deck.()}, %{id: "wb", deck: known.()}], games: [{0, 1, won}]}
      end

    new = for id <- Map.keys(wins), do: %{id: id, parent: "wb"}
    assert [%{id: "good"}] = DeckHunt.next(new, pods, ["wb"], true)

    assert ["good", "same"] =
             new |> DeckHunt.next(pods, ["wb"], false) |> Enum.map(& &1.id) |> Enum.sort()
  end

  test "a deck whose known deck never sat down in a round is judged last, not a crash" do
    pods =
      for k <- 1..6,
          do: %{
            seats: [%{id: "a", deck: []}, %{id: "ug", deck: []}],
            games: [{0, 1, rem(k, 2) * 1.0}]
          }

    new =
      for {id, parent} <- [{"b", "wb"}, {"a", "wb"}, {"c", "ug"}],
          do: %{id: id, parent: parent, colours: [:W, :B]}

    assert length(DeckHunt.next(new, pods, ["ug", "wb"], false)) == 2
    assert DeckHunt.next(new, [], ["ug", "wb"], true) == []
  end

  describe "two decks" do
    setup do
      :rand.seed(:exsss, {3, 1, 4})
      {spells, _} = DeckSearch.cards(:fdn, [:W, :B])
      names = Enum.map(spells, & &1.name)
      {mine, others} = Enum.split(names, 40)
      deck = fn from, n -> Enum.take_random(from, n) ++ Enum.take_random(names, 23 - n) end
      %{mine: mine, others: others, deck: deck}
    end

    test "are told apart by their cards when they differ, and not when they don't", c do
      a = for _ <- 1..40, do: c.deck.(c.mine, 12)
      b = for _ <- 1..40, do: c.deck.(c.others, 12)
      again = for _ <- 1..40, do: c.deck.(c.mine, 12)
      assert DeckHunt.apart(a, b) > 0.9
      assert_in_delta DeckHunt.apart(a, again), 0.5, 0.2
      assert DeckHunt.apart(a, []) == 0.5
    end

    test "of one pair both stay while both win; one that is behind or the same goes, never the last" do
      play = %{
        entries:
          Map.new(["a", "b"], &{&1, %{meta: %{colours: [:W, :B]}}})
          |> Map.put("c", %{meta: %{colours: [:U, :B]}})
      }

      bots = %{ids: ["a", "b", "c"], play: play}
      s = fn rate, n -> %{rate: rate, half: 0.03, drafts: n} end
      differ = fn _, _ -> 0.95 end
      same = fn _, _ -> 0.55 end
      standing = %{"a" => s.(0.52, 240), "b" => s.(0.5, 240), "c" => s.(0.3, 240)}
      assert DeckHunt.weed(bots, standing, differ) == []
      assert DeckHunt.weed(bots, standing, same) == ["b"]
      behind = %{standing | "b" => s.(0.42, 240)}
      assert DeckHunt.weed(bots, behind, differ) == ["b"]
      # The known deck goes if the new one is the better.
      assert DeckHunt.weed(bots, %{behind | "a" => s.(0.3, 240)}, differ) == ["a"]
      # A new one gets its time.
      assert DeckHunt.weed(bots, %{behind | "b" => s.(0.42, 80)}, differ) == []
    end

    test "are worth having when the new one wins about as much as the known one of its colours, or more" do
      r = &%{rate: &1, half: 0.05, drafts: 50}

      # A deck that beats the known one, though they look somewhat alike and it doesn't win half its games.
      assert DeckHunt.worth_adding?(r.(0.496), r.(0.434), 0.61)
      assert DeckHunt.worth_adding?(r.(0.47), r.(0.438), 0.78)
      assert DeckHunt.worth_adding?(r.(0.55), r.(0.56), 0.9)
      # One that wins half its games where its colours have a far better deck.
      refute DeckHunt.worth_adding?(r.(0.491), r.(0.612), 0.85)
      # The same deck again.
      refute DeckHunt.worth_adding?(r.(0.6), r.(0.5), 0.55)
    end

    test "a seat sees which of two decks of a pair it is heading for", c do
      types = [
        %{id: "a", colours: [:W, :B]},
        %{id: "b", colours: [:W, :B]},
        %{id: "c", colours: [:U, :G]}
      ]

      {other, _} = DeckSearch.cards(:fdn, [:U, :G])

      decks =
        for(_ <- 1..40, do: {"a", c.deck.(c.mine, 12)}) ++
          for(_ <- 1..40, do: {"b", c.deck.(c.others, 12)}) ++
          for(_ <- 1..40, do: {"c", Enum.take_random(Enum.map(other, & &1.name), 23)})

      names =
        :fdn
        |> Doppelgang.Environment.source()
        |> Doppelgang.Environment.cards()
        |> Enum.map(& &1.name)

      table = TypeTable.table(types, TypeTable.add(nil, decks), names)
      assert table.k == 3 and length(table.prior) == 3
      for {_, f} <- table.fit, do: assert_in_delta(Enum.sum(f), 1.0, 1.0e-6)
      nets = %{table: table}
      [a, b, _] = DeckNets.mixture(nets, Enum.take(c.mine, 15))
      assert a > 0.6 and a > 3 * b
      [_, b, _] = DeckNets.mixture(nets, Enum.take(c.others, 15))
      assert b > 0.6

      # The old rule stands in for a router here: it reads the same table.
      state = DraftRouter.new_state(table)
      %{types: [pa, pb, _]} = DraftRouter.probabilities(nil, state, Enum.take(c.mine, 15))
      assert pa > pb
    end
  end
end
