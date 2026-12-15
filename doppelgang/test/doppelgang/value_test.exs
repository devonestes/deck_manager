defmodule Doppelgang.ValueTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, Decks, Object, State, Value}

  @deck Decks.starter("UR")

  defp in_hand(f, side) do
    f["#{side} cards in hand"]
  end

  test "a position's features describe it from the given player's side" do
    s = Doppelgang.new([@deck, Decks.starter("WG")], seed: 3)
    s = s |> State.draw_n(0, 7) |> State.draw_n(1, 7)
    names = Value.names()
    assert length(names) == length(Value.features(s, 0))

    for p <- [0, 1] do
      f = Map.new(Enum.zip(names, Value.features(s, p)))
      assert f["my life"] == 20.0 and f["their life"] == 20.0
      assert in_hand(f, "my") == length(State.hand(s, p))
      assert in_hand(f, "their") == length(State.hand(s, 1 - p))
    end

    [a, b] = for p <- [0, 1], do: Map.new(Enum.zip(names, Value.features(s, p)))
    assert a["my burn spells in hand"] == b["their burn spells in hand"]
    assert a["my cards left in library"] == b["their cards left in library"]
  end

  test "creatures on the battlefield count for their controller" do
    s = Doppelgang.new([@deck, Decks.starter("WG")], seed: 3)
    bears = %Object{id: s.next_id, card: Card.get("Grizzly Bears"), owner: 1, controller: 1}
    s = %{Doppelgang.State.put_battlefield(s, [bears]) | next_id: s.next_id + 1}
    f = Map.new(Enum.zip(Value.names(), Value.features(s, 1)))
    assert f["my creatures"] == 1.0 and f["my creature power"] == 2.0
    assert f["their creatures"] == 0.0
  end

  test "training recovers a known chance of winning" do
    rng = :rand.seed_s(:exsss, {1, 2, 3})

    # Win chance is sigmoid(x - y): x helps, y hurts, z is noise.
    {rows, _} =
      Enum.map_reduce(1..4000, rng, fn _, rng ->
        {[x, y, z, u], rng} = uniforms(4, rng)
        x = 4 * x - 2
        y = 4 * y - 2
        p = 1 / (1 + :math.exp(-(x - y)))
        {{[x, y, z], u < p}, rng}
      end)

    model = Value.train(rows, lambda: 0.1)
    assert_in_delta Value.predict(model, [1.0, -1.0, 0.5]), 1 / (1 + :math.exp(-2)), 0.05
    assert_in_delta Value.predict(model, [0.0, 0.0, 0.5]), 0.5, 0.05
    assert Value.predict(model, [-1.0, 1.0, 0.5]) < 0.2

    %{calibration: calibration} = Value.evaluate(model, rows)

    for {predicted, actual, n} <- calibration,
        n > 100,
        do: assert_in_delta(predicted, actual, 0.06)
  end

  test "a model survives saving and loading" do
    model = Value.train([{[0.0], false}, {[1.0], true}, {[0.2], false}, {[0.9], true}])

    path =
      Path.join(
        System.tmp_dir!(),
        "doppelgang_value_test_#{System.unique_integer([:positive])}.etf"
      )

    Value.save(model, path)
    assert Value.load(path) == model
    File.rm!(path)
  end

  test "the saved model thinks more life and more cards are good" do
    model = Value.load()
    s = Doppelgang.new([@deck, @deck], seed: 5)
    base = Value.predict(model, Value.features(s, 0))
    hurt = put_in(s.players[0].life, 5)
    assert Value.predict(model, Value.features(hurt, 0)) < base
    assert Value.predict(model, Value.features(hurt, 1)) > 1 - base
  end

  defp uniforms(n, rng) do
    Enum.map_reduce(1..n, rng, fn _, rng -> :rand.uniform_s(rng) end)
  end

  test "every candidate feature is named; the first are features/2 and a model picks its columns" do
    s = Doppelgang.new([List.duplicate("Mountain", 60), List.duplicate("Forest", 60)], seed: 3)
    all = Value.all_features(s, 0)
    assert length(all) == length(Value.all_names())
    assert Enum.take(all, length(Value.names())) == Value.features(s, 0)

    life = Enum.find_index(Value.all_names(), &(&1 == "life difference"))
    assert Enum.at(all, life) == 0.0

    # A model fitted on chosen columns sees just those.
    model = %{columns: [life], mean: [0.0], sd: [1.0], weights: [0.0, 1.0]}
    assert Value.chance(model, s, 0) == 0.5

    # A linear model (fitted to differences between options) gives its sum as it is.
    linear = Map.merge(model, %{kind: :linear, weights: [0.5, 0.25], sd: [2.0]})
    assert Value.chance(linear, s, 0) == 0.5
    assert Value.predict(linear, [4.0]) == 1.0
  end
end
