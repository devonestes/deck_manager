defmodule Doppelgang.CardSetTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, CardSet, Environment}

  # Real cards stand in for a set's, so they read in the engine.
  @commons [
    "Lightning Bolt",
    "Counterspell",
    "Giant Growth",
    "Llanowar Elves",
    "Plains",
    "Island",
    "Forest",
    "Mountain"
  ]
  @text """
  booster|play
  variant|3|common=4,rare=1
  variant|1|common=3,rare=1,bonus=1
  sheet|common|plain|false
  #{Enum.map_join(@commons, "\n", &"card|#{&1}|1")}
  sheet|rare|plain|false
  card|Serra Angel|3
  card|Abrade|1
  sheet|bonus|foil|false
  card|Burst Lightning|1
  """

  defp set, do: CardSet.load(:test, "Test", CardSet.parse(@text))

  test "parse reads variants, sheets and weights" do
    parsed = CardSet.parse(@text)
    assert parsed.booster == "play"

    assert [{3, %{"common" => 4, "rare" => 1}}, {1, %{"bonus" => 1} = bonus}] = parsed.variants
    assert bonus["common"] == 3
    assert [{"Serra Angel", 3}, {"Abrade", 1}] = parsed.sheets["rare"]
  end

  test "packs have each sheet's count, with no card twice" do
    {packs, _} = CardSet.packs(set(), 200, :rand.seed_s(:exsss, 1))

    for pack <- packs do
      assert length(pack) == 5
      names = Enum.map(pack, & &1.name)
      assert names == Enum.uniq(names)
      assert Enum.count(names, &(&1 in ["Serra Angel", "Abrade"])) == 1
    end
  end

  test "variants and card weights are roughly respected" do
    {packs, _} = CardSet.packs(set(), 2000, :rand.seed_s(:exsss, 2))
    bonus = Enum.count(packs, fn p -> Enum.any?(p, &(&1.name == "Burst Lightning")) end)
    assert_in_delta bonus / 2000, 0.25, 0.04
    angels = Enum.count(packs, fn p -> Enum.any?(p, &(&1.name == "Serra Angel")) end)
    assert_in_delta angels / 2000, 0.75, 0.04
  end

  test "packs replay from the same random state" do
    a = CardSet.packs(set(), 5, :rand.seed_s(:exsss, 3))
    assert a == CardSet.packs(set(), 5, :rand.seed_s(:exsss, 3))
  end

  test "cards the engine can't play are skipped and counted" do
    parsed = CardSet.parse(@text <> "card|Not A Real Card|1\n")
    set = CardSet.load(:test, "Test", parsed)
    assert set.skipped == 1
    assert set.total == 12
    refute "Not A Real Card" in Enum.map(CardSet.cards(set), & &1.name)
    assert CardSet.load(:test, "Test", CardSet.parse(@text)).skipped == 0
  end

  test "a slot whose sheet has nothing readable takes a card from another sheet" do
    parsed =
      CardSet.parse(
        "variant|1|a=1,b=2\nsheet|a|plain|false\ncard|Nope|1\nsheet|b|plain|false\ncard|Plains|1\ncard|Island|1\ncard|Swamp|1\n"
      )

    {pack, _} = CardSet.pack(CardSet.load(:t, "T", parsed), :rand.seed_s(:exsss, 4))
    assert length(pack) == 3
    assert length(Enum.uniq_by(pack, & &1.name)) == 3
  end

  test "Foundations is a Play Booster of 14 cards" do
    set = Environment.set(:fdn)
    assert CardSet.pack_size(set) == 14
    assert set.booster == "play"
    {pack, _} = CardSet.pack(set, :rand.seed_s(:exsss, 5))
    assert length(pack) == 14
    assert Enum.all?(pack, &match?(%Card{}, &1))
  end

  @tag :slow
  test "environments: cubes and sets, with sources and ratings" do
    assert Environment.all() == [:pauper, :on_a_stick, :ornithopters, :vintage, :fdn]
    assert Environment.kind(:fdn) == :set
    assert Environment.kind(:pauper) == :cube
    assert Environment.title(:fdn) == "Foundations"
    assert {:ok, :fdn} = Environment.parse("fdn")
    assert :error = Environment.parse("nope")
    assert {ready, total} = Environment.ready(:fdn)
    assert ready <= total
    assert %CardSet{} = Environment.source(:fdn)
    assert is_list(Environment.source(:pauper))
    cards = Environment.cards(Environment.source(:fdn))
    values = Environment.values(:fdn, cards)
    assert Enum.all?(cards, &Map.has_key?(values, &1.name))
  end

  test "Draft.run drafts a set's boosters" do
    source = Environment.source(:fdn)
    values = Environment.values(:fdn, Environment.cards(source))
    seats = Doppelgang.Draft.run(source, seed: 7, values: values)
    assert length(seats) == 8
    assert Enum.all?(seats, &(length(&1.picks) == 42))
  end
end
