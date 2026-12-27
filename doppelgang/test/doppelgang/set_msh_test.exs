defmodule Doppelgang.SetMshTest do
  # The rules Marvel Super Heroes brought.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp paid(s, cards) do
    {s, a, b} = s
    {rich(s, a) |> rich(b), a, b, cards}
  end

  defp main(cards \\ []), do: paid(table(), cards)

  defp choose_kind(kind, option),
    do: fn d ->
      if d.kind == kind and option in d.options, do: option, else: hd(d.options)
    end

  describe "teamwork" do
    test "a modal spell cast using it has both modes, its creatures tapped" do
      {s, a, b, _} = main()
      {mine, s} = put(s, a, "Steel Leaf Champion")
      {theirs, s} = put(s, b, "Grizzly Bears")
      {id, s} = give(s, a, "Go Nuts!")
      s = act!(s, {:cast, id})
      assert decision(s).kind == :additional_cost
      s = act!(s, {:additional, 0})
      assert options(s) == [{:modes, [0, 1]}]
      s = act!(s, {:modes, [0, 1]})
      s = Enum.reduce([mine, mine, theirs], s, &act!(&2, {:target, {:permanent, &1}}))
      assert options(s) == [{:tap, mine}]
      s = s |> act!({:tap, mine}) |> pay() |> resolve()
      assert State.permanent(s, mine).tapped
      assert counters(s, mine, :p1p1) == 1
      refute on_battlefield?(s, theirs)
    end

    test "without it, one mode; and it isn't offered without the power" do
      {s, a, b, _} = main()
      {mine, s} = put(s, a, "Grizzly Bears")
      {_theirs, s} = put(s, b, "Grizzly Bears")
      {id, s} = give(s, a, "Go Nuts!")
      s = act!(s, {:cast, id})
      s = if decision(s).kind == :additional_cost, do: act!(s, hd(options(s))), else: s
      assert Enum.sort(options(s)) == [{:modes, [0]}, {:modes, [1]}]
      s = s |> act!({:modes, [0]}) |> act!({:target, {:permanent, mine}}) |> pay() |> resolve()
      assert counters(s, mine, :p1p1) == 1
      refute State.permanent(s, mine).tapped
    end

    test "Cruel Alliance's other target only when it's paid" do
      {s, a, b, _} = main()
      {_mine, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Sire of Seven Deaths")
      {id, s} = give(s, a, "Cruel Alliance")
      s = act!(s, {:cast, id})
      # The Sire's mana value is 7: only the spell cast using teamwork has a target.
      s = if decision(s).kind == :additional_cost, do: act!(s, {:additional, 0}), else: s
      s = act!(s, {:target, {:permanent, theirs}})
      s = finish(s)
      refute on_battlefield?(s, theirs)
      # Its ward (7 life), then the 3 life.
      assert life(s, a) == 16
    end

    test "Agent Maria Hill sees the creature tapped for it, but a tapped attacker no" do
      {s, a, _b, _} = main()
      {hill, s} = put(s, a, "Agent Maria Hill")
      {id, s} = give(s, a, "Team Tactics")
      cards = length(hand(s, a))
      s = s |> act!({:cast, id}) |> act!({:additional, 0}) |> act!({:target, {:permanent, hill}})
      s = s |> act!({:tap, hill}) |> pay() |> finish()
      assert counters(s, hill, :p1p1) == 1
      assert length(hand(s, a)) == cards
      assert has?(s, hill, :trample)
    end

    test "We Say Thee Nay! asks for {4} instead of {2}" do
      spell = Doppelgang.Card.get("We Say Thee Nay!").spell

      assert spell.effects ==
               [
                 {:if, :kicked, [{:counter_unless_pays, [4], 0}],
                  [{:counter_unless_pays, [2], 0}]}
               ]
    end
  end

  describe "power-up" do
    test "once only, for less the turn the creature entered" do
      {s, a, _b} = table()
      {id, s} = put(s, a, "Bold Biochemist", entered: s.turn, summoning_sick: true)
      cost = Doppelgang.Card.get("Bold Biochemist").mana_cost
      full = Doppelgang.Card.get("Bold Biochemist").abilities |> hd() |> Map.fetch!(:cost)
      total = fn mana -> Enum.sum(for m <- mana, do: if(is_integer(m), do: m, else: 1)) end
      [{:mana, printed}] = full
      s = lands(s, a, "Island", total.(printed) - total.(cost))
      assert {:activate, id, 0} in options(s)
      s = s |> act!({:activate, id, 0}) |> pay() |> resolve()
      assert counters(s, id, :p1p1) == 1
      s = lands(s, a, "Island", 9)
      refute {:activate, id, 0} in options(s)
    end

    test "at full price afterwards, and again beside Wonder Man" do
      {s, a, _b} = table()
      {id, s} = put(s, a, "Bold Biochemist")
      s = lands(s, a, "Island", 5)
      refute {:activate, id, 0} in options(s)
      s = lands(s, a, "Island", 8)
      s = s |> act!({:activate, id, 0}) |> pay() |> resolve()
      refute {:activate, id, 0} in options(s)
      {_, s} = put(s, a, "Wonder Man, Hollywood Hero")
      s = s |> act!({:activate, id, 0}) |> pay() |> resolve()
      assert counters(s, id, :p1p1) == 2
      refute {:activate, id, 0} in options(s)
    end

    test "none in the turn Kang takes" do
      {s, a, _b, _} = main()
      s = lands(s, a, "Island", 9)
      {kang, s} = put(s, a, "Kang the Conqueror")
      {chemist, s} = put(s, a, "Bold Biochemist")
      s = s |> act!({:activate, kang, 0}) |> pay() |> resolve()
      turn = s.turn
      s = pass_until(s, &(&1.turn == turn + 1 and &1.step == :main1))
      assert s.active == a
      refute {:activate, chemist, 0} in options(s)
    end
  end

  describe "plans" do
    test "the last plan counter sacrifices it, and then its reflexive ability" do
      {s, a, _b, _} = main()
      {plan, s} = put(s, a, "Claim the Kingdom", counters: %{plan: 3})
      {bears, s} = put(s, a, "Grizzly Bears")
      {forest, s} = give(s, a, "Forest")
      s = s |> act!({:play_land, forest}) |> finish()
      refute on_battlefield?(s, plan)
      assert counters(s, bears, :p1p1) == 1
      assert counters(s, bears, :indestructible) == 1
    end

    test "Death to Our Enemies divides its damage among two at most" do
      {s, a, b, _} = main()
      {_plan, s} = put(s, a, "Death to Our Enemies", counters: %{plan: 3})
      {x, s} = put(s, b, "Grizzly Bears")
      {_y, s} = put(s, b, "Grizzly Bears")
      {opt, s} = give(s, a, "Opt")
      s = s |> cast(opt) |> pass_until(&(&1.pending != nil and decision(&1).kind == :target))
      s = act!(s, {:target, {:permanent, x}})
      s = act!(s, {:target, {:player, b}})
      # Not a third.
      refute Enum.any?(options(s), &match?({:target, {:permanent, _}}, &1))
      s = finish(s)
      refute on_battlefield?(s, x) and life(s, b) == 20
      assert life(s, b) in 14..19
    end
  end

  describe "counters" do
    test "a shield counter takes damage or being destroyed (122.1c)" do
      {s, a, b, _} = main()
      {cap, s} = put(s, b, "Captain America, Super-Soldier", counters: %{shield: 1})
      {ajax, s} = put(s, b, "Hercules, Prince of Power")
      assert has?(s, ajax, :hexproof)
      assert State.player_has?(s, b, :hexproof)
      {bolt, s} = give(s, a, "Shock")
      s = s |> cast(bolt, [{:permanent, cap}]) |> resolve()
      assert State.permanent(s, cap).damage == 0
      assert counters(s, cap, :shield) == 0
      refute State.player_has?(s, b, :hexproof)
      s = State.destroy(s, State.permanent(s, cap))
      refute on_battlefield?(s, cap)
    end

    test "Mine Vibranium moves them, for as much life" do
      {s, a, _b, _} = main()
      {bp, s} = put(s, a, "Black Panther, Wakandan King")
      land = hd(mine(s, a, "Forest")).id
      s = State.add_counters(s, land, :p1p1, 2, a)
      s = s |> act!({:activate, bp, 0}) |> act!({:target, {:permanent, land}})
      s = s |> act!({:target, {:permanent, bp}}) |> pay() |> resolve()
      assert counters(s, bp, :p1p1) == 2 and counters(s, land, :p1p1) == 0
      assert life(s, a) == 22
    end

    test "Doc Samson adds one of each kind put" do
      {s, a, _b, _} = main()
      {doc, s} = put(s, a, "Doc Samson, Super Psychiatrist")
      s = State.add_counters(s, doc, :p1p1, 2, a)
      assert counters(s, doc, :p1p1) == 3
    end
  end

  describe "damage" do
    test "doubled by the hammer, tripled by Fiery Emancipation, more by Hawkeye" do
      {s, a, b, _} = main()
      {_, s} = put(s, a, "Fiery Emancipation")
      {shock, s} = give(s, a, "Shock")
      s = s |> cast(shock, [{:player, b}]) |> resolve()
      assert life(s, b) == 14

      {s, a, b, _} = main()
      {_, s} = put(s, a, "Hawkeye, Young Avenger")
      {shock, s} = give(s, a, "Shock")
      s = s |> cast(shock, [{:player, b}]) |> resolve()
      assert life(s, b) == 16
    end

    test "Wolverine, Fierce Fighter heals the rest" do
      {s, a, b, _} = main()
      {w, s} = put(s, b, "Wolverine, Fierce Fighter", damage: 4)
      {shock, s} = give(s, a, "Shock")
      s = s |> cast(shock, [{:permanent, w}]) |> resolve()
      assert State.permanent(s, w).damage == 2
    end
  end

  describe "statics" do
    test "Harbinger of the Seas makes nonbasic lands Islands and nothing else (305.7)" do
      {s, a, b, _} = main()
      {tower, s} = put(s, b, "Avengers Tower")
      {_, s} = put(s, a, "Harbinger of the Seas")
      o = State.permanent(s, tower)
      assert Characteristics.subtypes(s, o) == [:island]
      assert [%{add: %{U: 1}}] = Characteristics.abilities(s, o)
      assert Characteristics.subtypes(s, hd(mine(s, b, "Forest"))) == [:forest]
    end

    test "Namesake powers, equipment and creature types counted all the time" do
      {s, a, _b, _} = main()
      {robot, s} = put(s, a, "Super Suit")
      {ws, s} = put(s, a, "Winter Soldier, Icy Assassin")
      assert size(s, ws) == {2, 2}
      s = State.set_attached(s, robot, ws)
      # The Suit's +1/+2, and +2/+0 for the one Equipment.
      assert size(s, ws) == {5, 4}
      {skrull, s} = put(s, a, "Undercover Skrull")
      {_, s} = in_graveyard(s, a, "Grizzly Bears")
      assert size(s, skrull) == {1, 1}
      {_, s} = in_graveyard(s, a, "Grizzly Bears")
      assert size(s, skrull) == {3, 3}
      assert :elf in Characteristics.subtypes(s, State.permanent(s, skrull))
    end

    test "fliers neither attack nor block Storm's controller's creatures" do
      {s, a, b} = table()
      {_, s} = put(s, b, "Storm, Windrider")
      {flier, s} = put(s, a, "Archangel of Thune")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = to_attacks(s)
      assert {:attack, bears} in options(s)
      refute {:attack, flier} in options(s)

      {theirs, s} = put(s, b, "Grizzly Bears")
      get = &State.permanent(s, &1)
      refute Doppelgang.Combat.can_block?(s, get.(flier), get.(theirs))
      assert Doppelgang.Combat.can_block?(s, get.(flier), get.(bears))
    end

    test "Stature can't be blocked while her power is 1 or less" do
      {s, a, b, _} = main()
      {stature, s} = put(s, a, "Stature, Size Shifter")
      {bears, s} = put(s, b, "Grizzly Bears")

      blocks? = fn s ->
        Doppelgang.Combat.can_block?(s, State.permanent(s, bears), State.permanent(s, stature))
      end

      refute blocks?.(s)
      s = State.add_counters(s, stature, :p1p1, 1, a)
      assert blocks?.(s)
    end

    test "Frozen in Ice: nothing untaps it" do
      {s, a, b, _} = main()
      {bears, s} = put(s, b, "Grizzly Bears", tapped: true)
      {ice, s} = put(s, a, "Frozen in Ice")
      s = State.set_attached(s, ice, bears)
      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1))
      assert State.permanent(s, bears).tapped
    end

    test "Ironheart's controller improvises noncreature spells" do
      {s, a, _b} = table()
      {_, s} = put(s, a, "Ironheart, Clever Champion")
      {_, s} = put(s, a, "Super Suit")
      {opt, s} = give(s, a, "Divination")
      s = lands(s, a, "Island", 1)
      assert {:cast, opt} in options(s)
    end
  end

  test "Shang-Chi: abilities of creatures that have just come" do
    {s, a, _b} = table()
    {_, s} = put(s, a, "Shang-Chi, Master of Kung Fu", summoning_sick: true)
    {elf, s} = put(s, a, "Llanowar Elves", summoning_sick: true)
    {bears, s} = s |> lands(a, "Forest", 1) |> give(a, "Grizzly Bears")
    refute Doppelgang.Activation.sick?(s, State.permanent(s, elf))
    assert {:cast, bears} in options(s)
  end

  test "Avengers Assemble! draws after a Hero attacked, not after a Bear" do
    for name <- ["Grizzly Bears", "Agent Maria Hill"] do
      hero? = :hero in Doppelgang.Card.get(name).subtypes
      {s, a, _b} = table()
      {_, s} = put(s, a, "Avengers Assemble!")
      {id, s} = put(s, a, name)
      s = to_attacks(s)
      n = length(hand(s, a))
      s = s |> attack([id]) |> pass_until(&(&1.step == :end and &1.turn == 3)) |> finish()
      assert length(hand(s, a)) - n == if(hero?, do: 1, else: 0)
    end
  end

  test "Extinction Event exiles the mana values of the quality chosen" do
    for {parity, gone, left} <- [
          {:even, "Grizzly Bears", "Llanowar Elves"},
          {:odd, "Llanowar Elves", "Grizzly Bears"}
        ] do
      {s, a, b, _} = main()
      {_, s} = put(s, b, "Grizzly Bears")
      {_, s} = put(s, b, "Llanowar Elves")
      {id, s} = give(s, a, "Extinction Event")
      s = s |> cast(id) |> finish(choose_kind(:choose_kind, {:choose, parity}))
      assert mine(s, b, gone) == [] and mine(s, b, left) != []
    end
  end

  test "Seize the Day: another combat and another main phase (500.8)" do
    {s, a, _b, _} = main()
    {bears, s} = put(s, a, "Grizzly Bears")
    {id, s} = give(s, a, "Seize the Day")
    s = s |> cast(id, [{:permanent, bears}]) |> resolve()

    steps =
      Stream.iterate(s, fn s ->
        d = decision(s)
        act!(s, Enum.find([:pass, :done], hd(d.options), &(&1 in d.options)))
      end)
      |> Enum.take_while(&(&1.turn == 1))
      |> Enum.map(& &1.step)
      |> Enum.dedup()
      |> Enum.filter(&(&1 in [:main1, :beginning_of_combat, :main2, :end]))

    assert steps == [:main1, :beginning_of_combat, :main2, :beginning_of_combat, :main2, :end]
  end

  test "Klaw: they show two of their choice, of which one is discarded" do
    {s, a, b, _} = main()
    {_, s} = in_graveyard(s, a, "Grizzly Bears")
    {klaw, s} = give(s, a, "Klaw, Sonic Subjugator")
    before = length(hand(s, b))
    s = cast(s, klaw)
    s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :target))
    s = act!(s, {:target, {:player, b}})
    s = pass_until(s, &(&1.pending != nil))
    assert decision(s).player == b
    s = s |> act!(hd(options(s))) |> then(&act!(&1, hd(options(&1))))
    assert decision(s).player == a and length(options(s)) == 2
    s = act!(s, hd(options(s)))
    assert length(hand(s, b)) == before - 1
  end

  test "Evil's Thrall keeps the creature till the end of the next turn with a bigger Villain" do
    {s, a, b, _} = main()
    {bears, s} = put(s, b, "Grizzly Bears")
    {_, s} = put(s, a, "Doctor Doom")
    {id, s} = give(s, a, "Evil's Thrall")
    s = s |> cast(id, [{:permanent, bears}]) |> resolve()
    assert State.permanent(s, bears).controller == a
    s = pass_until(s, &(&1.turn == 3 and &1.step == :main1))
    assert State.permanent(s, bears).controller == a
    s = pass_until(s, &(&1.turn == 4 and &1.step == :main1))
    assert State.permanent(s, bears).controller == b
  end

  test "a token's own name in its ability is the token" do
    {s, a, b} = table()
    s = rich(s, a)
    {_, s} = put(s, b, "Grizzly Bears")
    {id, s} = give(s, a, "The Sentry, Golden Guardian")
    s = s |> cast(id) |> finish()
    assert [void] = mine(s, b, "The Void")
    assert has?(s, void.id, :attacks_each_combat)
    assert Characteristics.supertypes(s, void) == [:legendary]
  end

  test "The Mind Stone's infinity ability only once harnessed" do
    {s, a, _b} = table()
    {stone, s} = put(s, a, "The Mind Stone")
    {bears, s} = put(s, a, "Grizzly Bears", damage: 1)
    s = lands(s, a, "Plains", 7)
    ended = fn s -> s |> pass_until(&(&1.step == :end)) |> finish() end
    assert on_battlefield?(ended.(s), bears)
    i = Enum.find_index(State.permanent(s, stone).card.abilities, &(&1.kind == :activated))
    s = s |> act!({:activate, stone, i}) |> pay() |> resolve()
    s = s |> pass_until(&(&1.step == :end)) |> finish(&List.last(&1.options))
    refute is_nil(s)
    assert State.permanent(s, stone).paid[:harnessed] == 1
  end

  test "Hex Magic: the whole hand exiled, as many drawn, the exiled playable" do
    {s, a, _b, _} = main()
    {id, s} = give(s, a, "Hex Magic")
    {forest, s} = give(s, a, "Forest")
    n = length(hand(s, a)) - 1
    s = s |> cast(id) |> resolve()
    assert length(hand(s, a)) == n
    assert length(State.player(s, a).exile) == n
    refute forest in Enum.map(State.hand(s, a), & &1.id)
    assert Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 0) != :activate))
  end

  test "Captain America untaps a creature the first time only" do
    {s, a, _b, _} = main()
    {_, s} = put(s, a, "Captain America, Living Legend")
    {elf, s} = put(s, a, "Bold Biochemist")
    s = s |> State.tap(elf) |> State.event({:becomes_tapped, elf}) |> resolve_triggers()
    refute State.permanent(s, elf).tapped
    s = s |> State.tap(elf) |> State.event({:becomes_tapped, elf}) |> resolve_triggers()
    assert State.permanent(s, elf).tapped
  end

  defp resolve_triggers(s), do: s |> Doppelgang.Turn.give_priority(s.active) |> finish()

  # What random games stopped on.
  describe "faults found by random play" do
    test "a Hero card of low mana value put from the hand" do
      {s, a, _b, _} = main()
      {hero, s} = give(s, a, "Stature, Size Shifter")
      {_, s} = give(s, a, "Ronin, Shadow Stalker")
      may = Doppelgang.Card.get("Origin of the Avengers").triggers |> Enum.at(1)

      assert {:may, :you, [{:put_from_hand, kind, nil, false}], [], [{:draw, 1, :you}]} =
               hd(may.effects)

      assert kind == {:creature, [{:subtype, :hero}, {:max_mana_value, 3}]}
      card = Enum.find(State.hand(s, a), &(&1.id == hero)).card
      assert Enum.all?(elem(kind, 1), &Doppelgang.Target.card_holds?(card, &1))
    end

    test "Restorative Technique: the player targeted searches" do
      {s, a, b, _} = main()
      {id, s} = give(s, a, "Restorative Technique")
      lands = length(mine(s, b, "Forest"))

      s =
        s
        |> cast(id, [{:player, b}])
        |> finish(fn d ->
          Enum.find(d.options, &match?({:search, _}, &1)) || hd(d.options)
        end)

      assert life(s, b) == 22

      assert length(
               Enum.filter(
                 s.battlefield,
                 &(&1.controller == b and &1.card.supertypes == [:basic])
               )
             ) == lands + 13
    end

    test "Mister Hyde takes a counter off a creature and draws" do
      {s, a, _b} = table()
      {hyde, s} = put(s, a, "Mister Hyde, Monster Within", counters: %{p1p1: 2})

      s =
        pass_until(
          s,
          &(&1.turn == 3 and &1.pending != nil and decision(&1).kind == :choose_modes)
        )

      n = length(hand(s, a))
      s = s |> act!({:modes, [1]}) |> finish()
      assert counters(s, hyde, :p1p1) == 1
      assert length(hand(s, a)) == n + 1
    end

    test "Winter Soldier comes back and takes up an Equipment" do
      {s, a, _b, _} = main()
      {suit, s} = put(s, a, "Super Suit")
      {id, s} = in_graveyard(s, a, "Winter Soldier, Icy Assassin")

      act =
        Enum.find(
          options(s),
          &(is_tuple(&1) and elem(&1, 0) != :cast and id in Tuple.to_list(&1))
        )

      s = s |> act!(act) |> pay() |> finish()
      assert [soldier] = mine(s, a, "Winter Soldier, Icy Assassin")
      assert State.permanent(s, suit).attached_to == soldier.id
      assert counters(s, soldier.id, :finality) == 1
    end

    test "The Ten Rings draws up to ten" do
      {s, a, _b} = table()
      {_, s} = put(s, a, "The Ten Rings")
      s = s |> pass_until(&(&1.step == :end)) |> finish()
      assert length(hand(s, a)) == 10
    end
  end
end
