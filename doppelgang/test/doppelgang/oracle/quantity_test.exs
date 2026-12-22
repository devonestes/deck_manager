defmodule Doppelgang.Oracle.QuantityTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Oracle.{Lexer, Quantity}

  test "amounts" do
    assert Quantity.read("~'s power") == {:ok, :source_power}
    assert Quantity.read("its power") == {:ok, :source_power}
    assert Quantity.read("that creature's power") == {:ok, :sacrificed_power}
    assert Quantity.read("your devotion to black") == {:ok, {:devotion, :B}}

    assert Quantity.read("twice the number of creatures you control") ==
             {:ok, {:times, 2, {:count, {:creature, [{:controller, :you}]}}}}

    assert Quantity.read("2 plus the number of creatures and/or Spacecraft you control") ==
             {:ok,
              {:plus, 2,
               {:count,
                {:permanent,
                 [{:or, [{:types, [:creature]}, {:subtype, :spacecraft}]}, {:controller, :you}]}}}}
  end

  test "the number of permanents" do
    assert Quantity.read("the number of artifacts you control") ==
             {:ok, {:count, {:permanent, [{:types, [:artifact]}, {:controller, :you}]}}}

    assert Quantity.read("the number of Goblins on the battlefield") ==
             {:ok, {:count, {:permanent, [{:subtype, :goblin}]}}}

    assert Quantity.read("the number of creatures you control with power 2 or less") ==
             {:ok, {:count, {:creature, [{:controller, :you}, {:max_power, 2}]}}}

    assert Quantity.read("the number of attacking creatures") ==
             {:ok, {:count, {:creature, [:attacking]}}}

    assert Quantity.read("the number of creatures on the battlefield") ==
             {:ok, {:count, {:creature, []}}}
  end

  test "the number of counters and cards" do
    assert Quantity.read("the number of +1/+1 counters on ~") ==
             {:ok, {:source_counters, :p1p1}}

    assert Quantity.read("the number of charge counters on ~") ==
             {:ok, {:source_counters, :charge}}

    assert Quantity.read("the number of cards in your graveyard") ==
             {:ok, {:graveyard_cards, :any}}

    assert Quantity.read("the number of creature cards in your graveyard") ==
             {:ok, {:graveyard_cards, [:creature]}}

    assert Quantity.read("the number of opponents you attacked this turn") ==
             {:ok,
              {:if,
               {:happened,
                [
                  {:attacks, {:creature, [controller: :you]}, %{batch: true, attacked: :opponent}}
                ], 1}, 1}}
  end

  test "for each" do
    assert Quantity.each("for each creature card in your graveyard") ==
             {:ok, {:graveyard_cards, [:creature]}}

    assert Quantity.each("for each instant and sorcery card in your graveyard") ==
             {:ok, {:graveyard_cards, [:instant, :sorcery]}}

    assert Quantity.each("for each artifact and/or creature card in your graveyard") ==
             {:ok, {:graveyard_cards, [:artifact, :creature]}}

    assert Quantity.each("for each permanent card in your graveyard") ==
             {:ok, {:graveyard_cards, [:artifact, :creature, :enchantment, :land, :planeswalker]}}

    assert Quantity.each("for each card in your hand") == {:ok, {:hand_cards, :any}}
    assert Quantity.each("for each counter on ~") == {:ok, {:source_counters, :any}}
    assert Quantity.each("for each +1/+1 counter on ~") == {:ok, {:source_counters, :p1p1}}
    assert Quantity.each("for each creature you attacked with this turn") == {:ok, :attacked_with}

    assert Quantity.each("for each other artifact you control") ==
             {:ok, {:count, {:permanent, [{:types, [:artifact]}, :another, {:controller, :you}]}}}

    assert Quantity.each("for each Elf on the battlefield") ==
             {:ok, {:count, {:permanent, [{:subtype, :elf}]}}}
  end

  test "cards in all graveyards" do
    assert Quantity.read("the number of creature cards in all graveyards") ==
             {:ok, {:all_graveyard_cards, [:creature]}}
  end

  test "an amount less a number" do
    assert {:ok, {:plus, -1, {:occurrences, _}}} =
             Quantity.read("the number of cards you've drawn this turn minus one")
  end

  test "what it can't read" do
    assert Quantity.read("the number of snorkwump counters on ~") == :error
    assert Quantity.read("the number of creature cards in all exiles") == :error
    assert Quantity.each("for each nonsnow card discarded this way") == :error
    assert Quantity.each("for each spell cast before it this turn") == :error
  end

  test "parse hands back the rest" do
    tokens = Lexer.lex("~'s power to any target")
    assert {:ok, :source_power, [{:word, "to"} | _]} = Quantity.parse(tokens)
  end
end
