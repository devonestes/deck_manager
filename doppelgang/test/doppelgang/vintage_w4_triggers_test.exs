defmodule Doppelgang.VintageW4TriggersTest do
  # Vintage Cube cards that trigger on tokens made, targets chosen, levels gained and spells
  # cast, and artifacts: Kaldra Compleat, Shorikai, The Echoverse Fulcrum.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.State

  defp permanent(id), do: {:target, {:permanent, id}}

  test "Staff of the Storyteller: one counter for the tokens created at once" do
    {s, first, second} = table()
    s = s |> rich(first) |> lands(first, "Plains", 5)
    {staff, s} = give(s, first, "Staff of the Storyteller")
    s = s |> cast(staff) |> finish()
    [%{id: id}] = mine(s, first, "Staff of the Storyteller")
    assert counters(s, id, :story) == 1
    {souls, s} = give(s, first, "Lingering Souls")
    s = s |> cast(souls) |> finish()
    assert counters(s, id, :story) == 2
    before = length(hand(s, first))
    s = s |> activate(id, 0) |> resolve()
    assert length(hand(s, first)) == before + 1 and counters(s, id, :story) == 1

    # The opponent's tokens, and tokens that aren't creatures, don't count.
    {souls, s} = give(rich(s, second), second, "Lingering Souls")
    s = pass_until(s, &(&1.turn == 2 and &1.step == :main1))
    s = s |> cast(souls) |> finish()
    assert counters(s, id, :story) == 1
  end

  describe "Nadu, Winged Wisdom" do
    test "each creature's ability twice each turn, for spells and abilities" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {nadu, s} = put(s, first, "Nadu, Winged Wisdom")
      {giver, s} = put(s, first, "Giver of Runes")
      {greaves, s} = put(s, first, "Lightning Greaves")
      {_, s} = on_top(s, first, "Grizzly Bears")
      {_, s} = on_top(s, first, "Dryad Arbor")
      s = s |> activate(giver, 0, [permanent(nadu)]) |> act!(:pass) |> act!(:pass)
      # The trigger resolves first: a land goes onto the battlefield.
      assert [%{tapped: false}] = mine(s, first, "Dryad Arbor")
      s = finish(s, &List.last(&1.options))
      s = s |> activate(greaves, 0, [permanent(nadu)]) |> finish()
      assert "Grizzly Bears" in hand(s, first)
      {_, s} = on_top(s, first, "Serra Angel")
      s = s |> activate(greaves, 0, [permanent(giver)]) |> finish()
      assert "Serra Angel" in hand(s, first)
      # A third time for Nadu this turn: nothing.
      {_, s} = on_top(s, first, "Time Walk")
      s = s |> activate(greaves, 0, [permanent(nadu)]) |> finish()
      refute "Time Walk" in hand(s, first)
      assert length(s.stack) == 0
    end

    test "an opponent's spell counts, once however many of its targets it is" do
      {s, first, second} = table()
      s = rich(s, second)
      {nadu, s} = put(s, first, "Nadu, Winged Wisdom")
      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1))
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = cast(s, bolt, [{:permanent, nadu}])
      assert length(s.stack) == 2
    end
  end

  test "a copy of a spell targets too: ward, and Nadu" do
    {s, first, second} = table()
    s = s |> rich(first) |> rich(second)
    {[witch, _], s} = put_all(s, second, ["Sedgemoor Witch", "Nadu, Winged Wisdom"])
    {bolt, s} = give(s, first, "Lightning Bolt")
    {lutri, s} = give(s, first, "Lutri, the Spellchaser")
    s = cast(s, bolt, [{:permanent, witch}])
    # Ward's ability and Nadu's wait; order doesn't matter here.
    s = if decision(s).kind == :order_triggers, do: act!(s, {:trigger_first, 0}), else: s
    before = life(s, first)

    s =
      s |> cast(lutri) |> finish(fn d -> if :yes in d.options, do: :yes, else: hd(d.options) end)

    # 3 life for the Bolt and 3 for its copy, to the same Witch.
    assert life(s, first) == before - 6
    refute on_battlefield?(s, witch)
  end

  test "Stormchaser's Talent: an Otter, a spell back at level 2, Otters for spells at level 3" do
    {s, first, second} = table()
    s = rich(s, first, 5)
    {bolt, s} = in_graveyard(s, first, "Lightning Bolt")
    {class, s} = give(s, first, "Stormchaser's Talent")
    s = s |> cast(class) |> finish()
    [otter] = mine(s, first, "Otter")
    assert has?(s, otter.id, :prowess)
    [%{id: id}] = mine(s, first, "Stormchaser's Talent")
    s = s |> activate(id, 0) |> act!(:pass) |> act!(:pass)
    s = s |> act!({:target, {:card, bolt}}) |> resolve()
    assert "Lightning Bolt" in hand(s, first)
    [bolt] = for o <- State.hand(s, first), o.card.name == "Lightning Bolt", do: o.id
    s = s |> cast(bolt, [{:player, second}]) |> finish()
    assert length(mine(s, first, "Otter")) == 1
    assert size(s, otter.id) == {2, 2}
    s = s |> activate(id, 1) |> resolve()
    {bolt, s} = give(s, first, "Lightning Bolt")
    s = s |> cast(bolt, [{:player, second}]) |> finish()
    assert length(mine(s, first, "Otter")) == 2
  end

  test "Baloth Prime: six stun counters, untapped by losing lands" do
    {s, first, _} = table()
    s = lands(s, first, "Forest", 10)
    {baloth, s} = give(s, first, "Baloth Prime")
    s = s |> cast(baloth) |> finish()
    [%{id: id, tapped: true}] = mine(s, first, "Baloth Prime")
    assert counters(s, id, :stun) == 6
    s = act!(s, {:activate, id, 0})
    s = s |> act!(hd(options(s))) |> pay() |> finish()
    assert [%{tapped: true}] = for(o <- s.battlefield, o.token, do: o)
    assert counters(s, id, :stun) == 5 and State.permanent(s, id).tapped
    assert life(s, first) == 22
  end

  test "Cori-Steel Cutter: a Monk for the second spell, which may hold it" do
    {s, first, second} = table()
    s = rich(s, first)
    {id, s} = put(s, first, "Cori-Steel Cutter")
    {[a, b, c], s} = Enum.map_reduce(1..3, s, fn _, s -> give(s, first, "Lightning Bolt") end)
    s = s |> cast(a, [{:player, second}]) |> finish()
    assert mine(s, first, "Monk") == []
    s = cast(s, b, [{:player, second}]) |> act!(:pass) |> act!(:pass) |> act!(:yes) |> finish()
    [monk] = mine(s, first, "Monk")
    assert State.permanent(s, id).attached_to == monk.id
    assert size(s, monk.id) == {2, 2} and has?(s, monk.id, :haste)
    s = s |> cast(c, [{:player, second}]) |> finish()
    assert length(mine(s, first, "Monk")) == 1
    assert size(s, monk.id) == {3, 3}
  end

  test "Kaldra Compleat: a 5/5 Germ that exiles each creature it damages in combat" do
    {s, first, second} = table()
    s = rich(s, first)
    {kaldra, s} = give(s, first, "Kaldra Compleat")
    s = s |> cast(kaldra) |> finish()
    [germ] = mine(s, first, "Phyrexian Germ")
    assert size(s, germ.id) == {5, 5}
    for k <- [:first_strike, :trample, :indestructible, :haste], do: assert(has?(s, germ.id, k))
    {[a, b], s} = put_all(s, second, ["Serra Angel", "Grizzly Bears"])
    s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([germ.id])
    s = s |> block([{a, germ.id}, {b, germ.id}]) |> pass_until(&(&1.pending != nil))

    split =
      Enum.find(options(s), fn {:assign, split} -> {a, 3} in split and {b, 2} in split end)

    # Its ability triggers for each of them.
    s = act!(s, split)
    assert length(options(s)) == 2
    s = finish(s)
    refute on_battlefield?(s, a) or on_battlefield?(s, b)
    # Serra Angel survived 3 damage and was exiled.
    assert "Serra Angel" in for(o <- State.player(s, second).exile, do: o.card.name)
  end

  test "Shorikai: a Pilot crews as though its power were 2 greater" do
    {s, first, _} = table()
    s = rich(s, first)
    {id, s} = put(s, first, "Shorikai, Genesis Engine")
    s = s |> activate(id, 0) |> finish()
    [pilot] = mine(s, first, "Pilot")
    assert pilot.card.colours == []
    s = State.update_permanent(s, id, &%{&1 | tapped: false})
    refute {:activate, id, 1} in options(s)
    {_, s} = put(s, first, "Serra Angel")
    refute {:activate, id, 1} in options(s)
    {_, s} = put(s, first, "Llanowar Elves")
    # 3 for the Pilot, 4 and 1: 8.
    assert {:activate, id, 1} in options(s)
    s = act!(s, {:activate, id, 1})
    s = act!(s, {:tap, pilot.id})
    assert decision(s).context.crew == 5
    s = finish(s)
    assert size(s, id) == {8, 8}
  end

  test "The Echoverse Fulcrum: exiled to destroy all creatures" do
    {s, first, second} = table()
    s = rich(s, first)
    {bears, s} = put(s, second, "Grizzly Bears")
    {id, s} = put(s, first, "The Echoverse Fulcrum")
    s = s |> activate(id, 0) |> resolve()
    refute on_battlefield?(s, bears) or on_battlefield?(s, id)
    assert "The Echoverse Fulcrum" in for(o <- State.player(s, first).exile, do: o.card.name)
  end

  test "Sunfall: exiles every creature and incubates that many" do
    {s, first, second} = table()
    s = rich(s, first)
    {ids, s} = put_all(s, second, ["Grizzly Bears", "Llanowar Elves"])
    {own, s} = put(s, first, "Serra Angel")
    {spell, s} = give(s, first, "Sunfall")
    s = s |> cast(spell) |> resolve()
    refute Enum.any?([own | ids], &on_battlefield?(s, &1))
    [incubator] = mine(s, first, "Incubator")
    assert counters(s, incubator.id, :p1p1) == 3
    s = s |> activate(incubator.id, 0) |> resolve()
    assert size(s, incubator.id) == {3, 3}
  end
end
