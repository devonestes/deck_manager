defmodule Doppelgang.ValueTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{State, Value}

  @deck List.duplicate("Island", 12) ++
          List.duplicate("Mountain", 10) ++
          List.duplicate("Counterspell", 19) ++ List.duplicate("Lightning Bolt", 19)

  test "a position's features describe it from the given player's side" do
    s = Doppelgang.new([@deck, @deck], seed: 3)
    names = Value.names()

    for p <- [0, 1] do
      f = Map.new(Enum.zip(names, Value.features(s, p)))
      assert f["my life"] == 20.0 and f["their life"] == 20.0
      mine = f["my Bolts in hand"] + f["my Counterspells in hand"] + f["my lands in hand"]
      assert mine == length(State.hand(s, p))

      theirs =
        f["their Bolts in hand"] + f["their Counterspells in hand"] + f["their lands in hand"]

      assert theirs == length(State.hand(s, 1 - p))
    end

    [a, b] = for p <- [0, 1], do: Map.new(Enum.zip(names, Value.features(s, p)))
    assert a["my Bolts in hand"] == b["their Bolts in hand"]
    assert a["Bolts left in my library"] == b["Bolts left in their library"]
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
end
