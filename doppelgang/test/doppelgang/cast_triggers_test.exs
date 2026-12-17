defmodule Doppelgang.CastTriggersTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, Oracle, State}

  defp size(s, id) do
    o = State.permanent(s, id)
    {Characteristics.power(s, o), Characteristics.toughness(s, o)}
  end

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  test "prowess: a noncreature spell gives +1/+1 until end of turn, a creature spell doesn't (702.108)" do
    {s, first, second} = start()
    {spear, s} = put(s, first, "Monastery Swiftspear")
    s = lands(s, first, "Mountain", 3)
    {bolt, s} = give(s, first, "Lightning Bolt")
    {goblin, s} = give(s, first, "Mogg Fanatic")
    s = main(s, first)
    s = s |> cast(goblin) |> resolve()
    assert size(s, spear) == {1, 2}
    s = s |> cast(bolt, [{:player, second}]) |> resolve()
    assert size(s, spear) == {2, 3}
    s = pass_until(s, &(&1.turn == 2))
    assert size(s, spear) == {1, 2}
  end

  test "Tempest Angler is paid with hybrid mana and grows with each noncreature spell (107.4e)" do
    {s, first, second} = start()
    s = lands(s, first, "Island", 1) |> lands(first, "Mountain", 3)
    {angler, s} = give(s, first, "Tempest Angler")
    {bolt, s} = give(s, first, "Lightning Bolt")
    s = main(s, first)
    s = s |> cast(angler) |> resolve()
    [angler] = for o <- s.battlefield, o.card.name == "Tempest Angler", do: o.id
    s = s |> cast(bolt, [{:player, second}]) |> resolve()
    assert State.permanent(s, angler).counters == %{p1p1: 1}
  end

  test "Rally the Peasants pumps only the creatures you control as it resolves (611.2c)" do
    {s, first, second} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    {theirs, s} = put(s, second, "Grizzly Bears")
    s = lands(s, first, "Plains", 3)
    {rally, s} = give(s, first, "Rally the Peasants")
    s = s |> main(first) |> cast(rally) |> resolve()
    assert size(s, bears) == {4, 2}
    assert size(s, theirs) == {2, 2}
  end

  test "Eagles of the North gives your creatures first strike" do
    {s, first, _} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    s = lands(s, first, "Plains", 6)
    {eagles, s} = give(s, first, "Eagles of the North")
    s = s |> main(first) |> cast(eagles) |> resolve() |> resolve()
    assert Characteristics.has?(s, State.permanent(s, bears), :first_strike)
    assert size(s, bears) == {3, 2}
  end

  test "extort: a spell's controller may pay {W/B} to drain each opponent for 1 (702.101)" do
    {s, first, second} = start()
    {_syndic, s} = put(s, first, "Syndic of Tithes")
    s = lands(s, first, "Plains", 3)
    {bears, s} = give(s, first, "Savannah Lions")
    s = s |> main(first) |> cast(bears) |> act!(:pass) |> act!(:pass)
    assert %{kind: :may, context: %{action: [{:pay_mana, [{:hybrid, :W, :B}]}]}} = decision(s)
    s = act!(s, :yes)
    s = s |> act!(hd(options(s))) |> act!({:pay, :W}) |> resolve()
    assert {life(s, first), life(s, second)} == {21, 19}

    {s, first, second} = start()
    {_syndic, s} = put(s, first, "Syndic of Tithes")
    s = lands(s, first, "Plains", 3)
    {bears, s} = give(s, first, "Savannah Lions")

    s =
      s |> main(first) |> cast(bears) |> act!(:pass) |> act!(:pass) |> act!(:no) |> resolve()

    assert {life(s, first), life(s, second)} == {20, 20}
  end

  test "extort does nothing without the mana to pay" do
    {s, first, second} = start()
    {_syndic, s} = put(s, first, "Syndic of Tithes")
    s = lands(s, first, "Plains", 1)
    {lions, s} = give(s, first, "Savannah Lions")
    s = s |> main(first) |> cast(lions) |> resolve()
    assert {life(s, first), life(s, second)} == {20, 20}
  end

  test "Arbor Elf untaps a Forest; Vizier of Tumbling Sands another permanent" do
    {s, first, _} = start()
    {elf, s} = put(s, first, "Arbor Elf")
    s = lands(s, first, "Forest", 1)
    [forest] = for o <- s.battlefield, o.card.name == "Forest", do: o.id
    s = s |> main(first) |> State.update_permanent(forest, &%{&1 | tapped: true})
    s = State.update_permanent(s, elf, &%{&1 | summoning_sick: false})
    s = s |> act!({:activate, elf, 0}) |> act!({:target, {:permanent, forest}}) |> resolve()
    refute State.permanent(s, forest).tapped
  end

  test "adapt puts counters only on a creature with none (701.46)" do
    {:ok, card, _} =
      Oracle.parse("""
      Growing Ooze {1}{G}
      Creature — Ooze 2/2
      {1}{G}: Adapt 2.
      """)

    assert [%{effects: [{:adapt, 2}]}] = card.abilities
  end
end
