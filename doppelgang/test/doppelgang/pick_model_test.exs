defmodule Doppelgang.PickModelTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Cube, Draft, PickModel, Rating}
  alias Doppelgang.PickModel.Data

  # Twenty cards, and drafts of them in which a drafter always takes the card with the lowest index.
  setup_all do
    cards = Cube.cards() |> Enum.uniq_by(& &1.name) |> Enum.take(20)
    keys = PickModel.feature_keys(cards)
    table = PickModel.table(cards, keys, %{})
    map = Map.new(0..19, &{&1, &1})

    drafts =
      for d <- 1..60 do
        offset = rem(d * 7, 13)

        picks =
          for k <- 0..5 do
            pack = Enum.map(0..8, &rem(&1 * 2 + k + offset, 20)) |> Enum.uniq() |> Enum.sort()
            {0, k, pack, hd(pack)}
          end

        %{draft_id: "d#{d}", rank: "gold", win_rate: 0.6, n_games: 100.0, picks: picks}
      end

    %{cards: cards, keys: keys, table: table, map: map, drafts: drafts}
  end

  test "a split by draft id is fixed and keeps drafts apart", %{drafts: drafts} do
    {train, test} = Data.split(drafts)
    assert {train, test} == Data.split(Enum.reverse(drafts))
    assert length(test) == 6
    refute Enum.any?(test, &(&1 in train))
  end

  test "tensors: a row per pick, packs and pools padded to the sizes the network reads",
       %{drafts: drafts, map: map} do
    data = Data.tensors(Enum.take(drafts, 3), map, 20)
    {pack, pool} = PickModel.sizes()
    assert Nx.shape(data.pack) == {18, pack}
    assert Nx.shape(data.pool) == {3, pool}
    assert Nx.to_flat_list(data.k) |> Enum.take(6) == [0, 1, 2, 3, 4, 5]
    # The pool before the third pick of the first draft is its first two picks.
    assert data.pool[0][0] |> Nx.to_number() ==
             Enum.at(Enum.at(drafts, 0).picks, 0) |> elem(3)
  end

  @tag :slow
  test "training learns the pick and logits mask the padding", ctx do
    %{drafts: drafts, map: map, table: table} = ctx
    {ftab, _, _} = PickModel.normalise(table.rows)
    tables = {ftab, Nx.tensor(table.flags, type: :f32), Nx.tensor(1.0)}
    data = Data.tensors(drafts, map, 20)

    start =
      PickModel.loss(PickModel.init(20, Nx.axis_size(ftab, 1), dim: 8, hidden: 8), tables, data)

    params = PickModel.train(data, tables, 30, dim: 8, hidden: 8, batch: 16, rate: 0.02)
    assert PickModel.loss(params, tables, data) < start - 0.3

    hits =
      params
      |> PickModel.predict(tables, data)
      |> Enum.zip(Nx.to_flat_list(data.label))
      |> Enum.count(fn {p, l} -> p == l end)

    assert hits / Nx.axis_size(data.k, 0) > 0.8
  end

  test "a model saves and loads, scoring a pack the same", ctx do
    %{cards: cards, keys: keys, table: table} = ctx
    params = PickModel.init(20, Nx.axis_size(Nx.tensor(table.rows), 1), dim: 8, hidden: 8)
    model = PickModel.model(params, table, keys, true)

    path =
      Path.join(System.tmp_dir!(), "pick_model_test_#{System.unique_integer([:positive])}.etf")

    on_exit(fn -> File.rm(path) end)
    PickModel.save(model, path)
    loaded = PickModel.load(path)

    pack = Enum.take(cards, 5)
    pool = Enum.slice(cards, 5, 3)
    scores = PickModel.scores(model, pack, pool, 0, 3)
    assert length(scores) == 5
    now = PickModel.scores(loaded, pack, pool, 0, 3)
    for {a, b} <- Enum.zip(now, scores), do: assert_in_delta(a, b, 1.0e-5)
    assert loaded.names == model.names
  end

  test "a model reads a card it was not trained on by its features", ctx do
    %{cards: cards, keys: keys, table: table} = ctx
    params = PickModel.init(20, Nx.axis_size(Nx.tensor(table.rows), 1), dim: 8, hidden: 8)
    model = PickModel.model(params, table, keys, true)
    new = Cube.cards() |> Enum.reject(&(&1.name in model.names)) |> hd()
    wider = PickModel.with_cards(model, [new])
    assert length(wider.names) == 21
    assert [_, _] = PickModel.scores(wider, [new, hd(cards)], [], 0, 0)
  end

  @tag :slow
  test "a draft where some seats pick with the network", ctx do
    %{keys: keys} = ctx
    cube = Cube.pool(:pauper)
    values = Rating.heuristic(Cube.cards())
    cards = Cube.cards()
    table = PickModel.table(cards, keys, %{})

    params =
      PickModel.init(length(cards), Nx.axis_size(Nx.tensor(table.rows), 1), dim: 8, hidden: 8)

    model = PickModel.model(params, table, keys, false)

    seats = Draft.run(cube, seed: 5, values: values, seat_networks: %{0 => model, 3 => model})
    assert Enum.all?(seats, &(length(&1.picks) == 45))
    again = Draft.run(cube, seed: 5, values: values, seat_networks: %{0 => model, 3 => model})
    assert seats == again
    plain = Draft.run(cube, seed: 5, values: values)
    assert Enum.at(plain, 0).picks != Enum.at(seats, 0).picks
  end
end
