defmodule Doppelgang.Value.MLPTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Value
  alias Doppelgang.Value.MLP

  # Win when both of two signs agree: no linear model can tell.
  defp rows(n, seed) do
    rng = :rand.seed_s(:exsss, {seed, 2, 3})

    {rows, _} =
      Enum.map_reduce(1..n, rng, fn _, rng ->
        {a, rng} = :rand.normal_s(rng)
        {b, rng} = :rand.normal_s(rng)
        {noise, rng} = :rand.normal_s(rng)
        {{[a, b, noise], a * b > 0}, rng}
      end)

    rows
  end

  @tag :slow
  test "learns how features combine, where the logistic model can't" do
    train = rows(4000, 1)
    test = rows(1000, 2)
    mlp = Value.train(train, model: :mlp, hidden: 16, epochs: 30)
    linear = Value.train(train)

    assert Value.evaluate(mlp, test).accuracy > 0.9
    assert Value.evaluate(linear, test).accuracy < 0.6
  end

  test "the plain Elixir prediction is the network's" do
    net = Value.train(rows(500, 3), model: :mlp, hidden: 8, epochs: 3)
    model = Doppelgang.Net.unpack(net)
    [features | _] = for {x, _} <- rows(5, 4), do: x

    z =
      Enum.zip_with([features, model.mean, model.sd], fn [x, m, s] -> (x - m) / s end)
      |> Nx.tensor(type: :f32)
      |> Nx.reshape({1, 3})

    params =
      {Nx.tensor(model.w1, type: :f32) |> Nx.transpose(), Nx.tensor(model.b1, type: :f32),
       Nx.tensor(model.w2, type: :f32), Nx.tensor(model.b2, type: :f32)}

    expected = z |> then(&MLP.logits(params, &1)) |> Nx.sigmoid() |> Nx.to_flat_list() |> hd()

    for m <- [net, model],
        do: assert_in_delta(Value.predict(m, features), expected, 1.0e-4)
  end

  # 100 Ornithopters' first network had seen next to none of most deck types: such a deck moved its
  # chance by hundreds of standard deviations.
  test "a deck of a type hardly seen in training doesn't throw the network off" do
    alias Doppelgang.Value
    :rand.seed(:exsss, {4, 5, 6})
    width = length(Value.names())

    rows =
      for _ <- 1..400 do
        [ahead | rest] = for _ <- 1..width, do: :rand.normal()
        rare = :rand.uniform() * 1.0e-4
        {[ahead | rest] ++ [1.0 - rare, rare], ahead > 0}
      end

    model = rows |> Value.train(model: :mlp, epochs: 5) |> Doppelgang.Net.unpack()
    assert model.sd |> Enum.take(-2) |> Enum.all?(&(&1 >= 0.29))

    level = List.duplicate(0.0, width)
    [seen, rare] = for types <- [[1.0, 0.0], [0.0, 1.0]], do: Value.predict(model, level ++ types)
    assert abs(seen - rare) < 0.35

    # A network saved before this gets the same when it's loaded.
    file = Path.join(System.tmp_dir!(), "value_#{System.unique_integer([:positive])}.etf")
    on_exit(fn -> File.rm(file) end)
    old = %{model | sd: Enum.take(model.sd, width) ++ [1.0e-4, 1.0e-4]}
    Value.save(Map.put(old, :archetype, %{}), file)

    for sd <- Enum.take(Doppelgang.Net.list(Value.load(file).sd), -2),
        do: assert_in_delta(sd, 0.3, 1.0e-6)

    assert Enum.take(Doppelgang.Net.list(Value.load(file).sd), width) ==
             Enum.take(model.sd, width)
  end
end
