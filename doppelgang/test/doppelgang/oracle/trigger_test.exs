defmodule Doppelgang.Oracle.TriggerTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Oracle.Trigger

  test "times" do
    assert Trigger.read("the beginning of your upkeep") == {:ok, [:your_upkeep]}
    assert Trigger.read("the beginning of each upkeep") == {:ok, [:upkeep]}
    assert Trigger.read("the beginning of your end step") == {:ok, [:your_end_step]}
    assert Trigger.read("the beginning of each end step") == {:ok, [:end_step]}
    assert Trigger.read("the beginning of the end step") == {:ok, [:end_step]}

    assert Trigger.read("the beginning of combat on your turn") ==
             {:ok, [:your_beginning_of_combat]}

    assert Trigger.read("the beginning of each opponent's upkeep") == :error
    assert Trigger.read("the beginning of your draw step") == :error
  end

  test "this permanent" do
    assert Trigger.read("~ enters") == {:ok, [:enters]}
    assert Trigger.read("~ enters the battlefield") == {:ok, [:enters]}
    assert Trigger.read("~ enters untapped") == {:ok, [:enters_untapped]}
    assert Trigger.read("~ dies") == {:ok, [:dies]}
    assert Trigger.read("~ attacks") == {:ok, [:attacks]}
    assert Trigger.read("~ blocks") == {:ok, [:blocks]}
    assert Trigger.read("~ becomes blocked") == {:ok, [:becomes_blocked]}
    assert Trigger.read("~ leaves the battlefield") == {:ok, [:leaves]}

    assert Trigger.read("~ is put into a graveyard from the battlefield") ==
             {:ok, [:put_into_graveyard]}

    assert Trigger.read("~ is dealt damage") == {:ok, [:dealt_damage]}
    assert Trigger.read("~ deals damage to an opponent") == {:ok, [:damage_to_opponent]}

    assert Trigger.read("~ deals combat damage to a player") ==
             {:ok, [:combat_damage_to_player]}

    assert Trigger.read("~ exploits a creature") == {:ok, [:exploits]}

    assert Trigger.read("one or more +1/+1 counters are put on ~") ==
             {:ok, [:p1p1_counters_put]}

    assert Trigger.read("~ enters tapped") == :error
    assert Trigger.read("~ attacks while saddled") == :error
    assert Trigger.read("~ deals combat damage to a creature") == :error
  end

  test "several events" do
    assert Trigger.read("~ enters or dies") == {:ok, [:enters, :dies]}
    assert Trigger.read("~ enters or attacks") == {:ok, [:enters, :attacks]}
    assert Trigger.read("~ enters or leaves the battlefield") == {:ok, [:enters, :leaves]}
    assert Trigger.read("you cast ~ and when ~ dies") == {:ok, [:cast_self, :dies]}

    assert Trigger.read("enchanted creature becomes tapped or is dealt damage") ==
             {:ok, [:enchanted_becomes_tapped, :enchanted_dealt_damage]}

    assert Trigger.read("~ enters or explodes") == :error
  end

  test "this or another" do
    assert Trigger.read("~ or another creature dies") == {:ok, [:creature_dies]}

    assert Trigger.read("~ or another creature you control dies") ==
             {:ok, [:dies, :another_creature_you_control_dies]}

    assert Trigger.read("~ or another creature or planeswalker you control dies") ==
             {:ok, [:dies, :another_creature_you_control_dies]}

    assert Trigger.read("~ or another Dragon you control enters") ==
             {:ok, [:enters, {:another_creature_enters, {:subtype, :dragon}}]}

    assert Trigger.read("~ or another creature you control enters") ==
             {:ok, [:enters, :another_creature_enters]}

    assert Trigger.read("~ or another nontoken creature you control dies") == :error
  end

  test "the creature an Aura or Equipment is attached to" do
    assert Trigger.read("enchanted creature dies") == {:ok, [:enchanted_dies]}
    assert Trigger.read("equipped creature dies") == {:ok, [:enchanted_dies]}
    assert Trigger.read("equipped creature attacks") == {:ok, [:equipped_attacks]}
    assert Trigger.read("enchanted creature deals damage") == {:ok, [:enchanted_deals_damage]}
    assert Trigger.read("equipped creature deals combat damage to a player") == :error
  end

  test "objects entering, dying and attacking" do
    assert Trigger.read("another creature you control enters") ==
             {:ok, [:another_creature_enters]}

    assert Trigger.read("another creature you control with power 2 or less enters") ==
             {:ok, [{:another_creature_enters, {:max_power, 2}}]}

    assert Trigger.read("another artifact you control enters") ==
             {:ok, [{:another_enters, [:artifact]}]}

    assert Trigger.read("a land you control enters") == {:ok, [{:yours_enters, [:land]}]}

    assert Trigger.read("a creature you control enters") ==
             {:ok, [{:yours_enters, [:creature]}]}

    assert Trigger.read("a creature dies") == {:ok, [:creature_dies]}
    assert Trigger.read("another creature dies") == {:ok, [:another_creature_dies]}

    assert Trigger.read("another creature you control dies") ==
             {:ok, [:another_creature_you_control_dies]}

    assert Trigger.read("a creature you control dies") ==
             {:ok, [:dies, :another_creature_you_control_dies]}

    assert Trigger.read("a creature an opponent controls dies") ==
             {:ok, [:opponent_creature_dies]}

    assert Trigger.read("a creature you control with power 2 or less attacks") ==
             {:ok, [{:your_creature_attacks, {:max_power, 2}}]}

    assert Trigger.read("a creature enters") == :error
    assert Trigger.read("one or more creatures die") == :error
    assert Trigger.read("a creature you control attacks") == :error
    assert Trigger.read("another non-Human creature you control enters") == :error
  end

  test "creatures you control dealing combat damage" do
    assert Trigger.read("an artifact creature you control deals combat damage to a player") ==
             {:ok, [{:yours_deal_combat_damage_to_player, {:creature, [{:types, [:artifact]}]}}]}

    assert Trigger.read(
             "one or more Ninja or Rogue creatures you control deal combat damage to a player"
           ) ==
             {:ok,
              [
                {:one_or_more_yours_deal_combat_damage_to_player,
                 {:creature, [{:subtypes, [:ninja, :rogue]}]}}
              ]}

    assert Trigger.read("a creature deals combat damage to a player") == :error
  end

  test "players" do
    assert Trigger.read("you cast a spell") == {:ok, [:you_cast_spell]}
    assert Trigger.read("you cast a noncreature spell") == {:ok, [:you_cast_noncreature]}

    assert Trigger.read("you cast an instant or sorcery spell") ==
             {:ok, [:you_cast_instant_or_sorcery]}

    assert Trigger.read("you cast a spell during an opponent's turn") ==
             {:ok, [:you_cast_spell_opponents_turn]}

    assert Trigger.read("you cast a spell that targets ~") == {:ok, [:targeted_by_your_spell]}
    assert Trigger.read("you cast ~") == {:ok, [:cast_self]}
    assert Trigger.read("you draw a card") == {:ok, [:you_draw]}
    assert Trigger.read("you discard a card") == {:ok, [:you_discard]}
    assert Trigger.read("you cycle or discard another card") == {:ok, [:you_discard]}
    assert Trigger.read("you discard one or more cards") == {:ok, [:you_discard_one_or_more]}
    assert Trigger.read("you cycle ~") == {:ok, [:cycle]}
    assert Trigger.read("you sacrifice a permanent") == {:ok, [:you_sacrifice]}
    assert Trigger.read("you sacrifice another permanent") == {:ok, [:you_sacrifice_another]}

    assert Trigger.read("you sacrifice a Treasure") ==
             {:ok, [{:you_sacrifice, {:subtype, :treasure}}]}

    assert Trigger.read("you sacrifice another Eldrazi") ==
             {:ok, [{:you_sacrifice_another, {:subtype, :eldrazi}}]}

    assert Trigger.read("an opponent draws a card") == {:ok, [:opponent_draws]}

    assert Trigger.read("an opponent is dealt noncombat damage") ==
             {:ok, [:opponent_dealt_noncombat_damage]}

    assert Trigger.read("you cast an artifact spell") == :error
    assert Trigger.read("a player casts a creature spell") == :error
    assert Trigger.read("you sacrifice a creature") == :error
    assert Trigger.read("an opponent draws their second card each turn") == :error
  end

  test "delayed events this turn" do
    assert Trigger.delayed("a creature dies this turn") == {:ok, :creature_dies}

    assert Trigger.delayed("a nontoken creature you control dies this turn") ==
             {:ok, {:creature_you_control_dies, :nontoken}}

    assert Trigger.delayed("a creature dies") == :error
    assert Trigger.delayed("a creature you control dies this turn") == :error
    assert Trigger.delayed("you cast a spell this turn") == :error
  end
end
