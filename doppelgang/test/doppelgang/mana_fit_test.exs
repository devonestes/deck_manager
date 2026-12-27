defmodule Doppelgang.ManaFitTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, DeckSearch, ManaFit}

  defp at(inputs, name), do: Enum.at(inputs, Enum.find_index(ManaFit.names(), &(&1 == name)))

  setup_all do
    {spells, _} = DeckSearch.cards(:fdn, [:W])

    white =
      for c <- spells, Card.colours(c) == [:W], Card.coloured_symbols(c) == [:W], do: c

    by = fn costs -> for c <- white, Card.mana_value(c) in costs, do: c.name end
    %{cheap: by.([1, 2]), dear: by.([4, 5]), two: hd(by.([2]))}
  end

  defp deck(spells, lands),
    do: (spells |> Stream.cycle() |> Enum.take(40 - lands)) ++ List.duplicate("Plains", lands)

  test "a shuffle is read as what could have been done with it", c do
    # A land and a two-drop each turn: nothing to do on turn 1, then two mana, two, four, four, six, six.
    order = List.flatten(List.duplicate(["Plains", c.two], 20))
    x = ManaFit.inputs(order, true)
    assert length(x) == length(ManaFit.names())
    assert Enum.all?(x, &is_float/1)
    assert at(x, "mana spent early") == 8 / 5
    assert at(x, "lands of twelve") == 1.0
    assert at(x, "stuck for a colour") == 0.0

    # The same with lands of another colour: nothing can be cast, and what there is mana for is stuck.
    wrong = ManaFit.inputs(Enum.map(order, &if(&1 == "Plains", do: "Island", else: &1)), true)
    assert at(wrong, "mana spent") == 0.0
    assert at(wrong, "stuck for a colour") > 3

    # No lands at all; and whoever draws sees a card more.
    assert at(ManaFit.inputs(List.duplicate(c.two, 40), true), "mana spent") == 0.0
    late = List.duplicate("Plains", 7) ++ [c.two] ++ List.duplicate("Plains", 32)
    assert at(ManaFit.inputs(late, false), "mana spent early") == 2 / 5
  end

  test "learns from the luck of the draw what mana is worth, and what it makes of a deck's lands",
       c do
    # Every deck plays 17 lands, so no deck says anything of 16 or 18; and the side that could spend more mana wins.
    decks = [deck(c.cheap, 17), deck(c.dear, 17)]
    :rand.seed(:exsss, {1, 2, 3})

    games =
      for seed <- 1..700 do
        decks = Enum.map(decks, &Enum.shuffle/1)
        [a, b] = ManaFit.shuffled(decks, seed)

        by =
          at(ManaFit.inputs(a, true), "mana spent") - at(ManaFit.inputs(b, false), "mana spent")

        won = if :rand.uniform() < 1 / (1 + :math.exp(-3 * by)), do: 0, else: 1
        %{ids: ["cheap", "dear"], decks: decks, won: won, seed: seed}
      end

    {train, held} = Enum.split(games, 560)

    assert {:ok, models, info} = ManaFit.fit(%{"cheap" => nil, "dear" => nil}, train, held)
    assert info.after < info.before
    best = fn id, spells -> Enum.max_by(12..22, &ManaFit.value(models[id], deck(spells, &1))) end
    assert best.("dear", c.dear) > best.("cheap", c.cheap)

    # A deck most of whose lands are of the wrong colour is worth less.
    wrong = List.duplicate("Island", 15) ++ Enum.drop(Enum.reverse(deck(c.dear, 17)), 15)

    assert ManaFit.value(models["dear"], wrong) <
             ManaFit.value(models["dear"], deck(c.dear, 17)) - 0.2

    # The next turn goes on from what this one found.
    assert {:skip, _} = ManaFit.fit(models, Enum.take(train, 10), held)
    assert hd(Map.values(models)).known |> Enum.sum() > 100
  end
end
