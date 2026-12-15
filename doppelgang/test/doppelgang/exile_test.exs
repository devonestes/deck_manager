defmodule Doppelgang.ExileTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp named(s, name), do: Enum.find(s.battlefield, &(&1.card.name == name))

  # The first player casts `name` targeting the second player's Grizzly Bears.
  defp exiling(name, lands) do
    {s, first, second} = start()
    {bears, s} = put(s, second, "Grizzly Bears")
    s = lands(s, first, "Plains", lands)
    {card, s} = give(s, first, name)
    s = s |> main(first) |> cast(card) |> resolve()
    s = s |> act!({:target, {:permanent, bears}}) |> resolve()
    {s, first, second, bears}
  end

  test "Journey to Nowhere: the exiled card returns when it leaves (607.2a)" do
    {s, first, second, bears} = exiling("Journey to Nowhere", 2)
    refute on_battlefield?(s, bears)
    journey = named(s, "Journey to Nowhere")
    {_, s} = State.leave_battlefield(s, journey, :graveyard)
    s = s |> act!(:pass) |> resolve()
    assert %{controller: ^second} = named(s, "Grizzly Bears")
    _ = first
  end

  test "Trapped in the Screen: until it leaves, then back at once (610.3a)" do
    {s, _first, second, bears} = exiling("Trapped in the Screen", 3)
    refute on_battlefield?(s, bears)
    {_, s} = State.leave_battlefield(s, named(s, "Trapped in the Screen"), :graveyard)
    assert %{controller: ^second} = named(s, "Grizzly Bears")
  end

  test "ward: an opponent's ability targeting it is countered unless they pay (702.21)" do
    {s, first, second, _bears} = exiling("Trapped in the Screen", 3)
    {commando, s} = put(s, second, "Cathar Commando")
    s = lands(s, second, "Plains", 1)
    trapped = named(s, "Trapped in the Screen").id
    s = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.priority == second))
    s = s |> act!({:activate, commando, 0}) |> act!({:target, {:permanent, trapped}}) |> pay()
    s = s |> act!(:pass) |> act!(:pass)
    # The ward trigger resolves first: one Plains already paid for the ability.
    assert on_battlefield?(s, trapped)
    assert s.stack == []
    _ = first
  end

  test "two target creatures are two different creatures (601.2c)" do
    {s, first, second} = start()
    {bears, s} = put(s, second, "Grizzly Bears")
    s = lands(s, first, "Swamp", 4)
    {ashes, s} = give(s, first, "Ashes to Ashes")
    s = main(s, first)
    refute {:cast, ashes} in options(s)
    {lions, s} = put(s, second, "Grizzly Bears")
    s = act!(s, {:cast, ashes})
    s = act!(s, {:target, {:permanent, bears}})
    assert options(s) == [{:target, {:permanent, lions}}]
    s = s |> act!({:target, {:permanent, lions}}) |> pay() |> resolve()
    refute on_battlefield?(s, bears) or on_battlefield?(s, lions)
    assert life(s, first) == 15
  end

  test "Burning-Tree Emissary adds {R}{G}; Peregrine Drake untaps five lands" do
    {s, first, _} = start()
    s = lands(s, first, "Mountain", 2)
    {emissary, s} = give(s, first, "Burning-Tree Emissary")
    s = s |> main(first) |> cast(emissary) |> resolve() |> resolve()
    assert State.player(s, first).mana == %{R: 1, G: 1}

    {s, first, _} = start()
    s = lands(s, first, "Island", 7)
    {drake, s} = give(s, first, "Peregrine Drake")
    s = s |> main(first) |> cast(drake) |> resolve() |> resolve()
    assert Enum.count(s.battlefield, &(&1.card.name == "Island" and &1.tapped)) == 0
  end

  test "Peregrine Drake with more than five tapped lands: the player chooses which five" do
    {s, first, _} = start()
    s = s |> lands(first, "Island", 1) |> lands(first, "Swamp", 4)
    {_, s} = put(s, first, "Forest", tapped: true)
    {_, s} = put(s, first, "Forest", tapped: true)
    {drake, s} = give(s, first, "Peregrine Drake")
    s = s |> main(first) |> cast(drake) |> resolve() |> resolve()
    assert %{kind: :untap_lands, options: options} = decision(s)
    # Sets of five that differ by name: (no Island) 4 Swamps + Forest, 3 + 2 Forests;
    # (the Island) 4 Swamps, 3 + Forest, 2 + 2 Forests.
    assert length(options) == 5

    {:untap, ids} =
      Enum.find(options, fn {:untap, ids} ->
        Enum.count(ids, &(State.permanent(s, &1).card.name == "Forest")) == 2 and
          Enum.any?(ids, &(State.permanent(s, &1).card.name == "Island"))
      end)

    s = act!(s, {:untap, ids})

    untapped =
      for o <- s.battlefield, Doppelgang.Card.land?(o.card), not o.tapped, do: o.card.name

    assert Enum.sort(untapped) == ["Forest", "Forest", "Island", "Swamp", "Swamp"]
  end

  test "Falkenrath Noble drains whenever it or another creature dies; Mire Triton mills" do
    {s, first, second} = start()
    {_noble, s} = put(s, first, "Falkenrath Noble")
    {bears, s} = put(s, second, "Grizzly Bears")
    s = main(s, first)
    {_, s} = State.leave_battlefield(s, State.permanent(s, bears), :graveyard)
    s = s |> act!(:pass)
    s = s |> act!({:target, {:player, second}}) |> resolve()
    assert {life(s, first), life(s, second)} == {21, 19}

    s = lands(s, first, "Swamp", 2)
    {triton, s} = give(s, first, "Mire Triton")
    library = length(State.player(s, first).library)
    s = s |> cast(triton) |> resolve() |> resolve()
    assert length(State.player(s, first).library) == library - 2
    assert life(s, first) == 23
  end
end
