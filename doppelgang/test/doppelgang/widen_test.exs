defmodule Doppelgang.WidenTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, CardModel, DeckModel, Value}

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
    assert length(wide.w1) == Value.units()
    assert length(wide.mean) == length(Value.names()) + Value.Archetype.size("pauper")
    assert Value.widen(wide, "pauper") == wide

    features = for {_, i} <- Enum.with_index(Value.names()), do: rem(i, 5) * 1.0
    types = List.duplicate(0.3, Value.Archetype.size("pauper"))
    before = Value.predict(old, Enum.take(features, length(names)))
    assert_in_delta Value.predict(wide, features ++ types), before, 1.0e-9
  end

  test "deck and card networks say the same in today's shape" do
    deck = List.duplicate("Lightning Bolt", 20) ++ List.duplicate("Mountain", 17)
    model = DeckModel.load()

    small = %{
      model
      | w1: Enum.take(model.w1, 8),
        b1: Enum.take(model.b1, 8),
        w2: Enum.take(model.w2, 8)
    }

    wide = DeckModel.widen(small)
    assert length(wide.w1) >= DeckModel.units()
    assert_in_delta DeckModel.strength(wide, deck), DeckModel.strength(small, deck), 1.0e-9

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

  test "an environment without deck types borrows nobody's" do
    assert Value.Archetype.size("no such place") == 0
  end
end
