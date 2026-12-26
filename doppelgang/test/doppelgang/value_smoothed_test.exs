defmodule Doppelgang.ValueSmoothedTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, State, Value, WholeDeck}

  # A network of one unit that reads its first input: the chance is the sigmoid of it (above 0).
  @net %{
    kind: :mlp,
    mean: [0.0, 0.0],
    sd: [1.0, 1.0],
    w1: [[1.0, 0.0]],
    b1: [0.0],
    w2: [1.0],
    b2: 0.0
  }

  defp sigmoid(x), do: 1 / (1 + :math.exp(-x))
  defp targets(pack), do: for(<<y::float-32-native <- pack.y>>, do: y)

  test "a position is taught what the next one was taught and what the network made of it, the last the result" do
    # One game, the latest position first: won.
    won = Value.pack([{[2.0, 0.0], true}, {[1.0, 0.0], true}, {[0.0, 0.0], true}])
    lost = Value.pack([{[3.0, 0.0], false}, {[0.0, 0.0], false}])
    pack = Value.smoothed([won, lost], @net, 0.5)

    middle = 0.5 * sigmoid(2.0) + 0.5 * 1.0
    first = 0.5 * sigmoid(1.0) + 0.5 * middle

    assert pack.n == 5
    assert pack.x == won.x <> lost.x

    for {got, wanted} <- Enum.zip(targets(pack), [1.0, middle, first, 0.0, 0.5 * sigmoid(3.0)]) do
      assert_in_delta got, wanted, 1.0e-5
    end

    # All of the result and nothing of the network's view: the results themselves.
    assert targets(Value.smoothed([won, lost], @net, 1.0)) == [1.0, 1.0, 1.0, 0.0, 0.0]
  end

  test "the average of fits is one network of the same size" do
    other = %{@net | w1: [[3.0, 1.0]], b1: [1.0], w2: [0.0], b2: 1.0}

    assert %{kind: :mlp, w1: [[2.0, 0.5]], b1: [0.5], w2: [0.5], b2: 0.5, mean: [0.0, 0.0]} =
             Value.average([@net, other])

    assert Value.average([@net]) == @net
  end

  test "inputs that read hidden cards are penalised more, the others and the deck's types as ever" do
    names = Value.names()
    penalty = Value.hidden_penalty(length(names) + 3, 10)
    at = fn name -> Enum.at(penalty, Enum.find_index(names, &(&1 == name))) end

    assert length(penalty) == length(names) + 3
    assert at.("my hand_worth") == 10.0
    assert at.("their removal in hand") == 10.0
    assert at.("my library_worth") == 10.0
    assert at.("my life") == 1.0
    assert at.("my cards in hand") == 1.0
    assert at.("their creature power") == 1.0
    assert Enum.take(penalty, -3) == [1.0, 1.0, 1.0]
  end

  test "every input that changes when a card in hand is another of the deck is known to read hidden cards" do
    deck =
      Enum.flat_map(1..5, fn _ ->
        ["Grizzly Bears", "Think Twice", "Bake into a Pie", "Ambush Wolf", "Essence Scatter"] ++
          ["Mischievous Mystic", "Stab", "Hungry Ghoul"]
      end)

    {s, me, them} = start([deck, deck])
    s = pass_until(s, at(3, :main1))
    s = s |> lands(me, "Swamp", 3) |> lands(them, "Island", 3)
    {_, s} = put(s, me, "Grizzly Bears")
    {_, s} = put(s, them, "Hungry Ghoul")
    hidden = MapSet.new(Value.hidden_names())
    names = Value.names()

    moved =
      for p <- [me, them],
          h <- State.player(s, p).hand,
          c <- State.player(s, p).library,
          reduce: MapSet.new() do
        moved ->
          if h.card.name == c.card.name or Card.land?(h.card) or Card.land?(c.card) do
            moved
          else
            swap = fn zone ->
              Enum.map(zone, fn o ->
                cond do
                  o.id == h.id -> %{o | card: c.card}
                  o.id == c.id -> %{o | card: h.card}
                  true -> o
                end
              end)
            end

            other =
              State.update_player(s, p, &%{&1 | hand: swap.(&1.hand), library: swap.(&1.library)})

            [names, Value.features(s, me), Value.features(other, me)]
            |> Enum.zip()
            |> Enum.reduce(moved, fn {name, a, b}, moved ->
              if a == b, do: moved, else: MapSet.put(moved, name)
            end)
          end
      end

    assert MapSet.size(moved) > 20
    assert MapSet.to_list(MapSet.difference(moved, hidden)) == []
  end

  test "with too few positions the judge of positions stays as it was" do
    pack = Value.pack([{[1.0, 0.0], true}])
    assert {@net, "as they were"} == WholeDeck.positions(@net, [{1, pack}, {5, pack}])
  end
end
