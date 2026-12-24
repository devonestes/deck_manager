defmodule Doppelgang.PersonalityTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{DeckNets, Drafter, Personality, PickTiming}

  @ratings Map.new(1..40, &{"Card #{&1}", &1 / 10})

  defp drafter(versions \\ []) do
    entry = %{
      params: [commitment: 2.0, noise: 0.25],
      meta: %{},
      ratings: @ratings,
      timing: PickTiming.new(),
      versions: versions
    }

    Map.put(Drafter.heuristic(), :deck_nets, %{entries: %{"a" => entry}, ids: %{}, labels: %{}})
  end

  defp entry(drafter), do: drafter.deck_nets.entries["a"]

  test "the same seed is the same person, another seed another" do
    d = drafter()
    assert Personality.give(d, {7, 1}) == Personality.give(d, {7, 1})
    [one, two] = for seat <- [1, 2], do: Personality.give(d, {7, seat})

    for what <- [:ratings, :timing, :params], do: refute(entry(one)[what] == entry(two)[what])
    refute one.params == two.params
  end

  test "a person's taste is close to the deck's: what is far better stays better" do
    for seat <- 1..20 do
      ratings = entry(Personality.give(drafter(), {3, seat})).ratings
      assert map_size(ratings) == 40
      assert ratings["Card 40"] > ratings["Card 5"]
    end
  end

  test "some draft by an earlier version" do
    old = Map.new(@ratings, fn {name, r} -> {name, 100.0 - r} end)
    d = drafter([%{ratings: old, timing: nil}])
    early = Enum.count(1..200, &(entry(Personality.give(d, &1)).ratings["Card 1"] > 50))
    assert early in 60..140
  end

  test "a drafter that is measured, or has no deck types, stays as it is" do
    exact = Personality.exact(drafter())
    assert Personality.give(exact, 1) == exact
    plain = Drafter.heuristic()
    assert Personality.give(plain, 1) == plain
  end

  test "a type remembers how it drafted, the newest first, each way once and not for ever" do
    base = Path.join(System.tmp_dir!(), "versions_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(base) end)
    DeckNets.put_entry(base, "a", %{params: []})

    for i <- [1, 2, 2 | Enum.to_list(3..20)],
        do: DeckNets.remember(base, "a", %{ratings: %{"x" => i}, timing: nil})

    kept = for v <- DeckNets.entry(base, "a").versions, do: v.ratings["x"]
    assert hd(kept) == 20
    assert length(kept) == 12 and kept == Enum.uniq(kept)
  end
end
