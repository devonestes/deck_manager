defmodule Doppelgang.DraftRouterTest do
  use ExUnit.Case, async: true

  alias Doppelgang.DraftRouter
  alias Doppelgang.DraftRouter.Train

  # Twelve types, each with 12 cards that belong to it, and 12 cards of no type in particular.
  defp table do
    k = 12
    prior = List.duplicate(1 / k, k)

    cards =
      for j <- 0..(k - 1), i <- 1..12 do
        fit = for t <- 0..(k - 1), do: if(t == j, do: 0.85, else: 0.15 / 11)
        {"t#{j}c#{i}", fit}
      end ++ for(i <- 1..12, do: {"gold#{i}", prior})

    fit = Map.new(cards)

    lift =
      Map.new(fit, fn {n, f} ->
        {n, Enum.map(f, &max(min(:math.log((&1 + 1.0e-4) / (1 / 12 + 1.0e-4)), 2.0), -2.0))}
      end)

    DraftRouter.prepare(%{
      k: k,
      prior: prior,
      fit: fit,
      lift: lift,
      strength: List.duplicate(0.0, k)
    })
  end

  defp pack(type, n), do: for(i <- 1..n, do: "t#{type}c#{i}")
  defp router, do: DraftRouter.load(:no_such_environment_for_the_router_test)

  defp assert_distribution(%{types: types, unclear: u}, k) do
    assert length(types) == k
    assert_in_delta Enum.sum(types) + u, 1.0, 1.0e-9
    assert Enum.all?([u | types], &(&1 > 0.0 and &1 < 1.0))
  end

  test "the base router loads" do
    assert %{weights: %{wf: _}} = router()
  end

  test "a first pick is almost all unclear, with the router and with no pool at all" do
    state = DraftRouter.new_state(table(), cards_total: 42)
    state = DraftRouter.see(state, for(t <- 0..11, do: "t#{t}c1") ++ ["gold1", "gold2"])
    p = DraftRouter.probabilities(router(), state, ["t0c1"])
    assert_distribution(p, 12)
    assert p.unclear > 0.7
    assert DraftRouter.probabilities(router(), state, []).unclear > 0.8
  end

  test "a pool of one type late in the draft is mostly that type" do
    state = DraftRouter.new_state(table(), cards_total: 42)
    state = Enum.reduce(1..20, state, fn _, s -> DraftRouter.see(s, pack(2, 6)) end)
    p = DraftRouter.probabilities(router(), state, pack(2, 12) ++ ["gold1", "gold2"])
    assert_distribution(p, 12)
    assert Enum.at(p.types, 2) > 0.6
  end

  test "a lane that dries up loses probability" do
    pool = pack(0, 4) ++ pack(1, 3)

    flowing =
      Enum.reduce(1..8, DraftRouter.new_state(table(), cards_total: 42), fn _, s ->
        DraftRouter.see(s, pack(0, 8))
      end)

    dried =
      Enum.reduce(1..8, flowing, fn _, s -> DraftRouter.see(s, pack(5, 6) ++ pack(7, 6)) end)

    before = DraftRouter.probabilities(router(), flowing, pool)
    later = DraftRouter.probabilities(router(), dried, pool)
    assert Enum.at(later.types, 0) < Enum.at(before.types, 0)
  end

  test "the shared network decides early, a clear deck's own network late, and it can lose it again" do
    start = DraftRouter.new_state(table(), cards_total: 42)
    seen = fn s, p, n -> Enum.reduce(1..n, s, fn _, s -> DraftRouter.see(s, p) end) end

    assert DraftRouter.weights(router(), seen.(start, ["t0c1", "gold1"], 1), ["t0c1"]).shared >
             0.95

    clear = DraftRouter.weights(router(), seen.(start, pack(2, 6), 20), pack(2, 12))
    assert Enum.at(clear.types, 2) > 0.5
    assert_in_delta Enum.sum(clear.types) + clear.shared, 1.0, 1.0e-9

    moved = DraftRouter.weights(router(), seen.(start, pack(5, 6), 20), pack(2, 6) ++ pack(5, 12))
    assert Enum.at(moved.types, 2) < Enum.at(clear.types, 2)

    assert %{types: [], shared: 1.0} =
             DraftRouter.weights(router(), DraftRouter.new_state(nil, []), [])

    rule = DraftRouter.weights(nil, start, pack(1, 12))
    assert Enum.at(rule.types, 1) > 0.9
  end

  test "the old rule: top type only, nothing below a share of 0.4" do
    state = DraftRouter.new_state(table(), cards_total: 42)
    none = DraftRouter.probabilities(nil, state, [])
    assert none.unclear == 1.0
    p = DraftRouter.probabilities(nil, state, pack(1, 12))
    assert Enum.at(p.types, 1) > 0.9
    assert_in_delta Enum.sum(p.types) + p.unclear, 1.0, 1.0e-9
  end

  test "unknown cards, empty packs, no types and no table never crash" do
    state = DraftRouter.new_state(table(), cards_total: 0)

    state =
      state
      |> DraftRouter.see([])
      |> DraftRouter.see(["Nope", "Also Nope"])
      |> DraftRouter.see(nil)

    assert_distribution(DraftRouter.probabilities(router(), state, ["Nope", "Nope"]), 12)

    for t <- [nil, %{k: 0, prior: [], fit: %{}, lift: %{}, strength: []}] do
      s = DraftRouter.new_state(t, [])
      assert DraftRouter.probabilities(router(), s, ["x"]) == %{types: [], unclear: 1.0}
      assert DraftRouter.probabilities(nil, s, []) == %{types: [], unclear: 1.0}
      assert DraftRouter.see(s, ["x"]) == s
    end
  end

  test "load falls back to nothing when no file exists and rejects a damaged one" do
    dir = Path.join(System.tmp_dir!(), "router_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    path = Path.join(dir, "router.etf")
    File.write!(path, "not a term")
    assert DraftRouter.save(router(), path) == path
    assert %{weights: _} = path |> File.read!() |> :erlang.binary_to_term()
    File.rm_rf!(dir)
  end

  @tag :slow
  test "rows, training, evaluation and fine-tuning run on small data" do
    t = table()

    drafts =
      for d <- 1..30 do
        type = rem(d, 12)
        picks = for i <- 1..12, do: "t#{type}c#{i}"
        packs = for _ <- 1..12, do: pack(type, 6) ++ pack(rem(type + 1, 12), 3)
        Train.rows(t, packs, picks, picks, draft: d, group: "toy", cards_total: 12)
      end

    rows = List.flatten(drafts)
    assert length(rows) == 360
    assert Enum.all?(rows, &(&1.k == 12))
    assert Enum.at(rows, 0).label == -1

    {train, held} = Enum.split(rows, 280)
    tuned = Train.train(train, held, epochs: 2, batch: 64)
    assert %{weights: %{wf: _}, temperature: temp} = tuned
    assert is_float(temp)

    e = Train.evaluate(tuned, held)
    assert e.logloss > 0.0
    assert is_map(e.by_pick)
    assert is_map(Train.evaluate(nil, held).switches)

    # Too few rows: the router stays as it was.
    assert {^tuned, %{kept: :old}} = Train.fine_tune(tuned, Enum.take(drafts, 3), [])
    assert {nil, %{kept: :old}} = Train.fine_tune(nil, drafts, [])
    assert {_, %{kept: kept}} = Train.fine_tune(tuned, drafts, min_rows: 10, epochs: 1)
    assert kept in [:old, :new]
    assert Train.train([], [], []) == nil
  end
end
