defmodule Doppelgang.PickTimingTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, Draft, PickTiming, TimingLoop}

  @names ["Grizzly Bears", "Lightning Bolt", "Ornithopter", "Forest"]
  defp cards(names \\ @names), do: Enum.map(names, &Card.get/1)

  defp input(rows, i, name),
    do: rows |> Enum.at(i) |> Enum.at(Enum.find_index(PickTiming.names(), &(&1 == name)))

  test "a fresh network adds nothing, and picks as without one" do
    rows = PickTiming.rows(cards(), [], %{"Lightning Bolt" => 3.0}, [], 15)
    assert Enum.all?(rows, &(length(&1) == length(PickTiming.names())))
    assert PickTiming.added([{PickTiming.new(), 1.0}], rows) == [0.0, 0.0, 0.0, 0.0]

    scored = Enum.zip([1.0, 3.0, 2.0, 0.0], cards())
    assert {%{name: "Lightning Bolt"}, nil} = Draft.timed(scored, [], [], %{}, [], 15)

    assert {%{name: "Lightning Bolt"}, %{label: 1}} =
             Draft.timed(scored, [{PickTiming.new(), 1.0}], [], %{}, [], 15)
  end

  test "the inputs tell the pick, the copies held and what came round" do
    pool = cards(["Ornithopter", "Ornithopter"]) ++ List.duplicate(Card.get("Forest"), 14)
    seen = [["Ornithopter" | List.duplicate("Forest", 9)], List.duplicate("Forest", 15)]
    rows = PickTiming.rows(cards(), pool, %{}, seen, 15)

    assert input(rows, 2, :held) == 0.4
    assert input(rows, 0, :held) == 0.0
    assert input(rows, 2, :seen) == 0.5
    assert_in_delta input(rows, 2, :latest), 5 / 14, 1.0e-9
    assert input(rows, 0, :pack2) == 1.0
    assert_in_delta input(rows, 0, :pick), 1 / 14, 1.0e-9
  end

  test "it learns to leave a card early and take it late when that is what won" do
    pack = cards()
    values = %{"Ornithopter" => 1.0, "Lightning Bolt" => 0.8}

    picks = fn wait? ->
      for taken <- 0..14 do
        rows = PickTiming.rows(pack, List.duplicate(Card.get("Forest"), taken), values, [], 15)
        %{rows: rows, base: [0.0, 0.8, 1.0, -1.0], label: if(wait? and taken < 7, do: 1, else: 2)}
      end
    end

    drafts =
      for pod <- 1..300,
          {wait?, rate} <- [{true, 0.8}, {false, 0.2}],
          do: %{id: "a", pod: pod, rate: rate, picks: Enum.map(picks.(wait?), &PickTiming.pack/1)}

    net =
      Enum.reduce(1..8, PickTiming.new(), fn i, net ->
        TimingLoop.learn(%{"a" => net}, drafts, i)["a"]
      end)

    choice = fn taken ->
      pool = List.duplicate(Card.get("Forest"), taken)

      {card, _} =
        Draft.timed(Enum.zip([0.0, 0.8, 1.0, -1.0], pack), [{net, 1.0}], pool, values, [], 15)

      card.name
    end

    assert choice.(1) == "Lightning Bolt"
    assert choice.(12) == "Ornithopter"
  end

  test "drafts whose results have nothing to do with their picks teach nothing" do
    pack = cards()
    values = %{"Ornithopter" => 1.0, "Lightning Bolt" => 0.8}
    :rand.seed(:exsss, {5, 6, 7})

    drafts =
      for pod <- 1..60 do
        picks =
          for taken <- 0..14 do
            rows =
              PickTiming.rows(pack, List.duplicate(Card.get("Forest"), taken), values, [], 15)

            # It strays: far more often than its values say, whatever comes of it.
            PickTiming.pack(%{rows: rows, base: [0.0, 0.8, 1.0, -1.0], label: Enum.random(0..3)})
          end

        %{id: "a", pod: pod, rate: Enum.random([0.2, 0.5, 0.8]), picks: picks}
      end

    net = PickTiming.new()
    now = Enum.reduce(1..5, net, fn i, net -> TimingLoop.learn(%{"a" => net}, drafts, i)["a"] end)

    for taken <- [0, 7, 14] do
      pool = List.duplicate(Card.get("Forest"), taken)
      scored = Enum.zip([0.0, 0.8, 1.0, -1.0], pack)
      {card, _} = Draft.timed(scored, [{now, 1.0}], pool, values, [], 15)
      assert card.name == "Ornithopter"
    end
  end
end
