defmodule Doppelgang.VintageAuditR7SeldomTest do
  @moduledoc "What cards of the Vintage Cube do that random games (`mix doppelgang.audit`) seldom reach."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario, except: [resolve: 1]
  import Doppelgang.VintageW3Case

  alias Doppelgang.{Characteristics, State}

  setup do
    {s, first, second} = start()
    {:ok, s: main(s), a: first, b: second}
  end

  # A land enters under `p`'s control (its landfall abilities triggering).
  defp land_enters(s, p) do
    {id, s} = in_zone(s, p, :hand, "Forest")
    {_, s} = State.put_onto_battlefield(s, p, :hand, id)
    Doppelgang.Turn.give_priority(s, p)
  end

  defp counters(s, id, kind), do: Map.get(State.permanent(s, id).counters, kind, 0)

  test "Necromancy: an Aura on what it returns, which goes when it does", %{s: s, a: a} do
    {_, s} = in_zone(s, a, :graveyard, "Grizzly Bears")
    {necromancy, s} = give(s, a, "Necromancy")
    s = s |> lands(a, "Swamp", 3) |> cast(necromancy) |> settle()
    [%{id: bear}] = mine(s, a, "Grizzly Bears")
    assert [%{attached_to: ^bear} = aura] = mine(s, a, "Necromancy")
    assert :aura in subtypes(s, aura.id)

    s = s |> State.destroy(aura) |> Doppelgang.Turn.give_priority(a) |> settle()
    refute on_battlefield?(s, bear)
  end

  test "Scythecat Cub: a counter, then twice as many, then a counter again", %{s: s, a: a} do
    {cub, s} = put(s, a, "Scythecat Cub", counters: %{p1p1: 1})
    choose = answers(%{target: {:target, {:permanent, cub}}})
    s = s |> land_enters(a) |> settle(choose)
    assert counters(s, cub, :p1p1) == 2
    s = s |> land_enters(a) |> settle(choose)
    assert counters(s, cub, :p1p1) == 4
    s = s |> land_enters(a) |> settle(choose)
    assert counters(s, cub, :p1p1) == 5
  end

  test "Omnath, Locus of Creation: the first, second, third and fourth land", %{s: s, a: a, b: b} do
    {_, s} = put(s, a, "Omnath, Locus of Creation")
    {walker, s} = put(s, b, "Dack Fayden", counters: %{loyalty: 5})
    s = s |> land_enters(a) |> settle()
    assert {life(s, a), life(s, b)} == {24, 20}
    s = s |> land_enters(a) |> settle()
    assert State.player(s, a).mana == %{R: 1, G: 1, W: 1, U: 1}
    s = s |> land_enters(a) |> settle()
    assert {life(s, a), life(s, b), counters(s, walker, :loyalty)} == {24, 16, 1}
    s = s |> land_enters(a) |> settle()
    assert {life(s, a), life(s, b), counters(s, walker, :loyalty)} == {24, 16, 1}
  end

  test "Figure of Destiny: each step needs the one before, and the last is an 8/8", %{s: s, a: a} do
    {figure, s} = put(s, a, "Figure of Destiny")
    s = lands(s, a, "Mountain", 16)
    s = s |> activate(figure, 2) |> settle()
    assert size(s, figure) == {1, 1}
    s = s |> activate(figure, 0) |> settle() |> activate(figure, 1) |> settle()
    assert size(s, figure) == {4, 4}
    s = s |> activate(figure, 2) |> settle()
    assert size(s, figure) == {8, 8}
    assert has?(s, figure, :flying) and has?(s, figure, :first_strike)
  end

  test "Thassa's Oracle: devotion no less than the library wins", %{s: s, a: a} do
    s = lands(s, a, "Island", 2)
    {_, s} = give(s, a, "Thassa's Oracle")
    id = hd(State.hand(s, a)).id
    s = State.update_player(s, a, &%{&1 | library: Enum.take(&1.library, 2)})
    s = s |> cast(id) |> settle()
    assert %{winner: ^a} = s.result
  end

  test "Subtlety: a creature spell goes to the top or bottom of its owner's library", ctx do
    %{s: s, a: a, b: b} = ctx
    s = s |> lands(a, "Forest", 2) |> lands(b, "Island", 4)
    {bear, s} = give(s, a, "Grizzly Bears")
    {subtlety, s} = give(s, b, "Subtlety")
    s = s |> cast(bear) |> act!(:pass) |> cast(subtlety)
    spell = Enum.find(s.stack, &(&1.card.name == "Grizzly Bears")).id
    choices = %{target: {:target, {:spell, spell}}, top_or_bottom: :bottom}
    s = settle(s, answers(choices))
    assert List.last(State.player(s, a).library).card.name == "Grizzly Bears"
    assert mine(s, a, "Grizzly Bears") == []
  end

  test "Emperor of Bones: what it brings back has haste and is sacrificed at the end", ctx do
    %{s: s, a: a, b: b} = ctx
    {emperor, s} = put(s, a, "Emperor of Bones")
    s = lands(s, a, "Swamp", 2)
    {bear, s} = in_zone(s, b, :graveyard, "Grizzly Bears")
    s = pass_until(s, &(&1.step == :beginning_of_combat))
    s = settle(s, answers(%{target: {:target, {:card, bear}}}))
    assert names(s, b, :exile) == ["Grizzly Bears"]
    s = s |> activate(emperor, 0) |> settle()
    assert [%{id: back, controller: ^a, owner: ^b}] = mine(s, a, "Grizzly Bears")
    assert has?(s, back, :haste) and counters(s, back, :finality) == 1
    s = end_step(s)
    refute on_battlefield?(s, back)
    # 122.1h: with a finality counter it's exiled.
    assert names(s, b, :exile) == ["Grizzly Bears"]
  end

  test "emblems last after their planeswalker has gone", %{s: s, a: a, b: b} do
    {chandra, s} = put(s, a, "Chandra, Torch of Defiance", counters: %{loyalty: 7})
    s = s |> activate(chandra, 3) |> settle()
    refute on_battlefield?(s, chandra)
    s = lands(s, a, "Forest", 2)
    {bear, s} = give(s, a, "Grizzly Bears")
    s = s |> cast(bear) |> settle(answers(%{target: {:target, {:player, b}}}))
    assert life(s, b) == 15
  end

  test "Sword of the Meek: back from the graveyard onto a 1/1 that enters", %{s: s, a: a} do
    {_, s} = in_zone(s, a, :graveyard, "Sword of the Meek")
    {id, s} = in_zone(s, a, :hand, "Llanowar Elves")
    {elves, s} = State.put_onto_battlefield(s, a, :hand, id)
    s = s |> Doppelgang.Turn.give_priority(a) |> settle(answers(%{may: :yes}))
    assert [%{attached_to: host}] = mine(s, a, "Sword of the Meek")
    assert host == elves.id
    assert size(s, elves.id) == {2, 3}
  end

  test "Woodfall Primus persists once", %{s: s, a: a} do
    {primus, s} = put(s, a, "Woodfall Primus")
    s = s |> State.destroy(State.permanent(s, primus)) |> Doppelgang.Turn.give_priority(a)
    s = settle(s)
    assert [%{id: again, counters: %{m1m1: 1}}] = mine(s, a, "Woodfall Primus")
    assert Characteristics.power(s, State.permanent(s, again)) == 5
    s = s |> State.destroy(State.permanent(s, again)) |> Doppelgang.Turn.give_priority(a)
    assert mine(settle(s), a, "Woodfall Primus") == []
  end
end
