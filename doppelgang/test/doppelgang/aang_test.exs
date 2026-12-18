defmodule Doppelgang.AangTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, State}

  defp name(s, id), do: State.permanent(s, id).card.name

  defp bolt(s, p, target) do
    {bolt, s} = give(s, p, "Lightning Bolt")
    s |> lands(p, "Mountain", 1) |> cast(bolt, [{:permanent, target}]) |> resolve()
  end

  defp upkeep(s, turn), do: pass_until(s, &(&1.turn == turn and &1.step == :upkeep))

  # Orders triggered abilities as they come, and resolves the stack.
  defp settle(s) do
    case decision(s) do
      %{kind: :order_triggers, options: [first | _]} -> s |> act!(first) |> settle()
      _ -> if s.stack == [], do: s, else: s |> act!(:pass) |> settle()
    end
  end

  test "another creature leaving transforms Aang at the beginning of the next upkeep, once" do
    {s, first, _} = start()
    {aang, s} = put(s, first, "Aang, at the Crossroads")
    {bears, s} = put(s, first, "Grizzly Bears")
    {elves, s} = put(s, first, "Llanowar Elves")
    s = pass_until(s, at(1, :main1))
    s = s |> bolt(first, bears) |> bolt(first, elves)
    assert name(s, aang) == "Aang, at the Crossroads"

    # Two delayed triggers; the second finds Aang already transformed (701.28f).
    s = s |> upkeep(2) |> settle()
    assert name(s, aang) == "Aang, Destined Savior"
    refute Enum.any?(s.effects, &Map.has_key?(&1, :delayed))
    s = s |> upkeep(3) |> settle()
    assert name(s, aang) == "Aang, Destined Savior"
  end

  test "a copy of Aang transforms to Aang's back face and is still the card it really is (707.8a)" do
    {s, first, _} = start()
    {giant, s} = put(s, first, "Silent Hallcreeper")

    s =
      State.update_permanent(
        s,
        giant,
        &%{&1 | card: Doppelgang.Copy.become(&1, Card.get("Aang, at the Crossroads"), [])}
      )

    {bears, s} = put(s, first, "Grizzly Bears")
    s = s |> pass_until(at(1, :main1)) |> bolt(first, bears)
    s = s |> upkeep(2) |> settle()

    o = State.permanent(s, giant)
    assert o.card.name == "Aang, Destined Savior"
    assert Doppelgang.Object.card_names(o) == ["Silent Hallcreeper"]
  end

  test "earthbend: a land becomes a 0/0 creature with haste and counters, and comes back" do
    {s, first, _} = start()
    {aang, s} = put(s, first, "Aang, Destined Savior")
    s = State.update_permanent(s, aang, &%{&1 | card: Card.get("Aang, Destined Savior")})
    {land, s} = put(s, first, "Forest")
    s = pass_until(s, &(&1.step == :beginning_of_combat and &1.pending != nil))
    s = act!(s, {:target, {:permanent, land}}) |> resolve()

    o = State.permanent(s, land)
    assert Characteristics.creature?(s, o) and Card.land?(o.card)
    assert Characteristics.power_toughness(s, o) == {2, 2}
    assert Characteristics.has?(s, o, :haste) and Characteristics.has?(s, o, :vigilance)

    s = bolt(s, first, land)
    assert [back] = for(p <- s.battlefield, p.card.name == "Forest", p.tapped, do: p)
    refute Characteristics.creature?(s, back)
    # It came back once; the delayed ability for being exiled is gone with it.
    refute Enum.any?(s.effects, &Map.has_key?(&1, :delayed))
  end

  test "an earthbent land that's exiled comes back too" do
    {s, first, _} = start()
    {aang, s} = put(s, first, "Aang, Destined Savior")
    s = State.update_permanent(s, aang, &%{&1 | card: Card.get("Aang, Destined Savior")})
    {land, s} = put(s, first, "Forest")
    s = pass_until(s, &(&1.step == :beginning_of_combat and &1.pending != nil))
    s = act!(s, {:target, {:permanent, land}}) |> resolve()
    {swords, s} = give(s, first, "Swords to Plowshares")
    s = s |> lands(first, "Plains", 1) |> cast(swords, [{:permanent, land}]) |> resolve()
    assert [%{tapped: true}] = for(p <- s.battlefield, p.card.name == "Forest", do: p)
    assert State.player(s, first).exile == []
  end
end
