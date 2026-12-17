defmodule Doppelgang.Oracle.ObjectTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Oracle.{Lexer, Object}

  defp requirement(text) do
    with {:ok, object} <- Object.read(text), do: Object.requirement(object)
  end

  test "a targeted object" do
    assert {:ok, %Object{determiner: :target, other: false}} = Object.read("target creature")
    assert requirement("target creature") == {:ok, :creature}
    assert requirement("any target") == {:ok, :any}
    assert requirement("target player") == {:ok, :player}

    assert requirement("target player or planeswalker") ==
             {:ok, {:any_of, [:player, {:permanent, [types: [:planeswalker]]}]}}

    assert requirement("a token") == {:ok, {:permanent, [:token]}}
    assert requirement("target creature token") == {:ok, {:creature, [:token]}}

    assert requirement("target instant or sorcery spell with a single target") ==
             {:ok, {:spell, [{:types, [:instant, :sorcery]}, :single_target]}}

    assert requirement("target nonblack creature an opponent controls") ==
             {:ok, {:creature, [{:not_colour, :B}, {:controller, :opponent}]}}

    assert requirement("another target creature you control") ==
             {:ok, {:creature, [:another, {:controller, :you}]}}

    assert requirement("target nonartifact, nonblack creature") ==
             {:ok, {:creature, [{:not_type, :artifact}, {:not_colour, :B}]}}

    assert requirement("target attacking or blocking creature with power 3 or less") ==
             {:ok, {:creature, [:attacking_or_blocking, {:max_power, 3}]}}

    assert requirement("target red or green creature") ==
             {:ok, {:creature, [{:colours, [:R, :G]}]}}
  end

  test "nouns joined by or, commas and and/or" do
    assert requirement("target artifact, enchantment, or land") ==
             {:ok, {:permanent, [{:types, [:artifact, :enchantment, :land]}]}}

    assert requirement("target artifact creature") ==
             {:ok, {:creature, [{:types, [:artifact]}]}}

    assert requirement("target instant or sorcery spell") ==
             {:ok, {:spell, [{:types, [:instant, :sorcery]}]}}

    assert requirement("target creature spell or planeswalker spell") ==
             {:ok, {:spell, [{:types, [:creature, :planeswalker]}]}}

    assert requirement("target noncreature spell") == {:ok, {:spell, [{:not_type, :creature}]}}
    assert requirement("target spell or ability") == {:ok, :spell_or_ability}

    assert requirement("target activated or triggered ability you control") ==
             {:ok, {:ability, [{:controller, :you}]}}

    assert requirement("target Forest") == {:ok, {:permanent, [{:subtype, :forest}]}}

    assert requirement("target non-Dragon creature") ==
             {:ok, {:creature, [{:not_subtype, :dragon}]}}
  end

  test "cards in graveyards" do
    assert requirement("target creature card from your graveyard") ==
             {:ok, :creature_card_in_your_graveyard}

    assert requirement("target artifact or creature card from your graveyard") ==
             {:ok, {:card_in_your_graveyard, [:artifact, :creature]}}

    assert requirement("target creature card with mana value 3 or less from your graveyard") ==
             {:ok, {:card_in_your_graveyard, [:creature], [{:max_mana_value, 3}]}}

    assert requirement("target card from a graveyard") == {:ok, {:card_in_a_graveyard, :any}}

    assert requirement("target card from your graveyard") ==
             {:ok, {:card_in_your_graveyard, :any}}

    assert requirement("target permanent card from your graveyard") ==
             {:ok, {:card_in_your_graveyard, [:permanent]}}
  end

  test "subtypes before a card type" do
    assert requirement("target Elf creature") == {:ok, {:creature, [{:subtypes, [:elf]}]}}

    assert requirement("target Angel or Human creature card from your graveyard") ==
             {:ok, {:card_in_your_graveyard, [:creature], [{:subtypes, [:angel, :human]}]}}

    # A creature card or a Spacecraft card: not one card type with subtypes, but either kind.
    assert requirement("target creature or Spacecraft card from your graveyard") ==
             {:ok, {:card_in_your_graveyard, [:creature, {:subtype, :spacecraft}]}}
  end

  test "objects that aren't targeted" do
    assert {:ok, %Object{determiner: :each, other: true, plural: false} = each} =
             Object.read("each other artifact creature you control")

    assert Object.requirement(each) ==
             {:ok, {:creature, [{:types, [:artifact]}, :another, {:controller, :you}]}}

    assert {:ok, %Object{determiner: nil, plural: true} = creatures} =
             Object.read("creatures your opponents control")

    assert Object.requirement(creatures) == {:ok, {:creature, [{:controller, :opponent}]}}

    assert {:ok, %Object{other: true} = other} = Object.read("each creature other than ~")
    assert Object.requirement(other) == {:ok, {:creature, [:another]}}

    assert {:ok, %Object{determiner: :a, other: true}} = Object.read("another creature")
    assert {:ok, %Object{determiner: :one_or_more}} = Object.read("one or more creatures")

    assert {:ok, %Object{nouns: [[{:subtype, :wolf}], [{:subtype, :werewolf}]], plural: true}} =
             Object.read("Wolves and Werewolves you control")
  end

  test "plural kinds counted or affected" do
    assert {:ok, %Object{determiner: nil, plural: true, other: true} = object} =
             Object.read("other tapped artifact creatures you control")

    assert object.adjectives == [:tapped]
    assert object.nouns == [[{:type, :artifact}, {:type, :creature}]]

    assert {:ok, goblins} = Object.read("Goblins you control")

    assert Object.requirement(goblins) ==
             {:ok, {:permanent, [{:subtype, :goblin}, {:controller, :you}]}}
  end

  test "several targets: how many, as a cardinality {min, max} (601.2c, 115.1d)" do
    assert {:ok, %Object{determiner: :target, count: {1, 1}}} = Object.read("target creature")
    assert {:ok, %Object{determiner: :any_target, count: {1, 1}}} = Object.read("any target")

    assert {:ok, %Object{determiner: :target, count: {0, 1}} = up_to} =
             Object.read("up to one target creature or Vehicle")

    assert Object.requirement(up_to) ==
             {:ok, {:permanent, [{:or, [{:types, [:creature]}, {:subtype, :vehicle}]}]}}

    assert {:ok, %Object{determiner: :target, count: {0, 1}, other: true}} =
             Object.read("up to one other target creature")

    assert {:ok, %Object{determiner: :target, count: {1, 1}, other: true}} =
             Object.read("one other target creature")

    assert {:ok, %Object{determiner: :target, count: {1, 1}, other: true}} =
             Object.read("another target creature")

    assert {:ok,
            %Object{determiner: :target, count: {0, 2}, each: true, other: true, plural: true}} =
             Object.read("each of up to two other target creatures")

    assert {:ok, %Object{determiner: :target, count: {2, 2}, plural: true}} =
             Object.read("two target artifacts, creatures, and/or lands you control")

    assert {:ok, %Object{determiner: :target, count: {1, 2}, plural: true}} =
             Object.read("one or two target creatures")

    assert {:ok, %Object{determiner: :target, count: {0, :any}, plural: true}} =
             Object.read("any number of target creatures")

    # Not targeted: "one or more" (603.2c) has no cardinality; a count is the same one.
    assert {:ok, %Object{determiner: :one_or_more, count: nil}} =
             Object.read("one or more creatures")

    assert {:ok, %Object{determiner: :count, count: {2, 2}}} = Object.read("two creatures")
    assert {:ok, %Object{determiner: :count, count: {0, 2}}} = Object.read("up to two creatures")
  end

  test "parse leaves what follows the object" do
    assert {:ok, %Object{qualifiers: [{:controller, :you}]}, rest} =
             Object.parse(Lexer.lex("target creature you control gets +2/+2"))

    assert rest == [{:word, "gets"}, {:mod, 2, 2}]

    assert {:ok, %Object{nouns: [[{:type, :creature}]]}, [{:word, "and"} | _]} =
             Object.parse(Lexer.lex("target creature and target land"))
  end

  test "what isn't an object, or that the engine can't check" do
    assert Object.read("target") == :error
    assert Object.read("up to one") == :error
    assert Object.read("target creature with a funny hat") == :error
    assert requirement("target creature or player") == :error
    assert requirement("target creature card") == :error
  end

  test "a supertype" do
    assert requirement("target basic land") ==
             {:ok, {:permanent, [types: [:land], supertype: :basic]}}
  end

  test "with counters on it" do
    assert requirement("target creature with a +1/+1 counter on it") ==
             {:ok, {:creature, [{:counter, :p1p1}]}}

    assert {:ok, %Object{qualifiers: [{:controller, :you}, {:counter, :p1p1}], plural: true}} =
             Object.read("creatures you control with +1/+1 counters on them")
  end

  test "with power greater than its base power (208.4)" do
    assert requirement("target creature with power greater than its base power") ==
             {:ok, {:creature, [:power_above_base]}}

    assert {:ok,
            %Object{
              determiner: :one_or_more,
              qualifiers: [{:controller, :you}, :power_above_base]
            }} =
             Object.read(
               "one or more creatures you control each with power greater than its base power"
             )

    assert requirement("target creature each with flying") == :error
  end

  test "a count with nothing targeted: the same {min, max} as a targeted one" do
    assert {:ok, %Object{determiner: :count, count: {0, 2}, nouns: [[{:noun, :card}]]}} =
             Object.read("up to two cards")

    assert {:ok, %Object{determiner: :count, count: {2, 2}}} = Object.read("two creatures")
    assert {:ok, %Object{determiner: :count, count: {0, 5}}} = Object.read("up to five lands")

    assert {:ok, %Object{determiner: :count, count: {0, :any}}} =
             Object.read("any number of cards")

    assert {:ok, %Object{determiner: :count, count: {0, 1}, nouns: [[{:type, :enchantment}, _]]}} =
             Object.read("up to one enchantment card")

    assert {:ok, %Object{determiner: :one_or_more}} = Object.read("one or more creatures")

    assert {:ok, %Object{determiner: :target, count: {0, 2}}} =
             Object.read("up to two target creatures")
  end
end
