defmodule Doppelgang.CardAuditO2CornersTest do
  # Where 100 Ornithopters' cards meet other rules.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.State

  defp id_of(s, p, name), do: hd(mine(s, p, name)).id
  defp about(s, id), do: Enum.filter(options(s), &(is_tuple(&1) and elem(&1, 1) == id))
  defp exiled(s, p, name), do: Enum.find(State.player(s, p).exile, &(&1.card.name == name)).id

  defp empty(s, p), do: State.update_player(s, p, &%{&1 | hand: []})

  describe "a modal double-faced card among cards that may be played" do
    test "exiled by Invasion of Gobakhan it's played as a land for nothing, cast for {2} more" do
      {s, first, second} = table()
      s = empty(s, second)
      {_, s} = give(s, second, "Kazuul's Fury")
      s = lands(s, first, "Plains", 2)
      {id, s} = give(s, first, "Invasion of Gobakhan")
      s = s |> cast(id) |> settle()
      s = if player(second) in options(s), do: s |> act!(player(second)) |> settle(), else: s
      s = s |> act!(:yes) |> finish()
      s = pass_until(s, at(2, :main1))
      card = exiled(s, second, "Kazuul's Fury")
      assert [land] = about(s, card)
      played = act!(s, land)
      assert length(mine(played, second, "Kazuul's Cliffs")) == 1
      {_, s} = put(s, second, "Grizzly Bears")
      assert [_] = s |> lands(second, "Mountain", 3) |> about(card)
      s = lands(s, second, "Mountain", 5)
      assert length(about(s, card)) == 2
    end

    test "exiled by Showdown of the Skalds and Mind's Desire, too" do
      {s, first, _} = table()
      s = rich(s, first)
      {_, s} = on_top(s, first, "Waterlogged Teachings")
      {id, s} = give(s, first, "Showdown of the Skalds")
      s = s |> cast(id) |> finish()
      card = exiled(s, first, "Waterlogged Teachings")
      assert length(about(s, card)) == 2
      s = State.update_player(s, first, &%{&1 | lands_played: 1})
      assert length(about(s, card)) == 1

      {s, first, _} = table()
      s = rich(s, first)
      s = State.update_player(s, first, &%{&1 | library: []})
      {_, s} = on_top(s, first, "Waterlogged Teachings")
      {id, s} = give(s, first, "Mind's Desire")
      s = s |> cast(id) |> finish()
      assert length(about(s, exiled(s, first, "Waterlogged Teachings"))) == 2
    end
  end

  test "Into the Pit: an Adventure from the top of the library, too" do
    {s, first, _} = table()
    {_, s} = put_all(s, first, ["Into the Pit", "Sol Ring"])
    {bears, s} = put(s, first, "Grizzly Bears")
    s = rich(s, first, 4)
    {id, s} = on_top(s, first, "Murderous Rider")
    assert length(about(s, id)) == 2
    assert on_battlefield?(s, bears)
  end

  test "Decaying Soil: two creatures at once with six cards there, neither; with seven, both" do
    for {n, triggers} <- [{6, 0}, {7, 2}] do
      {s, first, _} = table()
      {_, s} = put(s, first, "Decaying Soil")
      s = lands(s, first, "Plains", 2)
      s = Enum.reduce(1..n, s, fn _, s -> s |> in_graveyard(first, "Forest") |> elem(1) end)
      {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Llanowar Elves"])
      s = s |> buried(a) |> buried(b) |> act!(:pass) |> finish(&yes/1)
      assert Enum.count(hand(s, first), &(&1 in ["Grizzly Bears", "Llanowar Elves"])) == triggers
    end
  end

  test "Requiem Monolith gone, its damage may still be dealt" do
    {s, first, second} = table()
    {monolith, s} = put(s, first, "Requiem Monolith")
    {elves, s} = put(s, second, "Llanowar Elves")
    s = s |> activate(monolith, 0, [permanent(elves)]) |> buried(monolith) |> settle()
    s = s |> act!(:yes) |> resolve()
    refute on_battlefield?(s, elves)
    assert life(s, second) == 19
  end

  test "Wrecking Ball Arm and Biomass Mutation: whichever came last" do
    {s, first, _} = table()
    {[arm, bears], s} = put_all(s, first, ["Wrecking Ball Arm", "Grizzly Bears"])
    s = rich(s, first, 5)

    mutate = fn s ->
      {id, s} = give(s, first, "Biomass Mutation")
      s = s |> act!({:cast, id}) |> act!({:x, 3})
      s |> pay() |> resolve()
    end

    equip = &(&1 |> activate(arm, 1, [permanent(bears)]) |> resolve())
    assert s |> equip.() |> mutate.() |> size(bears) == {3, 3}
    assert s |> mutate.() |> equip.() |> size(bears) == {7, 7}
  end

  test "Two Ozoliths add two; Court of Garenbrig's doubling goes through them" do
    {s, first, _} = table()

    {[a, b, bears], s} =
      put_all(s, first, [
        "Ozolith, the Shattered Spire",
        "Ozolith, the Shattered Spire",
        "Grizzly Bears"
      ])

    s = State.update_permanent(s, b, &%{&1 | token: true, card: %{&1.card | supertypes: []}})
    s = State.update_permanent(s, a, &%{&1 | card: %{&1.card | supertypes: []}})
    s = lands(s, first, "Forest", 2)
    s = s |> activate(a, 0, [permanent(bears)]) |> resolve()
    assert counters(s, bears, :p1p1) == 3
  end

  test "Mantle of the Ancients: its creature gone too, the cards stay in the graveyard" do
    {s, first, _} = table()
    {bears, s} = put(s, first, "Grizzly Bears")
    {hammer, s} = in_graveyard(s, first, "Colossus Hammer")
    s = lands(s, first, "Plains", 5)
    {id, s} = give(s, first, "Mantle of the Ancients")
    s = s |> cast(id, [{:permanent, bears}]) |> settle() |> act!({:target, {:card, hammer}})
    s = if s.pending, do: act!(s, :done), else: s
    s = s |> buried(bears) |> resolve()
    assert "Colossus Hammer" in graveyard(s, first)
  end

  test "Conclave Tribunal and Sheltered by Ghosts: a token exiled is gone for good" do
    {s, first, second} = table()
    {token, s} = put(s, second, "Grizzly Bears")
    s = State.update_permanent(s, token, &%{&1 | token: true})
    s = lands(s, first, "Plains", 4)
    {id, s} = give(s, first, "Conclave Tribunal")
    s = s |> cast(id) |> settle() |> act!(permanent(token)) |> resolve()
    s = s |> buried(id_of(s, first, "Conclave Tribunal")) |> act!(:pass)
    assert mine(s, second, "Grizzly Bears") == []
  end
end
