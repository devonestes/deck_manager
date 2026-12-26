defmodule Doppelgang.BuilderChoicesTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Builder, Card, DeckModel, DeckSearch, Widen}

  # A judge that looks at one thing of a deck only (`weights`: feature name => what one more of it is worth).
  defp judge(weights) do
    names = DeckModel.names()
    u = Enum.map(names, &Map.get(weights, &1, 0.0))
    Widen.fresh(names, 1) |> Map.merge(%{names: names, u: u, play: 0.0})
  end

  defp pool(colours, n) do
    {spells, _} = DeckSearch.cards(:fdn, colours)

    spells
    |> Enum.filter(&(length(Card.colours(&1)) == 1))
    |> Enum.sort_by(& &1.name)
    |> Enum.take(n)
  end

  defp lands(deck), do: Enum.count(deck, &Card.land?(Card.get(&1)))

  setup_all do
    white = pool([:W], 16)
    blue = pool([:U], 16)
    red = pool([:R], 3)
    %{pool: white ++ blue, red: red, values: Map.new(white ++ blue ++ red, &{&1.name, 2.0})}
  end

  # A judge that has learned from decks of every kind.
  defp seasoned(judge), do: Map.put(judge, :seen, %{lands: [15, 16, 17, 18], splash: true})

  test "the deck judge says how many lands a deck plays, whatever the setting", c do
    build = fn weights, spells ->
      Builder.build(
        Builder.new([spells: spells], value: seasoned(judge(weights))),
        c.pool,
        c.values
      )
    end

    for spells <- [22, 24] do
      assert lands(build.(%{"total land" => 1.0}, spells)) == 18
      assert lands(build.(%{"total land" => -1.0}, spells)) == 15
    end

    # Without a judge the setting is all there is.
    assert lands(Builder.build(Builder.new(spells: 24), c.pool, c.values)) == 16
    assert length(build.(%{"total land" => 1.0}, 23)) == 40
  end

  test "a judge is asked only about the kinds of deck it has learned from", c do
    keen = judge(%{"total land" => 1.0})

    build = fn judge ->
      Builder.build(Builder.new([spells: 24], value: judge), c.pool, c.values)
    end

    # It would like 18 lands, and has never seen a deck with more than its type's 16: one more is the most it may swap in.
    assert lands(build.(keen)) == 17

    decks = fn n, k ->
      for i <- 1..k do
        names =
          (Enum.drop(c.pool, i) ++ Enum.take(c.pool, i))
          |> Enum.take(40 - n)
          |> Enum.map(& &1.name)

        names ++ List.duplicate("Plains", n)
      end
    end

    assert Builder.learned(keen, decks.(17, 8)).seen == %{lands: [17], splash: false}
    assert lands(build.(Builder.learned(keen, decks.(17, 8)))) == 18
    # What it knew it keeps, and seven decks of a kind are too few to know it.
    twice =
      keen |> Builder.learned(decks.(17, 8)) |> Builder.learned(decks.(18, 9) ++ decks.(15, 7))

    assert twice.seen.lands == [17, 18]

    shy = judge(%{"total land" => -1.0})
    assert lands(build.(shy)) == 15
    assert lands(build.(Builder.learned(shy, decks.(18, 8)))) == 15
  end

  test "a third colour for a few strong cards is the judge's to weigh", c do
    pool = c.pool ++ c.red
    values = Map.merge(c.values, Map.new(c.red, &{&1.name, 4.0}))
    red = fn deck -> Enum.count(deck, &(&1 in Enum.map(c.red, fn r -> r.name end))) end

    build = fn judge ->
      Builder.build(Builder.new([max_colours: 2], value: judge), pool, values)
    end

    assert red.(build.(seasoned(judge(%{"R cards" => 1.0})))) > 0
    assert red.(build.(seasoned(judge(%{"R cards" => -1.0})))) == 0
    # One that has never seen a third colour played isn't asked.
    assert red.(build.(judge(%{"R cards" => 1.0}))) == 0

    splashed =
      for i <- 1..8 do
        Enum.map(Enum.take(Enum.drop(c.pool, i), 20) ++ c.red, & &1.name) ++
          List.duplicate("Plains", 17)
      end

    assert Builder.learned(judge(%{}), splashed).seen.splash
  end

  test "in practice every second deck is any of them, and the same pool is always the same deck",
       c do
    builder = Builder.new([card_noise: 0.6], value: judge(%{}))
    pools = for k <- 0..11, do: (Enum.drop(c.pool, k) ++ Enum.take(c.pool, k)) |> Enum.drop(1)
    counts = pools |> Enum.map(&lands(Builder.build(builder, &1, c.values))) |> Enum.uniq()
    assert length(counts) > 2

    assert Builder.build(builder, hd(pools), c.values) ==
             Builder.build(builder, hd(pools), c.values)
  end
end
