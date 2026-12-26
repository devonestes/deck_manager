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

  test "the deck judge says how many lands a deck plays, whatever the setting", c do
    build = fn weights, spells ->
      Builder.build(Builder.new([spells: spells], value: judge(weights)), c.pool, c.values)
    end

    for spells <- [22, 24] do
      assert lands(build.(%{"total land" => 1.0}, spells)) == 18
      assert lands(build.(%{"total land" => -1.0}, spells)) == 15
    end

    # Without a judge the setting is all there is.
    assert lands(Builder.build(Builder.new(spells: 24), c.pool, c.values)) == 16
    assert length(build.(%{"total land" => 1.0}, 23)) == 40
  end

  test "a third colour for a few strong cards is the judge's to weigh", c do
    pool = c.pool ++ c.red
    values = Map.merge(c.values, Map.new(c.red, &{&1.name, 4.0}))
    red = fn deck -> Enum.count(deck, &(&1 in Enum.map(c.red, fn r -> r.name end))) end

    build = fn weights ->
      Builder.build(Builder.new([max_colours: 2], value: judge(weights)), pool, values)
    end

    assert red.(build.(%{"R cards" => 1.0})) > 0
    assert red.(build.(%{"R cards" => -1.0})) == 0
  end

  test "in practice decks the judge finds nearly as good take turns", c do
    indifferent = judge(%{})
    builder = fn noise -> Builder.new([card_noise: noise], value: indifferent) end
    pools = for k <- 0..7, do: (Enum.drop(c.pool, k) ++ Enum.take(c.pool, k)) |> Enum.drop(1)

    counts = fn noise ->
      pools |> Enum.map(&lands(Builder.build(builder.(noise), &1, c.values))) |> Enum.uniq()
    end

    assert length(counts.(0.6)) > 1
    # The same pool is always the same deck.
    assert Builder.build(builder.(0.6), hd(pools), c.values) ==
             Builder.build(builder.(0.6), hd(pools), c.values)
  end
end
