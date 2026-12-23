defmodule Doppelgang.DeckModelTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Decks, DeckModel}

  test "a deck's features are named, one number each" do
    x = DeckModel.features(Decks.get("WG"))
    assert length(x) == length(DeckModel.names())
    assert Enum.all?(x, &is_float/1)
    named = Map.new(Enum.zip(DeckModel.names(), x))
    assert named["total land"] == 24.0
    refute Enum.any?(DeckModel.names(), &String.starts_with?(&1, "copies of"))
  end

  test "a creature counts for what its abilities do" do
    removal = Enum.find_index(DeckModel.card_names(), &(&1 == "removal"))
    assert Enum.at(DeckModel.card_vector(Doppelgang.Card.get("Man-o'-War")), removal) == 1.0
    assert Enum.at(DeckModel.card_vector(Doppelgang.Card.get("Grizzly Bears")), removal) == 0.0
  end

  test "a card outside the pauper cube is rated like one in it" do
    [stick | _] = Doppelgang.Cube.cards(:on_a_stick) -- Doppelgang.Cube.cards()
    rating = Enum.find_index(DeckModel.card_names(), &(&1 == "rating"))
    expected = Doppelgang.Rating.values([stick])[stick.name]
    assert Enum.at(DeckModel.card_vector(stick), rating) == expected
    assert expected > 0

    bolt = Doppelgang.Card.get("Lightning Bolt")
    by_cube = Doppelgang.Rating.values(Doppelgang.Cube.cards())
    assert Enum.at(DeckModel.card_vector(bolt), rating) == by_cube["Lightning Bolt"]
  end

  @tag :slow
  test "learns which decks win, and its plain strength matches Nx's" do
    rng = :rand.seed_s(:exsss, {1, 2, 3})

    {rows, _} =
      Enum.map_reduce(1..200, rng, fn _, rng ->
        Enum.map_reduce(1..6, rng, fn _, rng -> :rand.normal_s(rng) end)
      end)

    x = Nx.tensor(rows, type: :f32)
    # The deck with the bigger first feature wins.
    better? = fn a, b -> hd(Enum.at(rows, a)) > hd(Enum.at(rows, b)) end

    games =
      for a <- 0..199, b <- 0..199, a != b, rem(a * 7 + b, 11) == 0, do: {a, b, better?.(a, b)}

    {held, train} = Enum.split_with(games, fn {a, _, _} -> rem(a, 5) == 0 end)

    model = DeckModel.fit(x, train, held, hidden: 4, epochs: 30, batch: 64)
    features = Map.new(Enum.with_index(rows), fn {r, i} -> {i, r} end)
    assert DeckModel.evaluate(model, features, held).accuracy > 0.85

    params =
      {Nx.tensor(model.w1) |> Nx.transpose(), Nx.tensor(model.b1), Nx.tensor(model.w2),
       Nx.tensor(model.u), Nx.tensor(model.play)}

    z = Nx.divide(Nx.subtract(x, Nx.tensor(model.mean)), Nx.tensor(model.sd))
    nx = DeckModel.strengths(params, z) |> Nx.to_flat_list()

    for {row, s} <- Enum.zip(rows, nx) do
      assert_in_delta DeckModel.strength_of(model, row), s, 1.0e-3
    end
  end
end
