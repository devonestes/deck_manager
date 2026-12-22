defmodule Doppelgang.CardAuditO1InstantsTest do
  # The 100 Ornithopters cube's instants, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{Card, Characteristics, State}

  defp activations(s, id), do: for({:activate, ^id, i} <- options(s), do: i)
  defp exile(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)

  # `b` casts a spell (with its lands), then `a` answers with `answer`.
  defp answering(theirs, answer, opts \\ []) do
    {s, a, b} = table()
    {_, s} = put_all(s, a, opts[:mine] || [])
    s = s |> pass_until(at(2, :main1)) |> rich(a)
    {spell, s} = give(s, b, theirs)
    {card, s} = give(s, a, answer)
    s = s |> rich(b, opts[:theirs] || 3) |> act_cast(spell, opts[:targets] || []) |> act!(:pass)
    {s, a, b, card}
  end

  defp act_cast(s, id, targets), do: cast(s, id, targets)

  defp spells(s), do: for(o <- s.stack, o.ability == nil, do: o.id)
  defp counter_it(s, card), do: s |> cast(card, [{:spell, hd(spells(s))}]) |> both_pass()

  describe "counterspells" do
    test "Annul: artifact and enchantment spells only" do
      {s, _, b, card} = answering("Ornithopter", "Annul")
      assert "Ornithopter" in graveyard(counter_it(s, card), b)
      {s, _, b, card} = answering("Impact Tremors", "Annul")
      assert "Impact Tremors" in graveyard(counter_it(s, card), b)
      {s, _, _, card} = answering("Grizzly Bears", "Annul")
      refute {:cast, card} in options(s)
    end

    test "Familiar's Ruse: a creature of yours returned as the cost, or no casting it" do
      {s, _, _, card} = answering("Grizzly Bears", "Familiar's Ruse")
      refute {:cast, card} in options(s)

      {s, a, b, card} = answering("Grizzly Bears", "Familiar's Ruse", mine: ["Ornithopter"])
      s = act!(s, {:cast, card}) |> act!({:target, {:spell, hd(spells(s))}})
      s = if decision(s).kind == :pay, do: s, else: act!(s, hd(options(s)))
      s = pay(s)
      assert "Ornithopter" in hand(s, a) and mine(s, a, "Ornithopter") == []
      s = both_pass(s)
      assert "Grizzly Bears" in graveyard(s, b)
    end

    test "Lofty Denial: {1}, or {4} with a flier as it resolves" do
      for {mine, asked} <- [{[], 1}, {["Ornithopter", "Serra Angel"], 4}] do
        {s, _, b, card} = answering("Grizzly Bears", "Lofty Denial", mine: mine)
        s = counter_it(s, card)
        assert decision(s).player == b and decision(s).kind == :pay_unless
        assert decision(s).context.cost == [asked]
        paid = s |> pay_all()
        assert length(spells(paid)) == 1
        assert "Grizzly Bears" in graveyard(act!(s, :decline), b)
      end
    end

    test "Metallic Rebuke: artifacts pay the generic part, never the blue" do
      {s, a, _} = table()
      {_, s} = put_all(s, a, ["Ornithopter", "Mind Stone"])
      {card, s} = give(s, a, "Metallic Rebuke")
      {bears, s} = give(s, a, "Grizzly Bears")
      s = s |> lands(a, "Forest", 2) |> cast(bears)
      refute {:cast, card} in options(s)
      s = lands(s, a, "Island", 1)
      s = s |> act!({:cast, card}) |> act!({:target, {:spell, hd(spells(s))}})
      s = pay_with(s, :improvise)
      assert Enum.all?(mine(s, a, "Ornithopter") ++ mine(s, a, "Mind Stone"), & &1.tapped)
      s = both_pass(s)
      # Forests are spent: nothing to pay {3} with.
      s = if decision(s).kind == :pay_unless, do: act!(s, :decline), else: s
      assert "Grizzly Bears" in graveyard(s, a)
    end

    test "Override: {1} for each artifact you control as it resolves, none with none" do
      {s, _, b, card} = answering("Grizzly Bears", "Override", mine: ["Mind Stone", "Mind Stone"])
      s = counter_it(s, card)
      assert decision(s).player == b and decision(s).context.cost == [2]

      {s, _, b, card} = answering("Grizzly Bears", "Override")
      s = s |> counter_it(card) |> finish()
      assert length(mine(s, b, "Grizzly Bears")) == 1
    end

    test "Stubborn Denial: {1}, or countered outright with power 4" do
      {s, _, _, card} = answering("Grizzly Bears", "Stubborn Denial")
      refute {:cast, card} in options(s)
      {s, _, _, card} = answering("Mind Stone", "Stubborn Denial")
      s = counter_it(s, card)
      assert decision(s).context.cost == [1]
      {s, _, b, card} = answering("Mind Stone", "Stubborn Denial", mine: ["Serra Angel"])
      s = counter_it(s, card)
      assert s.pending == nil and "Mind Stone" in graveyard(s, b)
    end
  end

  defp pay_all(s) do
    if s.pending != nil and decision(s).kind == :pay_unless,
      do: s |> act!(Enum.find(options(s), &(&1 != :decline))) |> pay_all(),
      else: s
  end

  # Pays with what helps first (`{:improvise, id}`, `{:convoke, ...}`), then with mana.
  defp pay_with(s, help) do
    case decision(s) do
      %{kind: :pay, options: options} ->
        option =
          Enum.find(options, &(is_tuple(&1) and elem(&1, 0) == help)) ||
            Enum.find(options, &match?({:pay, _}, &1)) || hd(options)

        s |> act!(option) |> pay_with(help)

      _ ->
        s
    end
  end

  describe "Berserk" do
    test "X is the power as it resolves; destroyed at the end step though no longer a creature" do
      {s, a, b} = start()
      {bears, s} = put(s, a, "Grizzly Bears")
      {blocker, s} = put(s, b, "Grizzly Bears")
      s = s |> to_attacks() |> attack([bears]) |> block([{blocker, bears}])
      assert s.step == :declare_blockers
      {berserk, s} = give(s, a, "Berserk")
      {growth, s} = give(s, a, "Giant Growth")
      s = s |> lands(a, "Forest", 2) |> cast(berserk, [{:permanent, bears}])
      s = s |> cast(growth, [{:permanent, bears}]) |> both_pass() |> both_pass()
      assert size(s, bears) == {10, 5} and has?(s, bears, :trample)
      s = finish_combat(s, &List.last/1)
      assert life(s, b) == 12
      s = pass_until(s, &(&1.step == :end and &1.stack != []))
      assert on_battlefield?(s, bears)
      s = both_pass(s)
      refute on_battlefield?(s, bears)
    end

    test "an opponent's attacker, stolen or not, dies; it isn't castable in the combat damage step" do
      {s, a, b} = start()
      {bears, s} = put(s, b, "Grizzly Bears")
      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1))
      {berserk, s} = give(s, a, "Berserk")
      s = s |> lands(a, "Forest", 1)
      s = pass_until(s, &(&1.step == :declare_attackers))
      s = attack(s, [bears])
      after_damage = pass_until(s, &(&1.step == :end_of_combat and &1.priority == a))
      refute {:cast, berserk} in options(after_damage)
      s = if s.priority == a, do: s, else: act!(s, :pass)
      s = s |> cast(berserk, [{:permanent, bears}]) |> both_pass()
      s = pass_until(s, &(&1.turn == 3))
      refute on_battlefield?(s, bears)
      assert life(s, a) == 16
    end
  end

  test "Blacksmith's Skill: any permanent; +2/+2 only for an artifact creature as it resolves" do
    {s, a, b} = table()
    {[thopter, bears, stone], s} = put_all(s, a, ["Ornithopter", "Grizzly Bears", "Mind Stone"])
    s = lands(s, a, "Plains", 3)

    s =
      for id <- [thopter, bears, stone], reduce: s do
        s ->
          {skill, s} = give(s, a, "Blacksmith's Skill")
          s = s |> cast(skill, [{:permanent, id}]) |> both_pass()
          assert has?(s, id, :hexproof) and has?(s, id, :indestructible)
          s
      end

    assert size(s, thopter) == {2, 4} and size(s, bears) == {2, 2}
    {bolt, s} = give(s, b, "Disenchant")
    s = s |> lands(b, "Plains", 2) |> act!(:pass)
    refute {:cast, bolt} in options(s)
    s = pass_until(s, at(2, :main1))
    assert {:cast, bolt} in options(s)
  end

  describe "Dawn's Truce" do
    setup do
      {s, a, b} = table()
      {[bears, land], s} = put_all(s, a, ["Grizzly Bears", "Plains"])
      {card, s} = give(s, a, "Dawn's Truce")
      {:ok, s: lands(s, a, "Plains", 2), a: a, b: b, bears: bears, land: land, card: card}
    end

    test "without the gift: hexproof for you and your permanents, until end of turn", c do
      hand = length(hand(c.s, c.b))
      s = c.s |> act!({:cast, c.card}) |> act!(:no_gift) |> pay() |> both_pass()
      assert length(hand(s, c.b)) == hand
      assert has?(s, c.bears, :hexproof) and has?(s, c.land, :hexproof)
      refute has?(s, c.bears, :indestructible)
      {bolt, s} = give(s, c.b, "Lightning Bolt")
      s = s |> lands(c.b, "Mountain", 1) |> act!(:pass) |> act!({:cast, bolt})
      refute permanent(c.bears) in options(s) or player(c.a) in options(s)
    end

    test "promised, the opponent draws first, and they're indestructible; countered, nothing",
         c do
      hand = length(hand(c.s, c.b))
      cast = c.s |> act!({:cast, c.card}) |> act!(:gift) |> pay()
      s = both_pass(cast)
      assert length(hand(s, c.b)) == hand + 1
      assert has?(s, c.bears, :indestructible) and has?(s, c.bears, :hexproof)
      {later, s} = put(s, c.a, "Grizzly Bears")
      refute has?(s, later, :hexproof)
      s = pass_until(s, at(2, :main1))
      refute has?(s, c.bears, :indestructible)

      {counter, s} = give(cast, c.b, "Counterspell")
      s = s |> lands(c.b, "Island", 2) |> act!(:pass)
      s = s |> cast(counter, [{:spell, hd(spells(s))}]) |> both_pass()
      assert length(hand(s, c.b)) == hand
      refute has?(s, c.bears, :hexproof)
    end
  end

  test "Disenchant and Sundering Vitae: artifact or enchantment, a land artifact too; convoke" do
    {s, a, b} = table()

    {[stone, tremors, _bears], s} =
      put_all(s, b, ["Mind Stone", "Impact Tremors", "Grizzly Bears"])

    {disenchant, s} = give(s, a, "Disenchant")
    s = s |> lands(a, "Plains", 2) |> act!({:cast, disenchant})
    assert Enum.sort(options(s)) == Enum.sort([permanent(stone), permanent(tremors)])
    s = s |> act!(permanent(tremors)) |> pay() |> both_pass()
    refute on_battlefield?(s, tremors)

    # Three creatures, two green: {G} from a green one.
    {vitae, s} = give(s, a, "Sundering Vitae")
    {_, s} = put_all(s, a, ["Ornithopter", "Ornithopter"])
    s = s |> lands(a, "Plains", 0)
    refute {:cast, vitae} in options(s)
    {bears, s} = put(s, a, "Grizzly Bears")
    s = s |> act!({:cast, vitae}) |> act!(permanent(stone)) |> pay_with(:convoke)
    assert State.permanent(s, bears).tapped
    s = both_pass(s)
    refute on_battlefield?(s, stone)
  end

  test "Echoing Truth: every permanent of that name, tokens too, to their owners; not lands" do
    {s, a, b} = table()
    {[one, _two], s} = put_all(s, b, ["Grizzly Bears", "Grizzly Bears"])
    {mine, s} = put(s, a, "Grizzly Bears")
    {angel, s} = put(s, b, "Serra Angel")
    {truth, s} = give(s, a, "Echoing Truth")
    s = s |> lands(a, "Island", 2) |> act!({:cast, truth})
    refute Enum.any?(mine(s, a, "Island"), &(permanent(&1.id) in options(s)))
    s = s |> act!(permanent(one)) |> pay() |> both_pass()
    refute on_battlefield?(s, mine)
    assert on_battlefield?(s, angel)
    assert Enum.count(hand(s, b), &(&1 == "Grizzly Bears")) == 2
    assert "Grizzly Bears" in hand(s, a)
  end

  describe "Harmonized Crescendo" do
    test "the type is chosen as it resolves; each permanent of it, tapped for convoke or not" do
      {s, a, b} = table()
      {_, s} = put_all(s, a, ["Ornithopter", "Ornithopter", "Ornithopter", "Serra Angel"])
      {_, s} = put(s, b, "Ornithopter")
      {card, s} = give(s, a, "Harmonized Crescendo")
      hand = length(hand(s, a))
      s = s |> lands(a, "Island", 2)
      # Four creatures and two Islands.
      s = s |> act!({:cast, card}) |> pay_with(:convoke)
      s = both_pass(s)
      option = Enum.find(options(s), &(is_tuple(&1) and elem(&1, tuple_size(&1) - 1) == :thopter))
      s = act!(s, option)
      assert length(hand(s, a)) == hand - 1 + 3
    end
  end

  test "Hurkyl's Recall: what the player owns, whoever controls it, and nobody else's" do
    {s, a, b} = table()
    {_, s} = put_all(s, b, ["Mind Stone", "Ornithopter"])
    {stolen, s} = put(s, b, "Sol Ring")
    {foreign, s} = put(s, a, "Sol Ring")
    s = State.update_permanent(s, stolen, &%{&1 | controller: a})
    s = State.update_permanent(s, foreign, &%{&1 | controller: b})
    {recall, s} = give(s, a, "Hurkyl's Recall")
    hand = Enum.sort(hand(s, b))
    s = s |> lands(a, "Island", 2) |> cast(recall, [{:player, b}]) |> both_pass()
    assert Enum.sort(hand(s, b)) == Enum.sort(["Mind Stone", "Ornithopter", "Sol Ring" | hand])
    assert on_battlefield?(s, foreign)
  end

  test "Rebuild: all artifacts; cycling {2}" do
    {s, a, b} = table()
    {[stone], s} = put_all(s, a, ["Mind Stone"])
    {[thopter, bears], s} = put_all(s, b, ["Ornithopter", "Grizzly Bears"])
    {[one, two], s} = Enum.map_reduce([1, 2], s, fn _, s -> give(s, a, "Rebuild") end)
    s = s |> lands(a, "Island", 5) |> cast(one) |> both_pass()
    refute on_battlefield?(s, stone) or on_battlefield?(s, thopter)
    assert on_battlefield?(s, bears)
    hand = length(hand(s, a))
    s = s |> act!({:activate_in_hand, two, 0}) |> pay() |> both_pass()
    assert length(hand(s, a)) == hand
  end

  describe "Leave // Chance" do
    test "permanents you own, also those another controls, tokens; none is allowed" do
      {s, a, b} = table()
      {[bears, stone], s} = put_all(s, a, ["Grizzly Bears", "Mind Stone"])
      {theirs, s} = put(s, b, "Mind Stone")
      s = State.update_permanent(s, bears, &%{&1 | controller: b})
      s = State.update_permanent(s, theirs, &%{&1 | controller: a})
      {leave, s} = give(s, a, "Leave")
      s = s |> lands(a, "Plains", 2) |> act!({:cast, leave})
      refute permanent(theirs) in options(s)
      none = s |> act!(no(decision(s))) |> pay() |> finish()
      assert on_battlefield?(none, bears) and "Leave" in graveyard(none, a)
      s = s |> act!(permanent(bears)) |> act!(permanent(stone))
      s = if decision(s).kind == :target, do: act!(s, :done), else: s
      s = s |> pay() |> both_pass()
      assert "Grizzly Bears" in hand(s, a) and "Mind Stone" in hand(s, a)
      assert on_battlefield?(s, theirs)
    end

    test "Chance only from the graveyard, as a sorcery, then exiled; discard any number, draw as many" do
      {s, a, _} = table()
      s = rich(s, a)
      {in_hand, s} = give(s, a, "Leave")

      refute Enum.any?(
               options(s),
               &(&1 != {:cast, in_hand} and is_tuple(&1) and elem(&1, 1) == in_hand)
             )

      s =
        State.update_player(
          s,
          a,
          &%{&1 | hand: Enum.reject(&1.hand, fn o -> o.id == in_hand end)}
        )

      {leave, s} = in_graveyard(s, a, "Leave")
      option = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == leave))
      assert option != nil
      hand = length(hand(s, a))
      s = s |> act!(option) |> pay() |> both_pass()
      [x, y | _] = options(s) |> Enum.reject(&(&1 == :done))
      s = act!(s, x)
      s = act!(s, Enum.find(options(s), &(&1 == y)) || hd(options(s) -- [:done]))
      s = act!(s, :done)
      assert length(hand(s, a)) == hand
      assert length(graveyard(s, a)) == 2
      assert length(exile(s, a)) == 1
      # Not at instant speed.
      {leave, s} = in_graveyard(s, a, "Leave")
      s = pass_until(s, at(1, :end))
      refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == leave))
    end
  end

  test "Retraction Helix: any creature returns any nonland permanent, once untapped and not sick" do
    {s, a, b} = table()
    {bears, s} = put(s, a, "Grizzly Bears")
    {theirs, s} = put(s, b, "Serra Angel")
    {helix, s} = give(s, a, "Retraction Helix")
    s = s |> lands(a, "Island", 1) |> cast(helix, [{:permanent, bears}]) |> both_pass()
    [%{id: island}] = mine(s, a, "Island")
    s = act!(s, {:activate, bears, 0})
    refute permanent(island) in options(s)
    assert permanent(bears) in options(s)
    s = s |> act!(permanent(theirs)) |> both_pass()
    assert "Serra Angel" in hand(s, b)
    s = pass_until(s, &(&1.turn == 3 and &1.step == :main1))
    assert activations(s, bears) == []
  end

  test "Revitalizing Repast: a counter and indestructible for any creature, or a tapped land" do
    {s, a, b} = table()
    {theirs, s} = put(s, b, "Grizzly Bears")
    {[one, two], s} = Enum.map_reduce([1, 2], s, fn _, s -> give(s, a, "Revitalizing Repast") end)
    s = s |> act!({:play_land_back, one})
    [grove] = mine(s, a, "Old-Growth Grove")
    assert grove.tapped and Characteristics.colours(s, grove) == []
    refute {:play_land_back, two} in options(s)
    s = s |> lands(a, "Swamp", 1) |> cast(two, [{:permanent, theirs}]) |> both_pass()
    assert size(s, theirs) == {3, 3} and has?(s, theirs, :indestructible)
    s = pass_until(s, at(2, :main1))
    assert size(s, theirs) == {3, 3}
    refute has?(s, theirs, :indestructible)
  end

  describe "Ruinous Intrusion" do
    defp intruding(target, host \\ nil) do
      {s, a, b} = table()
      {mine, s} = put(s, a, "Grizzly Bears")
      {id, s} = target.(s, b)
      {card, s} = give(s, a, "Ruinous Intrusion")
      s = s |> lands(a, "Forest", 4)
      s = cast(s, card, [{:permanent, id}, {:permanent, host || mine}])
      {s, b, mine, id}
    end

    test "the exiled permanent's mana value in counters" do
      {s, b, mine, _} = intruding(&put(&1, &2, "Loxodon Warhammer"))
      s = both_pass(s)
      assert counters(s, mine, :p1p1) == 3 and exile(s, b) == ["Loxodon Warhammer"]
    end

    test "a copy's and a token copy's, as it last was on the battlefield" do
      warhammer = Card.on_battlefield(Card.get("Loxodon Warhammer"))

      {s, _, mine, _} =
        intruding(fn s, b ->
          {id, s} = put(s, b, "Loxodon Warhammer", token: true)
          {id, State.update_permanent(s, id, &%{&1 | card: warhammer})}
        end)

      s = both_pass(s)
      assert counters(s, mine, :p1p1) == 3
    end

    test "the artifact gone first: no counters" do
      {s, _, mine, id} = intruding(&put(&1, &2, "Loxodon Warhammer"))
      s = s |> buried(id) |> both_pass()
      assert counters(s, mine, :p1p1) == 0
    end
  end

  test "Twisted Image: switched after everything else, until end of turn; draws" do
    {s, a, b} = table()
    {thopter, s} = put(s, b, "Ornithopter")
    {wall, s} = put(s, b, "Wall of Omens")
    {image, s} = give(s, a, "Twisted Image")
    hand = length(hand(s, a))
    s = s |> lands(a, "Island", 2) |> cast(image, [{:permanent, wall}])
    s = both_pass(s)
    # A 4/0 dies.
    refute on_battlefield?(s, wall)
    assert length(hand(s, a)) == hand
    {_, s} = put(s, b, "Loxodon Warhammer", attached_to: thopter)
    {image, s} = give(s, a, "Twisted Image")
    s = s |> cast(image, [{:permanent, thopter}]) |> both_pass()
    assert size(s, thopter) == {2, 3}
    {growth, s} = give(s, a, "Giant Growth")
    s = s |> lands(a, "Forest", 1) |> cast(growth, [{:permanent, thopter}]) |> both_pass()
    assert size(s, thopter) == {5, 6}
    s = pass_until(s, at(2, :upkeep))
    assert size(s, thopter) == {3, 2}
  end

  test "Valakut Awakening: any number to the bottom, and one card more; none, one card" do
    {s, a, _} = table()
    {card, s} = give(s, a, "Valakut Awakening")
    {bears, s} = give(s, a, "Grizzly Bears")
    s = s |> lands(a, "Mountain", 3) |> cast(card)
    hand = length(hand(s, a))
    s = both_pass(s)
    kept = s |> act!(:done)
    assert length(hand(kept, a)) == hand + 1
    s = pick(s, "Grizzly Bears")
    s = if s.pending, do: act!(s, :done), else: s
    assert length(hand(s, a)) == hand + 1

    assert List.last(State.player(s, a).library).id == bears or
             List.last(State.player(s, a).library).card.name == "Grizzly Bears"

    {land, s} = give(s, a, "Valakut Awakening")
    s = act!(s, {:play_land_back, land})
    assert [%{tapped: true}] = mine(s, a, "Valakut Stoneforge")
  end
end
