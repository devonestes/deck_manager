defmodule Doppelgang.OracleTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Oracle

  defp parse!(text) do
    {:ok, card, tokens} = Oracle.parse(text)
    {card, tokens}
  end

  defp error(text) do
    {:error, _name, unreadable} = Oracle.parse(text)
    unreadable
  end

  test "a spell: its name is read as `~`, its targets and effects in order" do
    {card, _} =
      parse!("""
      Sign in Blood {B}{B}
      Sorcery
      Target player draws two cards and loses 2 life.
      """)

    assert card.mana_cost == [:B, :B] and card.types == [:sorcery]
    assert card.spell == %{targets: [:player], effects: [{:draw, 2, 0}, {:lose_life, 2, 0}]}
  end

  test "losing abilities and base power and toughness for a while; if it's a type" do
    {card, _} =
      parse!("""
      Test Binder {U}
      Instant
      Target creature loses all abilities until your next turn. If it's a creature, it also has base power and toughness 2/2 until end of turn.
      """)

    assert card.spell.effects == [
             {:become, %{loses_abilities: true, until: :your_next_turn}, 0},
             {:if, {:target_is, 0, :creature}, [{:become, %{base: {2, 2}}, 0}], []}
           ]

    assert error("""
           Test Binder {U}
           Instant
           Target creature loses all abilities until it leaves.
           """) =~ "loses all abilities"
  end

  test "a predefined token, tapped, created after another clause joined by and" do
    {card, _} =
      parse!("""
      Test Turtle {1}
      Creature — Turtle 1/1
      When this creature dies, exile it and create ten tapped Treasure tokens.
      """)

    assert [%{effects: [{:exile, :source_card}, {:create_tapped_tokens, 10, "Treasure"}]}] =
             card.triggers
  end

  test "another player's choice to have you act; damage to that player equal to a quantity" do
    {card, _} =
      parse!("""
      Test Hulk {1}
      Sorcery
      Target opponent may have you draw three cards. If the player doesn't, you mill three cards, then ~ deals damage to that player equal to the total mana value of those cards.
      """)

    assert card.spell == %{
             targets: [:opponent],
             effects: [
               {:may, 0, [{:draw, 3, :you}], [],
                [{:mill, 3, :you}, {:damage, {:amount, :milled_mana_value}, 0}]}
             ]
           }
  end

  test "casting the discarded card without paying its mana cost, if there are enough counters" do
    {card, _} =
      parse!("""
      Test Malcolm {1}
      Creature — Siren 1/1
      Whenever this creature deals combat damage to a player, put a chorus counter on it. Draw a card, then discard a card. If there are four or more chorus counters on this creature, you may cast the discarded card without paying its mana cost.
      """)

    assert [
             %{
               effects: [
                 _,
                 _,
                 _,
                 {:if, {:counters_at_least, :chorus, 4},
                  [{:may, :you, [{:cast_card, :discarded, :free}], [], []}], []}
               ]
             }
           ] =
             card.triggers
  end

  test "creature tokens you control; cast from the graveyard as an Adventure" do
    {card, _} =
      parse!("""
      Test Hildibrand {1}
      Creature — Human 1/1
      Creature tokens you control get +1/+1.
      When this creature dies, you may cast it from your graveyard as an Adventure until the end of your next turn.
      """)

    assert [%{affects: {:your_creatures, [:token]}, power: 1, toughness: 1}] = card.statics
    assert [%{effects: [{:graveyard_adventure, :source_card}]}] = card.triggers
  end

  test "cast from the graveyard, without spending mana" do
    {card, _} =
      parse!("""
      Test Hogaak {5}{B/G}{B/G}
      Creature — Avatar 8/8
      You can't spend mana to cast this spell.
      Convoke, delve
      You may cast this card from your graveyard.
      """)

    assert card.keywords == [:no_mana_to_cast, :convoke, :delve]
    assert card.from_graveyard_with == [:normal]
  end

  test "a fixed amount of damage divided among any number of targets" do
    {card, _} =
      parse!("""
      Test Fury {1}
      Creature — Elemental 1/1
      When this creature enters, it deals 4 damage divided as you choose among any number of target creatures and/or planeswalkers.
      """)

    assert [
             %{
               targets: [{:divided, {:permanent, [types: [:creature, :planeswalker]]}, 4}],
               effects: [{:damage, :divided, {:each_from, 0}}]
             }
           ] =
             card.triggers
  end

  test "keywords, triggered abilities, reminder text and ability words" do
    {card, _} =
      parse!("""
      Owlbear {3}{G}{G}
      Creature — Bird Bear 4/4
      Trample (This creature can deal excess combat damage to the player it's attacking.)
      Keen Senses — When this creature enters, draw a card.
      """)

    assert {card.power, card.toughness, card.subtypes} == {4, 4, [:bird, :bear]}
    assert card.keywords == [:trample]

    assert card.triggers == [
             %{when: {:enters, :self, %{}}, targets: [], effects: [{:draw, 1, :you}]}
           ]
  end

  test "activated abilities: costs, mana abilities and the source as `it`" do
    {card, _} =
      parse!("""
      Grim Bauble {B}
      Artifact
      {2}{B}, {T}, Sacrifice this artifact: Surveil 2.
      """)

    assert card.abilities == [
             %{
               kind: :activated,
               cost: [{:mana, [2, :B]}, :tap, :sacrifice],
               targets: [],
               effects: [{:surveil, 2, :you}],
               # The line it was read from, for a player choosing it.
               text: "{2}{B}, {T}, Sacrifice Grim Bauble: Surveil 2."
             }
           ]

    {elf, _} = parse!("Llanowar Elves {G}\nCreature — Elf Druid 1/1\n{T}: Add {G}.")
    assert elf.abilities == [%{kind: :mana, cost: [:tap], add: %{G: 1}, text: "{T}: Add {G}."}]
  end

  test "basic land types give their mana abilities (305.6)" do
    {card, _} = parse!("Tundra\nLand — Plains Island\n({T}: Add {W} or {U}.)")
    assert card.mana_cost == [] and card.subtypes == [:plains, :island]
    assert Enum.map(card.abilities, & &1.add) == [%{W: 1}, %{U: 1}]
  end

  test "entering tapped, and mana abilities that make a choice, colourless or two mana" do
    {chancery, _} =
      parse!("""
      Azorius Chancery
      Land
      This land enters tapped.
      When this land enters, return a land you control to its owner's hand.
      {T}: Add {W}{U}.
      """)

    assert chancery.enters_tapped

    assert chancery.abilities == [
             %{kind: :mana, cost: [:tap], add: %{W: 1, U: 1}, text: "{T}: Add {W}{U}."}
           ]

    land = {:permanent, [{:types, [:land]}, {:controller, :you}]}

    assert chancery.triggers == [
             %{when: {:enters, :self, %{}}, targets: [], effects: [{:return_chosen, land}]}
           ]

    {cove, _} = parse!("Tranquil Cove\nLand\n{T}: Add {W} or {U}.")
    assert Enum.map(cove.abilities, & &1.add) == [%{W: 1}, %{U: 1}]
    {stone, _} = parse!("Mind Stone {2}\nArtifact\n{T}: Add {C}.")
    assert stone.abilities == [%{kind: :mana, cost: [:tap], add: %{C: 1}, text: "{T}: Add {C}."}]
    {ornament, _} = parse!("Bonder's Ornament {3}\nArtifact\n{T}: Add one mana of any color.")
    assert length(ornament.abilities) == 5
  end

  test "searching for lands, cycling and landcycling (702.29)" do
    {landscape, _} =
      parse!("""
      Bountiful Landscape
      Land
      {T}, Sacrifice this land: Search your library for a basic Forest, Island, or Mountain card, put it onto the battlefield tapped, then shuffle.
      Cycling {G}{U}{R} ({G}{U}{R}, Discard this card: Draw a card.)
      """)

    assert [%{cost: [:tap, :sacrifice], effects: [search]}] = landscape.abilities

    assert search ==
             {:search_land, %{types: [:forest, :island, :mountain], basic: true},
              :battlefield_tapped}

    assert landscape.hand_abilities == [
             %{
               kind: :activated,
               cycling: true,
               cost: [{:mana, [:G, :U, :R]}, :discard],
               targets: [],
               effects: [{:draw, 1, :you}],
               text: "Cycling {G}{U}{R}"
             }
           ]

    {tusker, _} =
      parse!("""
      Krosan Tusker {5}{G}{G}
      Creature — Boar Beast 6/5
      Cycling {2}{G}
      When you cycle this card, you may search your library for a basic land card, reveal that card, put it into your hand, then shuffle.
      """)

    assert tusker.triggers == [
             %{
               when: {:cycle, :self, %{}},
               targets: [],
               # 701.19b: choosing not to search doesn't shuffle either.
               effects: [
                 {:may, :you, [{:search_land, %{types: :any, basic: true}, :hand}], [], []}
               ]
             }
           ]

    {cycler, _} = parse!("Oliphant {5}{R}\nCreature — Elephant 5/5\nMountaincycling {1}")

    assert [%{effects: [{:search_land, %{types: [:mountain], basic: false}, :hand}]}] =
             cycler.hand_abilities
  end

  test "target phrases become requirements with filters" do
    {card, _} =
      parse!("""
      Flesh Burrower {1}{G}
      Creature — Insect 2/2
      Deathtouch
      Whenever this creature attacks, another target creature you control gains deathtouch until end of turn.
      """)

    assert [%{targets: [{:creature, [:another, {:controller, :you}]}]}] = card.triggers

    {cut_down, _} =
      parse!("""
      Cut Down {B}
      Instant
      Destroy target nonblack creature with total power and toughness 5 or less.
      """)

    assert cut_down.spell.targets == [
             {:creature, [{:not_colour, :B}, {:max_total_power_toughness, 5}]}
           ]
  end

  test "targets of other kinds: permanents, spells and cards by type" do
    target = fn line ->
      {card, _} = parse!("X {1}\nInstant\n" <> line)
      hd(card.spell.targets)
    end

    assert target.("Destroy target artifact or enchantment.") ==
             {:permanent, [{:types, [:artifact, :enchantment]}]}

    assert target.("Tap target permanent.") == {:permanent, []}
    assert target.("Counter target creature spell.") == {:spell, [{:types, [:creature]}]}

    assert target.("Return target instant or sorcery card from your graveyard to your hand.") ==
             {:card_in_your_graveyard, [:instant, :sorcery]}

    assert target.("Target attacking creature without flying gets -1/-2 until end of turn.") ==
             {:creature, [:attacking, {:without, :flying}]}

    assert target.("Target creature you don't control gets -1/-1 until end of turn.") ==
             {:creature, [{:controller, :opponent}]}

    assert target.("Destroy target creature with power 2 or less.") ==
             {:creature, [{:max_power, 2}]}
  end

  test "tokens are described by the effect that creates them (111.4)" do
    {card, tokens} =
      parse!("""
      Imperial Oath {5}{W}
      Sorcery
      Create three 2/2 white Samurai creature tokens with vigilance. Scry 3.
      """)

    assert card.spell.effects == [{:create_tokens, 3, "Samurai"}, {:scry, 3, :you}]

    assert tokens == %{
             "Samurai" => %{
               types: [:creature],
               subtypes: [:samurai],
               colours: [:W],
               power: 2,
               toughness: 2,
               keywords: [:vigilance]
             }
           }
  end

  test "how many targets: the first min chosen, the rest may be left out (601.2c, 115.1d)" do
    spell = fn text ->
      {card, _} = parse!("Test {R}\nSorcery\n" <> text)
      card.spell
    end

    assert spell.("Tap two target creatures.") ==
             %{targets: [:creature, :creature], effects: [{:tap, 0}, {:tap, 1}]}

    assert spell.("Tap up to two target creatures.") ==
             %{
               targets: [{:up_to, :creature}, {:up_to, :creature}],
               effects: [{:tap, 0}, {:tap, 1}]
             }

    assert spell.("Tap one or two target creatures.") ==
             %{
               targets: [:creature, {:up_to, {:related, :different, 0, :creature}}],
               effects: [{:tap, 0}, {:tap, 1}]
             }

    assert spell.("Return up to one other target creature to its owner's hand.") ==
             %{targets: [{:up_to, {:creature, [:another]}}], effects: [{:return_to_hand, 0}]}
  end

  test "paying energy: \"if you do\" and \"that much\"" do
    {grubs, _} =
      parse!("""
      Thriving Grubs {1}{R}
      Creature — Gremlin 2/1
      Whenever this creature attacks, you may pay {E}{E}. If you do, put a +1/+1 counter on it.
      """)

    assert [
             %{
               effects: [
                 {:may, :you, [{:pay_energy, 2}], [{:put_counters, :p1p1, 1, :source}], []}
               ]
             }
           ] =
             grubs.triggers

    {discharge, _} =
      parse!("""
      Galvanic Discharge {R}
      Instant
      Choose target creature or planeswalker. You get {E}{E}{E}, then you may pay any amount of {E}. Galvanic Discharge deals that much damage to that permanent.
      """)

    assert discharge.spell == %{
             targets: [{:permanent, [types: [:creature, :planeswalker]]}],
             effects: [{:get_energy, 3, :you}, {:pay_any_energy, {:damage, :paid, 0}}]
           }
  end

  test "\"you may\" is a choice as it resolves; \"if you do\" goes with it" do
    {card, _} =
      parse!("""
      Seer {1}{U}
      Creature — Human Wizard 1/1
      When this creature enters, you may draw a card.
      Whenever this creature attacks, you may discard a card. If you do, draw a card.
      Whenever this creature deals combat damage to a player, that player discards a card.
      """)

    assert [
             %{when: {:enters, :self, %{}}, effects: [{:may, :you, [{:draw, 1, :you}], [], []}]},
             %{
               when: {:attacks, :self, %{}},
               effects: [{:may, :you, [{:discard, 1, :you}], [{:draw, 1, :you}], []}]
             },
             %{
               when: {:deals_damage, :self, %{damage: :combat, to: :player}},
               effects: [{:discard, 1, :each_opponent}]
             }
           ] = card.triggers
  end

  test "any creature type or kind of counter printed on a card, with its own plural" do
    {card, _} =
      parse!("""
      Penguin Chief {1}{W}
      Creature — Penguin Badger 2/2
      Other Mice you control get +1/+1.
      {T}: Put a quest counter on this creature.
      """)

    assert card.subtypes == [:penguin, :badger]
    assert [%{affects: {:your_creatures, [:another, {:subtypes, [:mouse]}]}}] = card.statics
    assert [%{effects: [{:put_counters, :quest, 1, :source}]}] = card.abilities
  end

  test "a lord of subtypes before \"creatures\": each one the creature must have" do
    {card, _} =
      parse!("""
      Warband Lord {1}{G}
      Creature — Elf Warrior 2/2
      Other Elf Warrior creatures you control get +1/+1.
      """)

    assert [
             %{
               affects:
                 {:your_creatures, [:another, {:subtypes, [:elf]}, {:subtypes, [:warrior]}]}
             }
           ] =
             card.statics
  end

  describe "what it can't read is an error naming the text" do
    test "an unknown sentence" do
      assert error("Fog {G}\nInstant\nPrevent all combat damage that would be dealt this turn.") ==
               "prevent all combat damage that would be dealt this turn"
    end

    test "an unknown keyword" do
      assert error("Spectral Sailor {U}\nCreature — Spirit 1/1\nFlash\nFlying, ward 2") =~
               "ward"
    end

    test "an unknown card type, subtype or mana symbol" do
      assert error("Liliana {1}{B}{B}\nLegendary Conspiracy") == "card type conspiracy"

      assert error("Rat Colony {1}{B}\nCreature — Rat Snorkwump 2/1") == "subtype snorkwump"
      # A subtype with rules the engine doesn't have yet (721: Cases).
      assert error("Wizard Case {U}\nEnchantment — Case") == "subtype case"
      assert error("Icehide Troll {2}{S}{G}\nSnow Creature — Troll 2/3") == "mana symbol S"
    end

    test "an optional effect it can't read" do
      assert error(
               "Seer {1}{U}\nCreature — Human Wizard 1/1\nWhen this creature enters, you may juggle."
             ) ==
               "juggle"
    end

    @tag :tmp_dir
    test "reading a cards file raises, listing every card it can't read", %{tmp_dir: dir} do
      path = Path.join(dir, "cards.txt")

      File.write!(path, """
      # A comment.
      Shock {R}
      Instant
      Shock deals 2 damage to any target.

      Fog {G}
      Instant
      Prevent all combat damage that would be dealt this turn.
      """)

      error = assert_raise ArgumentError, fn -> Oracle.read!(path) end
      assert error.message =~ "Fog: prevent all combat damage"
      refute error.message =~ "Shock"
    end
  end
end
