defmodule Doppelgang.PlayLoopTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.Tactics
  alias Doppelgang.PlayLoop

  @off Tactics.all() -- Tactics.default()

  test "the population can switch on every off-by-default tactic, and off any default but the fixes" do
    knobbed = for {:tactic, t} <- PlayLoop.knobs(), do: t
    assert @off -- knobbed == []
    assert @off != []
    assert Enum.sort(knobbed) == Enum.sort(Tactics.all() -- Tactics.fixes())
  end

  test "a tactic's thresholds are varied only while the tactic is on" do
    params = [perturb: 0.15]
    thresholds = [:wipe_margin, :swing, :danger, :ramp_lands]

    changed =
      for seed <- 1..300, p = PlayLoop.mutate(params, seed), do: Keyword.keys(p) -- [:perturb]

    refute Enum.any?(changed, &Enum.any?(&1, fn k -> k in thresholds end))
    assert :enable in List.flatten(changed)

    on = [perturb: 0.15, enable: [:wipe, :ramp]]

    keys =
      for seed <- 1..400, p = PlayLoop.mutate(on, seed), k <- Keyword.keys(p), do: k

    assert :wipe_margin in keys and :danger in keys and :ramp_lands in keys
    refute :swing in keys

    # Mutating a threshold changes it by 15%.
    swing =
      for seed <- 1..400,
          p = PlayLoop.mutate([enable: [:threaten]], seed),
          Keyword.has_key?(p, :swing),
          do: p[:swing]

    assert Enum.all?(swing, &(&1 in [0.46, 0.34]))
  end

  test "variants record changes to the defaults, so later defaults reach them" do
    config = Doppelgang.Agents.Rules.init(0, enable: [:sink], disable: [:flash])
    assert :sink in config.tactics and :hold in config.tactics
    refute :flash in config.tactics
    assert Doppelgang.Agents.Rules.init(0, []).tactics == Tactics.default()

    # A default can be switched off by a mutation and is then judged like any option.
    offs =
      for seed <- 1..400,
          p = PlayLoop.mutate([], seed),
          :disable in Keyword.keys(p),
          p[:disable] != [],
          do: p[:disable]

    assert offs != []
    assert Enum.all?(List.flatten(offs), &(&1 in Tactics.default()))
  end

  test "an explicit tactics list is migrated: only the defaults of the day are disabled" do
    old = [
      perturb: 0.15,
      tactics: [:targets, :sacrifice, :modes, :unblockable, :sink],
      extra_tactics: [:alpha]
    ]

    new = Tactics.migrate(old)
    refute Keyword.has_key?(new, :tactics)
    assert Enum.sort(new[:enable]) == [:alpha, :sink]
    assert new[:disable] == []
    assert Tactics.migrate(new) == new

    # The defaults added since reach it.
    on = Tactics.effective(new)
    assert Tactics.default() -- on == []
    assert :alpha in on and :sink in on

    # A list missing one of the old defaults disables it.
    assert Tactics.migrate(tactics: [:targets, :modes])[:disable] == [:sacrifice, :unblockable]
    assert Tactics.migrate(tactics: :all) == [tactics: :all]
    assert Tactics.migrate(perturb: 0.1) == [perturb: 0.1]
  end

  test "a resumed state with explicit tactics lists gets the current defaults" do
    old = [
      perturb: 0.15,
      tactics: [:targets, :sacrifice, :modes, :unblockable],
      extra_tactics: [:alpha]
    ]

    state =
      PlayLoop.migrate_state(%{
        gen: 3,
        params: old,
        pop: [%{params: old, score: 0.5}],
        champion: 1
      })

    assert Tactics.default() -- Tactics.effective(state.params) == []
    assert hd(state.pop).params == state.params
    refute Keyword.has_key?(state.params, :tactics)
    assert PlayLoop.describe_tactics(old) =~ "flash"
    assert PlayLoop.describe_tactics(old) =~ "alpha"
  end

  test "an option found to do nothing is not varied again" do
    exclude = [{:tactic, :wipe}]

    toggled =
      for seed <- 1..300,
          p = PlayLoop.mutate([], seed, exclude),
          do: :wipe in (p[:enable] || [])

    refute true in toggled
  end
end
