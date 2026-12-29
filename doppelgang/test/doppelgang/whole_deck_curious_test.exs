defmodule Doppelgang.WholeDeckCuriousTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{CardModel, DeckNets, DeckSearch, WholeDeck}

  # Bots with one type, "a", which has card values and nothing else.
  defp bots(cards) do
    nets = fn keys ->
      %{entries: %{"a" => Map.new(keys, &{&1, nil}) |> Map.put(:card_value, cards)}}
    end

    %{
      ids: ["a"],
      drafter: %{deck_nets: nets.([:pick, :timing])},
      builder: %{deck_nets: nets.([:student, :deck_value])},
      play: nets.([:value, :hand_value])
    }
  end

  setup_all do
    {spells, _} = DeckSearch.cards(:fdn, [:W, :U])
    names = spells |> Enum.map(& &1.name) |> Enum.sort() |> Enum.take(40)
    base = CardModel.saved(:fdn) || CardModel.load()
    %{names: names, cards: Map.put(base, :offsets, Map.new(["Plains" | names], &{&1, 0.0}))}
  end

  test "curious bots think the more of a card the less they have seen of it", c do
    [never, little, much | rest] = c.names
    known = Map.merge(Map.new(rest, &{&1, 50.0}), %{never => 0.0, little => 10.0, much => 1000.0})
    bots = bots(Map.put(c.cards, :known, known))
    curious = WholeDeck.curious(bots)

    for stage <- [curious.drafter.deck_nets, curious.builder.deck_nets, curious.play] do
      now = stage.entries["a"].card_value.offsets
      assert_in_delta now[never], 0.5, 1.0e-6
      assert_in_delta now[little], 0.5 * :math.sqrt(0.5), 1.0e-6
      assert now[much] < 0.06 and now[much] > 0.0
      assert now["Plains"] == 0.0
      # What it drafts, builds and plays by says the same.
      was = DeckNets.ratings(Map.put(c.cards, :known, known))

      assert stage.entries["a"].ratings[never] - was[never] >
               stage.entries["a"].ratings[much] - was[much]
    end

    # The bots themselves are as they were.
    assert bots.play.entries["a"].card_value.offsets[never] == 0.0
  end

  test "strangers to a type are the cards of its colours, the less known the likelier", c do
    [never, much | _] = c.names
    cards = Map.put(c.cards, :known, %{never => 0.0, much => 90.0})
    bots = bots(cards) |> put_in([:play, :entries, "a", :meta], %{colours: [:W, :U]})
    # (An environment's own name, as `Doppelgang.TrainEnv` has it.)
    ctx = %{name: Doppelgang.TrainEnv.new(:fdn).name}

    strange = WholeDeck.strange(Map.put(bots, :ctx, ctx))["a"]
    weight = Map.new(strange, fn {name, _, w} -> {name, w} end)
    assert weight[never] == 1.0
    assert_in_delta weight[much], 0.1, 1.0e-6
    refute Map.has_key?(weight, "Llanowar Elves")
  end
end
