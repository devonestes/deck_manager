defmodule Doppelgang.Oracle.ConditionsTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Oracle.{Conditions, Lexer}

  test "what the permanent that left was" do
    assert Conditions.read("it was a creature") == {:ok, :was_creature}
  end

  test "what you control" do
    assert Conditions.read("you control an Eldrazi") ==
             {:ok, {:control, {:permanent, [{:subtype, :eldrazi}]}}}

    assert Conditions.read("you control a creature with power 4 or greater") ==
             {:ok, {:control, {:creature, [{:min_power, 4}]}}}

    assert Conditions.read("you control a Mountain or a Plains") ==
             {:ok,
              {:any_of,
               [
                 {:control, {:permanent, [{:subtype, :mountain}]}},
                 {:control, {:permanent, [{:subtype, :plains}]}}
               ]}}

    assert Conditions.read("you control no Snakes") ==
             {:ok, {:not, {:control, {:permanent, [{:subtype, :snake}]}}}}

    assert Conditions.read("you control ten or more lands") == {:ok, {:lands_at_least, 10}}

    assert Conditions.read("you control three or more creatures") ==
             {:ok, {:creatures_at_least, 3}}

    assert Conditions.read("you control three or more artifacts") ==
             {:ok, {:control_at_least, 3, {:permanent, [{:types, [:artifact]}]}}}

    assert Conditions.read("you control three or more attacking creatures") ==
             {:ok, {:control_at_least, 3, {:creature, [:attacking]}}}

    assert Conditions.read("an opponent controls an Island") ==
             {:ok, {:opponent_controls, {:permanent, [{:subtype, :island}]}}}
  end

  test "graveyards and counters" do
    assert Conditions.read("there are four or more card types among cards in your graveyard") ==
             {:ok, {:graveyard_card_types_at_least, 4}}

    assert Conditions.read("there are seven or more cards in your graveyard") ==
             {:ok, {:graveyard_at_least, 7, :any}}

    assert Conditions.read(
             "there are three or more instant and/or sorcery cards in your graveyard"
           ) == {:ok, {:graveyard_at_least, 3, [:instant, :sorcery]}}

    assert Conditions.read("there are three or more creature cards in your graveyard") ==
             {:ok, {:graveyard_at_least, 3, [:creature]}}

    assert Conditions.read("there are no arrowhead counters on ~") ==
             {:ok, {:not, {:counters_at_least, :arrowhead, 1}}}

    assert Conditions.read("~ has no +1/+1 counters on it") ==
             {:ok, {:not, {:counters_at_least, :p1p1, 1}}}

    assert Conditions.read("~ has two or more +1/+1 counters on it") ==
             {:ok, {:counters_at_least, :p1p1, 2}}

    assert Conditions.read("~ has two or more counters on it") ==
             {:ok, {:counters_at_least, :any, 2}}
  end

  test "mana spent, life and this turn" do
    assert Conditions.read("five or more mana was spent to cast that spell") ==
             {:ok, {:mana_spent_at_least, 5}}

    assert Conditions.read("{R}{R} was spent to cast it") == {:ok, {:mana_spent_of, :R, 2}}
    assert Conditions.read("{R}{G} was spent to cast it") == :error

    assert Conditions.read("an opponent has 10 or less life") ==
             {:ok, {:opponent_life_at_most, 10}}

    assert Conditions.read("an opponent lost 3 or more life this turn") ==
             {:ok, {:opponent_lost_life_at_least, 3}}

    assert Conditions.read("an artifact entered the battlefield under your control this turn") ==
             {:ok,
              {:happened, [{:enters, {:permanent, [types: [:artifact], controller: :you]}, %{}}],
               1}}

    assert Conditions.read("you haven't cast a spell this turn") ==
             {:ok, {:not, {:happened, [{:cast, {:spell, [controller: :you]}, %{}}], 1}}}

    assert Conditions.read("it's your turn") == {:ok, :your_turn}
    assert Conditions.read("X is 5 or more") == {:ok, {:x_at_least, 5}}
  end

  test "or" do
    assert Conditions.read("a creature died this turn or you attacked this turn") ==
             {:ok,
              {:any_of,
               [
                 {:happened, [{:dies, :creature, %{}}], 1},
                 {:happened, [{:attacks, {:creature, [controller: :you]}, %{batch: true}}], 1}
               ]}}
  end

  test "events that happened this turn, as many times, or not" do
    happened = fn events, n -> {:ok, {:happened, events, n}} end
    you = {:controller, :you}

    assert Conditions.read("you gained life this turn") ==
             happened.([{:gain_life, :you, %{}}], 1)

    assert Conditions.read("you've cast two or more spells this turn") ==
             happened.([{:cast, {:spell, [you]}, %{}}], 2)

    assert Conditions.read("a creature died under your control this turn") ==
             happened.([{:dies, {:creature, [you]}, %{}}], 1)

    assert Conditions.read("you gained or lost life this turn") ==
             happened.([{:gain_life, :you, %{}}, {:lose_life, :you, %{}}], 1)

    assert Conditions.read("you didn't attack this turn") ==
             {:ok, {:not, {:happened, [{:attacks, {:creature, [you]}, %{batch: true}}], 1}}}
  end

  test "a permanent with a keyword" do
    assert Conditions.read("you control a creature with flying") ==
             {:ok, {:control, {:creature, [{:with, :flying}]}}}
  end

  test "more than a number of events this turn" do
    assert Conditions.read("you've drawn more than one card this turn") ==
             {:ok, {:happened, [{:draw, :you, %{}}], 2}}
  end

  test "what it can't read" do
    assert Conditions.read("you control three or more creatures with different toughnesses") ==
             :error

    assert Conditions.read("you attacked this turn and drew a card") == :error
  end

  test "different powers and attackers this turn" do
    assert Conditions.read("you control three or more creatures with different powers") ==
             {:ok, {:different_powers_at_least, 3}}

    assert Conditions.read("you attacked with three or more creatures this turn") ==
             {:ok, {:attacked_with_at_least, 3}}
  end

  test "parse hands back the rest" do
    assert {:ok, :monarch, [:comma | _]} = Conditions.parse(Lexer.lex("you're the monarch, draw"))
  end
end
