defmodule Doppelgang.Oracle.TriggerTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Oracle.Trigger

  test "times: a step, and whose turn it is" do
    you = %{turn: :you}
    assert Trigger.read("the beginning of your upkeep") == {:ok, [{:beginning, :upkeep, you}]}
    assert Trigger.read("the beginning of each upkeep") == {:ok, [{:beginning, :upkeep, %{}}]}
    assert Trigger.read("the beginning of your end step") == {:ok, [{:beginning, :end, you}]}
    assert Trigger.read("the beginning of each end step") == {:ok, [{:beginning, :end, %{}}]}
    assert Trigger.read("the beginning of the end step") == {:ok, [{:beginning, :end, %{}}]}
    assert Trigger.read("the beginning of your draw step") == {:ok, [{:beginning, :draw, you}]}

    assert Trigger.read("the beginning of each player's draw step") ==
             {:ok, [{:beginning, :draw, %{}}]}

    assert Trigger.read("the beginning of each opponent's upkeep") ==
             {:ok, [{:beginning, :upkeep, %{turn: :opponents}}]}

    assert Trigger.read("the beginning of combat on your turn") ==
             {:ok, [{:beginning, :beginning_of_combat, you}]}

    assert Trigger.read("the beginning of each combat") ==
             {:ok, [{:beginning, :beginning_of_combat, %{}}]}

    assert Trigger.read("the beginning of your first main phase") ==
             {:ok, [{:beginning, :main1, you}]}

    assert Trigger.read("the beginning of your postcombat main phase") ==
             {:ok, [{:beginning, :main2, you}]}

    assert Trigger.read("the beginning of your second upkeep") == :error
  end

  test "this permanent" do
    assert Trigger.read("~ enters") == {:ok, [{:enters, :self, %{}}]}
    assert Trigger.read("~ enters the battlefield") == {:ok, [{:enters, :self, %{}}]}
    assert Trigger.read("~ enters untapped") == {:ok, [{:enters, :self, %{untapped: true}}]}
    assert Trigger.read("~ dies") == {:ok, [{:dies, :self, %{}}]}
    assert Trigger.read("~ attacks") == {:ok, [{:attacks, :self, %{}}]}
    assert Trigger.read("~ blocks") == {:ok, [{:blocks, :self, %{}}]}
    assert Trigger.read("~ becomes blocked") == {:ok, [{:becomes_blocked, :self, %{}}]}
    assert Trigger.read("~ becomes tapped") == {:ok, [{:becomes_tapped, :self, %{}}]}
    assert Trigger.read("~ leaves the battlefield") == {:ok, [{:leaves, :self, %{}}]}

    assert Trigger.read("~ is put into a graveyard from the battlefield") ==
             {:ok, [{:put_into_graveyard, :self, %{}}]}

    assert Trigger.read("~ is dealt damage") == {:ok, [{:dealt_damage, :self, %{}}]}

    assert Trigger.read("~ deals damage to an opponent") ==
             {:ok, [{:deals_damage, :self, %{to: :opponent}}]}

    assert Trigger.read("~ deals combat damage to a player") ==
             {:ok, [{:deals_damage, :self, %{damage: :combat, to: :player}}]}

    assert Trigger.read("another player casts a spell from anywhere other than their hand") ==
             {:ok, [{:cast, {:spell, [{:controller, :opponent}]}, %{not_from: :hand}}]}

    assert Trigger.read("~ attacks for the first time each turn") ==
             {:ok, [{:attacks, :self, %{nth: 1}}]}

    assert Trigger.read("~ deals combat damage to a player or planeswalker") ==
             {:ok, [{:deals_damage, :self, %{damage: :combat, to: :player_or_planeswalker}}]}

    assert Trigger.read("~ deals combat damage") ==
             {:ok, [{:deals_damage, :self, %{damage: :combat}}]}

    assert Trigger.read("~ exploits a creature") == {:ok, [{:exploits, :self, %{}}]}

    assert Trigger.read("a source you control deals noncombat damage to an opponent") ==
             {:ok,
              [
                {:deals_damage, {:source, [{:controller, :you}]},
                 %{damage: :noncombat, to: :opponent}}
              ]}

    assert Trigger.read("a source you control dies") == :error

    assert Trigger.read("~ becomes the target of a spell") ==
             {:ok, [{:becomes_target, :self, %{by: :spell}}]}

    assert Trigger.read("~ becomes the target of an ability") == :error

    assert Trigger.read("one or more +1/+1 counters are put on ~") ==
             {:ok, [{:counters_put, :self, %{counter: :p1p1}}]}

    assert Trigger.read("~ enters tapped") == :error

    # "While saddled" is a condition as it happens (`while:`), read with the ability.
    assert Doppelgang.Oracle.Conditions.read("saddled") == {:ok, {:source_is, :saddled}}

    assert Trigger.read("~ attacks with another creature with greater power") ==
             {:ok,
              [
                {:attacks, :self,
                 %{with: {:creature, [:another, {:power_than_source, :greater}]}}}
              ]}

    assert Trigger.read("~ trains") == {:ok, [{:trains, :self, %{}}]}
    assert Trigger.read("~ attacks while crewed") == :error

    assert Trigger.read("~ deals combat damage to a creature") ==
             {:ok, [{:deals_damage, :self, %{to: :creature, damage: :combat}}]}

    assert Trigger.read("~ deals combat damage to a snorkwump") == :error
  end

  test "several events" do
    assert Trigger.read("~ enters or dies") ==
             {:ok, [{:enters, :self, %{}}, {:dies, :self, %{}}]}

    assert Trigger.read("~ enters or leaves the battlefield") ==
             {:ok, [{:enters, :self, %{}}, {:leaves, :self, %{}}]}

    assert Trigger.read("you cast ~ and when ~ dies") ==
             {:ok, [{:cast, :self, %{}}, {:dies, :self, %{}}]}

    assert Trigger.read("~ enters and whenever it deals combat damage to a player") ==
             {:ok,
              [{:enters, :self, %{}}, {:deals_damage, :self, %{damage: :combat, to: :player}}]}

    assert Trigger.read("a creature enters and whenever it attacks") == :error

    assert Trigger.read("you attack with one or more non-Gnome creatures") ==
             {:ok,
              [
                {:attacks, {:creature, [{:not_subtype, :gnome}, {:controller, :you}]},
                 %{batch: true}}
              ]}

    assert Trigger.read("you attack with a creature") == :error

    assert Trigger.read("enchanted creature becomes tapped or is dealt damage") ==
             {:ok, [{:becomes_tapped, :attached, %{}}, {:dealt_damage, :attached, %{}}]}

    assert Trigger.read("~ enters or explodes") == :error

    assert Trigger.read("an opponent draws their second card each turn") ==
             {:ok, [{:draw, :opponent, %{nth: 2}}]}
  end

  test "this or another: its own event, and the other's" do
    assert Trigger.read("~ or another creature dies") ==
             {:ok, [{:dies, :self, %{}}, {:dies, {:creature, [:another]}, %{}}]}

    assert Trigger.read("~ or another nontoken creature you control dies") ==
             {:ok,
              [
                {:dies, :self, %{}},
                {:dies, {:creature, [:another, :nontoken, {:controller, :you}]}, %{}}
              ]}

    assert Trigger.read("~ or another Dragon you control enters") ==
             {:ok,
              [
                {:enters, :self, %{}},
                {:enters, {:permanent, [{:subtype, :dragon}, :another, {:controller, :you}]}, %{}}
              ]}
  end

  test "the creature an Aura or Equipment is attached to" do
    assert Trigger.read("enchanted creature dies") == {:ok, [{:dies, :attached, %{}}]}
    assert Trigger.read("equipped creature dies") == {:ok, [{:dies, :attached, %{}}]}
    assert Trigger.read("equipped creature attacks") == {:ok, [{:attacks, :attached, %{}}]}

    assert Trigger.read("enchanted creature deals damage") ==
             {:ok, [{:deals_damage, :attached, %{}}]}

    assert Trigger.read("equipped creature deals combat damage to a player") ==
             {:ok, [{:deals_damage, :attached, %{damage: :combat, to: :player}}]}

    assert Trigger.read("~ or equipped creature deals combat damage to a player") ==
             {:ok,
              [
                {:deals_damage, :self, %{damage: :combat, to: :player}},
                {:deals_damage, :attached, %{damage: :combat, to: :player}}
              ]}
  end

  test "objects: each one the event happens to" do
    assert Trigger.read("another creature you control enters") ==
             {:ok, [{:enters, {:creature, [:another, {:controller, :you}]}, %{}}]}

    assert Trigger.read("another creature you control with power 2 or less enters") ==
             {:ok,
              [{:enters, {:creature, [:another, {:controller, :you}, {:max_power, 2}]}, %{}}]}

    assert Trigger.read("a land you control enters") ==
             {:ok, [{:enters, {:permanent, [{:types, [:land]}, {:controller, :you}]}, %{}}]}

    assert Trigger.read("a creature enters") == {:ok, [{:enters, :creature, %{}}]}

    assert Trigger.read("another non-Human creature you control enters") ==
             {:ok,
              [
                {:enters, {:creature, [:another, {:not_subtype, :human}, {:controller, :you}]},
                 %{}}
              ]}

    assert Trigger.read("a creature dies") == {:ok, [{:dies, :creature, %{}}]}

    assert Trigger.read("a creature an opponent controls dies") ==
             {:ok, [{:dies, {:creature, [{:controller, :opponent}]}, %{}}]}

    assert Trigger.read("a creature you control attacks") ==
             {:ok, [{:attacks, {:creature, [{:controller, :you}]}, %{}}]}

    assert Trigger.read("a Dwarf you control becomes tapped") ==
             {:ok,
              [{:becomes_tapped, {:permanent, [{:subtype, :dwarf}, {:controller, :you}]}, %{}}]}

    assert Trigger.read("an artifact you control is put into a graveyard from the battlefield") ==
             {:ok,
              [
                {:put_into_graveyard, {:permanent, [{:types, [:artifact]}, {:controller, :you}]},
                 %{}}
              ]}

    assert Trigger.read("an artifact creature you control deals combat damage to a player") ==
             {:ok,
              [
                {:deals_damage, {:creature, [{:types, [:artifact]}, {:controller, :you}]},
                 %{damage: :combat, to: :player}}
              ]}

    assert Trigger.read("a creature card enters") == :error
  end

  test "one or more: once for all of them at once (603.2c)" do
    assert Trigger.read("one or more creatures die") ==
             {:ok, [{:dies, :creature, %{batch: true}}]}

    assert Trigger.read(
             "one or more Ninja or Rogue creatures you control deal combat damage to a player"
           ) ==
             {:ok,
              [
                {:deals_damage, {:creature, [{:subtypes, [:ninja, :rogue]}, {:controller, :you}]},
                 %{damage: :combat, to: :player, batch: true}}
              ]}

    assert Trigger.read("you attack") ==
             {:ok, [{:attacks, {:creature, [{:controller, :you}]}, %{batch: true}}]}
  end

  test "players" do
    you = {:controller, :you}

    assert Trigger.read("you cast a spell") == {:ok, [{:cast, {:spell, [you]}, %{}}]}

    assert Trigger.read("you cast a noncreature spell") ==
             {:ok, [{:cast, {:spell, [{:not_type, :creature}, you]}, %{}}]}

    assert Trigger.read("you cast an instant or sorcery spell") ==
             {:ok, [{:cast, {:spell, [{:types, [:instant, :sorcery]}, you]}, %{}}]}

    assert Trigger.read("you cast a spell during an opponent's turn") ==
             {:ok, [{:cast, {:spell, [you]}, %{turn: :opponents}}]}

    assert Trigger.read("you cast a spell that targets ~") ==
             {:ok, [{:cast, {:spell, [you]}, %{targets: :self}}]}

    assert Trigger.read("a player casts an artifact spell") ==
             {:ok, [{:cast, {:spell, [{:types, [:artifact]}]}, %{}}]}

    assert Trigger.read("an opponent casts a creature spell") ==
             {:ok, [{:cast, {:spell, [{:types, [:creature]}, {:controller, :opponent}]}, %{}}]}

    assert Trigger.read("you cast ~") == {:ok, [{:cast, :self, %{}}]}
    assert Trigger.read("you draw a card") == {:ok, [{:draw, :you, %{}}]}
    assert Trigger.read("you discard a card") == {:ok, [{:discard, :you, %{}}]}
    assert Trigger.read("you cycle or discard another card") == {:ok, [{:discard, :you, %{}}]}

    assert Trigger.read("you discard one or more cards") ==
             {:ok, [{:discard, :you, %{batch: true}}]}

    assert Trigger.read("you cycle ~") == {:ok, [{:cycle, :self, %{}}]}

    assert Trigger.read("you sacrifice a permanent") ==
             {:ok, [{:sacrifice, {:permanent, [you]}, %{}}]}

    assert Trigger.read("you sacrifice another Eldrazi") ==
             {:ok, [{:sacrifice, {:permanent, [{:subtype, :eldrazi}, :another, you]}, %{}}]}

    assert Trigger.read("you sacrifice a creature") ==
             {:ok, [{:sacrifice, {:creature, [you]}, %{}}]}

    assert Trigger.read("an opponent draws a card") == {:ok, [{:draw, :opponent, %{}}]}

    assert Trigger.read("an opponent is dealt noncombat damage") ==
             {:ok, [{:dealt_damage, :opponent, %{damage: :noncombat}}]}

    assert Trigger.read("you cast a spell of the chosen type") ==
             {:ok, [{:cast, {:spell, [:chosen_type, {:controller, :you}]}, %{}}]}

    assert Trigger.read("an opponent draws their sixth card each turn") == :error
  end

  test "spells cast: any kind of spell, where from, and the nth each turn" do
    you = {:controller, :you}
    cast = fn filters, opts -> {:ok, [{:cast, {:spell, filters ++ [you]}, opts}]} end

    assert Trigger.read("you cast a blue spell") == cast.([colours: [:U]], %{})
    assert Trigger.read("you cast an instant") == cast.([types: [:instant]], %{})
    assert Trigger.read("you cast a kicked spell") == cast.([:kicked], %{})
    assert Trigger.read("you cast a colorless spell") == cast.([:colourless], %{})
    assert Trigger.read("you cast a historic spell") == cast.([:historic], %{})
    assert Trigger.read("you cast an Elf spell") == cast.([subtypes: [:elf]], %{})

    assert Trigger.read("you cast a red permanent spell") ==
             cast.([:permanent, {:colours, [:R]}], %{})

    assert Trigger.read("you cast a spell with mana value 4 or greater") ==
             cast.([min_mana_value: 4], %{})

    assert Trigger.read("you cast a creature spell with power 4 or greater") ==
             cast.([types: [:creature], min_power: 4], %{})

    assert Trigger.read("you cast a spell from exile") == cast.([cast_from: :exile], %{})

    assert Trigger.read("you cast a spell from your graveyard") ==
             cast.([cast_from: :graveyard], %{})

    assert Trigger.read("you cast your second spell each turn") == cast.([], %{nth: 2})

    assert Trigger.read("you cast your first instant or sorcery spell each turn") ==
             cast.([types: [:instant, :sorcery]], %{nth: 1})

    assert Trigger.read("a player casts their second spell each turn") ==
             {:ok, [{:cast, {:spell, []}, %{nth: 2}}]}

    assert Trigger.read("you cast an instant or sorcery spell during your turn") ==
             cast.([types: [:instant, :sorcery]], %{turn: :you})
  end

  test "a player's own actions: life, scry, surveil, and how often this turn" do
    assert Trigger.read("you gain life") == {:ok, [{:gain_life, :you, %{}}]}
    assert Trigger.read("an opponent loses life") == {:ok, [{:lose_life, :opponent, %{}}]}
    assert Trigger.read("you scry") == {:ok, [{:scry, :you, %{}}]}

    assert Trigger.read("you scry or surveil") ==
             {:ok, [{:scry, :you, %{}}, {:surveil, :you, %{}}]}

    assert Trigger.read("you gain life for the first time each turn") ==
             {:ok, [{:gain_life, :you, %{nth: 1}}]}

    assert Trigger.read("you gain life for the first time during each of your turns") ==
             {:ok, [{:gain_life, :you, %{nth: 1, turn: :you}}]}

    assert Trigger.read("you gain or lose life during your turn") ==
             {:ok, [{:gain_life, :you, %{turn: :you}}, {:lose_life, :you, %{turn: :you}}]}

    assert Trigger.read("you gain control of a creature") == :error
  end

  test "attacking alone, and with at least so many" do
    yours = {:creature, [{:controller, :you}]}

    assert Trigger.read("a creature you control attacks alone") ==
             {:ok, [{:attacks, yours, %{alone: true}}]}

    assert Trigger.read("you attack with three or more creatures") ==
             {:ok, [{:attacks, yours, %{batch: true, at_least: 3}}]}
  end

  test "delayed events this turn" do
    assert Trigger.delayed("a creature dies this turn") == {:ok, {:dies, :creature, %{}}}

    assert Trigger.delayed("a nontoken creature you control dies this turn") ==
             {:ok, {:dies, {:creature, [:nontoken, {:controller, :you}]}, %{}}}

    assert Trigger.delayed("a creature or enchantment you control enters this turn") ==
             {:ok,
              {:enters, {:permanent, [{:types, [:creature, :enchantment]}, {:controller, :you}]},
               %{}}}

    assert Trigger.delayed("a creature dies") == :error
    assert Trigger.delayed("~ enters or dies this turn") == :error
  end
end
