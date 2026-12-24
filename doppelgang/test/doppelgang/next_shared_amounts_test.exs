defmodule Doppelgang.NextSharedAmountsTest do
  # Amounts worked out as an effect resolves or all the time: divided damage among one or
  # two targets, mana spent, a spell's mana value, cards in zones, what's on the battlefield.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  defp perm(id), do: {:target, {:permanent, id}}
  defp pl(p), do: {:target, {:player, p}}

  defp exiled(s, p, name) do
    {id, s} = give(s, p, name)
    card = Enum.find(State.hand(s, p), &(&1.id == id))

    {id,
     State.update_player(
       s,
       p,
       &%{&1 | hand: List.delete(&1.hand, card), exile: [card | &1.exile]}
     )}
  end

  defp bury(s, p, names), do: Enum.reduce(names, s, &(in_graveyard(&2, p, &1) |> elem(1)))

  # The first player's next turn, at its first main phase, whatever triggers on the way.
  defp next_main(s) do
    s |> pass_until(&(&1.turn == 3 and &1.step == :main1)) |> finish()
  end

  describe "damage divided among one or two targets (601.2d)" do
    test "Forked Bolt: one each to two, or both to one; never to none" do
      {s, a, b} = table()
      s = lands(s, a, "Mountain", 1)
      {x, s} = put(s, b, "Elite Vanguard")
      {bolt, s} = give(s, a, "Forked Bolt")
      s = act!(s, {:cast, bolt})
      two = s |> act!(perm(x)) |> act!(pl(b)) |> act!({:divide, 1}) |> pay()
      two = resolve(two)
      refute on_battlefield?(two, x)
      assert life(two, b) == 19

      one = s |> act!(pl(b)) |> act!(:done) |> pay() |> resolve()
      assert life(one, b) == 18
    end

    test "Fire, of Fire // Ice, and Inferno Titan's three among up to three" do
      {s, a, b} = table()
      s = lands(s, a, "Mountain", 2)
      {fire, s} = give(s, a, "Fire")
      s = s |> act!({:cast, fire}) |> act!(pl(b)) |> act!(:done) |> pay() |> resolve()
      assert life(s, b) == 18

      {s, a, b} = table()
      s = lands(s, a, "Mountain", 6)
      {[x, y], s} = put_all(s, b, ["Elite Vanguard", "Grizzly Bears"])
      {titan, s} = give(s, a, "Inferno Titan")
      s = s |> cast(titan) |> resolve()
      s = s |> act!(perm(x)) |> act!(perm(y)) |> act!(pl(b))
      s = s |> act!({:divide, 1}) |> act!({:divide, 1}) |> resolve()
      refute on_battlefield?(s, x)
      assert on_battlefield?(s, y) and life(s, b) == 19
    end
  end

  describe "what a spell cost" do
    test "Chrome Host Seedshark incubates the mana value of the spell cast" do
      {s, a, _} = table()
      s = lands(s, a, "Island", 3)
      {_, s} = put(s, a, "Chrome Host Seedshark")
      {spell, s} = give(s, a, "Divination")
      s = s |> cast(spell) |> finish()
      assert [token] = mine(s, a, "Incubator")
      assert token.counters[:p1p1] == 3
    end

    test "Spell Swindle makes a Treasure for each mana of the countered spell's value" do
      {s, a, b} = table()
      s = s |> lands(a, "Island", 3) |> lands(b, "Island", 5)
      {div, s} = give(s, a, "Divination")
      {swindle, s} = give(s, b, "Spell Swindle")
      s = s |> cast(div) |> act!(:pass)
      s = s |> act!({:cast, swindle}) |> then(&act!(&1, hd(options(&1)))) |> pay() |> resolve()
      assert length(mine(s, b, "Treasure")) == 3
      assert "Divination" in graveyard(s, a)
    end

    test "Shantotto grows by the mana spent, and draws for four or more" do
      {s, a, _} = table()
      s = lands(s, a, "Island", 7)
      {sh, s} = put(s, a, "Shantotto, Tactician Magician")
      {three, s} = give(s, a, "Divination")
      {four, s} = give(s, a, "Memory Deluge")
      before = length(State.hand(s, a))
      s = s |> cast(three) |> finish()
      assert size(s, sh) == {3, 4}
      # Divination's two cards, and none from Shantotto.
      assert length(State.hand(s, a)) == before - 1 + 2
      s = s |> cast(four) |> act!(:pass)
      # Shantotto's ability has resolved: +4/+0 more and a card.
      s = if s.pending, do: s, else: pass_until(s, &(length(&1.stack) == 1 or &1.pending != nil))
      assert size(s, sh) == {7, 4}
      assert length(State.hand(s, a)) == before - 2 + 2 + 1
    end

    test "Memory Deluge looks at as many cards as mana was spent: seven with flashback" do
      {s, a, _} = table()
      s = lands(s, a, "Island", 7)
      {deluge, s} = give(s, a, "Memory Deluge")
      s = s |> cast(deluge) |> resolve()
      assert length(decision(s).context.cards) == 4

      {s, a, _} = table()
      s = lands(s, a, "Island", 7)
      {deluge, s} = in_graveyard(s, a, "Memory Deluge")
      s = s |> act!({:flashback, deluge}) |> pay() |> resolve()
      assert length(decision(s).context.cards) == 7
      before = length(State.hand(s, a))
      s = finish(s)
      assert length(State.hand(s, a)) == before + 2
    end
  end

  describe "cards in zones" do
    test "Ill-Timed Explosion deals the greatest mana value discarded to each creature" do
      {s, a, b} = table()
      s = s |> lands(a, "Island", 2) |> lands(a, "Mountain", 2)
      s = State.update_player(s, a, &%{&1 | hand: []})
      {[big, small], s} = put_all(s, b, ["Colossal Dreadmaw", "Grizzly Bears"])
      {x, s} = give(s, a, "Divination")
      {y, s} = give(s, a, "Colossal Dreadmaw")
      # The two cards drawn are Plains: to discard a spell of value 3 and a creature of 6.
      {spell, s} = give(s, a, "Ill-Timed Explosion")
      s = s |> cast(spell) |> resolve() |> act!(:yes)
      s = s |> act!({:discard, x}) |> act!({:discard, y}) |> finish()
      refute on_battlefield?(s, small)
      refute on_battlefield?(s, big)
    end

    test "Crackling Drake counts instants and sorceries you own in exile and your graveyard" do
      {s, a, b} = table()
      {drake, s} = put(s, a, "Crackling Drake")
      assert size(s, drake) == {0, 4}
      s = bury(s, a, ["Divination", "Lightning Bolt", "Grizzly Bears"])
      {_, s} = exiled(s, a, "Doom Blade")
      {_, s} = exiled(s, b, "Doom Blade")
      s = bury(s, b, ["Divination"])
      assert size(s, drake) == {3, 4}
    end

    test "Huskburster Swarm costs {1} less for each creature card you own there" do
      {s, a, _} = table()
      s = lands(s, a, "Swamp", 5)
      {swarm, s} = give(s, a, "Huskburster Swarm")
      refute {:cast, swarm} in options(s)
      s = bury(s, a, ["Grizzly Bears", "Elite Vanguard", "Divination"])
      refute {:cast, swarm} in options(s)
      {_, s} = exiled(s, a, "Colossal Dreadmaw")
      s = s |> cast(swarm) |> resolve()
      assert [_] = mine(s, a, "Huskburster Swarm")
    end

    test "Dark Matter Manipulator gets +2/+0 for every whole seven cards in your graveyard" do
      {s, a, _} = table()
      {m, s} = put(s, a, "Dark Matter Manipulator")
      s = bury(s, a, List.duplicate("Plains", 6))
      assert size(s, m) == {1, 2}
      s = bury(s, a, ["Plains"])
      assert size(s, m) == {3, 2}
      s = bury(s, a, List.duplicate("Plains", 7))
      assert size(s, m) == {5, 2}
    end

    test "Exdeath transforms with six permanent cards; Neo Exdeath is as strong as there are" do
      {s, a, _} = table()
      {ex, s} = put(s, a, "Exdeath, Void Warlock")
      s = bury(s, a, List.duplicate("Plains", 5) ++ ["Divination"])
      s = pass_until(s, &(&1.turn == 2))
      assert State.permanent(s, ex).card.name == "Exdeath, Void Warlock"
      s = bury(s, a, ["Grizzly Bears", "Divination"])
      s = pass_until(s, &(&1.turn == 4))
      assert State.permanent(s, ex).card.name == "Neo Exdeath, Dimension's End"
      permanents = Enum.count(State.player(s, a).graveyard, &Doppelgang.Card.permanent?(&1.card))
      assert permanents >= 6 and size(s, ex) == {permanents, 3}
    end

    test "Summon: Esper Ramuh deals the noncreature, nonland cards in your graveyard" do
      {s, a, b} = table()
      s = lands(s, a, "Mountain", 4)
      {wurm, s} = put(s, b, "Colossal Dreadmaw")
      s = bury(s, a, ["Divination", "Lightning Bolt", "Ornithopter", "Plains", "Grizzly Bears"])
      {ramuh, s} = give(s, a, "Summon: Esper Ramuh")
      s = s |> cast(ramuh) |> resolve() |> act!(perm(wurm)) |> resolve()
      # Two of them: the artifact creature and the land aren't counted.
      assert State.permanent(s, wurm).damage == 2
    end
  end

  describe "what's on the battlefield" do
    test "Jumbo Cactuar's 10,000 Needles" do
      {s, a, b} = table()
      {c, s} = put(s, a, "Jumbo Cactuar")
      s = s |> to_attacks() |> attack([c])
      assert size(s, c) == {10_000, 7}
      assert s |> finish_combat() |> life(b) <= 0
    end

    test "Butch DeLoria gets +1/+1 for each other Rogue and/or Snake; his counter makes one" do
      {s, a, b} = table()
      s = lands(s, a, "Swamp", 2)
      {butch, s} = put(s, a, "Butch DeLoria, Tunnel Snake")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> activate(butch, 0, [perm(bears)]) |> resolve()
      assert has?(s, bears, :menace)
      assert :rogue in Doppelgang.Characteristics.subtypes(s, State.permanent(s, bears))
      s = s |> to_attacks() |> attack([butch]) |> finish()
      assert size(s, butch) == {3, 3}
      assert life(finish_combat(s), b) == 17
    end

    test "Karn draws a card for each color among your other artifacts" do
      {s, a, _} = table()
      s = rich(s, a, 2)

      {_, s} =
        put_all(s, a, ["Ornithopter", "Baleful Strix", "Molten Gatekeeper", "Grizzly Bears"])

      {karn, s} = give(s, a, "Karn, Gilded Guardian")
      before = length(State.hand(s, a))
      s = s |> cast(karn) |> finish()
      # Blue, black and red: the Bears aren't an artifact, and Karn isn't another.
      assert length(State.hand(s, a)) == before - 1 + 3
    end

    test "Phyrexian Swarmlord makes an Insect for each poison counter your opponents have" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Phyrexian Swarmlord")

      s =
        s
        |> State.update_player(b, &%{&1 | poison: 2})
        |> State.update_player(a, &%{&1 | poison: 5})

      s = s |> pass_until(&(&1.turn == 3 and &1.step == :upkeep and &1.stack != [])) |> finish()
      assert [one, _] = mine(s, a, "Phyrexian Insect")
      assert :infect in one.card.keywords
    end

    test "Barret Wallace deals the equipped creatures you control to the defending player" do
      {s, a, b} = table()
      {barret, s} = put(s, a, "Barret Wallace")
      {bears, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, a, "Bonesplitter", attached_to: barret)
      {_, s} = put(s, a, "Bonesplitter", attached_to: bears)
      {_, s} = put(s, a, "Bonesplitter", attached_to: bears)
      s = s |> to_attacks() |> attack([barret]) |> finish()
      assert life(s, b) == 18
    end

    test "Item Shopkeep gives an attacking equipped creature menace" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Item Shopkeep")
      {bears, s} = put(s, a, "Grizzly Bears")
      {plain, s} = put(s, a, "Elite Vanguard")
      {_, s} = put(s, a, "Bonesplitter", attached_to: bears)
      s = s |> to_attacks() |> attack([bears, plain])
      assert perm(bears) in options(s)
      refute perm(plain) in options(s)
      s = s |> act!(perm(bears)) |> finish()
      assert has?(s, bears, :menace)
    end

    test "Noise Marine deals the spells you've cast this turn, itself among them" do
      {s, a, b} = table()
      s = s |> lands(a, "Mountain", 6)
      {bolt, s} = give(s, a, "Lightning Bolt")
      {marine, s} = give(s, a, "Noise Marine")
      s = s |> cast(bolt, [{:player, b}]) |> resolve()

      s =
        s
        |> cast(marine)
        |> finish(fn d -> Enum.find(d.options, &(&1 == pl(b))) || hd(d.options) end)

      assert life(s, b) == 20 - 3 - 2
    end

    test "General Marhault Elsdragon: +3/+3 for each creature blocking it" do
      {s, a, b} = table()
      {_, s} = put(s, a, "General Marhault Elsdragon")
      {bears, s} = put(s, a, "Grizzly Bears")
      {[x, y], s} = put_all(s, b, ["Elite Vanguard", "Elite Vanguard"])
      s = s |> to_attacks() |> attack([bears]) |> block([{x, bears}, {y, bears}]) |> finish()
      assert size(s, bears) == {8, 8}
    end

    test "Slash of Light: creatures you control plus Equipment you control" do
      {s, a, b} = table()
      s = lands(s, a, "Plains", 2)
      {_, s} = put_all(s, a, ["Grizzly Bears", "Elite Vanguard", "Bonesplitter"])
      {wurm, s} = put(s, b, "Colossal Dreadmaw")
      {slash, s} = give(s, a, "Slash of Light")
      s = s |> cast(slash, [{:permanent, wurm}]) |> resolve()
      assert State.permanent(s, wurm).damage == 3
    end

    test "Summon: Bahamut's Mega Flare: the total mana value of your other permanents" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Summon: Bahamut", counters: %{lore: 3})
      {_, s} = put_all(s, a, ["Grizzly Bears", "Colossal Dreadmaw", "Plains"])
      s = next_main(s)
      assert life(s, b) == 20 - 2 - 6
    end
  end

  describe "counters equal to an amount" do
    test "Galuf's Final Act: as it dies, its power in +1/+1 counters on a creature" do
      {s, a, b} = table()
      s = s |> lands(a, "Forest", 2) |> lands(a, "Mountain", 1)
      {bears, s} = put(s, a, "Grizzly Bears")
      {other, s} = put(s, a, "Elite Vanguard")
      {act, s} = give(s, a, "Galuf's Final Act")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(act, [{:permanent, bears}]) |> resolve()
      assert size(s, bears) == {3, 2}
      s = s |> cast(bolt, [{:permanent, bears}]) |> resolve()
      s = s |> act!(perm(other)) |> finish()
      assert counters(s, other, :p1p1) == 3
      assert life(s, b) == 20
    end

    test "Jenova: its power in counters, a Mutant, whose death in your turn draws its power" do
      {s, a, _} = table()
      s = lands(s, a, "Mountain", 1)
      {_, s} = put(s, a, "Jenova, Ancient Calamity")
      {bears, s} = put(s, a, "Grizzly Bears")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = pass_until(s, &(decision(&1).kind == :target))
      s = s |> act!(perm(bears)) |> finish()
      assert counters(s, bears, :p1p1) == 1
      assert :mutant in Doppelgang.Characteristics.subtypes(s, State.permanent(s, bears))
      before = length(State.hand(s, a))
      s = s |> cast(bolt, [{:permanent, bears}]) |> finish()
      assert length(State.hand(s, a)) == before - 1 + 3
    end
  end
end
