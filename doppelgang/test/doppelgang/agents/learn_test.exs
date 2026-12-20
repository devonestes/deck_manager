defmodule Doppelgang.Agents.LearnTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.{Learn, Rules}

  @deck List.duplicate("Mountain", 10) ++
          List.duplicate("Lightning Bolt", 6) ++
          List.duplicate("Grizzly Bears", 8) ++ List.duplicate("Giant Growth", 4)

  test "pieces are switched on one by one, off by default" do
    refute Learn.on?(Rules.init(0, []), :target)
    assert Learn.on?(Rules.init(0, learn: true), :discard)
    assert Learn.on?(Rules.init(0, learn: [:target]), :target)
    refute Learn.on?(Rules.init(0, learn: [:target]), :discard)
    assert Rules.init(0, learn: [:block]).plan_blocks
    refute Rules.init(0, learn: [:target]).plan_blocks
  end

  test "an agent with every choice scored plays whole games, perturbed" do
    agent = [learn: true, perturb: 0.15, consider_worlds: 1]

    for seed <- 1..3 do
      %{result: result} =
        Doppelgang.Game.play(
          [@deck, @deck],
          [{Rules, [perturb_seed: seed] ++ agent}, {Rules, []}],
          seed: seed,
          max_decisions: 20_000
        )

      assert result.turn > 0
    end
  end

  test "hand value and engine worth change nothing they shouldn't and play whole games" do
    assert Rules.init(0, deck: @deck).spell_density > 0.0
    refute Rules.init(0, []).hand_value

    for seed <- 1..3 do
      %{result: result} =
        Doppelgang.Game.play(
          [@deck, @deck],
          [{Rules, hand_value: true, engine_worth: true}, {Rules, []}],
          seed: seed,
          max_decisions: 20_000
        )

      assert result.turn > 0
    end
  end

  test "trading up on mana is off by default and the loop's tweaks are agent options" do
    assert Rules.init(0, []).trade_up == 0.0
    assert Rules.init(0, trade_up: 0.02).trade_up == 0.02
    config = Rules.init(0, [])

    for key <- Doppelgang.PlayLoop.knobs(), is_atom(key), do: assert(Map.has_key?(config, key))

    params = [perturb: 0.15, learn: true]
    changed = Doppelgang.PlayLoop.mutate(params, 3)
    assert changed == Doppelgang.PlayLoop.mutate(params, 3)
    assert changed != params

    excluded = Doppelgang.PlayLoop.knobs() -- [:trade_up]
    assert Keyword.has_key?(Doppelgang.PlayLoop.mutate([], 5, excluded), :trade_up)
    refute Keyword.has_key?(Doppelgang.PlayLoop.mutate([], 5), :plan_use)
  end

  test "batches of mirror results are pooled" do
    a = %{mean: 0.52, low: 0.50, high: 0.54, pairs: 500, tally: %{win: 5}}
    b = %{mean: 0.54, low: 0.52, high: 0.56, pairs: 500, tally: %{win: 6}}
    pooled = Doppelgang.PlayLoop.pool_batches([a, b])
    assert_in_delta pooled.mean, 0.53, 1.0e-9
    assert pooled.pairs == 1000 and pooled.tally.win == 11
    assert pooled.high - pooled.low < 0.04
  end
end
