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
    model = Value.train(rows(500, 3), model: :mlp, hidden: 8, epochs: 3)
    [features | _] = for {x, _} <- rows(5, 4), do: x

    z =
      Enum.zip_with([features, model.mean, model.sd], fn [x, m, s] -> (x - m) / s end)
      |> Nx.tensor(type: :f32)
      |> Nx.reshape({1, 3})

    params =
      {Nx.tensor(model.w1, type: :f32) |> Nx.transpose(), Nx.tensor(model.b1, type: :f32),
       Nx.tensor(model.w2, type: :f32), Nx.tensor(model.b2, type: :f32)}

    expected = z |> then(&MLP.logits(params, &1)) |> Nx.sigmoid() |> Nx.to_flat_list() |> hd()
    assert_in_delta Value.predict(model, features), expected, 1.0e-4
  end
end
