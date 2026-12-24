defmodule Doppelgang.NextSharedCopiesTest do
  # Tokens that are copies with exceptions (707.9), and spells copied when next cast (707.10).
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp tokens(s, p), do: for(o <- s.battlefield, o.controller == p, o.token, do: o)

  test "Miirym, Sentinel Wyrm: a copy of the Dragon that entered, which isn't legendary" do
    {s, a, _} = table()
    s = rich(s, a, 4)
    {_, s} = put(s, a, "Miirym, Sentinel Wyrm")
    {dragon, s} = give(s, a, "Atsushi, the Blazing Sky")
    s = s |> cast(dragon) |> finish()
    assert [token] = tokens(s, a)

    assert token.card.name == "Atsushi, the Blazing Sky" and
             :legendary not in token.card.supertypes
  end

  test "Firion, Wild Rose Warrior: an Equipment's copy equips for {2} less, until the upkeep" do
    {s, a, _} = table()
    s = rich(s, a)
    {_, s} = put_all(s, a, ["Firion, Wild Rose Warrior", "Grizzly Bears"])
    {sword, s} = give(s, a, "Buster Sword")
    s = s |> cast(sword) |> finish()
    assert [token] = tokens(s, a)
    [sword] = for o <- mine(s, a, "Buster Sword"), not o.token, do: o.id

    costs = fn id ->
      o = State.permanent(s, id)

      for %{equip: true} = e <- Characteristics.abilities(s, o),
          do: Doppelgang.Activation.reduced(s, a, o, e).cost
    end

    assert costs.(sword) == [[mana: [2]]] and costs.(token.id) == [[mana: [0]]]
    s = pass_until(s, &(&1.turn == 2 and &1.step == :draw))
    assert tokens(s, a) == [] and on_battlefield?(s, sword)
  end

  test "Ardyn, the Usurper: the exiled creature card's copy is a 5/5 black Demon" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Ardyn, the Usurper")
    {bears, s} = in_graveyard(s, b, "Grizzly Bears")
    s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :target))
    s = s |> act!({:target, {:card, bears}}) |> finish()
    assert [token] = tokens(s, a)
    assert token.card.name == "Grizzly Bears" and token.card.subtypes == [:demon]
    assert size(s, token.id) == {5, 5} and Characteristics.colours(s, token) == [:B]
    assert has?(s, token.id, :menace)
    assert graveyard(s, b) == []
  end

  test "205.1b: a 5/5 black Demon copy of an Equipment creature card is still an Equipment" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Ardyn, the Usurper")
    {octopus, s} = in_graveyard(s, b, "Acquisition Octopus")
    s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :target))
    s = s |> act!({:target, {:card, octopus}}) |> finish()
    assert [token] = tokens(s, a)
    assert Enum.sort(token.card.subtypes) == [:demon, :equipment]
    assert Enum.sort(Characteristics.subtypes(s, token)) == [:demon, :equipment]
  end

  test "Summon: G.F. Cerberus's second chapter: the next instant or sorcery is copied once" do
    {s, a, b} = table()
    s = lands(s, a, "Mountain", 2)
    {_, s} = put(s, a, "Summon: G.F. Cerberus", counters: %{lore: 1})
    s = s |> pass_until(at(3, :main1)) |> finish()
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(bolt, [{:player, b}]) |> finish()
    assert life(s, b) == 14
    assert on_battlefield?(s, hd(mine(s, a, "Summon: G.F. Cerberus")).id)
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(bolt, [{:player, b}]) |> finish()
    assert life(s, b) == 11
  end

  test "Summon: G.F. Cerberus's third chapter: the next instant or sorcery is copied twice" do
    {s, a, b} = table()
    s = lands(s, a, "Mountain", 2)
    {_, s} = put(s, a, "Summon: G.F. Cerberus", counters: %{lore: 2})
    s = s |> pass_until(at(3, :main1)) |> finish()
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(bolt, [{:player, b}]) |> finish()
    assert life(s, b) == 11
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(bolt, [{:player, b}]) |> finish()
    assert life(s, b) == 8
  end

  test "Doppelgang: X tokens that are copies of each of X target permanents" do
    {s, a, b} = table()
    s = rich(s, a)
    {bears, s} = put(s, a, "Grizzly Bears")
    {maw, s} = put(s, b, "Colossal Dreadmaw")
    {spell, s} = give(s, a, "Doppelgang")

    s =
      s
      |> cast_choosing(spell, [
        {:x, 2},
        {:target, {:permanent, bears}},
        {:target, {:permanent, maw}}
      ])
      |> finish()

    names = for o <- tokens(s, a), do: o.card.name
    assert Enum.frequencies(names) == %{"Colossal Dreadmaw" => 2, "Grizzly Bears" => 2}
  end
end
