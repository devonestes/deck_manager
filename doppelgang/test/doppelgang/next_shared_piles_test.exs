defmodule Doppelgang.NextSharedPilesTest do
  # Piles of revealed cards, made by one player and chosen by the other; cards looked at and
  # put in three places.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.Agents.Rules
  alias Doppelgang.{State, View}

  defp top(s, p, names),
    do:
      Enum.map_reduce(Enum.reverse(names), s, &on_top(&2, p, &1))
      |> then(fn {ids, s} -> {Enum.reverse(ids), s} end)

  # The rules agent's choice, which has to be one of the options.
  defp agent(s) do
    d = decision(s)

    {choice, _} =
      Rules.choose(View.for_player(s, d.player), d, Rules.init(d.player, consider: false))

    assert choice in d.options
    choice
  end

  @five ["Grizzly Bears", "Colossal Dreadmaw", "Forest", "Sol Ring", "Doom Blade"]

  test "Fact or Fiction: the opponent separates, you choose the pile for your hand" do
    {s, a, b} = table()
    s = rich(s, a)
    {[bears, maw | _], s} = top(s, a, @five)
    {spell, s} = give(s, a, "Fact or Fiction")
    s = s |> cast(spell) |> resolve()
    assert %{kind: :separate_piles, player: ^b} = decision(s)
    agent(s)
    s = act!(s, {:pile, [bears, maw]})
    assert %{kind: :choose_pile, player: ^a, context: c} = decision(s)
    assert length(c.face_up) == 2 and length(c.face_down) == 3
    agent(s)
    s = s |> act!(:face_down) |> finish()

    assert Enum.sort(hand(s, a) -- List.duplicate("Plains", 7)) == [
             "Doom Blade",
             "Forest",
             "Sol Ring"
           ]

    assert Enum.sort(graveyard(s, a) -- ["Fact or Fiction"]) == [
             "Colossal Dreadmaw",
             "Grizzly Bears"
           ]
  end

  test "Intrude on the Mind: you separate, the opponent chooses; a Thopter as big as the other pile" do
    {s, a, b} = table()
    s = rich(s, a)
    {[bears, maw | _], s} = top(s, a, @five)
    {spell, s} = give(s, a, "Intrude on the Mind")
    s = s |> cast(spell) |> resolve()
    assert %{kind: :separate_piles, player: ^a} = decision(s)
    s = act!(s, {:pile, [bears, maw]})
    assert %{kind: :choose_pile, player: ^b} = decision(s)
    s = s |> act!(:face_up) |> finish()

    assert Enum.sort(hand(s, a) -- List.duplicate("Plains", 7)) == [
             "Colossal Dreadmaw",
             "Grizzly Bears"
           ]

    assert [thopter] = for(o <- s.battlefield, o.token, do: o)
    assert size(s, thopter.id) == {3, 3}
  end

  test "Moment of Truth: one to the hand, one to the graveyard, one to the bottom" do
    {s, a, _} = table()
    s = rich(s, a)
    {[bears, maw, forest], s} = top(s, a, ["Grizzly Bears", "Colossal Dreadmaw", "Forest"])
    {spell, s} = give(s, a, "Moment of Truth")
    s = s |> cast(spell) |> resolve()
    s = act!(s, {:take, [maw]})
    assert Enum.sort(options(s)) == Enum.sort([{:take, [bears]}, {:take, [forest]}])
    s = s |> act!({:take, [forest]}) |> finish()
    assert "Colossal Dreadmaw" in hand(s, a) and "Forest" in graveyard(s, a)
    assert List.last(State.player(s, a).library).id == bears
  end

  test "Psychic Spiral: the graveyard shuffled in, and that many cards milled" do
    {s, a, b} = table()
    s = rich(s, a)
    {_, s} = in_graveyard(s, a, "Grizzly Bears")
    {_, s} = in_graveyard(s, a, "Forest")
    {spell, s} = give(s, a, "Psychic Spiral")
    before = length(State.player(s, b).library)
    s = s |> cast(spell, [{:player, b}]) |> finish()
    assert graveyard(s, a) == ["Psychic Spiral"]
    assert length(State.player(s, b).library) == before - 2
  end

  test "Elixir: the nonland cards shuffled in, a life for each" do
    {s, a, _} = table()
    s = rich(s, a)
    {elixir, s} = put(s, a, "Elixir")
    {_, s} = in_graveyard(s, a, "Grizzly Bears")
    {_, s} = in_graveyard(s, a, "Sol Ring")
    {_, s} = in_graveyard(s, a, "Forest")
    s = s |> activate(elixir, 0) |> finish()
    assert graveyard(s, a) == ["Forest"] and life(s, a) == 22
    refute on_battlefield?(s, elixir)
  end
end
