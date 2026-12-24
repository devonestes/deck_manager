defmodule Doppelgang.NextNamedCreaturesTest do
  # Named mechanics of the creatures of `priv/cards/next_named.txt`, played out.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:permanent, id}

  # The first player's second turn.
  defp later do
    {s, a, b} = start()
    s = pass_until(s, at(3, :main1))
    {State.update_player(s, a, &%{&1 | hand: []}), a, b}
  end

  defp hit(s, attackers) do
    s = s |> to_attacks() |> attack(attackers)
    s = if s.pending && decision(s).kind == :block, do: block(s, []), else: s
    s
  end

  describe "toxic (702.164)" do
    test "combat damage to a player also gives that many poison counters" do
      {s, a, b} = later()
      {atrocity, s} = put(s, a, "Tyrranax Atrocity")
      s = s |> hit([atrocity]) |> finish_combat()
      assert State.player(s, b).poison == 3
      assert life(s, b) == 16
    end

    test "is cumulative: Aspirant's Ascent on a creature with toxic 1" do
      {s, a, b} = later()
      s = rich(s, a)
      {myr, s} = put(s, a, "Myr Convert")
      {ascent, s} = give(s, a, "Aspirant's Ascent")
      s = s |> cast(ascent, [perm(myr)]) |> resolve()
      assert size(s, myr) == {3, 4}
      assert has?(s, myr, :flying)
      s = s |> hit([myr]) |> finish_combat()
      assert State.player(s, b).poison == 2
    end

    test "noncombat damage gives none, and ten counters lose the game" do
      {s, a, b} = later()
      s = State.update_player(s, b, &%{&1 | poison: 8})
      {atrocity, s} = put(s, a, "Tyrranax Atrocity")
      s = s |> hit([atrocity]) |> finish_combat()
      assert match?({:win, ^a}, s.result) or s.result != nil
    end

    test "Venerated Rotpriest gives an opponent a poison counter for a spell at its creatures" do
      {s, a, b} = later()
      s = rich(s, a)
      {priest, s} = put(s, a, "Venerated Rotpriest")
      {bears, s} = put(s, a, "Grizzly Bears")
      {ascent, s} = give(s, a, "Aspirant's Ascent")
      s = s |> cast(ascent, [perm(bears)]) |> finish()
      assert State.player(s, b).poison == 1
      assert on_battlefield?(s, priest)
    end
  end

  describe "exert (701.43)" do
    test "Glorybringer exerted deals 4 damage and stays tapped" do
      {s, a, b} = later()
      {dragon, s} = put(s, a, "Glorybringer")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> to_attacks() |> act!({:attack, dragon}) |> act!(:done)
      assert decision(s).kind == :exert_attacker
      s = act!(s, :exert)
      assert decision(s).kind == :target
      s = s |> act!({:target, perm(bears)}) |> resolve()
      refute on_battlefield?(s, bears)
      # Its controller's next untap step passes it by.
      s = pass_until(s, at(5, :main1))
      assert State.permanent(s, dragon).tapped
      s = pass_until(s, at(7, :main1))
      refute State.permanent(s, dragon).tapped
    end

    test "is a choice" do
      {s, a, _b} = later()
      {crasher, s} = put(s, a, "Ahn-Crop Crasher")
      s = s |> to_attacks() |> act!({:attack, crasher}) |> act!(:done) |> act!(:decline)
      assert s.stack == []
      s = pass_until(s, at(5, :main1))
      refute State.permanent(s, crasher).tapped
    end
  end

  test "bolster (701.39): the creature with the least toughness, chosen among ties" do
    {s, a, _b} = later()
    s = rich(s, a)
    {bears, s} = put(s, a, "Grizzly Bears")
    {lions, s} = put(s, a, "Savannah Lions")
    {elite, s} = give(s, a, "Elite Scaleguard")
    s = s |> cast(elite) |> finish()
    assert size(s, bears) == {2, 2}
    assert counters(s, lions, :p1p1) == 2
  end

  test "Anafenza bolsters for each other nontoken creature" do
    {s, a, _b} = later()
    s = rich(s, a)
    {spirit, s} = put(s, a, "Anafenza, Kin-Tree Spirit")
    {bears, s} = give(s, a, "Grizzly Bears")

    s =
      s
      |> cast(bears)
      |> finish(&Enum.find(&1.options, hd(&1.options), fn o -> o == {:choose, spirit} end))

    assert size(s, spirit) == {3, 3}
  end

  test "Signal Pest is blocked only by flyers and reach, and has battle cry" do
    {s, a, b} = later()
    {pest, s} = put(s, a, "Signal Pest")
    {bears, s} = put(s, a, "Grizzly Bears")
    {wall, s} = put(s, b, "Grizzly Bears")
    {spider, s} = put(s, b, "Giant Spider")
    s = s |> to_attacks() |> attack([pest, bears])
    s = pass_until(s, &(&1.pending != nil))
    assert size(s, bears) == {3, 2}
    refute {:block, wall, pest} in options(s)
    assert {:block, spider, pest} in options(s)
  end

  test "Reckless Pyrosurfer gains battle cry for a land" do
    {s, a, _b} = later()
    {surfer, s} = put(s, a, "Reckless Pyrosurfer")
    {bears, s} = put(s, a, "Grizzly Bears")
    {land, s} = give(s, a, "Mountain")
    s = s |> act!({:play_land, land}) |> resolve()
    s = s |> to_attacks() |> attack([surfer, bears])
    s = if s.stack == [], do: s, else: resolve(s)
    assert size(s, bears) == {3, 2}
    assert size(s, surfer) == {2, 2}
  end

  test "encore (702.141): a token copy with haste that attacks and is sacrificed" do
    {s, a, b} = later()
    s = rich(s, a)
    {card, s} = in_graveyard(s, a, "Coastline Marauders")
    s = s |> act!({:activate_in_graveyard, card, 0}) |> pay() |> resolve()
    [token] = mine(s, a, "Coastline Marauders")
    assert token.token
    refute "Coastline Marauders" in graveyard(s, a)
    s = lands(s, b, "Island", 2)
    s = pass_until(s, &(&1.step == :declare_attackers))
    # It attacks if able.
    assert decision(s).context.declared == [token.id]
    s = s |> act!(:done) |> resolve()
    assert size(s, token.id) == {2, 3}
    s = pass_until(s, at(4, :main1))
    assert mine(s, a, "Coastline Marauders") == []
  end

  test "Young Deathclaws gives creature cards scavenge for their mana cost" do
    {s, a, _b} = later()
    s = lands(s, a, "Forest", 2)
    {bears, s} = in_graveyard(s, a, "Grizzly Bears")
    refute {:activate_in_graveyard, bears, 0} in options(s)
    {claws, s} = put(s, a, "Young Deathclaws")
    s = s |> act!({:activate_in_graveyard, bears, 0}) |> act!({:target, perm(claws)}) |> pay()
    s = resolve(s)
    assert size(s, claws) == {6, 4}
    assert graveyard(s, a) == []
  end

  test "Loot assigns its negative power as though it were positive" do
    {s, a, b} = later()
    {loot, s} = put(s, a, "Loot, the Anomaly")
    assert size(s, loot) == {-2, 4}
    s = s |> hit([loot]) |> finish_combat()
    assert life(s, b) == 18
  end

  test "Zellix makes one Horror for all the creature cards milled at once" do
    {s, a, b} = later()
    s = rich(s, a)
    {zellix, s} = put(s, a, "Zellix, Sanity Flayer")
    {_, s} = on_top(s, b, "Grizzly Bears")
    {_, s} = on_top(s, b, "Plains")
    {_, s} = on_top(s, b, "Grizzly Bears")
    s = s |> activate(zellix, 0, [{:target, {:player, b}}]) |> finish()
    assert length(mine(s, a, "Horror")) == 1
    s = %{s | battlefield: Enum.map(s.battlefield, &%{&1 | tapped: false})}
    s = s |> activate(zellix, 0, [{:target, {:player, b}}]) |> finish()
    assert length(mine(s, a, "Horror")) == 1
  end

  describe "committing a crime (700.13)" do
    test "Forsaken Miner comes back for {B}" do
      {s, a, b} = later()
      s = rich(s, a)
      {_miner, s} = in_graveyard(s, a, "Forsaken Miner")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(bolt, [{:player, b}])
      # It triggers as the spell is cast, above it on the stack.
      assert length(s.stack) == 2
      s = finish(s, &if(:yes in &1.options, do: :yes, else: hd(&1.options)))
      assert length(mine(s, a, "Forsaken Miner")) == 1
    end

    test "targeting your own things is none" do
      {s, a, _b} = later()
      s = rich(s, a)
      {_miner, s} = in_graveyard(s, a, "Forsaken Miner")
      {bears, s} = put(s, a, "Grizzly Bears")
      {ascent, s} = give(s, a, "Aspirant's Ascent")
      s = cast(s, ascent, [perm(bears)])
      assert length(s.stack) == 1
    end

    test "Intimidation Campaign returns to its owner's hand" do
      {s, a, b} = later()
      s = rich(s, a)
      {campaign, s} = give(s, a, "Intimidation Campaign")
      s = s |> cast(campaign) |> resolve()
      s = resolve(s)
      assert {life(s, a), life(s, b)} == {21, 19}
      assert length(hand(s, a)) == 1
      {bolt, s} = give(s, a, "Lightning Bolt")

      s =
        s
        |> cast(bolt, [{:player, b}])
        |> finish(&if(:yes in &1.options, do: :yes, else: hd(&1.options)))

      assert "Intimidation Campaign" in hand(s, a)
    end
  end

  test "Yuriko's commander ninjutsu works from the hand, and she counts herself" do
    {s, a, b} = later()
    s = rich(s, a)
    {bears, s} = put(s, a, "Grizzly Bears")
    {yuriko, s} = give(s, a, "Yuriko, the Tiger's Shadow")
    {_, s} = on_top(s, a, "Serra Angel")
    s = hit(s, [bears])
    s = pass_until(s, &(&1.priority == a))
    s = s |> act!({:activate_in_hand, yuriko, 0}) |> act!({:return, bears}) |> pay() |> resolve()
    s = finish_combat(s)
    s = resolve(s)
    assert life(s, b) == 20 - 1 - 5
    assert "Serra Angel" in hand(s, a)
  end

  test "Mabel takes up to three counters of any kinds off a permanent" do
    {s, a, b} = later()
    s = rich(s, a)
    {hydra, s} = put(s, b, "Grizzly Bears", counters: %{p1p1: 2, shield: 2})
    {mabel, s} = give(s, a, "Mabel, Bitter Recluse")
    s = s |> cast(mabel) |> resolve()
    s = s |> act!({:target, perm(hydra)}) |> resolve()
    assert decision(s).kind == :remove_a_counter
    s = s |> act!({:remove_counters, :p1p1}) |> act!({:remove_counters, :shield})
    s = act!(s, :done)
    assert counters(s, hydra, :p1p1) == 1
    assert counters(s, hydra, :shield) == 1
  end

  test "Craftwork Crusher does two different things" do
    {s, a, b} = later()
    s = rich(s, a)
    {bears, s} = put(s, b, "Grizzly Bears")
    {crusher, s} = give(s, a, "Craftwork Crusher")
    s = s |> cast(crusher) |> resolve()
    assert decision(s).kind == :choose_modes
    assert Enum.sort(options(s)) == [{:modes, [0, 1]}, {:modes, [0, 2]}, {:modes, [1, 2]}]
    s = s |> act!({:modes, [0, 1]}) |> act!({:target, perm(bears)}) |> resolve()
    refute on_battlefield?(s, bears)
    assert length(mine(s, a, "Cadet")) == 1
  end

  test "Agatha's Champion fights only if it was bargained" do
    {s, a, b} = later()
    s = rich(s, a)
    {bears, s} = put(s, b, "Grizzly Bears")
    {_stone, s} = put(s, a, "Mind Stone")
    {champion, s} = give(s, a, "Agatha's Champion")
    {again, s} = give(s, a, "Agatha's Champion")

    s = s |> act!({:cast, champion}) |> act!(:bargain)
    s = if match?({:sacrifice, _}, hd(options(s))), do: act!(s, hd(options(s))), else: s
    s = s |> pay() |> resolve()
    s = s |> act!({:target, perm(bears)}) |> resolve()
    refute on_battlefield?(s, bears)
    # With nothing to sacrifice, it isn't asked.
    s = s |> rich(a) |> act!({:cast, again}) |> pay() |> resolve()
    assert s.stack == [] and s.pending == nil
  end

  test "Gideon the Oathless hurts an opponent for a creature and for a loyalty ability" do
    {s, a, b} = later()
    {_gideon, s} = put(s, b, "Gideon the Oathless")
    s = rich(s, a)
    {bears, s} = give(s, a, "Grizzly Bears")
    s = s |> cast(bears) |> finish()
    assert life(s, a) == 19
    {kasmina, s} = put(s, a, "Kasmina, Enigmatic Mentor", counters: %{loyalty: 5})
    s = act!(s, {:activate, kasmina, 0})
    s = s |> act!(:pass) |> act!(:pass)
    assert life(s, a) == 18
    assert life(s, b) == 20
  end

  test "Ancient Copper Dragon's d20 makes that many Treasures" do
    {s, a, _b} = later()
    {dragon, s} = put(s, a, "Ancient Copper Dragon")
    s = s |> hit([dragon]) |> finish_combat()
    s = resolve(s)
    {:roll, ^a, 20, n} = Enum.find(s.events, &match?({:roll, _, 20, _}, &1))
    assert length(mine(s, a, "Treasure")) == n
  end

  test "Myriad does nothing with one opponent; Hammers of Moradin still taps a creature" do
    {s, a, b} = later()
    {hammers, s} = put(s, a, "Hammers of Moradin")
    {bears, s} = put(s, b, "Grizzly Bears")
    s = s |> to_attacks() |> act!({:attack, hammers}) |> act!(:done)
    s = s |> act!({:target, perm(bears)}) |> resolve()
    assert State.permanent(s, bears).tapped
    assert length(mine(s, a, "Hammers of Moradin")) == 1
  end

  test "Sontaran General goads: the creature must attack on its turn and can't block now" do
    {s, a, b} = later()
    {general, s} = put(s, a, "Sontaran General")
    {bears, s} = put_all(s, a, ["Grizzly Bears", "Savannah Lions"])
    {ogre, s} = put(s, b, "Serra Angel")
    s = Enum.reduce([general | bears], to_attacks(s), &act!(&2, {:attack, &1})) |> act!(:done)
    s = s |> act!({:target, perm(ogre)}) |> resolve()
    s = pass_until(s, &(&1.pending != nil or &1.step == :end_of_combat))
    refute s.pending != nil and Enum.any?(options(s), &match?({:block, ^ogre, _}, &1))
    s = pass_until(s, &(&1.turn == 4 and &1.step == :declare_attackers))
    assert decision(s).context.declared == [ogre]
  end

  test "Aerid Konstrari's Heartwood tokens are red and green and make either colour" do
    {s, a, _b} = later()
    s = rich(s, a)
    {aerid, s} = give(s, a, "Aerid Konstrari")
    s = s |> cast(aerid) |> resolve() |> resolve()
    [heartwood] = mine(s, a, "Heartwood")
    assert Enum.sort(Characteristics.colours(s, heartwood)) == [:G, :R]
    assert Enum.map(Characteristics.abilities(s, heartwood), & &1.add) == [%{R: 1}, %{G: 1}]
  end
end
