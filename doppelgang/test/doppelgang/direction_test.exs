defmodule Doppelgang.DirectionTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Direction
  alias Doppelgang.Direction.Data
  alias Doppelgang.ArchetypePick.Selector

  # Four archetype columns' worth of structure is not needed: two archetypes (red, blue), two
  # drafters, four cards a pack, three rounds.
  @red for i <- 0..5, do: "R#{i}"
  @blue for i <- 0..5, do: "U#{i}"
  @names @red ++ @blue
  @g 7

  defp tables do
    rows =
      for name <- @names do
        red = String.starts_with?(name, "R")
        if red, do: [1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0], else: [0.0, 1.0, 0.0, 1.0, 0.0, 0.0, 0.0]
      end

    m0 = Nx.tensor(rows ++ [List.duplicate(0.0, @g)], type: :f32)
    %{names: @names, index: @names |> Enum.with_index() |> Map.new(), m0: m0, m: m0}
  end

  defp model do
    stats = %{
      mean: Nx.broadcast(0.0, {4, @g}),
      std: Nx.broadcast(1.0, {4, @g}),
      tmean: Nx.broadcast(0.0, {4, @g}),
      tstd: Nx.broadcast(1.0, {4, @g})
    }

    Direction.model(tables(), stats, {Nx.tensor(0.0), Nx.tensor(1.0)}, nil, 2, ps: 4, seats: 2)
  end

  defp indexes(names), do: Enum.map(names, &Map.fetch!(tables().index, &1))

  # `{pack, chosen}` tensors for one draft from lists of pack names and chosen names per pick,
  # the rest of the 12 picks empty.
  defp draft(picks) do
    n = length(@names)

    packs =
      for {pack, _} <- picks, do: Enum.take(indexes(pack) ++ [n, n, n, n], 4)

    chosen = for {_, c} <- picks, do: if(c, do: hd(indexes([c])), else: n)
    blank = List.duplicate(List.duplicate(n, 4), 12 - length(packs))
    pack = Nx.tensor([packs ++ blank], type: :s32)
    chosen = Nx.tensor([chosen ++ List.duplicate(n, 12 - length(chosen))], type: :s32)
    {pack, chosen}
  end

  # Layout of `Direction.features/3`: pool and value-weighted pool, five scalars, signals of each
  # round, then the wheel.
  defp column(round, colour), do: 2 * @g + 5 + round * @g + 2 + colour
  defp wheel_column(colour), do: 2 * @g + 5 + 3 * @g + 2 + colour

  defp at(model, picks, t, col) do
    {pack, chosen} = draft(picks)

    x = Direction.features(model, pack, chosen)
    x |> Nx.slice([0, t, col], [1, 1, 1]) |> Nx.squeeze() |> Nx.to_number()
  end

  test "packs that keep holding a colour raise its signal" do
    red = for i <- 0..3, do: {Enum.slice(@red, i, 4), nil}
    blue = for i <- 0..3, do: {Enum.slice(@blue, i, 4), nil}
    m = model()
    # the red column is index 3 among W U B R G
    assert at(m, red, 3, column(0, 3)) > at(m, blue, 3, column(0, 3))
    assert at(m, blue, 3, column(0, 1)) > at(m, red, 3, column(0, 1))
    # signals only count in the round they were seen in
    assert at(m, red, 3, column(1, 3)) == 0.0
  end

  test "the wheel shows what the others took" do
    first = ["R0", "R1", "U0", "U1"]
    # I took R0; with two drafters the other one took R1 (or U0), leaving two cards
    other_red = [{first, "R0"}, {["U2", "U3", "R2", "R3"], "R2"}, {["U0", "U1"], nil}]
    other_blue = [{first, "R0"}, {["U2", "U3", "R2", "R3"], "R2"}, {["R1", "U1"], nil}]
    m = model()
    assert at(m, other_red, 2, wheel_column(3)) == 1.0
    assert at(m, other_red, 2, wheel_column(1)) == 0.0
    assert at(m, other_blue, 2, wheel_column(1)) == 1.0
    assert at(m, other_blue, 2, wheel_column(3)) == 0.0
  end

  test "the pool is read at the pick, not including it" do
    picks = [{["R0", "R1", "U0", "U1"], "R0"}, {["R2", "U2", "R3", "U3"], nil}]
    m = model()
    assert at(m, picks, 0, 3) == 0.0
    assert at(m, picks, 1, 5) == 1.0
  end

  describe "the saved model" do
    setup do
      {:ok, model: Direction.load()}
    end

    defp mono(model, flag, n) do
      m0 = Nx.to_list(model.tables.m0)

      model.tables.names
      |> Enum.zip(m0)
      |> Enum.filter(fn {_, row} ->
        flags = Enum.take(row, -5)
        Enum.at(flags, flag) == 1.0 and Enum.sum(flags) == 1.0
      end)
      |> Enum.map(&elem(&1, 0))
      |> Enum.take(n)
    end

    test "reads a red pool as red", %{model: model} do
      red = mono(model, 3, 10)
      other = mono(model, 1, 10)

      history =
        red
        |> Enum.with_index()
        |> Enum.map(fn {c, i} -> {Enum.drop(red, i) ++ other, c} end)

      {archetypes, pairs} = Direction.predict(model, history ++ [{other, nil}])
      assert_in_delta Enum.sum(archetypes), 1.0, 1.0e-4
      assert_in_delta Enum.sum(pairs), 1.0, 1.0e-4

      with_red =
        for {p, q} <- Enum.zip(Data.pairs(), pairs), String.contains?(p, "R"), reduce: 0.0 do
          acc -> acc + q
        end

      assert with_red > 0.7
    end

    test "save and load keep it", %{model: model} do
      path =
        Path.join(System.tmp_dir!(), "direction_test_#{System.unique_integer([:positive])}.etf")

      Direction.save(model, path)
      loaded = Direction.load(path)
      File.rm!(path)
      pack = mono(model, 3, 5)
      assert Direction.predict(model, [{pack, nil}]) == Direction.predict(loaded, [{pack, nil}])
    end

    test "the selector's evidence is the log of its probabilities", %{model: model} do
      pack = mono(model, 2, 6)
      state = %{hist: [{pack, nil}], open: []}
      {logs, _} = Selector.evidence(%{direction: model, opts: %{mu: 0.0}, pairs: []}, state)
      assert_in_delta logs |> Enum.map(&:math.exp/1) |> Enum.sum(), 1.0, 1.0e-3
      assert length(logs) == model.k
    end

    @tag :slow
    test "the table model reads the draft and weighs the archetypes", %{model: model} do
      pack = mono(model, 2, 8)
      history = [{pack, nil}]
      {_, _, table} = Direction.read(model, history)
      assert_in_delta Enum.sum(table.open), 1.0, 1.0e-4
      assert_in_delta Enum.sum(table.neighbour), 1.0, 1.0e-4
      assert length(table.open) == 10
      assert {_, _, nil} = Direction.read(%{model | table: nil}, history)

      pairs = for i <- 0..(model.k - 1), do: rem(i, 10)
      state = %{hist: history, open: []}
      {plain, _} = Selector.evidence(%{direction: model, opts: %{mu: 0.0}, pairs: pairs}, state)
      {weighed, _} = Selector.evidence(%{direction: model, opts: %{mu: 3.0}, pairs: pairs}, state)
      assert plain != weighed

      # the more open its pair, the more an archetype gains from the table
      open = List.to_tuple(table.open)
      gains = Enum.zip_with(weighed, plain, &(&1 - &2))
      best = Enum.max_by(Enum.with_index(pairs), fn {p, _} -> elem(open, p) end) |> elem(1)
      assert Enum.at(gains, best) == Enum.max(gains)
    end
  end
end
