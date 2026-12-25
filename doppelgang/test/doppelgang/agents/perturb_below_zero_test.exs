defmodule Doppelgang.Agents.PerturbBelowZeroTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.Perturb

  test "options that costs have taken below zero are perturbed like any others" do
    for seed <- 1..200,
        scored <- [
          [a: -0.05, b: -0.01],
          [a: -0.05, b: -0.05, c: -0.3],
          [a: 0.0, b: -0.05],
          [a: 0.4, b: -0.05]
        ] do
      config = %{perturb: 0.15, perturb_seed: seed}
      out = Perturb.scale(scored, config, %{turn: 3, next_id: 40}, 7)
      assert Keyword.keys(out) == Keyword.keys(scored)
      # Nothing moves by more than its own share.
      for {{k, v}, {k, w}} <- Enum.zip(scored, out),
          do: assert(abs(w - v) <= abs(v) * 0.15 + 1.0e-9)
    end
  end
end
