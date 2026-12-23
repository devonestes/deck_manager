defmodule Doppelgang.BuildModelTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{ArchetypeModel, BuildModel, Card, Cube, Deckbuilder}
  alias Doppelgang.BuildModel.{Features, Net}

  @targets %{
    n: 100,
    creatures: {12.0, 1.5},
    lands: 17.0,
    duals: 1.0,
    buckets: [{6.0, 1.5}, {5.0, 1.5}, {4.0, 1.5}, {3.0, 1.5}],
    splash_rate: 0.0,
    splash_cards: 2.0,
    pairs: %{}
  }

  # A model with random weights: the archetype model is the saved FDN one, the build network
  # has its own output weights per archetype.
  defp model(seed \\ 1) do
    am = ArchetypeModel.load("fdn")
    params = Net.init(length(am.keys), length(Features.scalars()), am.k, seed: seed)
    {wa, _} = Nx.Random.normal(Nx.Random.key(seed), 0.0, 1.5, shape: Nx.shape(params.wa))
    params = %{params | wa: wa}
    BuildModel.new("fdn", am, params, Map.new(0..(am.k - 1), &{&1, @targets}))
  end

  defp pool(model) do
    model.am.cards
    |> Enum.map(&Card.get/1)
    |> Enum.reject(&Cube.land?/1)
    |> Enum.take(70)
  end

  test "builds a legal 40-card deck within the archetype's limits" do
    m = model()
    deck = Deckbuilder.build(pool(m), %{}, archetype_model: m, archetype: 0)

    assert Deckbuilder.size(deck) == 40
    assert length(deck.spells) == 23
    assert Enum.sum(Map.values(deck.basics)) + length(deck.lands) == 17
    assert Enum.count(deck.spells, &Cube.creature?/1) in 10..15
    assert Enum.count(deck.spells, &(Card.mana_value(&1) >= 5)) <= 6
    assert length(deck.colours) <= 2
    assert Enum.all?(deck.spells, fn c -> Enum.all?(Card.colours(c), &(&1 in deck.colours)) end)
  end

  @tag :slow
  test "the archetype changes the deck" do
    m = model()
    p = pool(m)

    names = fn a ->
      Deckbuilder.build(p, %{}, archetype_model: m, archetype: a).spells
      |> Enum.map(& &1.name)
      |> Enum.sort()
    end

    assert names.(0) != names.(5)
  end

  test "without the option the builder is unchanged" do
    m = model()
    p = pool(m)
    values = Map.new(p, &{&1.name, 1.0})
    assert Deckbuilder.build(p, values) == Deckbuilder.build(p, values, archetype_model: nil)
    assert Deckbuilder.build(p, values).spells != []
    assert m.targets[0].lands == 17.0
  end
end
