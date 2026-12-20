defmodule Doppelgang.PlayLoopTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.Tactics
  alias Doppelgang.PlayLoop

  @off Tactics.all() -- Tactics.default()

  test "the population can switch on the seven off-by-default tactics" do
    assert Enum.sort(for {:tactic, t} <- PlayLoop.knobs(), do: t) == Enum.sort(@off)
    assert length(@off) == 7
  end

  test "a tactic's thresholds are varied only while the tactic is on" do
    params = [perturb: 0.15]
    thresholds = [:wipe_margin, :swing, :danger, :ramp_lands]

    changed =
      for seed <- 1..300, p = PlayLoop.mutate(params, seed), do: Keyword.keys(p) -- [:perturb]

    refute Enum.any?(changed, &Enum.any?(&1, fn k -> k in thresholds end))
    assert :extra_tactics in List.flatten(changed)

    on = [perturb: 0.15, extra_tactics: [:wipe, :ramp]]

    keys =
      for seed <- 1..400, p = PlayLoop.mutate(on, seed), k <- Keyword.keys(p), do: k

    assert :wipe_margin in keys and :danger in keys and :ramp_lands in keys
    refute :swing in keys

    # Mutating a threshold changes it by 15%.
    swing =
      for seed <- 1..400,
          p = PlayLoop.mutate([extra_tactics: [:threaten]], seed),
          Keyword.has_key?(p, :swing),
          do: p[:swing]

    assert Enum.all?(swing, &(&1 in [0.46, 0.34]))
  end

  test "switching a tactic on only adds to the defaults, in every variant" do
    for seed <- 1..300 do
      p = PlayLoop.mutate([perturb: 0.15, extra_tactics: [:wipe]], seed)
      config = Doppelgang.Agents.Rules.init(0, p)
      assert Tactics.default() -- config.tactics == []
    end

    config = Doppelgang.Agents.Rules.init(0, extra_tactics: [:sink])
    assert Enum.sort(config.tactics) == Enum.sort([:sink | Tactics.default()])
    assert Doppelgang.Agents.Rules.init(0, []).tactics == Tactics.default()
  end

  test "an option found to do nothing is not varied again" do
    exclude = [{:tactic, :wipe}]

    toggled =
      for seed <- 1..300,
          t = PlayLoop.mutate([], seed, exclude)[:extra_tactics],
          do: :wipe in t

    refute true in toggled
  end
end
