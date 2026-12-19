defmodule Doppelgang.Oracle.EffectTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Oracle.{Effect, Object}

  defp requirement(%Object{} = object) do
    {:ok, requirement} = Object.requirement(object)
    requirement
  end

  test "life equal to a quantity" do
    assert {:ok,
            %Effect{verb: :gain_life, subject: {:ref, :you}, amount: {:quantity, :source_power}}} =
             Effect.read("you gain life equal to its power")
  end

  test "an imperative verb and its object" do
    assert {:ok, %Effect{verb: :destroy, object: %Object{determiner: :target} = object}} =
             Effect.read("destroy target nonblack creature")

    assert requirement(object) == {:creature, [{:not_colour, :B}]}

    assert {:ok, %Effect{verb: :exile, object: %Object{other: true}}} =
             Effect.read("exile another target permanent")

    assert {:ok, %Effect{verb: :tap, object: %Object{determiner: :all} = all}} =
             Effect.read("tap all creatures your opponents control")

    assert requirement(all) == {:creature, [{:controller, :opponent}]}

    assert {:ok, %Effect{verb: :untap, object: {:ref, :self}}} = Effect.read("untap ~")
    assert {:ok, %Effect{verb: :sacrifice, object: {:ref, :it}}} = Effect.read("sacrifice it")

    assert {:ok, %Effect{verb: :sacrifice, object: {:ref, :it}}} =
             Effect.read("sacrifice that permanent")

    assert {:ok, %Effect{verb: :counter, object: %Object{determiner: :target}}} =
             Effect.read("counter target noncreature spell")
  end

  test "where an object is returned or put" do
    assert {:ok, %Effect{verb: :return, to: :hand, object: object}} =
             Effect.read("return target creature card from your graveyard to your hand")

    assert requirement(object) == :creature_card_in_your_graveyard

    assert {:ok,
            %Effect{verb: :return, to: :hand, object: %Object{determiner: :target, count: {0, 2}}}} =
             Effect.read("return up to two target creatures to their owners' hands")

    assert {:ok, %Effect{verb: :return, to: :hand, object: %Object{determiner: :a}}} =
             Effect.read("return a land you control to its owner's hand")

    assert {:ok, %Effect{verb: :return, to: :battlefield}} =
             Effect.read("return target creature card from your graveyard to the battlefield")

    assert {:ok, %Effect{verb: :put, to: :battlefield}} =
             Effect.read(
               "put target creature card from a graveyard onto the battlefield under your control"
             )

    assert {:ok, %Effect{verb: :put, to: {:library, :top}, object: {:ref, :it}}} =
             Effect.read("put that card on top of its owner's library")

    assert {:ok, %Effect{verb: :put, to: {:library, :bottom}, object: %Object{}}} =
             Effect.read("put target attacking creature on the bottom of its owner's library")

    assert Effect.read("return target creature to its owner's library") == :error
  end

  test "counters" do
    assert {:ok, %Effect{verb: :put_counters, counters: [p1p1: 1], object: object}} =
             Effect.read("put a +1/+1 counter on each other creature you control")

    assert %Object{determiner: :each, other: true} = object

    assert {:ok, %Effect{counters: [m1m1: 2]}} =
             Effect.read("put two -1/-1 counters on target creature")

    assert {:ok, %Effect{counters: [p1p1: :x]}} =
             Effect.read("put X +1/+1 counters on target creature")

    assert {:ok, %Effect{counters: [flying: 1, deathtouch: 1, lifelink: 1]}} =
             Effect.read(
               "put a flying counter, a deathtouch counter, and a lifelink counter on target creature"
             )

    assert {:ok, %Effect{counters: [p1p1: 1, trample: 1]}} =
             Effect.read("put a +1/+1 counter and a trample counter on ~")

    assert {:ok, %Effect{object: %Object{determiner: :target, count: {0, 2}, each: true}}} =
             Effect.read("put a +1/+1 counter on each of up to two other target creatures")

    # A plural count needs a plural counter.
    assert Effect.read("put two +1/+1 counter on target creature") == :error
  end

  test "a subject that gets or gains something until end of turn" do
    assert {:ok, %Effect{verb: :get, pt: {2, 2}, duration: :end_of_turn, subject: subject}} =
             Effect.read("target creature gets +2/+2 until end of turn")

    assert %Object{determiner: :target} = subject

    assert {:ok, %Effect{verb: :get, pt: {:x, 0}, keywords: [:trample]}} =
             Effect.read("target creature gets +X/+0 and gains trample until end of turn")

    assert {:ok, %Effect{pt: {{:minus, :x}, {:minus, :x}}}} =
             Effect.read("each creature gets -X/-X until end of turn")

    assert {:ok, %Effect{verb: :gain, keywords: [:flying, :first_strike, :lifelink]}} =
             Effect.read("~ gains flying, first strike, and lifelink until end of turn")

    assert {:ok, %Effect{verb: :get, subject: %Object{determiner: :target, count: {0, 2}}}} =
             Effect.read("up to two target creatures each get +1/+1 until end of turn")

    assert {:ok, %Effect{verb: :gain, subject: %Object{determiner: nil}}} =
             Effect.read("Humans you control gain haste until end of turn")

    assert {:ok, %Effect{verb: :gain, subject: {:ref, :attached}, duration: :end_of_turn}} =
             Effect.read("until end of turn, equipped creature gains vigilance")

    # Without a duration it's a static ability, not an effect.
    assert {:ok, %Effect{duration: nil}} = Effect.read("target creature gets +1/+1")
  end

  test "damage" do
    assert {:ok, %Effect{verb: :damage, subject: {:ref, :self}, damage: [{3, any}]}} =
             Effect.read("~ deals 3 damage to any target")

    assert %Object{determiner: :any_target} = any

    assert {:ok, %Effect{damage: [{1, %Object{}}, {1, {:ref, :you}}]}} =
             Effect.read("~ deals 1 damage to any target and 1 damage to you")

    assert {:ok, %Effect{damage: [{:x, creatures}, {:x, players}]}} =
             Effect.read("~ deals X damage to each creature and each player")

    assert requirement(creatures) == :creature
    assert requirement(players) == :player

    assert {:ok, %Effect{subject: nil, damage: [{:that_much, {:ref, {:attacked, :subject}}}]}} =
             Effect.read(
               "deals that much damage to the player or planeswalker that creature is attacking"
             )

    assert {:ok, %Effect{damage: [{2, %Object{determiner: :each}}]}} =
             Effect.read("it deals 2 damage to each opponent")

    assert {:ok, %Effect{damage: [{{:quantity, :source_power}, %Object{}}]}} =
             Effect.read("~ deals damage equal to its power to target creature")
  end

  test "a player draws, discards, mills, gains or loses life" do
    assert {:ok, %Effect{verb: :draw, subject: nil, amount: 2}} = Effect.read("draw two cards")

    assert {:ok, %Effect{verb: :draw, subject: %Object{determiner: :each}, amount: 1}} =
             Effect.read("each player draws a card")

    assert {:ok, %Effect{verb: :discard, subject: {:ref, :that_player}}} =
             Effect.read("that player or that planeswalker's controller discards two cards")

    assert {:ok, %Effect{verb: :discard_hand, subject: nil}} = Effect.read("discard your hand")

    assert {:ok, %Effect{verb: :mill, subject: %Object{determiner: :target}, amount: 3}} =
             Effect.read("target player mills three cards")

    assert {:ok, %Effect{verb: :lose_life, amount: 2}} = Effect.read("each opponent loses 2 life")
    assert {:ok, %Effect{verb: :gain_life, amount: :x}} = Effect.read("you gain X life")

    assert {:ok, %Effect{verb: :gain_life, amount: :that_much}} =
             Effect.read("you gain that much life")

    assert {:ok, %Effect{verb: :get_energy, subject: {:ref, :you}, amount: 2}} =
             Effect.read("you get {E}{E}")

    assert {:ok, %Effect{verb: :reveal_hand}} = Effect.read("target opponent reveals their hand")

    assert {:ok, %Effect{verb: :draw, subject: {:ref, :same_name}}} =
             Effect.read("each player who controls a permanent named ~ draws a card")

    assert Effect.read("draw a creature") == :error

    # "Up to two cards": how many is chosen, the object's {min, max}.
    assert {:ok, %Effect{verb: :discard, amount: {0, 2}}} = Effect.read("discard up to two cards")
    assert {:ok, %Effect{verb: :draw, amount: :that_many}} = Effect.read("draw that many cards")

    assert {:ok, %Effect{verb: :untap, object: %Object{determiner: :count, count: {0, 5}}}} =
             Effect.read("untap up to five lands")
  end

  test "other verbs on objects" do
    assert {:ok, %Effect{verb: :tap_or_untap}} = Effect.read("tap or untap target permanent")

    assert {:ok, %Effect{verb: :exile, duration: :source_leaves}} =
             Effect.read(
               "exile target creature an opponent controls until ~ leaves the battlefield"
             )

    assert {:ok, %Effect{verb: :gain_control, duration: :end_of_turn}} =
             Effect.read("gain control of target creature until end of turn")

    assert {:ok, %Effect{verb: :remove_counters, counters: [m1m1: 1], object: {:ref, :self}}} =
             Effect.read("remove a -1/-1 counter from ~")

    assert {:ok, %Effect{verb: :fight, subject: %Object{}, object: %Object{}}} =
             Effect.read("target creature you control fights target creature you don't control")

    assert {:ok, %Effect{verb: :explore}} = Effect.read("target creature you control explores")
    assert {:ok, %Effect{verb: :connive, subject: {:ref, :self}}} = Effect.read("~ connives")

    assert {:ok, %Effect{verb: :skip_untap, subject: {:ref, :it}}} =
             Effect.read("it doesn't untap during its controller's next untap step")

    assert {:ok, %Effect{verb: :regenerate}} = Effect.read("regenerate target creature")
  end

  test "restrictions this turn, as keywords gained" do
    assert {:ok, %Effect{verb: :gain, keywords: [:cant_block], duration: :end_of_turn}} =
             Effect.read("target creature can't block this turn")

    assert {:ok, %Effect{keywords: [:cant_attack, :cant_block]}} =
             Effect.read("target creature can't attack or block this turn")

    assert {:ok, %Effect{keywords: [:unblockable], subject: {:ref, :self}}} =
             Effect.read("~ can't be blocked this turn")

    assert {:ok, %Effect{keywords: [{:only_blocked_by, :flying}]}} =
             Effect.read(
               "target creature can't be blocked this turn except by creatures with flying"
             )

    assert {:ok, %Effect{keywords: [{:only_blocked_by, :flying}]}} =
             Effect.read(
               "target creature can't be blocked except by creatures with flying this turn"
             )

    assert {:ok, %Effect{verb: :gain, subject: %Object{determiner: nil} = theirs}} =
             Effect.read("creatures your opponents control can't block this turn")

    assert requirement(theirs) == {:creature, [{:controller, :opponent}]}
    assert Effect.read("target creature can't block") == :error
  end

  test "protection of your choice, and shielding from opponents" do
    assert {:ok, %Effect{verb: :protection_choice, choices: [], duration: :end_of_turn}} =
             Effect.read(
               "target creature you control gains protection from the color of your choice until end of turn"
             )

    assert {:ok, %Effect{verb: :protection_choice, choices: [:artifacts]}} =
             Effect.read(
               "~ gains protection from artifacts or from the color of your choice until end of turn"
             )

    assert {:ok, %Effect{verb: :shield, subject: %Object{determiner: :target}}} =
             Effect.read(
               "target creature can't be the target of spells or abilities your opponents control this turn"
             )
  end

  test "counter unless its controller pays" do
    assert {:ok, %Effect{verb: :counter_unless_pays, cost: [3], object: %Object{}}} =
             Effect.read("counter target spell unless its controller pays {3}")

    assert {:ok, %Effect{verb: :counter_unless_pays, cost: [:X]}} =
             Effect.read("counter target noncreature spell unless they pay {X}")

    assert Effect.read("counter target spell unless its controller pays 3 life") == :error
  end

  test "damage equal to a quantity" do
    assert {:ok, %Effect{verb: :damage, subject: {:ref, :self}, damage: [{{:quantity, q}, _}]}} =
             Effect.read(
               "~ deals damage equal to the number of creatures you control to any target"
             )

    assert q == {:count, {:creature, [{:controller, :you}]}}
  end

  test "a player sacrifices, the owner puts it on top or bottom" do
    assert {:ok, %Effect{verb: :sacrifice, subject: %Object{}, object: %Object{} = object}} =
             Effect.read("each player sacrifices two nontoken creatures of their choice")

    assert {object.determiner, object.count, object.adjectives} == {:count, {2, 2}, [:nontoken]}

    assert {:ok, %Effect{verb: :top_or_bottom, object: %Object{determiner: :target}}} =
             Effect.read(
               "the owner of target attacking creature puts it on their choice of the top or bottom of their library"
             )
  end

  test "token creation" do
    assert {:ok, %Effect{verb: :create, amount: 2, to: nil, token: token}} =
             Effect.read(
               "create two 1/1 white and blue Elf Warrior artifact creature tokens with flying and haste"
             )

    assert token == %{
             power: 1,
             toughness: 1,
             colours: [:W, :U],
             subtypes: [:elf, :warrior],
             types: [:artifact, :creature],
             keywords: [:flying, :haste],
             quote: nil
           }

    assert {:ok, %Effect{amount: :x, to: :tapped, token: %{colours: []}}} =
             Effect.read("create X tapped 1/1 colorless Thopter artifact creature tokens")

    assert {:ok, %Effect{amount: 1, to: :attacking, token: %{quote: 0}}} =
             Effect.read(
               "create a 2/2 black Zombie creature token with «0» that's tapped and attacking"
             )

    assert Effect.read("create a Treasure token") == :error
  end
end
