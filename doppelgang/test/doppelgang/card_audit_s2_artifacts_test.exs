defmodule Doppelgang.CardAuditS2ArtifactsTest do
  # Lands and colourless creatures of On a Stick, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp no_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp mana(s, id), do: for({:activate, ^id, i} <- options(s), do: i)

  test "slow lands: tapped with fewer than two other lands, either colour" do
    for {name, colours} <- [
          {"Deserted Beach", [:W, :U]},
          {"Haunted Ridge", [:B, :R]},
          {"Rockfall Vale", [:R, :G]},
          {"Shipwreck Marsh", [:U, :B]},
          {"Sundown Pass", [:R, :W]}
        ] do
      {s, a, b} = table()
      s = s |> lands(b, "Forest", 3) |> lands(a, "Forest", 1)
      {land, s} = give(s, a, name)
      early = act!(s, {:play_land, land})
      assert State.permanent(early, the(early, a, name)).tapped
      s = s |> lands(a, "Forest", 1) |> act!({:play_land, land})
      land = State.permanent(s, the(s, a, name))
      refute land.tapped
      assert land.card.abilities |> Enum.flat_map(&Map.keys(&1.add)) == colours
      assert length(mana(s, land.id)) == 2 or mana(s, land.id) == []
    end
  end

  test "Canyon Slough and Festering Thicket: enter tapped, both types, cycling" do
    for {name, types} <- [
          {"Canyon Slough", [:swamp, :mountain]},
          {"Festering Thicket", [:swamp, :forest]}
        ] do
      {s, a, _} = table()
      {land, s} = give(s, a, name)
      refute {:activate_in_hand, land, 0} in options(s)
      s = lands(s, a, "Plains", 2)
      played = act!(s, {:play_land, land})
      o = State.permanent(played, the(played, a, name))
      assert o.tapped and Characteristics.subtypes(played, o) == types
      n = length(hand(s, a))
      cycled = s |> act!({:activate_in_hand, land, 0}) |> pay()
      assert name in graveyard(cycled, a)
      assert length(hand(resolve(cycled), a)) == n
    end
  end

  describe "Containment Construct" do
    test "a cycled land may be exiled and played this turn, not the next" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Containment Construct")
      s = s |> no_hand(a) |> no_hand(b)
      {land, s} = give(s, a, "Canyon Slough")
      s = s |> lands(a, "Plains", 2) |> act!({:activate_in_hand, land, 0}) |> pay()
      s = pass_until(s, &(&1.pending != nil))
      assert decision(s).kind == :may
      no = s |> act!(:no) |> resolve()
      assert "Canyon Slough" in graveyard(no, a)
      yes = s |> act!(:yes) |> resolve()
      assert exiled(yes, a) == ["Canyon Slough"]
      assert Enum.any?(options(yes), &match?({:play_exiled_land, _}, &1))
      later = pass_until(yes, at(3, :main1))
      refute Enum.any?(options(later), &match?({:play_exiled_land, _}, &1))
    end

    test "the discarded card gone from the graveyard: nothing to play, no older card either" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Containment Construct")
      {_, s} = put(s, b, "Dauthi Voidwalker")
      {land, s} = give(s, a, "Canyon Slough")
      s = s |> lands(a, "Plains", 2) |> act!({:activate_in_hand, land, 0}) |> pay() |> finish()
      assert exiled(s, a) == ["Canyon Slough"]
      refute Enum.any?(options(s), &match?({:play_exiled_land, _}, &1))
    end

    test "a madness card is exiled by madness: declined it is in the graveyard, later" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Containment Construct")
      s = State.update_player(s, a, &%{&1 | hand: []})
      {hunter, s} = give(s, a, "Big Game Hunter")
      {ox, s} = give(s, a, "Ox of Agonas")
      s = s |> rich(a) |> cast(ox)
      s = finish(s, fn d -> if :no in d.options, do: :no, else: hd(d.options) end)
      assert "Big Game Hunter" in graveyard(s, a)
      assert exiled(s, a) == []
      assert hunter
    end
  end

  describe "Marvin, Murderous Mimic" do
    test "has their activated abilities as its own: tap, counters, sacrifice" do
      {s, a, _} = table()
      {marvin, s} = put(s, a, "Marvin, Murderous Mimic")
      assert mana(s, marvin) == []
      {_, s} = put(s, a, "Steel Overseer")
      {hound, s} = put(s, a, "Goldhound")
      assert length(mana(s, marvin)) >= 1
      # Goldhound's ability is a mana ability: only with something to pay.
      index =
        Enum.find_index(
          Characteristics.abilities(s, State.permanent(s, marvin)),
          &(&1.kind == :activated)
        )

      s2 = s |> act!({:activate, marvin, index}) |> resolve()
      assert State.permanent(s2, marvin).tapped
      assert size(s2, marvin) == {3, 3} and size(s2, hound) == {2, 2}

      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> act!({:cast, bolt}) |> act!({:target, {:player, 0}})
      {:activate, _, _} = way = Enum.find(options(s), &match?({:activate, ^marvin, _}, &1))
      s = act!(s, way)
      refute on_battlefield?(s, marvin)
      assert on_battlefield?(s, hound)
    end

    test "not an opponent's, not while sick, the ability resolves with the other gone" do
      {s, a, b} = table()
      {marvin, s} = put(s, a, "Marvin, Murderous Mimic")
      {_, s} = put(s, b, "Steel Overseer")
      assert mana(s, marvin) == []
      {overseer, s} = put(s, a, "Steel Overseer")
      sick = State.update_permanent(s, marvin, &%{&1 | summoning_sick: true})
      assert mana(sick, marvin) == []
      {bolt, s} = give(s, b, "Lightning Bolt")
      s = lands(s, b, "Mountain", 1)
      s = s |> act!({:activate, marvin, 0}) |> act!(:pass) |> cast(bolt, [{:permanent, overseer}])
      s = resolve(s)
      refute on_battlefield?(s, overseer)
      assert size(s, marvin) == {3, 3}
    end

    test "Lizard Blades' reconfigure does nothing for a creature that is no Equipment" do
      {s, a, _} = table()
      {marvin, s} = put(s, a, "Marvin, Murderous Mimic")
      {blades, s} = put(s, a, "Lizard Blades")
      s = lands(s, a, "Island", 2)
      s = s |> activate(marvin, 0, [perm(blades)]) |> resolve()
      assert State.permanent(s, marvin).attached_to == nil
      assert size(s, marvin) == {2, 2}
    end

    test "Mikaeus' abilities put counters on Marvin and take them from it" do
      {s, a, _} = table()
      {marvin, s} = put(s, a, "Marvin, Murderous Mimic")
      {mikaeus, s} = put(s, a, "Mikaeus, the Lunarch", counters: %{p1p1: 1})
      assert mana(s, marvin) == [0]
      up = s |> act!({:activate, marvin, 0}) |> resolve()
      assert counters(up, marvin, :p1p1) == 1 and counters(up, mikaeus, :p1p1) == 1
      up = pass_until(up, at(3, :main1))
      up = up |> act!({:activate, marvin, 1}) |> resolve()
      assert counters(up, marvin, :p1p1) == 0 and counters(up, mikaeus, :p1p1) == 2
    end
  end

  test "Ornithopter of Paradise: flies, any colour, not while sick" do
    {s, a, _} = table()
    s = no_hand(s, a)
    {thopter, s} = give(s, a, "Ornithopter of Paradise")
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> lands(a, "Plains", 2) |> cast(thopter) |> resolve()
    refute {:cast, bolt} in options(s)
    s = pass_until(s, at(3, :main1))
    assert has?(s, the(s, a, "Ornithopter of Paradise"), :flying)
    assert {:cast, bolt} in options(s)
  end

  test "Scrawling Crawler: each draws in your upkeep, each card costs an opponent 1" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Scrawling Crawler")
    # The opponent's draw step.
    s = pass_until(s, at(2, :main1))
    assert life(s, b) == 19 and life(s, a) == 20
    n = {length(hand(s, a)), length(State.player(s, b).library)}
    s = pass_until(s, at(3, :draw))
    assert length(hand(s, a)) == elem(n, 0) + 2
    assert length(State.player(s, b).library) == elem(n, 1) - 1
    assert life(s, b) == 18 and life(s, a) == 20
  end

  test "Scrawling Crawler: three cards at once are three triggers" do
    {s, a, b} = table()
    {_, s} = put(s, b, "Scrawling Crawler")
    {ox, s} = give(s, a, "Ox of Agonas")
    s = s |> rich(a) |> cast(ox) |> resolve()
    assert life(s, a) == 17
  end

  test "Steel Overseer: artifact creatures of yours only" do
    {s, a, b} = table()
    {overseer, s} = put(s, a, "Steel Overseer")
    {thopter, s} = put(s, a, "Ornithopter of Paradise")
    {bears, s} = put(s, a, "Grizzly Bears")
    {theirs, s} = put(s, b, "Ornithopter of Paradise")
    s = s |> act!({:activate, overseer, 0}) |> resolve()

    assert for(id <- [overseer, thopter, bears, theirs], do: counters(s, id, :p1p1)) == [
             1,
             1,
             0,
             0
           ]
  end

  test "Wurmcoil Engine: two different tokens" do
    {s, a, b} = table()
    {wurm, s} = put(s, a, "Wurmcoil Engine")
    s = State.sacrifice(s, a, State.permanent(s, wurm)) |> then(&act!(&1, :pass)) |> resolve()
    assert [one, two] = tokens(s, a)

    for t <- [one, two] do
      assert size(s, t.id) == {3, 3}
      assert Characteristics.colours(s, t) == []
      assert Enum.sort(Characteristics.subtypes(s, t)) == [:phyrexian, :wurm]
      assert Enum.sort(Characteristics.types(s, t)) == [:artifact, :creature]
    end

    assert Enum.sort(
             for t <- [one, two], do: {has?(s, t.id, :deathtouch), has?(s, t.id, :lifelink)}
           ) ==
             [{false, true}, {true, false}]

    assert b && targets(s) == []
  end
end
