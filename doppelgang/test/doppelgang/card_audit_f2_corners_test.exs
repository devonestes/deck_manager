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
end
