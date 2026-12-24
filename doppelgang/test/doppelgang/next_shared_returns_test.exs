defmodule Doppelgang.NextSharedReturnsTest do
  # Cards put from a graveyard onto the battlefield: several targets, a limit on all of them
  # together, counters besides, and a card returning itself.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  defp graveyard_ability(s, id) do
    option = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 0) != :cast and elem(&1, 1) == id))
    assert option
    s |> act!(option) |> pay() |> finish()
  end

  defp graveyard_ability?(s, id),
    do: Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 0) != :cast and elem(&1, 1) == id))

  defp named(s, p, name), do: mine(s, p, name)

  test "Evil Reawakened: with two +1/+1 counters besides" do
    {s, a, _} = table()
    s = lands(s, a, "Swamp", 5)
    {bears, s} = in_graveyard(s, a, "Grizzly Bears")
    {spell, s} = give(s, a, "Evil Reawakened")
    s = s |> cast(spell, [{:card, bears}]) |> finish()
    assert [o] = named(s, a, "Grizzly Bears")
    assert o.counters == %{p1p1: 2}
  end

  test "Graceful Restoration: one with a counter, or up to two with power 2 or less" do
    {s, a, _} = table()
    s = s |> lands(a, "Swamp", 3) |> lands(a, "Plains", 2)
    {bears, s} = in_graveyard(s, a, "Grizzly Bears")
    {vanguard, s} = in_graveyard(s, a, "Elite Vanguard")
    {big, s} = in_graveyard(s, a, "Colossal Dreadmaw")
    {spell, s} = give(s, a, "Graceful Restoration")

    one = s |> act!({:cast, spell}) |> act!({:modes, [0]}) |> act!({:target, {:card, big}})
    one = one |> pay() |> finish()
    assert [o] = named(one, a, "Colossal Dreadmaw")
    assert o.counters == %{p1p1: 1}

    two = s |> act!({:cast, spell}) |> act!({:modes, [1]})
    refute {:target, {:card, big}} in options(two)
    two = two |> act!({:target, {:card, bears}}) |> act!({:target, {:card, vanguard}})
    two = two |> pay() |> finish()
    assert [_] = named(two, a, "Grizzly Bears")
    assert [_] = named(two, a, "Elite Vanguard")
  end

  test "Phoenix's third chapter: any number of creature cards, 6 mana value between them" do
    {s, a, _} = table()
    {bears, s} = in_graveyard(s, a, "Grizzly Bears")
    {vanguard, s} = in_graveyard(s, a, "Elite Vanguard")
    {giant, s} = in_graveyard(s, a, "Aerie Auxiliary")
    {_, s} = in_graveyard(s, a, "Colossal Dreadmaw")

    trigger =
      hd(
        Enum.filter(
          Doppelgang.Card.get("Phoenix, Warden of Fire").triggers,
          &(&1.when == {:chapter, 3})
        )
      )

    assert [any_number_of: requirement] = trigger.targets

    # 2 and 4 make 6; a third card worth 1 more is too many, the six-drop never fits with one.
    assert Doppelgang.Target.together?(s, requirement, [{:card, bears}], {:card, giant})

    refute Doppelgang.Target.together?(
             s,
             requirement,
             [{:card, bears}, {:card, giant}],
             {:card, vanguard}
           )
  end

  test "Lively Dirge: up to two creature cards, 4 mana value between them, not targeted" do
    {s, a, _} = table()
    s = lands(s, a, "Swamp", 4)
    {bears, s} = in_graveyard(s, a, "Grizzly Bears")
    {vanguard, s} = in_graveyard(s, a, "Elite Vanguard")
    {giant, s} = in_graveyard(s, a, "Aerie Auxiliary")
    {spell, s} = give(s, a, "Lively Dirge")
    s = s |> act!({:cast, spell}) |> act!({:modes, [1]}) |> pay()

    s =
      finish(s, fn
        %{kind: :graveyard_take} = d ->
          takes = for {:take, ids} <- d.options, do: Enum.sort(ids)
          assert Enum.sort([bears, vanguard]) in takes
          assert [giant] in takes
          refute Enum.sort([bears, giant]) in takes

          Enum.find(
            d.options,
            &(&1 != {:take, []} and Enum.sort(elem(&1, 1)) == Enum.sort([bears, vanguard]))
          )

        d ->
          hd(d.options)
      end)

    assert [_] = named(s, a, "Grizzly Bears")
    assert [_] = named(s, a, "Elite Vanguard")
    assert named(s, a, "Aerie Auxiliary") == []
  end

  test "Ragnarok dying: destroy one permanent, return a nonlegendary permanent card" do
    trigger = hd(Doppelgang.Card.get("Ragnarok, Divine Deliverance").triggers)
    assert trigger.when == {:dies, :self, %{}}
    assert trigger.effects == [destroy: 0, return_to_battlefield: 1]

    assert [
             {:permanent, []},
             {:card_in_your_graveyard, [:permanent], [not_supertype: :legendary]}
           ] =
             trigger.targets
  end

  describe "a card returning itself from the graveyard" do
    test "Relentless X-ATM092: tapped, with a finality counter, exiled when it would die" do
      {s, a, _} = table()
      s = s |> lands(a, "Mountain", 10)
      {robot, s} = in_graveyard(s, a, "Relentless X-ATM092")
      s = graveyard_ability(s, robot)
      assert [o] = named(s, a, "Relentless X-ATM092")
      assert o.tapped and o.counters == %{finality: 1}
      {bolt, s} = give(s, a, "Lightning Bolt")
      {shock, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(bolt, [{:permanent, o.id}]) |> finish()
      s = s |> cast(shock, [{:permanent, o.id}]) |> finish()
      assert named(s, a, "Relentless X-ATM092") == []
      assert Enum.any?(State.player(s, a).exile, &(&1.card.name == "Relentless X-ATM092"))
    end

    test "Garland: transformed, as Chaos" do
      {s, a, _} = table()
      s = s |> lands(a, "Swamp", 4) |> lands(a, "Mountain", 3)
      {garland, s} = in_graveyard(s, a, "Garland, Knight of Cornelia")
      s = graveyard_ability(s, garland)

      assert [o] = named(s, a, "Chaos, the Endless")
      assert {o.card.power, o.card.toughness} == {5, 5}
    end

    test "Gallia: for another creature card exiled, tapped with a +1/+1 counter" do
      {s, a, _} = table()
      s = lands(s, a, "Swamp", 5)
      {gallia, s} = in_graveyard(s, a, "Gallia, Tragic Host")
      {_, s} = in_graveyard(s, a, "Divination")
      # No other creature card there: it can't be paid.
      refute graveyard_ability?(s, gallia)
      {bears, s} = in_graveyard(s, a, "Grizzly Bears")
      s = graveyard_ability(s, gallia)
      assert [o] = named(s, a, "Gallia, Tragic Host")
      assert o.tapped and o.counters == %{p1p1: 1}
      assert bears
      assert Enum.any?(State.player(s, a).exile, &(&1.card.name == "Grizzly Bears"))
      assert graveyard(s, a) == ["Divination"]
    end

    test "Grim Repriser: only once an opponent has been dealt noncombat damage this turn" do
      {s, a, b} = table()
      s = s |> lands(a, "Swamp", 1) |> lands(a, "Mountain", 2)
      {grim, s} = in_graveyard(s, a, "Grim Repriser")
      refute graveyard_ability?(s, grim)
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(bolt, [{:player, b}]) |> finish()
      s = graveyard_ability(s, grim)
      assert [o] = named(s, a, "Grim Repriser")
      assert o.counters == %{finality: 1}
    end

    test "Proctor of Potential: only once you've surveilled this turn" do
      {s, a, _} = table()
      s = s |> lands(a, "Plains", 2) |> lands(a, "Island", 2)
      {proctor, s} = in_graveyard(s, a, "Proctor of Potential")
      refute graveyard_ability?(s, proctor)
      {bears, s} = give(s, a, "Elite Vanguard")
      {_, s} = put(s, a, "Proctor of Potential")
      s = s |> cast(bears) |> finish()
      s = graveyard_ability(s, proctor)
      assert length(named(s, a, "Proctor of Potential")) == 2
    end
  end
end
