defmodule Doppelgang.CubesVersionsTest do
  @moduledoc "Regression tests for the faults random games of the cubes' other versions found."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.State

  test "six cards are exiled for a creature spell whose mana convoke pays" do
    {s, me, _, _} = ready(["Dazzling Theater", "Grizzly Bears", "Grizzly Bears", "Grizzly Bears"])
    {room, s} = {hd(mine(s, me, "Dazzling Theater")), s}

    s =
      State.update_permanent(
        s,
        room.id,
        &%{&1 | card: Doppelgang.Card.room(&1.card, ["Dazzling Theater"])}
      )

    s =
      Enum.reduce(s.battlefield, s, fn o, s ->
        if :land in o.card.types and o.controller == me and o.card.name != "Island",
          do: tapped(s, o.id),
          else: s
      end)

    s = Enum.reduce(tl(mine(s, me, "Island")), s, &tapped(&2, &1.id))
    s = Enum.reduce(1..6, s, fn _, s -> s |> in_graveyard(me, "Shock") |> elem(1) end)
    {eye, s} = give(s, me, "Abhorrent Oculus")
    s = Doppelgang.Turn.give_priority(s, me)
    s = act!(s, {:cast, eye})

    s =
      Enum.reduce(1..6, s, fn _, s ->
        assert %{kind: :exile_cost, options: [option | _]} = decision(s)
        act!(s, option)
      end)

    s = finish(s)
    assert mine_now(s, me, "Abhorrent Oculus")
    assert Enum.count(exiled(s, me), &(&1 == "Shock")) == 6
  end

  test "a creature that would enter with a counter for each of something there's none of has no counter" do
    {s, me, _, _} = ready()
    {id, s} = give(s, me, "Grizzly Bears")
    s = act!(s, {:cast, id}) |> pay()
    [spell] = s.stack

    s =
      State.add_effect(s, spell.id, %{
        enters_with: %{p1p1: {{:amount, {:graveyard_cards, :any}}, me}}
      })

    s = finish(s)
    assert mine_now(s, me, "Grizzly Bears").counters == %{}
  end
end
