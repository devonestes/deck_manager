defmodule Doppelgang.CardAuditF2CornersTest do
  # Corners of the rules that Foundations' cards come to.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}
  import Doppelgang.CardAudit, only: [buried: 2, permanent: 1, player: 1, both_pass: 1]

  alias Doppelgang.State

  defp moon(s, p, id) do
    s = lands(s, p, "Island", 3)
    {card, s} = give(s, p, "Imprisoned in the Moon")
    s |> cast_choosing(card, [permanent(id)]) |> resolve()
  end

  defp bolt(s, p, target) do
    s = lands(s, p, "Mountain", 1)
    {card, s} = give(s, p, "Lightning Bolt")
    s |> cast_choosing(card, [target]) |> resolve()
  end

  test "Twinflame Tyrant without its abilities doubles nothing" do
    {s, first, second} = table()
    {tyrant, s} = put(s, first, "Twinflame Tyrant")
    assert life(bolt(s, first, player(second)), second) == 14
    assert life(bolt(s, first, player(first)), first) == 17
    s = moon(s, first, tyrant)
    assert life(bolt(s, first, player(second)), second) == 17
  end

  test "Doubling Season without its abilities doubles nothing" do
    {s, first, _} = table()
    {season, s} = put(s, first, "Doubling Season")
    s = lands(s, first, "Plains", 2)
    {card, s} = give(s, first, "Resolute Reinforcements")
    assert length(mine(s |> cast(card) |> resolve(), first, "Soldier")) == 2
    s = State.add_effect(s, season, %{until: :indefinite, loses_abilities: true})
    assert length(mine(s |> cast(card) |> resolve(), first, "Soldier")) == 1
  end

  test "Crystal Barricade without its abilities prevents nothing" do
    {s, first, second} = table()
    {wall, s} = put(s, second, "Crystal Barricade")
    {bears, s} = put(s, second, "Grizzly Bears")
    assert on_battlefield?(bolt(s, first, permanent(bears)), bears)

    refute player(second) in (fn s ->
                                s = lands(s, first, "Mountain", 1)
                                {card, s} = give(s, first, "Lightning Bolt")
                                options(act!(s, {:cast, card}))
                              end).(s)

    s = moon(s, first, wall)
    refute on_battlefield?(bolt(s, first, permanent(bears)), bears)
    assert life(bolt(s, first, player(second)), second) == 17
  end

  test "Drakuseth with lifelink: 4 and 3 and 3 at once, one gain of 10" do
    {s, first, second} = start()
    {dragon, s} = put(s, first, "Drakuseth, Maw of Flames")
    {bears, s} = put(s, second, "Grizzly Bears")
    {elves, s} = put(s, second, "Llanowar Elves")
    {exemplar, s} = put(s, first, "Exemplar of Light")
    s = to_attacks(s)
    s = State.add_effect(s, dragon, %{keywords: [:lifelink], until: :indefinite})
    s = s |> act!({:attack, dragon}) |> act!(:done)
    s = act!(s, player(second))
    refute player(second) in options(s)
    s = s |> act!(permanent(bears)) |> act!(permanent(elves))
    s = both_pass(s)
    assert {life(s, first), life(s, second)} == {30, 16}
    refute on_battlefield?(s, bears) or on_battlefield?(s, elves)
    s = finish(s)
    assert counters(s, exemplar, :p1p1) == 1
  end

  test "Drakuseth: no other targets is fine; the first gone, the others still take 3" do
    {s, first, second} = start()
    {dragon, s} = put(s, first, "Drakuseth, Maw of Flames")
    {bears, s} = put(s, second, "Grizzly Bears")
    s = to_attacks(s)
    s = s |> act!({:attack, dragon}) |> act!(:done)
    alone = s |> act!(player(second)) |> act!(:no_target)
    alone = if alone.pending, do: act!(alone, :no_target), else: alone
    assert life(both_pass(alone), second) == 16
    s = s |> act!(permanent(bears)) |> act!(player(second)) |> act!(:no_target)
    s = s |> buried(bears) |> both_pass()
    assert life(s, second) == 17
  end

  test "Herald of Eternal Dawn: life 0, an empty library, no winner; gone, life 0 loses" do
    {s, first, second} = table()
    {herald, s} = put(s, first, "Herald of Eternal Dawn")
    s = State.update_player(s, first, &%{&1 | life: 2})
    s = bolt(s, first, player(first))
    assert s.result == nil and life(s, first) == -1
    empty = State.update_player(s, first, &%{&1 | library: [], life: 5})
    empty = empty |> State.draw(first) |> act!(:pass)
    assert empty.result == nil
    empty = empty |> buried(herald) |> act!(:pass)
    assert empty.result == nil
    s = s |> buried(herald) |> act!(:pass)
    assert s.result.winner == second
  end

  test "Herald of Eternal Dawn without its abilities doesn't save its controller" do
    {s, first, second} = table()
    {herald, s} = put(s, first, "Herald of Eternal Dawn")
    s = State.update_player(s, first, &%{&1 | life: 0})
    s = act!(s, :pass)
    assert s.result == nil
    s = State.add_effect(s, herald, %{until: :indefinite, loses_abilities: true}) |> act!(:pass)
    assert s.result.winner == second
  end

  test "Empyrean Eagle: flying gained by the creature's own ability, Equipment, or taken away" do
    {s, first, _} = table()
    {_, s} = put(s, first, "Empyrean Eagle")
    {squire, s} = put(s, first, "Skyknight Squire", counters: %{p1p1: 3})
    {bears, s} = put(s, first, "Grizzly Bears")
    {hawk, s} = put(s, first, "Healer's Hawk")
    {_, s} = put(s, first, "Celestial Armor", attached_to: bears)
    assert {size(s, squire), size(s, bears), size(s, hawk)} == {{5, 5}, {5, 3}, {2, 2}}
    s = State.add_effect(s, hawk, %{until: :indefinite, loses_abilities: true})
    assert size(s, hawk) == {1, 1}
    {_, s} = put(s, first, "Empyrean Eagle")
    [a, b] = mine(s, first, "Empyrean Eagle")
    assert {size(s, a.id), size(s, b.id), size(s, bears)} == {{3, 4}, {3, 4}, {6, 4}}
  end

  test "Nine-Lives Familiar without its abilities stays dead; doubled as it comes back" do
    {s, first, _} = table()
    {cat, s} = put(s, first, "Nine-Lives Familiar", counters: %{revival: 3})
    lost = State.add_effect(s, cat, %{until: :indefinite, loses_abilities: true})
    assert (lost |> buried(cat) |> act!(:pass)).stack == []
    {_, s} = put(s, first, "Doubling Season")
    s = s |> buried(cat) |> act!(:pass) |> finish() |> pass_until(at(1, :end)) |> finish()
    [cat] = mine(s, first, "Nine-Lives Familiar")
    assert counters(s, cat.id, :revival) == 4
  end

  test "High Fae Trickster with Omniscience and with Muldrotha: at instant speed" do
    {s, first, _} = table()
    {_, s} = put(s, first, "High Fae Trickster")
    {_, free} = put(s, first, "Omniscience")
    {demon, free} = free |> pass_until(at(2, :main1)) |> give(first, "Rune-Scarred Demon")
    free = act!(free, :pass)
    cast = Enum.find(options(free), &(inspect(&1) =~ "#{demon}"))
    free = free |> act!(cast) |> pay() |> both_pass()
    assert [_] = mine(free, first, "Rune-Scarred Demon")

    {_, s} = put(s, first, "Muldrotha, the Gravetide")
    s = lands(s, first, "Forest", 2)
    {bears, s} = in_graveyard(s, first, "Grizzly Bears")
    s = pass_until(s, at(1, :end))
    assert Enum.any?(options(s), &(inspect(&1) =~ "#{bears}"))
    s = pass_until(s, at(2, :main1)) |> act!(:pass)
    refute Enum.any?(options(s), &(inspect(&1) =~ "#{bears}"))
  end

  test "Quilled Greatwurm with Muldrotha: either way, six counters only for its own" do
    {s, first, _} = table()
    {_, s} = put(s, first, "Muldrotha, the Gravetide")
    {_, s} = in_graveyard(s, first, "Quilled Greatwurm")
    s = lands(s, first, "Forest", 6)
    # No counters among creatures, so only Muldrotha's way.
    assert [way] = for({:cast_with, _, _} = o <- options(s), do: o)
    s = s |> act!(way) |> pay() |> both_pass()
    assert [_] = mine(s, first, "Quilled Greatwurm")
  end

  test "Kaito: 'can't be blocked this turn' stays on a creature that then loses its abilities" do
    {s, first, second} = start()
    {kaito, s} = put(s, first, "Kaito, Cunning Infiltrator", counters: %{loyalty: 3})
    {bears, s} = put(s, first, "Grizzly Bears")
    {_, s} = put(s, second, "Rune-Sealed Wall")
    s = pass_until(s, at(3, :main1)) |> activate(kaito, 0, [permanent(bears)]) |> finish()
    s = State.add_effect(s, bears, %{loses_abilities: true})
    s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([bears])
    s = Doppelgang.CardAudit.play_until(s, at(3, :main2))
    assert life(s, second) == 18
  end

  test "a copy of a spell's damage at once: Slagstorm and Exemplar of Light with lifelink" do
    {s, first, second} = table()
    {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 4})
    {hawk, s} = put(s, second, "Healer's Hawk")
    {exemplar, s} = put(s, first, "Exemplar of Light")
    s = State.add_effect(s, bears, %{keywords: [:lifelink]})
    s = rich(s, first)
    {bite, s} = give(s, first, "Bite Down")
    s = s |> cast_choosing(bite, [permanent(bears), permanent(hawk)]) |> finish()
    # The creature deals it, all 6 of it.
    assert life(s, first) == 26
    assert counters(s, exemplar, :p1p1) == 1
  end
end
