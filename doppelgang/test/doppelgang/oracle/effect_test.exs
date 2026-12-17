defmodule Doppelgang.Oracle.EffectTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Oracle.{Effect, Object}

  defp requirement(%Object{} = object) do
    {:ok, requirement} = Object.requirement(object)
    requirement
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

    assert {:ok, %Effect{verb: :return, to: :hand, object: %Object{determiner: {:up_to, 2}}}} =
             Effect.read("return up to two target creatures to their owners' hands")

    assert {:ok, %Effect{verb: :return, to: :hand, object: %Object{determiner: :a}}} =
             Effect.read("return a land you control to its owner's hand")

    assert {:ok, %Effect{verb: :return, to: :battlefield}} =
             Effect.read("return target creature card from your graveyard to the battlefield")

    assert {:ok, %Effect{verb: :put, to: :battlefield}} =
             Effect.read(
               "put target creature card from a graveyard onto the battlefield under your control"
             )

    assert {:ok, %Effect{verb: :put, to: :library, object: {:ref, :it}}} =
             Effect.read("put that card on top of its owner's library")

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

    assert {:ok, %Effect{object: %Object{determiner: {:up_to, 2}, each: true}}} =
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

    assert {:ok, %Effect{verb: :get, subject: %Object{determiner: {:up_to, 2}}}} =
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

    assert {:ok, %Effect{subject: nil, damage: [{:that_much, {:ref, :defending}}]}} =
             Effect.read(
               "deals that much damage to the player or planeswalker that creature is attacking"
             )

    assert {:ok, %Effect{damage: [{2, %Object{determiner: :each}}]}} =
             Effect.read("it deals 2 damage to each opponent")

    assert Effect.read("~ deals damage equal to its power to target creature") == :error
  end
end
