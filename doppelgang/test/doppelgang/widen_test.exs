defmodule Doppelgang.WidenTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, CardModel, DeckModel, Net, Value}

  @priv :code.priv_dir(:doppelgang)

  test "a position network with fewer inputs and units says the same in today's shape" do
    old = @priv |> Path.join("value_model.etf") |> File.read!() |> :erlang.binary_to_term()
    names = Enum.drop(Value.names(), -4)

    cut = fn row ->
      row
      |> Enum.take(length(names))
      |> Enum.concat(List.duplicate(0.1, max(length(names) - length(row), 0)))
    end

    old = %{old | names: names, mean: cut.(old.mean), sd: cut.(old.sd), w1: Enum.map(old.w1, cut)}

    wide = Value.widen(old, "pauper")
    assert wide.names == Value.names()
    assert Net.units(wide) == Value.units()
    assert Net.width(wide) == length(Value.names()) + Value.Archetype.size("pauper")
    assert Value.widen(wide, "pauper") == wide

    features = for {_, i} <- Enum.with_index(Value.names()), do: rem(i, 5) * 1.0
    types = List.duplicate(0.3, Value.Archetype.size("pauper"))
    before = Value.predict(old, Enum.take(features, length(names)))
    assert_in_delta Value.predict(wide, features ++ types), before, 1.0e-5
  end

  test "deck and card networks say the same in today's shape" do
    deck = List.duplicate("Lightning Bolt", 20) ++ List.duplicate("Mountain", 17)
    model = Net.unpack(DeckModel.load())

    small = %{
      model
      | w1: Enum.take(model.w1, 8),
        b1: Enum.take(model.b1, 8),
        w2: Enum.take(model.w2, 8)
    }

    wide = DeckModel.widen(small)
    assert Net.units(wide) >= DeckModel.units()
    assert_in_delta DeckModel.strength(wide, deck), DeckModel.strength(small, deck), 1.0e-4

    cards = Enum.map(["Lightning Bolt", "Grizzly Bears", "Forest"], &Card.get/1)
    model = CardModel.load(Path.join(@priv, "card_model.etf"))
    wide = CardModel.widen(model)
    assert wide.names == CardModel.model_names()
    assert CardModel.reads_lands?(wide) == CardModel.reads_lands?(model)

    for {a, b} <-
          Enum.zip(
            Nx.to_flat_list(CardModel.predict(model, cards)),
            Nx.to_flat_list(CardModel.predict(wide, cards))
          ),
        do: assert_in_delta(a, b, 1.0e-5)
  end

  defp rows(b, k), do: for(<<row::binary-size(k * 4) <- b>>, do: Net.list(row))

  test "an environment without deck types borrows nobody's" do
    assert Value.Archetype.size("no such place") == 0
  end

  test "an input that never changed in training doesn't drown the others when it does" do
    alias Doppelgang.Value.MLP
    # Rounding leaves such an input a spread of about 1.0e-7.
    rows = for i <- 1..400, do: [17 / 40, rem(i, 7) / 7]
    won = for i <- 1..400, do: if(rem(i, 7) > 3, do: 1.0, else: 0.0)

    net =
      MLP.fit(Nx.tensor(rows, type: :f32), Nx.tensor(won, type: :f32), epochs: 20) |> Net.unpack()

    assert Enum.all?(net.sd, &(&1 > 0.01))
    # Networks learned before that are mended when they are brought up to date.
    old = %{net | sd: [1.2e-7, Enum.at(net.sd, 1)]} |> Map.put(:names, ["lands", "x"])
    mended = Doppelgang.Widen.lists(old, ["lands", "x"], 1)
    assert Net.list(mended.sd) == [1.0, Enum.at(net.sd, 1)]
  end

  test "inputs not used yet are measured by the rows learned from, and the network says what it said" do
    alias Doppelgang.Value.MLP
    rows = for i <- 1..300, do: [rem(i, 5) / 5, rem(i * 7, 31) * 1.0]
    won = for i <- 1..300, do: if(rem(i, 5) > 2, do: 1.0, else: 0.0)
    x = Nx.tensor(rows, type: :f32)
    old = MLP.fit(Nx.slice_along_axis(x, 0, 1, axis: 1), Nx.tensor(won, type: :f32), epochs: 5)
    wide = old |> Map.put(:names, ["a"]) |> Doppelgang.Widen.lists(["a", "b"], 24)
    now = Doppelgang.Widen.settle(wide, x)

    [{[sd, new], [_, middle]}, {[was, _], _}] =
      for n <- [now, wide], do: {Net.list(n.sd), Net.list(n.mean)}

    assert sd == was and new > 5 and middle > 10

    for row <- Enum.take(rows, 20),
        do: assert_in_delta(MLP.predict(now, row), MLP.predict(wide, row), 1.0e-6)
  end

  test "a pick timing network keeps each weight with its input when new ones come in between" do
    alias Doppelgang.PickTiming
    net = PickTiming.new()
    net = %{net | w1: rows(net.w1, length(PickTiming.names()))}
    names = PickTiming.names()
    gone = [:pool_land, :card_removal]
    [_, _] = gone -- gone -- names
    keep = for n <- names, do: n not in gone
    cut = fn row -> for {x, true} <- Enum.zip(row, keep), do: x end
    old = %{net | names: cut.(names), w1: Enum.map(net.w1, cut)}
    now = PickTiming.current(old)
    assert now.names == names

    for {was, row} <- Enum.zip(net.w1, rows(now.w1, length(names))),
        {n, a, b} <- Enum.zip([names, was, row]),
        do: assert(b == if(n in gone, do: 0.0, else: a))
  end

  test "networks saved before they said what they read keep each weight with its input" do
    alias Doppelgang.{BuildStudent, HandModel, Traits, Widen}
    alias Doppelgang.Agents.Student
    new = Enum.map(Traits.since(:named_networks), &to_string/1)

    for {names, blocks, widen} <- [
          {BuildStudent.names(), ["card", "pool"], &BuildStudent.widen/1},
          {HandModel.names(), ["hand"], &hd(HandModel.widen(%{nets: [&1]}).nets)},
          {Student.names(), ["option"], &Student.widen(%{target: &1}).target}
        ] do
      added = for b <- blocks, t <- new, do: "#{b}: #{t}"
      assert added -- names == []
      # (The keywords of an option came with the later traits.)
      count =
        Enum.count(names, &(&1 not in added and not String.starts_with?(&1, "option has: ")))

      before = Widen.names(%{mean: List.duplicate(0.0, count)}, names)
      assert length(before) == count and before -- names == [] and before -- added == before

      full =
        Widen.fresh(before, 32)
        |> Map.put(:w2, Net.floats(List.duplicate(0.1, 32)))
        |> Map.delete(:names)

      now = widen.(full)
      assert now.names == names
      assert Net.width(now) == length(names)
      x = for n <- before, into: %{}, do: {n, :erlang.phash2(n, 100) / 100}

      # Whatever the new inputs are, it says what it said.
      assert_in_delta Doppelgang.Value.MLP.predict(full, Enum.map(before, &x[&1])),
                      Doppelgang.Value.MLP.predict(now, Enum.map(names, &Map.get(x, &1, 0.7))),
                      1.0e-5

      # And once it does say, that is what counts.
      assert Widen.names(now, names) == names
    end
  end
end
