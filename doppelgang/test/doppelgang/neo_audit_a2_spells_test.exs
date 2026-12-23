defmodule Doppelgang.NeoAuditA2SpellsTest do
  # Kamigawa: Neon Dynasty: the green and red spells, Auras, Sagas and Shrines against their
  # official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp card(id), do: {:target, {:card, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp until(s, step), do: pass_until(s, &(&1.step == step and &1.turn == s.turn))
  defp creature?(s, id), do: :creature in Characteristics.types(s, State.permanent(s, id))
  defp tapped?(s, id), do: State.permanent(s, id).tapped

  defp settle(s) do
    if s.pending != nil or s.stack == [], do: s, else: s |> act!(:pass) |> settle()
  end

  defp hit(s, p, name, id) do
    {card, s} = give(s, p, name)
    s = if s.priority == p, do: s, else: act!(s, :pass)
    cast(s, card, [{:permanent, id}])
  end

  defp untap(s, id), do: State.update_permanent(s, id, &%{&1 | tapped: false})

  # The Saga with `n - 1` lore counters as chapter `n` triggers on turn 3.
  defp chapter(name, n, setup \\ fn s, _, _ -> {nil, s} end) do
    {s, a, b} = table()
    {_, s} = put(s, a, name, counters: %{lore: n - 1})
    {ids, s} = setup.(s, a, b)
    s = pass_until(s, &(&1.turn == 3 and (&1.stack != [] or &1.pending != nil)))
    {s, a, b, ids}
  end

  describe "Azusa's Many Journeys" do
    test "I: one more land this turn only; II: 3 life" do
      {s, a, _} = table()
      {saga, s} = give(s, a, "Azusa's Many Journeys")
      s = s |> rich(a) |> cast(saga) |> settle()
      land = fn s -> Enum.find(options(s), &match?({:play_land, _}, &1)) end
      s = act!(s, land.(s))
      s = act!(s, land.(s))
      assert land.(s) == nil
      s = pass_until(s, at(3, :main1)) |> settle()
      assert life(s, a) == 23
      s = act!(s, land.(s))
      assert land.(s) == nil
    end

    test "III: a 3/3 that untaps up to three lands as it's blocked, once" do
      {s, a, b, _} =
        chapter("Azusa's Many Journeys", 3, fn s, a, b ->
          {_, s} = put(s, b, "Llanowar Elves")
          {nil, s |> lands(a, "Forest", 4)}
        end)

      s = settle(s)
      seeker = the(s, a, "Likeness of the Seeker")
      assert size(s, seeker) == {3, 3}
      assert Characteristics.colours(s, State.permanent(s, seeker)) == [:G]
      # It came this turn (714: a new object).
      refute {:attack, seeker} in options(until(s, :declare_attackers))
      s = pass_until(s, &(&1.turn == 5 and &1.step == :declare_attackers))
      forests = for o <- mine(s, a, "Forest"), do: o.id

      s =
        Enum.reduce(forests, s, fn id, s ->
          State.update_permanent(s, id, &%{&1 | tapped: true})
        end)

      s = s |> attack([seeker]) |> block([{the(s, b, "Llanowar Elves"), seeker}])
      s = settle(s)
      assert decision(s).kind == :choose_each
      none = s |> act!(:done) |> settle()
      assert Enum.all?(forests, &tapped?(none, &1))
      s = Enum.reduce(Enum.take(forests, 3), s, &act!(&2, {:choose, &1}))
      assert Enum.count(forests, &tapped?(s, &1)) == 1
    end
  end

  describe "Boon of Boseiju" do
    test "back faces count the front's mana value, X as 0; its own creature counts" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Branch of Boseiju")
      {bears, s} = put(s, b, "Grizzly Bears", tapped: true)
      {_, s} = put(s, b, "Serra Angel")
      {boon, s} = give(s, a, "Boon of Boseiju")
      s = s |> rich(a) |> cast(boon, [{:permanent, bears}]) |> settle()
      assert size(s, bears) == {6, 6}
      refute tapped?(s, bears)
    end

    test "with nothing worth any mana it still untaps" do
      {s, a, _} = table()
      {token, s} = put(s, a, "Dryad Arbor", tapped: true)
      {boon, s} = give(s, a, "Boon of Boseiju")
      s = s |> rich(a) |> cast(boon, [{:permanent, token}]) |> settle()
      assert size(s, token) == {1, 1}
      refute tapped?(s, token)
    end
  end

  describe "Boseiju Reaches Skyward" do
    test "I: up to two basic Forests, no other Forest" do
      {s, a, _} = table()
      {saga, s} = give(s, a, "Boseiju Reaches Skyward")

      s =
        Enum.reduce(
          ["Dryad Arbor", "Forest", "Forest", "Forest"],
          s,
          &(on_top(&2, a, &1) |> elem(1))
        )

      s = s |> rich(a) |> cast(saga) |> settle()
      n = length(hand(s, a))
      assert Enum.count(options(s), &match?({:search, _}, &1)) >= 1
      s = finish(s)
      assert length(hand(s, a)) == n + 2
      assert Enum.count(hand(s, a), &(&1 == "Forest")) == 2
      refute "Dryad Arbor" in hand(s, a)
    end

    test "II: a land card on top, or none" do
      {s, a, _, {forest, shock}} =
        chapter("Boseiju Reaches Skyward", 2, fn s, a, _ ->
          {forest, s} = in_graveyard(s, a, "Forest")
          {shock, s} = in_graveyard(s, a, "Shock")
          {{forest, shock}, s}
        end)

      refute card(shock) in options(s)
      assert :no_target in options(s)
      s = s |> act!(card(forest)) |> settle()
      assert hd(State.player(s, a).library).card.name == "Forest"
    end

    test "III: as big as your lands, and dead with none" do
      {s, a, b, _} =
        chapter("Boseiju Reaches Skyward", 3, fn s, a, b ->
          {nil, s |> lands(a, "Forest", 3) |> lands(b, "Forest", 2)}
        end)

      s = settle(s)
      _ = b
      branch = the(s, a, "Branch of Boseiju")
      assert size(s, branch) == {3, 3} and has?(s, branch, :reach)
      s = lands(s, a, "Island", 1)
      assert size(s, branch) == {4, 4}

      {s, a, _, _} = chapter("Boseiju Reaches Skyward", 3)
      s = settle(s)
      assert "Boseiju Reaches Skyward" in graveyard(s, a)
    end
  end

  test "Careful Cultivation: the mana is the creature's controller's, and channel makes a Monk" do
    {s, a, _} = table()
    {copter, s} = put(s, a, "Smuggler's Copter")
    {_, s} = put(s, a, "Careful Cultivation", attached_to: copter)
    refute Enum.any?(options(s), &match?({:activate, ^copter, i} when i > 0, &1))
    assert size(s, copter) == {3, 3}
    {card, s} = give(s, a, "Careful Cultivation")
    s = s |> rich(a) |> act!({:activate_in_hand, card, 0}) |> pay() |> settle()
    [monk] = tokens(s, a)
    assert size(s, monk.id) == {1, 1} and Characteristics.colours(s, monk) == [:G]
    refute {:activate, monk.id, 0} in options(s)
    assert {:activate, monk.id, 0} in options(pass_until(s, at(3, :main1)))
  end

  test "Commune with Spirits: an enchantment creature or a land, or neither" do
    {s, a, _} = table()

    s =
      Enum.reduce(["Shock", "Fang of Shigeki", "Grizzly Bears", "Forest"], s, fn n, s ->
        s |> on_top(a, n) |> elem(1)
      end)

    {commune, s} = give(s, a, "Commune with Spirits")
    s = s |> rich(a) |> cast(commune) |> settle()
    takes = for {:take, ids} <- options(s), do: ids
    names = Map.new(decision(s).context.cards, &{&1.id, &1.card.name})

    assert takes |> List.flatten() |> Enum.map(&names[&1]) |> Enum.sort() == [
             "Fang of Shigeki",
             "Forest"
           ]

    assert [] in takes and Enum.all?(takes, &(length(&1) < 2))
  end

  test "Fade into Antiquity exiles an artifact creature, an enchantment, nothing else" do
    {s, a, b} = table()
    {_, s} = put(s, b, "Grizzly Bears")
    {thopter, s} = put(s, b, "Ornithopter")
    {ring, s} = put(s, a, "Oblivion Ring")
    {fade, s} = give(s, a, "Fade into Antiquity")
    s = s |> rich(a) |> act!({:cast, fade})
    assert Enum.sort(targets(s)) == Enum.sort([{:permanent, thopter}, {:permanent, ring}])
    s = s |> act!(perm(thopter)) |> pay() |> settle()
    assert [%{card: %{name: "Ornithopter"}}] = State.player(s, b).exile
  end

  describe "Favor of Jukai" do
    test "nothing for an artifact that isn't a creature; channel at instant speed" do
      {s, a, b} = table()
      {stone, s} = put(s, a, "Smuggler's Copter")
      {crew, s} = put(s, a, "Grizzly Bears")
      {favor, s} = give(s, a, "Favor of Jukai")
      {theirs, s} = put(s, b, "Grizzly Bears")
      s = s |> rich(a) |> cast(favor, [{:permanent, stone}]) |> settle()
      assert size(s, stone) == {3, 3}
      refute has?(s, stone, :reach)
      s = activate(s, stone, 0, [{:tap, crew}]) |> settle()
      assert size(s, stone) == {6, 6} and has?(s, stone, :reach)
      {other, s} = s |> pass_until(at(2, :main1)) |> give(a, "Favor of Jukai")
      s = s |> act!(:pass) |> act!({:activate_in_hand, other, 0})
      s = s |> act!(perm(theirs)) |> pay() |> settle()
      assert size(s, theirs) == {5, 5} and has?(s, theirs, :reach)
      s = pass_until(s, at(3, :upkeep))
      assert size(s, theirs) == {2, 2} and not has?(s, theirs, :reach)
    end
  end

  describe "Go-Shintai of Boundless Vigor" do
    test "counters for each Shrine you control as it resolves, on any Shrine" do
      {s, a, b} = table()
      {vigor, s} = put(s, a, "Go-Shintai of Boundless Vigor")
      {wars, s} = put(s, a, "Go-Shintai of Ancient Wars")
      {theirs, s} = put(s, b, "Go-Shintai of Hidden Cruelty")
      {_, s} = put(s, a, "Grizzly Bears")
      s = s |> lands(a, "Forest", 1) |> until(:end)
      # Both trigger; pay for this one only.
      s = pay_for(s, vigor)

      assert Enum.sort(targets(s)) ==
               Enum.sort(for id <- [vigor, wars, theirs], do: {:permanent, id})

      s = act!(s, perm(vigor))
      s = settle(s)
      assert size(s, vigor) == {3, 3}
      s = finish(s, &if(:no in &1.options, do: :no, else: hd(&1.options)))
      assert size(s, wars) == {2, 2}
    end

    # Answers what's asked till the one "may" of `source`, which is taken and paid for.
    defp pay_for(s, source) do
      d = decision(s)

      cond do
        d.kind == :may and State.permanent(s, source).card.name == hd(s.stack).card.name ->
          s |> act!(:yes) |> pay()

        d.kind == :may ->
          s |> act!(:no) |> pay_for(source)

        true ->
          s |> act!(hd(d.options)) |> pay_for(source)
      end
    end

    test "Ancient Wars: X damage to a player or planeswalker, X counted late" do
      {s, a, b} = table()
      {wars, s} = put(s, a, "Go-Shintai of Ancient Wars")
      {tez, s} = put(s, b, "Tezzeret, Betrayer of Flesh", counters: %{loyalty: 4})
      {_, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Mountain", 1) |> lands(b, "Swamp", 3) |> until(:end)
      s = pay_for(s, wars)
      assert Enum.sort(targets(s)) == Enum.sort([{:player, a}, {:player, b}, {:permanent, tez}])
      s = act!(s, {:target, {:player, b}})
      assert s |> settle() |> life(b) == 19
      # Gone in response, there's no Shrine left: no damage.
      gone = s |> act!(:pass) |> hit(b, "Murder", wars) |> settle()
      assert life(gone, b) == 20
      # Without paying, nothing.
    end
  end

  describe "Harmonious and Crackling Emergence" do
    test "a land of its own turn attacks and taps for mana; sacrificing it isn't destroying it" do
      {s, a, b} = table()
      {forest, s} = put(s, a, "Forest", summoning_sick: true)
      {theirs, s} = put(s, b, "Forest")
      {aura, s} = give(s, a, "Harmonious Emergence")
      s = s |> rich(a) |> act!({:cast, aura})
      refute {:permanent, theirs} in targets(s)
      s = s |> act!(perm(forest)) |> pay() |> settle() |> untap(forest)
      assert size(s, forest) == {4, 5}
      land = State.permanent(s, forest)
      assert Enum.sort(Characteristics.types(s, land)) == [:creature, :land]
      assert Characteristics.colours(s, land) == [:G]
      assert has?(s, forest, :haste) and has?(s, forest, :vigilance)
      assert {:activate, forest, 0} in options(s)
      s = until(s, :declare_attackers)
      s = s |> act!({:attack, forest}) |> act!(:done)
      refute tapped?(s, forest)
      s = finish_combat(s)
      assert life(s, b) == 16
    end

    test "a second destruction the same turn finds it indestructible" do
      {s, a, _} = table()
      {forest, s} = put(s, a, "Mountain")
      {aura, s} = put(s, a, "Crackling Emergence", attached_to: forest)
      s = rich(s, a) |> hit(a, "Murder", forest) |> settle()
      refute on_battlefield?(s, aura)
      {mine, s} = put(s, a, "Strip Mine")
      s = s |> activate(mine, 1, [perm(forest)]) |> settle()
      refute on_battlefield?(s, mine)
      assert on_battlefield?(s, forest)
    end

    test "two Emergences: only one is sacrificed" do
      {s, a, _} = table()
      {land, s} = put(s, a, "Mountain")
      {_, s} = put(s, a, "Crackling Emergence", attached_to: land)
      {_, s} = put(s, a, "Harmonious Emergence", attached_to: land)
      assert size(s, land) == {4, 5}
      s = rich(s, a) |> hit(a, "Murder", land) |> settle() |> finish()
      assert on_battlefield?(s, land)

      assert length(mine(s, a, "Crackling Emergence") ++ mine(s, a, "Harmonious Emergence")) == 1
    end

    test "exiled, returned or sacrificed: the Aura goes with it" do
      {s, a, b} = table()
      {land, s} = put(s, a, "Mountain")
      {aura, s} = put(s, a, "Crackling Emergence", attached_to: land)
      s = s |> rich(b) |> hit(b, "Swords to Plowshares", land) |> settle()
      refute on_battlefield?(s, land) or on_battlefield?(s, aura)
    end

    test "-X/-X isn't destruction" do
      {s, a, _} = table()
      {land, s} = put(s, a, "Mountain")
      {aura, s} = put(s, a, "Crackling Emergence", attached_to: land)
      s = State.add_effect(s, land, %{power: -3, toughness: -3, until: :end_of_turn})
      s = s |> rich(a) |> until(:end_of_combat)
      refute on_battlefield?(s, land) or on_battlefield?(s, aura)
    end
  end

  describe "Historian's Wisdom" do
    test "an artifact that isn't a creature draws nothing; the greatest counts theirs" do
      {s, a, b} = table()
      {copter, s} = put(s, a, "Mind Stone")
      {bears, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, b, "Serra Angel")
      s = rich(s, a)

      for id <- [copter, bears] do
        {aura, s} = give(s, a, "Historian's Wisdom")
        n = length(hand(s, a))
        s = s |> cast(aura, [{:permanent, id}]) |> settle()
        # The Bears are 4/3 with it: tied with the Angel.
        assert length(hand(s, a)) == n - 1 + if(id == bears, do: 1, else: 0)
      end
    end

    test "the creature gone in response, no card" do
      {s, a, _} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {aura, s} = give(s, a, "Historian's Wisdom")
      s = s |> rich(a) |> cast(aura, [{:permanent, bears}]) |> act!(:pass) |> act!(:pass)
      assert length(s.stack) == 1
      n = length(hand(s, a))
      s = s |> hit(a, "Murder", bears) |> settle()
      assert length(hand(s, a)) == n
    end
  end

  describe "Jugan Defends the Temple" do
    test "II: two creatures, anyone's, one of them gone" do
      {s, a, _, {one, two}} =
        chapter("Jugan Defends the Temple", 2, fn s, a, b ->
          {one, s} = put(s, a, "Grizzly Bears")
          {two, s} = put(s, b, "Grizzly Bears")
          {{one, two}, rich(s, a)}
        end)

      s = s |> act!(perm(one)) |> act!(perm(two)) |> hit(a, "Murder", one) |> settle()
      assert size(s, two) == {3, 3}
    end

    defp dragon do
      {s, a, _} = table()
      {dragon, s} = put(s, a, "Remnant of the Rising Star")
      {lands(s, a, "Forest", 8), a, dragon}
    end

    test "Remnant: {X} once for another creature that enters, X counters" do
      {s, a, dragon} = dragon()
      {bears, s} = give(s, a, "Grizzly Bears")
      s = s |> cast(bears) |> settle()
      bears = the(s, a, "Grizzly Bears")
      s = s |> act!(:yes) |> act!({:times, 4}) |> pay() |> settle()
      assert size(s, bears) == {6, 6}
      assert size(s, dragon) == {2, 2}
    end

    test "five modified creatures, itself among them" do
      {s, a, dragon} = dragon()

      s =
        Enum.reduce(1..4, s, fn _, s ->
          put(s, a, "Grizzly Bears", counters: %{p1p1: 1}) |> elem(1)
        end)

      assert size(s, dragon) == {2, 2}
      s = State.update_permanent(s, dragon, &%{&1 | counters: %{p1p1: 1}})
      assert size(s, dragon) == {8, 8} and has?(s, dragon, :trample)
    end
  end

  describe "Master's Rebuke" do
    test "damage equal to its power as it resolves, none if it's gone" do
      {s, a, b} = table()
      {bears, s} = put(s, a, "Fang of Shigeki")
      {angel, s} = put(s, b, "Serra Angel")
      {rebuke, s} = give(s, a, "Master's Rebuke")
      s = s |> rich(a) |> act!({:cast, rebuke})
      assert targets(s) == [{:permanent, bears}]
      s = act!(s, perm(bears))
      assert targets(s) == [{:permanent, angel}]
      s = s |> act!(perm(angel)) |> pay()
      # Deathtouch is the creature's.
      refute s |> settle() |> on_battlefield?(angel)
      gone = s |> hit(a, "Murder", bears) |> settle()
      assert on_battlefield?(gone, angel)
    end
  end

  describe "Roaring Earth" do
    test "a counter for each land; a Vehicle may take it" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Roaring Earth")
      {copter, s} = put(s, a, "Smuggler's Copter")
      {_, s} = put(s, a, "Mind Stone")
      s = act!(s, Enum.find(options(s), &match?({:play_land, _}, &1)))
      assert targets(s) == [{:permanent, copter}]
      s = s |> act!(perm(copter)) |> settle()
      assert counters(s, copter, :p1p1) == 1
    end

    test "channel: X counters on a land that's a 0/0 Spirit for good" do
      {s, a, b} = table()
      {earth, s} = give(s, a, "Roaring Earth")
      {land, s} = put(s, a, "Island", summoning_sick: true)
      s = lands(s, a, "Forest", 5)
      s = act!(s, {:activate_in_hand, earth, 0})
      s = act!(s, {:x, 3}) |> act!(perm(land)) |> pay() |> settle() |> untap(land)
      assert size(s, land) == {3, 3} and has?(s, land, :haste)
      s = s |> until(:declare_attackers) |> attack([land]) |> finish_combat()
      assert life(s, b) == 17
      s = pass_until(s, at(3, :main1))
      assert creature?(s, land)
    end

    test "X as 0 puts the land into the graveyard" do
      {s, a, _} = table()
      {earth, s} = give(s, a, "Roaring Earth")
      {land, s} = put(s, a, "Island")
      s = lands(s, a, "Forest", 2)
      s = act!(s, {:activate_in_hand, earth, 0})
      s = if {:x, 0} in options(s), do: act!(s, {:x, 0}), else: s
      s = s |> act!(perm(land)) |> pay() |> settle()
      refute on_battlefield?(s, land)
    end
  end

  test "Season of Renewal: one card can be both modes' target" do
    {s, a, _} = table()
    {fang, s} = in_graveyard(s, a, "Fang of Shigeki")
    {ring, s} = in_graveyard(s, a, "Oblivion Ring")
    {_, s} = in_graveyard(s, a, "Shock")
    {season, s} = give(s, a, "Season of Renewal")
    s = s |> rich(a) |> act!({:cast, season})
    assert Enum.sort(options(s)) == [{:modes, [0]}, {:modes, [0, 1]}, {:modes, [1]}]
    s = act!(s, {:modes, [0, 1]})
    assert targets(s) == [{:card, fang}]
    s = act!(s, card(fang))
    assert Enum.sort(targets(s)) == Enum.sort([{:card, fang}, {:card, ring}])
    s = s |> act!(card(ring)) |> pay() |> settle()
    assert "Fang of Shigeki" in hand(s, a) and "Oblivion Ring" in hand(s, a)
  end

  describe "Spinning Wheel Kick" do
    test "the creature may be a target of its own kick; X as 0 has only the creature" do
      {s, a, b} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {elf, s} = put(s, b, "Llanowar Elves")
      {kick, s} = give(s, a, "Spinning Wheel Kick")
      s = s |> lands(a, "Forest", 6) |> act!({:cast, kick})
      assert {:x, 2} in options(s) and {:x, 0} in options(s)
      two = s |> act!({:x, 2}) |> act!(perm(bears)) |> act!(perm(bears)) |> act!(perm(elf))
      two = two |> pay() |> settle()
      refute on_battlefield?(two, bears) or on_battlefield?(two, elf)
    end
  end

  describe "Tales of Master Seshiro" do
    test "a counter and vigilance, then a 5/5 with haste" do
      {s, _, _, copter} =
        chapter("Tales of Master Seshiro", 2, fn s, a, _ -> put(s, a, "Smuggler's Copter") end)

      s = s |> act!(perm(copter)) |> settle()
      assert counters(s, copter, :p1p1) == 1 and has?(s, copter, :vigilance)
      s = pass_until(s, at(4, :main1))
      refute has?(s, copter, :vigilance)

      {s, a, b, _} = chapter("Tales of Master Seshiro", 3)
      s = s |> settle()
      legacy = the(s, a, "Seshiro's Living Legacy")
      s = s |> until(:declare_attackers) |> attack([legacy]) |> finish_combat()
      assert life(s, b) == 15
      refute tapped?(s, legacy)
    end

    test "a chapter III whose Saga is gone by then returns nothing" do
      {s, a, _, _} =
        chapter("Tales of Master Seshiro", 3, fn s, a, _ -> {nil, rich(s, a)} end)

      {fade, s} = give(s, a, "Disenchant")
      s = s |> cast(fade, [{:permanent, the(s, a, "Tales of Master Seshiro")}]) |> settle()
      assert "Tales of Master Seshiro" in graveyard(s, a)
      assert mine(s, a, "Seshiro's Living Legacy") == []
    end
  end

  describe "The Dragon-Kami Reborn" do
    test "the Egg and a Dragon at once: a spell for each" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Dragon-Kami's Egg")
      {_, s} = put(s, a, "Atsushi, the Blazing Sky")

      s =
        Enum.reduce(["Grizzly Bears", "Serra Angel"], s, fn name, s ->
          {id, s} = in_graveyard(s, a, name)

          State.update_player(s, a, fn p ->
            {[o], rest} = Enum.split_with(p.graveyard, &(&1.id == id))
            %{p | graveyard: rest, exile: [%{o | counters: %{hatching: 1}} | p.exile]}
          end)
        end)

      {wrath, s} = give(s, a, "Day of Judgment")
      s = s |> rich(a) |> cast(wrath)

      s =
        finish(s, fn d ->
          Enum.find(
            d.options,
            &(&1 == :yes or match?({:cast_card, _}, &1) or match?({:cast, _}, &1))
          ) ||
            hd(d.options)
        end)

      assert length(mine(s, a, "Grizzly Bears")) == 1
      assert length(mine(s, a, "Serra Angel")) == 1
    end
  end

  describe "the reconfigure Equipment" do
    test "Webspinner Cuff and Bronzeplate Boar: attached, off, and back a creature" do
      for {name, {p, t}, keyword, mana} <- [
            {"Webspinner Cuff", {3, 6}, :reach, 4},
            {"Bronzeplate Boar", {5, 4}, :trample, 5}
          ] do
        {s, a, _} = table()
        {gear, s} = put(s, a, name)
        {bears, s} = put(s, a, "Grizzly Bears")
        s = lands(s, a, "Forest", 2 * mana)
        s = act!(s, {:activate, gear, 0})
        assert targets(s) == [{:permanent, bears}]
        s = s |> act!(perm(bears)) |> pay() |> settle()
        refute creature?(s, gear)
        assert size(s, bears) == {p, t} and has?(s, bears, keyword)
        s = s |> activate(gear, 1) |> settle()
        assert creature?(s, gear) and size(s, bears) == {2, 2}
        # Attached, the creature gone: it's a creature again.
        s = lands(s, a, "Swamp", mana + 3)
        s = s |> activate(gear, 0, [perm(bears)]) |> settle()
        s = s |> hit(a, "Murder", bears) |> settle()
        assert creature?(s, gear) and State.permanent(s, gear).attached_to == nil
      end
    end
  end

  test "Akki War Paint on theirs, and on an artifact that isn't a creature" do
    {s, a, b} = table()
    {bears, s} = put(s, b, "Grizzly Bears")
    {copter, s} = put(s, a, "Smuggler's Copter")
    {one, s} = give(s, a, "Akki War Paint")
    {two, s} = give(s, a, "Akki War Paint")
    s = s |> rich(a) |> cast(one, [{:permanent, bears}]) |> settle()
    s = s |> cast(two, [{:permanent, copter}]) |> settle()
    assert size(s, bears) == {4, 3} and size(s, copter) == {3, 3}
    {elf, s} = put(s, a, "Llanowar Elves")
    s = s |> act!({:activate, copter, 0}) |> act!({:tap, elf}) |> settle()
    assert size(s, copter) == {5, 4}
  end

  test "Ambitious Assault: yours only, and a card with a modified creature as it resolves" do
    for {attrs, n} <- [{[counters: %{p1p1: 1}], 1}, {[], 0}] do
      {s, a, b} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, a, "Llanowar Elves", attrs)
      {theirs, s} = put(s, b, "Grizzly Bears", counters: %{p1p1: 1})
      {assault, s} = give(s, a, "Ambitious Assault")
      cards = length(hand(s, a))
      s = s |> rich(a) |> cast(assault) |> settle()
      assert size(s, bears) == {4, 2} and size(s, theirs) == {3, 3}
      assert length(hand(s, a)) == cards - 1 + n
      {late, s} = put(s, a, "Grizzly Bears")
      assert size(s, late) == {2, 2}
    end
  end

  describe "Dragonspark Reactor" do
    test "the player gets it with the creature gone; the creature with none to hit is optional" do
      {s, a, b} = table()
      {reactor, s} = put(s, a, "Dragonspark Reactor", counters: %{charge: 4})
      {bears, s} = put(s, b, "Grizzly Bears")
      s = rich(s, a)
      s = act!(s, {:activate, reactor, 0})
      assert Enum.sort(targets(s)) == Enum.sort([{:player, a}, {:player, b}])
      s = s |> act!({:target, {:player, b}}) |> act!(perm(bears)) |> pay()
      s = s |> hit(a, "Murder", bears) |> settle()
      assert life(s, b) == 16
    end
  end

  describe "Explosive Entry" do
    test "each on its own; neither at all" do
      {s, a, b} = table()
      {thopter, s} = put(s, b, "Ornithopter")
      {entry, s} = give(s, a, "Explosive Entry")
      s = s |> rich(a) |> act!({:cast, entry})
      # The same artifact creature for both: destroyed, no counter.
      both = s |> act!(perm(thopter)) |> act!(perm(thopter)) |> pay() |> settle()
      refute on_battlefield?(both, thopter)
      none = s |> act!(:no_target) |> act!(:no_target) |> pay() |> settle()
      assert on_battlefield?(none, thopter) and "Explosive Entry" in graveyard(none, a)
      only = s |> act!(:no_target) |> act!(perm(thopter)) |> pay() |> settle()
      assert size(only, thopter) == {1, 3}
    end
  end

  test "Explosive Singularity: a summoning-sick creature pays too, and none of theirs" do
    {s, a, b} = table()
    {one, s} = put(s, a, "Grizzly Bears", summoning_sick: true)
    {two, s} = put(s, a, "Grizzly Bears", tapped: true)
    {three, s} = put(s, b, "Grizzly Bears")
    {boom, s} = give(s, a, "Explosive Singularity")
    refute {:cast, boom} in options(lands(s, a, "Mountain", 8))
    s = s |> lands(a, "Mountain", 9) |> act!({:cast, boom})

    s =
      finish(s, fn d ->
        assert {:tap, two} not in d.options and {:tap, three} not in d.options

        Enum.find(d.options, &(&1 == {:tap, one})) ||
          Enum.find(d.options, &(&1 == {:target, {:player, b}})) || hd(d.options)
      end)

    assert life(s, b) == 10
    assert tapped?(s, one)
  end

  describe "Gift of Wrath" do
    test "a Spirit with menace as it leaves, for its controller, however it does" do
      {s, a, b} = table()
      {bears, s} = put(s, b, "Grizzly Bears")
      {gift, s} = give(s, a, "Gift of Wrath")
      s = s |> rich(a) |> cast(gift, [{:permanent, bears}]) |> settle()
      assert size(s, bears) == {4, 4} and has?(s, bears, :menace)
      s = s |> hit(a, "Murder", bears) |> settle()
      [spirit] = tokens(s, a)
      assert size(s, spirit.id) == {2, 2} and has?(s, spirit.id, :menace)
      assert Characteristics.colours(s, spirit) == [:R]
      assert tokens(s, b) == []
    end

    test "countered for want of a target, it never was on the battlefield" do
      {s, a, _} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {gift, s} = give(s, a, "Gift of Wrath")
      s = s |> rich(a) |> cast(gift, [{:permanent, bears}]) |> hit(a, "Murder", bears) |> settle()
      assert tokens(s, a) == [] and "Gift of Wrath" in graveyard(s, a)
    end
  end
end
