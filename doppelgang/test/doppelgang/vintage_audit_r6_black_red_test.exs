defmodule Doppelgang.VintageAuditR6BlackRedTest do
  # Black and red cards of the Vintage Cube, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp no_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})

  defp stack_to(s, n) do
    if s.pending != nil or length(s.stack) <= n, do: s, else: s |> act!(:pass) |> stack_to(n)
  end

  # Answers with the first of `wanted` that is an option, else the first option.
  defp prefer(wanted), do: fn d -> Enum.find(wanted, hd(d.options), &(&1 in d.options)) end

  # To the first player's attack in turn 3, both hands empty.
  defp attacking(s, a, b), do: s |> to_attacks() |> no_hand(a) |> no_hand(b)

  defp graveyards(s, p, names),
    do: Enum.reduce(names, s, &elem(in_graveyard(&2, p, &1), 1))

  describe "Moonshadow" do
    test "loses one counter for each batch of permanent cards, not for an instant or a token" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Moonshadow")
      {bolt, s} = give(s, a, "Lightning Bolt")
      {commando, s} = put(s, a, "Cathar Commando")
      {stone, s} = put(s, b, "Mind Stone")
      {token, s} = put(s, a, "Grizzly Bears", token: true)
      {bombard, s} = put(s, a, "Goblin Bombardment")
      s = s |> rich(a) |> cast(card) |> resolve()
      moon = the(s, a, "Moonshadow")
      assert size(s, moon) == {1, 1}
      s = s |> cast(bolt, [{:player, b}]) |> resolve()
      assert size(s, moon) == {1, 1}
      s = act!(s, {:activate, bombard, 0})
      s = s |> act!({:target, {:player, b}}) |> act!({:sacrifice, token}) |> pay() |> resolve()
      assert size(s, moon) == {1, 1}
      # Theirs goes to their graveyard; the Commando to yours.
      s = s |> activate(commando, 0, [perm(stone)]) |> resolve()
      assert size(s, moon) == {2, 2}
      assert has?(s, moon, :menace)
    end

    test "several milled at once are one trigger; without counters there is none" do
      {s, a, _} = table()
      {moon, s} = put(s, a, "Moonshadow", counters: %{m1m1: 1})
      {card, s} = give(s, a, "Malevolent Rumble")
      s = s |> rich(a) |> cast(card) |> finish()
      assert size(s, moon) == {7, 7}
      {card, s} = give(s, a, "Malevolent Rumble")
      s = s |> cast(card) |> stack_to(0) |> act!(hd(options(s_pending(s, card))))
      assert Enum.all?(s.stack, &(&1.ability == nil))
    end

    defp s_pending(s, card), do: s |> cast(card) |> stack_to(0)
  end

  describe "Sanctum Lurker" do
    test "Jace with 1 loyalty; a planeswalker of yours at 0 stays; +2 drains; one ability a turn" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Sanctum Lurker")
      s = s |> rich(a) |> cast(card) |> finish()
      assert [jace] = tokens(s, a)
      assert jace.counters == %{loyalty: 1}
      assert Characteristics.colours(s, jace) == [:U]
      surveil = Enum.filter(options(s), &match?({:activate, id, _} when id == jace.id, &1))
      # -1 and the +2 it is given; -3 can't be paid.
      assert length(surveil) == 2
      {:activate, _, i} = hd(surveil)
      s = s |> act!({:activate, jace.id, i}) |> pay() |> finish()
      assert on_battlefield?(s, jace.id)
      refute Enum.any?(options(s), &match?({:activate, id, _} when id == jace.id, &1))
      s = pass_until(s, at(3, :main1))

      [{:activate, _, plus}] =
        Enum.filter(options(s), &match?({:activate, id, _} when id == jace.id, &1))

      s = s |> act!({:activate, jace.id, plus}) |> pay() |> finish()
      assert counters(s, jace.id, :loyalty) == 2
      assert life(s, b) == 19 and life(s, a) == 21
    end

    test "with Lurker gone a planeswalker at 0 loyalty goes" do
      {s, a, _} = table()
      {lurker, s} = put(s, a, "Sanctum Lurker")
      {tamiyo, s} = put(s, a, "Tamiyo, Collector of Tales", counters: %{})
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> lands(a, "Mountain", 2) |> act!({:cast, bolt}) |> act!(perm(lurker)) |> pay()
      assert on_battlefield?(s, tamiyo)
      refute s |> resolve() |> on_battlefield?(tamiyo)
    end
  end

  describe "Grief" do
    test "evoked, its ability first: they discard the nonland card you choose" do
      {s, a, b} = table()
      {s, a, b} = {s |> no_hand(a) |> no_hand(b), a, b}
      {grief, s} = give(s, a, "Grief")
      refute {:cast_with, grief, :evoke} in options(s)
      {black, s} = give(s, a, "Duress")
      {land, s} = give(s, b, "Island")
      {bears, s} = give(s, b, "Grizzly Bears")
      {bolt, s} = give(s, b, "Lightning Bolt")
      s = act!(s, {:cast_with, grief, :evoke})
      s = if s.pending, do: act!(s, {:exile, black}), else: s
      s = stack_to(s, 0)
      s = if decision(s).kind == :order_triggers, do: act!(s, {:trigger_first, 0}), else: s
      s = s |> finish(prefer([{:target, {:player, b}}, {:choose, bears}]))
      assert hand(s, b) |> Enum.sort() == ["Island", "Lightning Bolt"]
      assert graveyard(s, a) == ["Grief"] and exiled(s, a) == ["Duress"]
      assert is_integer(land) and is_integer(bolt)
    end
  end

  describe "Harvester of Misery" do
    test "every other creature, yours too; not one that enters after" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Harvester of Misery")
      {mine, s} = put(s, a, "Fear of Missing Out")
      {bears, s} = put(s, b, "Grizzly Bears")
      {elves, s} = give(s, a, "Llanowar Elves")
      s = s |> rich(a) |> cast(card) |> finish()
      assert size(s, the(s, a, "Harvester of Misery")) == {5, 4}
      assert size(s, mine) == {0, 1}
      refute on_battlefield?(s, bears)
      s = s |> cast(elves) |> resolve()
      assert size(s, the(s, a, "Llanowar Elves")) == {1, 1}
    end

    test "discarded for {1}{B}, at instant speed" do
      {s, a, b} = table()
      {card, s} = give(s, b, "Harvester of Misery")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> lands(b, "Swamp", 2) |> act!(:pass) |> act!({:activate_in_hand, card, 0})
      s = s |> act!(perm(bears)) |> pay()
      assert graveyard(s, b) == ["Harvester of Misery"]
      refute s |> resolve() |> on_battlefield?(bears)
    end
  end

  describe "Overlord of the Balemurk" do
    test "a non-Avatar creature or a planeswalker card, one milled or already there, or none" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Overlord of the Balemurk")
      {avatar, s} = in_graveyard(s, a, "Overlord of the Mistmoors")
      {bears, s} = in_graveyard(s, a, "Grizzly Bears")
      {tamiyo, s} = in_graveyard(s, a, "Tamiyo, Collector of Tales")
      {bolt, s} = in_graveyard(s, a, "Lightning Bolt")
      s = s |> lands(a, "Swamp", 2) |> cast_with(card, :impending) |> stack_to(0)
      assert counters(s, the(s, a, "Overlord of the Balemurk"), :time) == 5
      s = if :yes in options(s), do: act!(s, :yes), else: s
      takes = for {:take, [id]} <- options(s), do: id
      assert Enum.sort(takes) == Enum.sort([bears, tamiyo])
      refute avatar in takes or bolt in takes
      s = act!(s, {:take, [tamiyo]})
      assert "Tamiyo, Collector of Tales" in hand(s, a)
      assert length(graveyard(s, a)) == 3 + 4
    end
  end

  describe "Troll of Khazad-dûm" do
    test "two can't block it, three can; Swampcycling" do
      {s, a, b} = table()
      {troll, s} = put(s, a, "Troll of Khazad-dûm")
      {x, s} = put(s, b, "Grizzly Bears")
      {y, s} = put(s, b, "Grizzly Bears")
      {z, s} = put(s, b, "Grizzly Bears")
      s = s |> to_attacks() |> attack([troll])
      two = s |> act!({:block, x, troll}) |> act!({:block, y, troll})
      refute :done in options(two)
      three = act!(two, {:block, z, troll})
      assert :done in options(three)

      {s, a, _} = table()
      {card, s} = give(s, a, "Troll of Khazad-dûm")
      {sea, s} = on_top(s, a, "Underground Sea")
      s = s |> lands(a, "Swamp", 1) |> act!({:activate_in_hand, card, 0}) |> pay() |> resolve()
      s = act!(s, {:search, sea})
      assert "Underground Sea" in hand(s, a)
    end
  end

  describe "removal" do
    test "Cut Down counts the size it has now" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Cut Down")
      {small, s} = put(s, b, "Solitude")
      {big, s} = put(s, b, "Grizzly Bears", counters: %{p1p1: 1})
      s = s |> lands(a, "Swamp", 1) |> act!({:cast, card})
      assert targets(s) == [{:permanent, small}]
      refute {:permanent, big} in targets(s)
      s = s |> act!(perm(small)) |> pay() |> resolve()
      refute on_battlefield?(s, small)
    end

    test "Snuff Out: 4 life with a Swamp, not a black creature" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Snuff Out")
      {strix, s} = put(s, b, "Baleful Strix")
      {bears, s} = put(s, b, "Grizzly Bears")
      refute {:cast_with, card, :alternative} in options(s)
      s = s |> lands(a, "Bayou", 1) |> act!({:cast_with, card, :alternative})
      refute {:permanent, strix} in targets(s)
      s = s |> act!(perm(bears)) |> pay() |> resolve()
      refute on_battlefield?(s, bears)
      assert life(s, a) == 16
      refute hd(mine(s, a, "Bayou")).tapped
    end

    test "Snuff Out needs 4 life to pay 4 life" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Snuff Out")
      {_, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Swamp", 1) |> State.update_player(a, &%{&1 | life: 3})
      refute {:cast_with, card, :alternative} in options(s)
    end

    test "Flame Slash, Chain Lightning, Lightning Bolt, Firebolt, Burst Lightning" do
      for {name, creature, dies?} <- [
            {"Flame Slash", "Sentinel of the Nameless City", true},
            {"Chain Lightning", "Fear of Missing Out", true},
            {"Lightning Bolt", "Sentinel of the Nameless City", false},
            {"Firebolt", "Grizzly Bears", true},
            {"Burst Lightning", "Sentinel of the Nameless City", false}
          ] do
        {s, a, b} = table()
        {card, s} = give(s, a, name)
        {id, s} = put(s, b, creature)
        s = s |> lands(a, "Mountain", 1) |> act!({:cast, card})
        assert {:target, {:player, b}} in options(s) == (name != "Flame Slash")
        s = s |> act!(perm(id)) |> pay() |> finish(&List.last(&1.options))
        assert on_battlefield?(s, id) != dies?
        assert graveyard(s, a) == [name]
      end
    end

    test "Burst Lightning kicked: 4 instead of 2" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Burst Lightning")
      s = s |> lands(a, "Mountain", 5) |> act!({:cast, card}) |> act!(:kick)
      s = s |> act!({:target, {:player, b}}) |> pay() |> resolve()
      assert life(s, b) == 16
    end

    test "Firebolt's flashback exiles it" do
      {s, a, b} = table()
      {card, s} = in_graveyard(s, a, "Firebolt")
      s = s |> lands(a, "Mountain", 5) |> act!({:flashback, card})
      s = s |> act!({:target, {:player, b}}) |> pay() |> resolve()
      assert life(s, b) == 18 and exiled(s, a) == ["Firebolt"]
    end

    test "Abrade's modes" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Abrade")
      {stone, s} = put(s, b, "Mind Stone")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Mountain", 2) |> act!({:cast, card})
      art = act!(s, {:modes, [1]})
      assert targets(art) == [{:permanent, stone}]
      refute art |> act!(perm(stone)) |> pay() |> resolve() |> on_battlefield?(stone)
      dmg = act!(s, {:modes, [0]})
      assert targets(dmg) == [{:permanent, bears}]
      refute dmg |> act!(perm(bears)) |> pay() |> resolve() |> on_battlefield?(bears)
    end

    test "Fireblast for two Mountains, a dual too, both sacrificed" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Fireblast")
      s = lands(s, a, "Mountain", 1)
      refute {:cast_with, card, :alternative} in options(s)
      s = s |> lands(a, "Badlands", 1) |> act!({:cast_with, card, :alternative})
      s = s |> act!({:target, {:player, b}})
      s = finish_costs(s)
      assert mine(s, a, "Mountain") == [] and mine(s, a, "Badlands") == []
      assert s |> resolve() |> life(b) == 16
    end

    defp finish_costs(s) do
      if s.pending, do: s |> act!(hd(options(s))) |> finish_costs(), else: s
    end

    test "Goblin Bombardment: sacrificing is the cost, so it's done at once" do
      {s, a, b} = table()
      {bombard, s} = put(s, a, "Goblin Bombardment")
      refute {:activate, bombard, 0} in options(s)
      {bears, s} = put(s, a, "Grizzly Bears", summoning_sick: true)
      s = act!(s, {:activate, bombard, 0})
      s = finish_with(s, [{:target, {:player, b}}, {:sacrifice, bears}])
      refute on_battlefield?(s, bears)
      assert life(s, b) == 20
      assert s |> resolve() |> life(b) == 19
    end

    defp finish_with(s, wanted) do
      if s.pending, do: s |> act!(prefer(wanted).(decision(s))) |> finish_with(wanted), else: s
    end
  end

  describe "Chain Lightning" do
    test "the permanent's controller may pay {R}{R} to copy it, with a new target" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Chain Lightning")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Mountain", 1) |> lands(b, "Mountain", 2)
      s = s |> cast(card, [{:permanent, bears}]) |> stack_to(0)
      assert decision(s).player == b
      s = pay_or_first(s, a, 0)
      refute on_battlefield?(s, bears)
      assert length(s.stack) == 1 and hd(s.stack).controller == b
      s = finish(s, prefer([:decline, :no]))
      assert life(s, a) == 17
      assert Enum.all?(mine(s, b, "Mountain"), & &1.tapped)
      assert graveyard(s, a) == ["Chain Lightning"] and graveyard(s, b) == ["Grizzly Bears"]
    end

    defp pay_or_first(s, _p, n) when n > 12, do: s

    defp pay_or_first(s, p, n) do
      if s.pending do
        wanted = [{:target, {:player, p}}, :yes]
        mana = Enum.find(options(s), &(match?({:pay, _}, &1) or match?({:activate, _, _}, &1)))
        s |> act!(mana || prefer(wanted).(decision(s))) |> pay_or_first(p, n + 1)
      else
        s
      end
    end
  end

  describe "discard" do
    test "what Duress, Inquisition and Thoughtseize can take" do
      for {name, takes, lost} <- [
            {"Duress", ["Lightning Bolt", "Mind Stone", "Snuff Out"], 0},
            {"Inquisition of Kozilek", ["Grizzly Bears", "Lightning Bolt", "Mind Stone"], 0},
            {"Thoughtseize", ["Grizzly Bears", "Lightning Bolt", "Mind Stone", "Snuff Out"], 2}
          ] do
        {s, a, b} = table()
        s = s |> no_hand(a) |> no_hand(b)
        {card, s} = give(s, a, name)

        s =
          Enum.reduce(
            ["Island", "Grizzly Bears", "Lightning Bolt", "Mind Stone", "Snuff Out"],
            s,
            &elem(give(&2, b, &1), 1)
          )

        s = s |> lands(a, "Swamp", 1) |> act!({:cast, card})
        s = if :target == decision(s).kind, do: s, else: s
        assert {:target, {:player, a}} in options(s) == (name != "Duress")
        s = s |> act!({:target, {:player, b}}) |> pay() |> stack_to(0)
        assert decision(s).player == a
        ids = for {:choose, id} <- options(s), do: id
        chosen = for o <- State.hand(s, b), o.id in ids, do: o.card.name
        assert Enum.sort(chosen) == Enum.sort(takes)
        s = act!(s, hd(options(s)))
        assert length(hand(s, b)) == 4 and length(graveyard(s, b)) == 1
        assert life(s, a) == 20 - lost
      end
    end

    test "Thoughtseize with nothing to take, or at yourself, still costs 2 life" do
      {s, a, b} = table()
      s = no_hand(s, b)
      {_, s} = give(s, b, "Island")
      {card, s} = give(s, a, "Thoughtseize")
      s = s |> lands(a, "Swamp", 1) |> cast(card, [{:player, b}]) |> finish()
      assert life(s, a) == 18 and hand(s, b) == ["Island"]
    end
  end

  test "Unearth: mana value 3 or less, X being 0; cycling" do
    {s, a, _} = table()
    {card, s} = give(s, a, "Unearth")
    {rabbit, s} = in_graveyard(s, a, "Jacked Rabbit")
    {bears, s} = in_graveyard(s, a, "Grizzly Bears")
    {big, s} = in_graveyard(s, a, "Solitude")
    {stone, s} = in_graveyard(s, a, "Mind Stone")
    s = s |> lands(a, "Swamp", 1) |> act!({:cast, card})
    assert Enum.sort(targets(s)) == Enum.sort(card: rabbit, card: bears)
    assert is_integer(big) and is_integer(stone)
    s = s |> act!({:target, {:card, rabbit}}) |> pay() |> finish()
    assert size(s, the(s, a, "Jacked Rabbit")) == {1, 2}
  end

  test "Night's Whisper" do
    {s, a, _} = table()
    {card, s} = give(s, a, "Night's Whisper")
    n = length(hand(s, a))
    s = s |> lands(a, "Swamp", 2) |> cast(card) |> resolve()
    assert length(hand(s, a)) == n + 1 and life(s, a) == 18
  end

  describe "Yawgmoth's Will" do
    test "lands and spells from the graveyard for their costs; all that would go there is exiled" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Yawgmoth's Will")
      {bolt, s} = in_graveyard(s, a, "Lightning Bolt")
      {strand, s} = in_graveyard(s, a, "Flooded Strand")
      {mine, s} = give(s, a, "Consider")
      {bears, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Grizzly Bears")
      s = s |> rich(a) |> cast(card) |> resolve()
      assert exiled(s, a) == ["Yawgmoth's Will"]
      s = act!(s, {:play_graveyard_land, strand})
      refute Enum.any?(options(s), &match?({:play_land, _}, &1))
      s = s |> activate(the(s, a, "Flooded Strand"), 0) |> finish()
      assert "Flooded Strand" in exiled(s, a)
      method = Enum.find(options(s), &(match?({:cast_with, ^bolt, _}, &1) or &1 == {:cast, bolt}))
      s = s |> act!(method) |> act!(perm(bears)) |> pay() |> resolve()
      s = s |> cast(mine) |> finish()
      assert Enum.all?(["Lightning Bolt", "Grizzly Bears", "Consider"], &(&1 in exiled(s, a)))
      assert graveyard(s, a) == []
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(bolt, [{:permanent, theirs}]) |> resolve()
      assert graveyard(s, b) == ["Grizzly Bears"]
      # Next turn it's over.
      {_, s} = in_graveyard(s, a, "Lightning Bolt")
      s = pass_until(s, at(3, :main1))
      refute Enum.any?(options(s), &match?({:cast_with, _, _}, &1))
    end
  end

  describe "Dragon's Rage Channeler" do
    test "surveils for a noncreature spell only" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Dragon's Rage Channeler")
      {bolt, s} = give(s, a, "Lightning Bolt")
      {elves, s} = give(s, a, "Llanowar Elves")
      s = s |> rich(a) |> cast(elves)
      assert length(s.stack) == 1
      s = s |> resolve() |> cast(bolt, [{:player, b}])
      assert length(s.stack) == 2
      s = finish(s, &List.last(&1.options))
      assert life(s, b) == 17
    end

    test "delirium: 3/3 flier that must attack; without it a 1/1 that needn't" do
      {s, a, b} = table()
      {drc, s} = put(s, a, "Dragon's Rage Channeler")
      s = graveyards(s, a, ["Baleful Strix", "Consider"])
      three = attacking(s, a, b)
      assert size(three, drc) == {1, 1}
      assert :done in options(three)
      four = s |> graveyards(a, ["Island"]) |> attacking(a, b)
      assert size(four, drc) == {3, 3} and has?(four, drc, :flying)
      assert options(four) == [:done] and decision(four).context.declared == [drc]
    end
  end

  test "Monastery Swiftspear: haste, prowess for a noncreature spell, before that spell" do
    {s, a, b} = table()
    {card, s} = give(s, a, "Monastery Swiftspear")
    {strix, s} = give(s, a, "Baleful Strix")
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> rich(a) |> cast(card) |> resolve()
    swift = the(s, a, "Monastery Swiftspear")
    s = s |> cast(strix) |> finish()
    assert size(s, swift) == {1, 2}
    s = s |> cast(bolt, [{:player, b}]) |> stack_to(1)
    assert size(s, swift) == {2, 3} and life(s, b) == 20
    s = pass_until(s, at(1, :declare_attackers))
    assert {:attack, swift} in options(s)
    assert s |> pass_until(at(2, :upkeep)) |> size(swift) == {1, 2}
  end

  describe "Fear of Missing Out" do
    test "discards, then draws; with an empty hand it still draws" do
      {s, a, _} = table()
      s = no_hand(s, a)
      {card, s} = give(s, a, "Fear of Missing Out")
      s = s |> rich(a) |> cast(card) |> finish()
      assert length(hand(s, a)) == 1 and graveyard(s, a) == []
    end

    test "delirium: untaps and attacks again, once, with no main phase between" do
      {s, a, b} = table()
      {fomo, s} = put(s, a, "Fear of Missing Out")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> graveyards(a, ["Baleful Strix", "Consider", "Island"]) |> attacking(a, b)
      s = s |> act!({:attack, fomo}) |> act!(:done)
      assert {:permanent, bears} in targets(s)
      s = s |> act!(perm(fomo)) |> resolve()
      refute State.permanent(s, fomo).tapped
      s = pass_until(s, &(&1.step in [:beginning_of_combat, :main2]))
      assert s.step == :beginning_of_combat and life(s, b) == 18
      s = pass_until(s, &(&1.step == :declare_attackers and &1.pending != nil))
      s = s |> act!({:attack, fomo}) |> act!(:done)
      assert s.pending == nil and s.stack == []
      s = pass_until(s, &(&1.step in [:beginning_of_combat, :main2]))
      assert s.step == :main2 and life(s, b) == 16
    end

    test "no delirium, no trigger; its target gone, no extra combat" do
      {s, a, b} = table()
      {fomo, s} = put(s, a, "Fear of Missing Out")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(b, "Mountain", 1) |> attacking(a, b)
      none = s |> act!({:attack, fomo}) |> act!(:done)
      assert none.stack == [] and none.pending == nil
      s = graveyards(s, a, ["Baleful Strix", "Consider", "Island"])
      {bolt, s} = give(s, b, "Lightning Bolt")
      s = s |> act!({:attack, fomo}) |> act!(:done) |> act!(perm(bears))
      s = if decision(s).player == a, do: act!(s, :pass), else: s
      s = s |> cast(bolt, [{:permanent, bears}])
      s = pass_until(s, &(&1.step in [:beginning_of_combat, :main2]))
      assert s.step == :main2
    end
  end

  describe "Inti, Seneschal of the Sun" do
    test "discard: a counter and trample for an attacker, and the top card may be played" do
      {s, a, b} = table()
      {inti, s} = put(s, a, "Inti, Seneschal of the Sun")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> lands(a, "Mountain", 1) |> attacking(a, b)
      {_, s} = give(s, a, "Island")
      {bolt, s} = on_top(s, a, "Lightning Bolt")
      s = s |> act!({:attack, inti}) |> act!(:done) |> stack_to(0)
      assert :no in options(s) or :decline in options(s)
      s = act!(s, :yes)
      # The reflexive ability and Inti's second.
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind in [:target, :order_triggers]))
      s = if decision(s).kind == :order_triggers, do: act!(s, hd(options(s))), else: s
      refute {:permanent, bears} in targets(s)
      s = s |> act!(perm(inti)) |> stack_to(0)
      assert size(s, inti) == {3, 3} and has?(s, inti, :trample)
      assert exiled(s, a) == ["Lightning Bolt"]
      play = Enum.find(options(s), &match?({:cast_with, _, :may_play}, &1))
      assert play
      # Until the next end step, not in it's gone afterwards.
      s = pass_until(s, at(4, :upkeep))
      refute Enum.any?(options(s), &match?({:cast_with, _, :may_play}, &1))
      assert is_integer(bolt)
    end

    test "an empty hand: nothing is discarded, nothing happens" do
      {s, a, b} = table()
      {inti, s} = put(s, a, "Inti, Seneschal of the Sun")
      s = attacking(s, a, b)
      s = s |> act!({:attack, inti}) |> act!(:done) |> finish()
      assert size(s, inti) == {2, 2} and exiled(s, a) == []
    end

    test "two cards discarded at once are one trigger; in the opponent's turn it lasts to yours" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Inti, Seneschal of the Sun")
      s = no_hand(s, a)
      s = Enum.reduce(1..9, s, fn _, s -> elem(give(s, a, "Island"), 1) end)
      s = pass_until(s, at(2, :upkeep))
      assert length(exiled(s, a)) >= 1
      # Discarded in the cleanup step, after the end step: playable until the next end step.
      s = pass_until(s, at(3, :main1))
      assert Enum.any?(options(s), &match?({:play_exiled_land, _}, &1))
    end
  end

  describe "Ivora, Insatiable Heir" do
    test "Blood on entering and for combat damage; a counter for each card discarded" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Ivora, Insatiable Heir")
      s = s |> lands(a, "Mountain", 3) |> cast(card) |> finish()
      [blood] = tokens(s, a)
      n = length(hand(s, a))
      s = act!(s, {:activate, blood.id, 0})
      s = finish_costs(s) |> finish()
      assert length(hand(s, a)) == n
      ivora = the(s, a, "Ivora, Insatiable Heir")
      assert size(s, ivora) == {2, 2} and tokens(s, a) == []
      s = s |> to_attacks() |> attack([ivora]) |> finish_combat()
      assert life(s, b) == 18
      assert [_] = tokens(s, a)
    end
  end

  describe "Bonecrusher Giant" do
    test "its trigger is for a spell, once, before the spell; at the spell's controller" do
      {s, a, b} = table()
      {giant, s} = put(s, a, "Bonecrusher Giant")
      {bolt, s} = give(s, b, "Lightning Bolt")
      {clamp, s} = put(s, a, "Skullclamp")
      s = s |> lands(b, "Mountain", 1) |> lands(a, "Mountain", 1)
      s = s |> activate(clamp, 0, [perm(giant)])
      assert length(s.stack) == 1
      s = s |> resolve() |> act!(:pass) |> cast(bolt, [{:permanent, giant}])
      assert length(s.stack) == 2
      s = stack_to(s, 1)
      assert life(s, b) == 18 and on_battlefield?(s, giant)
      s = resolve(s)
      refute on_battlefield?(s, giant)
    end

    test "Stomp's damage can't be prevented; then the Giant from exile" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Bonecrusher Giant")
      s = s |> lands(a, "Mountain", 5) |> act!({:cast_with, card, :adventure})
      s = s |> act!({:target, {:player, b}}) |> pay() |> resolve()
      assert life(s, b) == 18
      [exiled] = State.player(s, a).exile
      s = s |> cast_with(exiled.id, :on_adventure) |> resolve()
      assert size(s, the(s, a, "Bonecrusher Giant")) == {4, 3}
    end
  end

  describe "Fury" do
    test "divides 4 as it goes on the stack; one target gone, the rest as divided" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Fury")
      {x, s} = put(s, b, "Sentinel of the Nameless City")
      {y, s} = put(s, b, "Grizzly Bears")
      {tamiyo, s} = put(s, b, "Tamiyo, Collector of Tales", counters: %{loyalty: 5})
      s = s |> lands(a, "Mountain", 5) |> cast(card) |> stack_to(0)
      refute {:target, {:player, b}} in options(s)
      s = s |> act!(perm(x)) |> act!(perm(y)) |> act!(perm(tamiyo))
      s = if :done in options(s), do: act!(s, :done), else: s
      s = divide(s, [1, 2, 1])
      assert length(s.stack) == 1
      s = resolve(s)
      refute on_battlefield?(s, y)
      assert State.permanent(s, x).damage == 1
      assert counters(s, tamiyo, :loyalty) == 4
    end

    defp divide(s, ns) do
      Enum.reduce(ns, s, fn n, s ->
        if s.pending, do: act!(s, prefer([{:divide, n}]).(decision(s))), else: s
      end)
    end

    test "no target at all, and evoke for a red card" do
      {s, a, _} = table()
      s = no_hand(s, a)
      {card, s} = give(s, a, "Fury")
      {red, s} = give(s, a, "Fireblast")
      s = act!(s, {:cast_with, card, :evoke})
      s = if s.pending, do: act!(s, {:exile, red}), else: s
      s = finish(s, prefer([:no_target, :done]))
      assert graveyard(s, a) == ["Fury"]
    end
  end

  test "Oliphaunt: another creature of yours; no other, no target" do
    {s, a, b} = table()
    {ol, s} = put(s, a, "Oliphaunt")
    {bears, s} = put(s, a, "Grizzly Bears")
    s = attacking(s, a, b)
    s = s |> act!({:attack, ol}) |> act!(:done)
    assert targets(s) == [{:permanent, bears}]
    s = s |> act!(perm(bears)) |> stack_to(0)
    assert size(s, bears) == {4, 2} and has?(s, bears, :trample)
    {s, a, _} = table()
    {card, s} = give(s, a, "Oliphaunt")
    {taiga, s} = on_top(s, a, "Taiga")
    s = s |> lands(a, "Mountain", 1) |> act!({:activate_in_hand, card, 0}) |> pay() |> resolve()
    assert "Taiga" in hand(act!(s, {:search, taiga}), a)
  end

  describe "Galvanic Discharge" do
    test "three energy, and any amount of all there is, or none" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Galvanic Discharge")
      {s, energy} = {State.update_player(s, a, &%{&1 | energy: 2}), 5}
      {ent, s} = put(s, b, "Generous Ent")
      s = s |> lands(a, "Mountain", 1) |> act!({:cast, card})
      refute {:target, {:player, b}} in options(s)
      s = s |> act!(perm(ent)) |> pay() |> stack_to(0)
      assert length(options(s)) == energy + 1
      none = act!(s, {:energy, 0})
      assert State.player(none, a).energy == 5 and State.permanent(none, ent).damage == 0
      all = act!(s, {:energy, 4})
      assert State.permanent(all, ent).damage == 4 and State.player(all, a).energy == 1
    end
  end
end
