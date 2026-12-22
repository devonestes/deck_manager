defmodule Doppelgang.VintageW2GraveyardTest do
  @moduledoc "Vintage Cube: spells cast and lands played from the graveyard."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, MadeUp, State}

  setup do
    {s, p, q} = start()
    %{s: pass_until(s, at(1, :main1)), p: p, q: q}
  end

  @bear "Test Bear {1}{G}\nCreature — Bear 2/2"

  defp named(s, name), do: Enum.find(s.battlefield, &(&1.card.name == name))
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)

  defp finish(s, choose \\ &hd(&1.options)) do
    cond do
      s.pending != nil -> s |> act!(choose.(decision(s))) |> finish(choose)
      s.stack == [] -> s
      true -> s |> act!(:pass) |> finish(choose)
    end
  end

  defp graveyard_with(s, p, names),
    do: Enum.reduce(names, s, fn name, s -> s |> MadeUp.into(p, :graveyard, name) |> elem(1) end)

  describe "Bilbo, Thief in the Night" do
    setup %{s: s, p: p} do
      {bilbo, s} = put(s, p, "Bilbo, Thief in the Night")
      s = lands(s, p, "Volcanic Island", 1)
      %{s: s, bilbo: bilbo}
    end

    test "attacking, casts an instant from the graveyard for {1} less, then exiled",
         %{s: s, p: p, q: q, bilbo: bilbo} do
      s = graveyard_with(s, p, ["Forest", "Think Twice", "Counterspell", "Force of Will"])
      s = s |> to_attacks() |> act!({:attack, bilbo}) |> act!(:done)
      s = s |> act!(:pass) |> act!(:pass)
      assert options(s) == [:yes, :no]
      s = act!(s, :yes)
      # Only Think Twice, {U} now: nothing for the others to counter, or too dear.
      s = finish(s)
      assert exiled(s, p) == ["Think Twice"]
      assert "Forest" in graveyard(s, p)
      assert life(s, q) == 20
    end

    test "an artifact cast this way isn't exiled when it dies", %{s: s, p: p, bilbo: bilbo} do
      s = graveyard_with(s, p, ["Mind Stone"])
      s = s |> to_attacks() |> act!({:attack, bilbo}) |> act!(:done)
      s = finish(s)
      assert stone = named(s, "Mind Stone")
      {_, s} = State.leave_battlefield(s, stone, :graveyard)
      assert "Mind Stone" in graveyard(s, p)
    end
  end

  describe "Serra Paragon" do
    setup %{s: s, p: p} do
      {_, s} = put(s, p, "Serra Paragon")
      %{s: s}
    end

    test "a land or a permanent spell of mana value 3 or less, one a turn", %{s: s, p: p} do
      s = lands(s, p, "Bayou", 6)
      {bear, s} = MadeUp.into(s, p, :graveyard, "Vivi Ornitier")
      {stone, s} = MadeUp.into(s, p, :graveyard, "Mind Stone")
      {relic, s} = MadeUp.into(s, p, :graveyard, "Relic of Sauron")
      {bolt, s} = MadeUp.into(s, p, :graveyard, "Lightning Bolt")
      {forest, s} = MadeUp.into(s, p, :graveyard, "Forest")
      assert {:cast_with, stone, :permitted} in options(s)
      assert {:play_graveyard_land, forest} in options(s)
      for no <- [bear, relic, bolt], do: refute({:cast_with, no, :permitted} in options(s))
      s = s |> act!({:cast_with, stone, :permitted}) |> pay() |> resolve()
      refute {:play_graveyard_land, forest} in options(s)

      # What was cast is exiled when it goes to the graveyard, for 2 life.
      s = State.sacrifice(s, p, named(s, "Mind Stone"))
      s = s |> act!(:pass) |> finish()
      assert exiled(s, p) == ["Mind Stone"]
      assert life(s, p) == 22
    end

    test "a land played this way has the ability too, and it's the turn's land", %{s: s, p: p} do
      {forest, s} = MadeUp.into(s, p, :graveyard, "Forest")
      s = act!(s, {:play_graveyard_land, forest})
      refute Enum.any?(options(s), &match?({:play_land, _}, &1))
      s = pass_until(s, at(3, :main1))
      {mountain, s} = MadeUp.into(s, p, :graveyard, "Mountain")
      assert {:play_graveyard_land, mountain} in options(s)
      s = State.sacrifice(s, p, named(s, "Forest"))
      s = s |> act!(:pass) |> finish()
      assert exiled(s, p) == ["Forest"]
      assert life(s, p) == 22
    end
  end

  describe "escape" do
    test "Uro cast from the hand is sacrificed, but does what he does", %{s: s, p: p} do
      s = lands(s, p, "Tropical Island", 3)
      {uro, s} = give(s, p, "Uro, Titan of Nature's Wrath")
      lands = Enum.count(s.battlefield)
      s = s |> cast(uro) |> finish(&answer/1)
      assert "Uro, Titan of Nature's Wrath" in graveyard(s, p)
      assert life(s, p) == 23
      assert Enum.count(s.battlefield) == lands + 1
    end

    defp answer(%{options: options}), do: if(:yes in options, do: :yes, else: hd(options))

    test "Phlage escapes for five other cards and stays", %{s: s, p: p, q: q} do
      s = lands(s, p, "Plateau", 4)
      {phlage, s} = MadeUp.into(s, p, :graveyard, "Phlage, Titan of Fire's Fury")
      s = graveyard_with(s, p, List.duplicate("Forest", 4))
      refute {:cast_with, phlage, :escape} in options(s)
      s = graveyard_with(s, p, ["Forest"])
      s = act!(s, {:cast_with, phlage, :escape})

      s =
        finish(s, fn d ->
          Enum.find(d.options, hd(d.options), &(&1 == {:target, {:player, q}}))
        end)

      assert named(s, "Phlage, Titan of Fire's Fury")
      assert graveyard(s, p) == []
      assert {life(s, p), life(s, q)} == {23, 17}
    end

    test "Underworld Breach gives the graveyard escape, and goes at the end step",
         %{s: s, p: p, q: q} do
      {_, s} = put(s, p, "Underworld Breach")
      s = lands(s, p, "Mountain", 2)
      {bolt, s} = MadeUp.into(s, p, :graveyard, "Lightning Bolt")
      s = graveyard_with(s, p, ["Forest", "Forest"])
      refute {:cast_with, bolt, :granted_escape} in options(s)
      {forest, s} = MadeUp.into(s, p, :graveyard, "Forest")
      refute {:cast_with, forest, :granted_escape} in options(s)
      s = act!(s, {:cast_with, bolt, :granted_escape})
      s = act!(s, {:target, {:player, q}})
      s = Enum.reduce(1..3, s, fn _, s -> act!(s, hd(options(s))) end)
      s = s |> pay() |> resolve()
      assert life(s, q) == 17
      # It isn't exiled: it can escape again, with three more.
      assert graveyard(s, p) == ["Lightning Bolt"]
      s = pass_until(s, &(&1.step == :end and &1.stack != []))
      s = resolve(s)
      refute named(s, "Underworld Breach")
    end

    test "a titan that escapes with Breach stays too", %{s: s, p: p} do
      {_, s} = put(s, p, "Underworld Breach")
      s = lands(s, p, "Tropical Island", 3)
      {uro, s} = MadeUp.into(s, p, :graveyard, "Uro, Titan of Nature's Wrath")
      s = graveyard_with(s, p, List.duplicate("Forest", 3))
      s = s |> act!({:cast_with, uro, :granted_escape}) |> finish()
      assert named(s, "Uro, Titan of Nature's Wrath")
    end
  end

  test "a card with no mana cost can't be cast for it", %{s: s, p: p} do
    vision = MadeUp.card("Test Vision\nSorcery\nColor indicator: {U}\nDraw three cards.")
    {vision, s} = MadeUp.into(s, p, :hand, vision)
    refute {:cast, vision} in options(s)
  end

  describe "Detective's Phoenix" do
    test "bestowed from the graveyard by collecting evidence 6", %{s: s, p: p} do
      s = lands(s, p, "Mountain", 1)
      {bear, s} = MadeUp.into(s, p, :battlefield, MadeUp.card(@bear))
      {phoenix, s} = MadeUp.into(s, p, :graveyard, "Detective's Phoenix")
      s = graveyard_with(s, p, ["Force of Will", "Forest"])
      refute Enum.any?(options(s), &match?({:cast_with, ^phoenix, _}, &1))
      s = graveyard_with(s, p, ["Lightning Bolt"])
      s = act!(s, {:cast_with, phoenix, :bestow})
      s = act!(s, {:target, {:permanent, bear}})
      s = act!(s, Enum.at(options(s), 0))
      s = act!(s, List.last(options(s)))
      s = s |> finish()
      bear = State.permanent(s, bear)
      assert Characteristics.power_toughness(s, bear) == {4, 4}
      assert Characteristics.has?(s, bear, :haste)
      assert named(s, "Detective's Phoenix").attached_to == bear.id
    end
  end

  test "Wrenn and Six's emblem gives instants and sorceries retrace", %{s: s, p: p, q: q} do
    {wrenn, s} = put(s, p, "Wrenn and Six", counters: %{loyalty: 7})
    s = lands(s, p, "Mountain", 2)
    {bolt, s} = MadeUp.into(s, p, :graveyard, "Lightning Bolt")
    {stone, s} = MadeUp.into(s, p, :graveyard, "Mind Stone")
    refute {:cast_with, bolt, :retrace} in options(s)
    s = s |> act!({:activate, wrenn, 2}) |> resolve()
    refute on_battlefield?(s, wrenn)
    refute {:cast_with, stone, :retrace} in options(s)
    hand = length(State.hand(s, p))
    s = act!(s, {:cast_with, bolt, :retrace})
    s = s |> act!({:target, {:player, q}}) |> finish()
    assert life(s, q) == 17
    assert length(State.hand(s, p)) == hand - 1
    assert "Lightning Bolt" in graveyard(s, p)
  end
end
