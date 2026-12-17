defmodule Doppelgang.Oracle.LexerTest do
  use ExUnit.Case, async: true

  import Doppelgang.Oracle.Lexer, only: [lex: 1]

  test "words, types, colours and punctuation" do
    assert lex("Target nonblack creature an opponent controls gets -2/-2 until end of turn.") ==
             [
               {:word, "target"},
               {:non, {:colour, :B}},
               {:type, :creature},
               {:word, "an"},
               {:noun, :opponent},
               {:word, "controls"},
               {:word, "gets"},
               {:mod, -2, -2},
               {:word, "until"},
               {:word, "end"},
               {:word, "of"},
               {:word, "turn"},
               :period
             ]
  end

  test "plurals are the singular with a flag" do
    assert lex("Elves, Wolves and creatures") == [
             {:plural, {:subtype, :elf}},
             :comma,
             {:plural, {:subtype, :wolf}},
             {:word, "and"},
             {:plural, {:type, :creature}}
           ]

    assert lex("cards abilities Plains Islands") == [
             {:plural, {:noun, :card}},
             {:plural, {:noun, :ability}},
             {:subtype, :plains},
             {:plural, {:subtype, :island}}
           ]
  end

  test "subtypes are capitalised; other words only at the start of a sentence" do
    assert lex("Treasure treasure") == [{:subtype, :treasure}, {:word, "treasure"}]
    assert lex("Flying. Creature") == [{:keyword, :flying}, :period, {:type, :creature}]
    assert lex("a Creature") == [{:word, "a"}, {:word, "creature"}]

    assert lex("goblins and goblins") ==
             [{:plural, {:subtype, :goblin}}, {:word, "and"}, {:word, "goblins"}]
  end

  test "non-" do
    assert lex("non-Dragon nontoken noncreature nonlegendary nonsense") == [
             {:non, {:subtype, :dragon}},
             {:non, {:noun, :token}},
             {:non, {:type, :creature}},
             {:non, {:supertype, :legendary}},
             {:word, "nonsense"}
           ]
  end

  test "numbers, X and power/toughness" do
    assert lex("two 3 X a 2/2 +X/+0 */*") == [
             {:number, 2},
             {:number, 3},
             {:number, :x},
             {:word, "a"},
             {:pt, 2, 2},
             {:mod, :x, 0},
             {:pt, :star, :star}
           ]

    assert lex("-X/-X") == [{:mod, {:minus, :x}, {:minus, :x}}]
  end

  test "mana symbols" do
    assert lex("{2}{R}, {T}, {Q}, {E}: Add {W/U}{B/P}{X}{C}.") == [
             {:mana, 2},
             {:mana, :R},
             :comma,
             :tap,
             :comma,
             :untap,
             :comma,
             :energy,
             :colon,
             {:word, "add"},
             {:mana, {:hybrid, :W, :U}},
             {:mana, {:phyrexian, :B}},
             {:mana, :x},
             {:mana, :C},
             :period
           ]
  end

  test "counters and two-word keywords" do
    assert lex("put two +1/+1 counters and a stun counter on ~") == [
             {:word, "put"},
             {:number, 2},
             {:plural, {:counter, :p1p1}},
             {:word, "and"},
             {:word, "a"},
             {:counter, :stun},
             {:word, "on"},
             :self
           ]

    assert lex("first strike and double strike") ==
             [{:keyword, :first_strike}, {:word, "and"}, {:keyword, :double_strike}]

    assert lex("counter target spell") ==
             [{:word, "counter"}, {:word, "target"}, {:noun, :spell}]
  end

  test "~ and possessives, quotes" do
    assert lex("~'s power — «Flying»") == [
             :self,
             {:word, "'s"},
             {:word, "power"},
             :dash,
             :open_ability,
             {:keyword, :flying},
             :close_ability
           ]

    assert lex("an opponent's \"hand\"") ==
             [{:word, "an"}, {:word, "opponent's"}, :quote, {:word, "hand"}, :quote]
  end
end
