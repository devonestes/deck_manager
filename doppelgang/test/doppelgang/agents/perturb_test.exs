defmodule Doppelgang.Agents.PerturbTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.{Perturb, Rules}

  defp view(turn), do: %{turn: turn, next_id: 100 + turn}
  defp config(size, seed), do: %{perturb: size, perturb_seed: seed}

  test "is off by default" do
    assert Rules.init(0, []).perturb == 0.0
    scored = [{:a, 0.6}, {:b, 0.55}]
    assert Perturb.scale(scored, Rules.init(0, []), view(1), 1) == scored
  end

  test "scales each value by a factor within the size, the same way for the same position" do
    scored = [{:a, 0.6}, {:b, 0.5}, {:c, 0.4}]
    out = Perturb.scale(scored, config(0.15, 7), view(3), 1)
    assert out == Perturb.scale(scored, config(0.15, 7), view(3), 1)

    for {{c, v}, {c, w}} <- Enum.zip(scored, out) do
      assert w >= v * 0.85 and w <= v * 1.15
    end
  end

  test "changes the best option only when another is near it" do
    wins = fn best, other ->
      Enum.count(1..500, fn seed ->
        scored = Perturb.scale([{:best, best}, {:other, other}], config(0.15, seed), view(2), 1)
        elem(Enum.max_by(scored, &elem(&1, 1)), 0) == :other
      end)
    end

    near = wins.(0.55, 0.52)
    assert near > 50 and near < 250
    assert wins.(0.60, 0.20) == 0
  end

  test "changes only one option, never when the best is far ahead, more often when close" do
    changed = fn scored, seed ->
      out = Perturb.scale(scored, config(0.15, seed), view(4), 1)
      Enum.count(Enum.zip(scored, out), fn {a, b} -> a != b end)
    end

    close = [{:a, 0.5}, {:b, 0.5}, {:c, 0.2}]
    assert Enum.all?(1..200, &(changed.(close, &1) <= 1))
    assert Enum.count(1..200, &(changed.(close, &1) == 1)) == 200
    assert Enum.all?(1..200, &(changed.([{:a, 0.6}, {:b, 0.4}], &1) == 0))

    often = fn gap -> Enum.count(1..400, &(changed.([{:a, 0.5}, {:b, 0.5 - gap}], &1) == 1)) end
    assert often.(0.01) > often.(0.05)
    assert often.(0.05) > often.(0.07)
  end

  test "the old mode scales every option; stats count decisions and changed choices" do
    Perturb.reset_stats()
    scored = [{:a, 0.5}, {:b, 0.5}]
    cfg = Map.put(config(0.15, 3), :perturb_mode, :all)
    out = Perturb.scale(scored, cfg, view(5), 1)
    assert Enum.all?(Enum.zip(scored, out), fn {a, b} -> a != b end)
    assert Perturb.stats().decisions >= 1
  end
end
