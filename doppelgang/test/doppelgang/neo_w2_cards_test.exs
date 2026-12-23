defmodule Doppelgang.NeoW2CardsTest do
  # Dragons, enchantment themes and the Invoke cycle of Kamigawa: Neon Dynasty, against their
  # official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.Agents.Rules
  alias Doppelgang.State

  defp perm(id), do: {:target, {:permanent, id}}
  defp card(id), do: {:target, {:card, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp until(s, step), do: pass_until(s, &(&1.step == step and &1.turn == s.turn))
  defp in_hand(s, p, name), do: Enum.find(State.hand(s, p), &(&1.card.name == name)).id

  # Passes until the stack is empty or something is asked.
  defp settle(s) do
    if s.pending != nil or s.stack == [], do: s, else: s |> act!(:pass) |> settle()
  end

  defp kill(s, p, id) do
    {murder, s} = give(s, p, "Murder")
    s |> cast(murder, [{:permanent, id}]) |> settle()
  end

  describe "Satsuki, the Living Lore" do
    test "a lore counter on each of your Sagas, as a sorcery, triggering their chapters" do
      {s, a, b} = table()
      {satsuki, s} = put(s, a, "Satsuki, the Living Lore")
      {mine, s} = put(s, a, "Tribute to Horobi", counters: %{lore: 1})
      {theirs, s} = put(s, b, "Tribute to Horobi", counters: %{lore: 1})
      s = s |> activate(satsuki, 0) |> act!(:pass) |> act!(:pass)
      assert counters(s, mine, :lore) == 2 and counters(s, theirs, :lore) == 1
      s = settle(s)
      assert length(tokens(s, b)) == 1
      s = until(s, :end)
      refute {:activate, satsuki, 0} in options(s)
    end

    test "dying, returns a Saga or enchantment creature, a Saga card, or nothing" do
      {s, a, b} = table()
      {satsuki, s} = put(s, a, "Satsuki, the Living Lore")
      {saga, s} = put(s, a, "Tribute to Horobi", counters: %{lore: 1})
      {weaver, s} = put(s, a, "Weaver of Harmony")
      {_, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, a, "Spirit-Sister's Call")
      {_, s} = put(s, b, "Weaver of Harmony")
      {dead, s} = in_graveyard(s, a, "The Kami War")
      {_, s} = in_graveyard(s, a, "Spirit-Sister's Call")
      s = s |> rich(a) |> kill(a, satsuki)
      assert options(s) == [{:modes, [0]}, {:modes, [1]}, {:modes, []}]
      first = act!(s, {:modes, [0]})
      assert Enum.sort(targets(first)) == [{:permanent, saga}, {:permanent, weaver}]
      first = first |> act!(perm(saga)) |> settle()
      assert "Tribute to Horobi" in hand(first, a)
      second = act!(s, {:modes, [1]})
      assert targets(second) == [{:card, dead}]
      second = second |> act!(card(dead)) |> settle()
      assert "The Kami War" in hand(second, a)
      none = act!(s, {:modes, []})
      assert none.stack == [] and on_battlefield?(none, saga)
    end
  end

  test "Go-Shintai of Hidden Cruelty: {1} to destroy a creature no tougher than your Shrines" do
    {s, a, b} = table()
    {shrine, s} = put(s, a, "Go-Shintai of Hidden Cruelty")
    {elves, s} = put(s, b, "Llanowar Elves")
    {bears, s} = put(s, b, "Grizzly Bears")
    # One of theirs doesn't count.
    {_, s} = put(s, b, "Go-Shintai of Hidden Cruelty")
    s = s |> lands(a, "Swamp", 1) |> until(:end) |> settle()
    assert decision(s).kind == :may
    s = s |> act!(:yes) |> pay()
    assert targets(s) == [{:permanent, elves}]
    s = s |> act!(perm(elves)) |> settle()
    refute on_battlefield?(s, elves)
    assert on_battlefield?(s, bears) and has?(s, shrine, :deathtouch)
  end

  test "Go-Shintai: X is counted again as the ability resolves" do
    {s, a, b} = table()
    {shrine, s} = put(s, a, "Go-Shintai of Hidden Cruelty")
    {elves, s} = put(s, b, "Llanowar Elves")
    s = s |> lands(a, "Swamp", 1) |> lands(b, "Swamp", 3) |> until(:end) |> settle()
    s = s |> act!(:yes) |> pay() |> act!(perm(elves)) |> act!(:pass)
    {murder, s} = give(s, b, "Murder")
    s = s |> cast(murder, [{:permanent, shrine}]) |> settle()
    refute on_battlefield?(s, shrine)
    assert on_battlefield?(s, elves)
  end

  describe "Weaver of Harmony" do
    test "other enchantment creatures of yours get +1/+1" do
      {s, a, b} = table()
      {weaver, s} = put(s, a, "Weaver of Harmony")
      {shrine, s} = put(s, a, "Go-Shintai of Hidden Cruelty")
      {bears, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Go-Shintai of Hidden Cruelty")
      assert size(s, weaver) == {2, 2} and size(s, shrine) == {3, 3}
      assert size(s, bears) == {2, 2} and size(s, theirs) == {2, 2}
    end

    test "copies an ability of an enchantment source, with a new target" do
      {s, a, b} = table()
      {weaver, s} = put(s, a, "Weaver of Harmony")
      {one, s} = put(s, b, "Grizzly Bears")
      {two, s} = put(s, b, "Mind Stone")
      {war, s} = give(s, a, "The Kami War")
      s = s |> rich(a) |> cast(war) |> settle()
      s = act!(s, perm(one))
      s = s |> activate(weaver, 0, [{:target, {:spell, hd(s.stack).id}}])
      s = s |> act!(:pass) |> act!(:pass)
      assert perm(two) in options(s)
      s = s |> act!(perm(two)) |> settle()
      assert Enum.sort(exiled(s, b)) == ["Grizzly Bears", "Mind Stone"]
    end

    test "copies a chapter with the mode chosen for it" do
      {s, a, b} = table()
      {weaver, s} = put(s, a, "Weaver of Harmony")
      {one, s} = put(s, b, "Llanowar Elves")
      {two, s} = put(s, b, "Llanowar Elves")
      {life, s} = give(s, a, "Life of Toshiro Umezawa")
      s = s |> rich(a) |> cast(life) |> settle() |> act!({:modes, [1]}) |> act!(perm(one))
      s = activate(s, weaver, 0, [{:target, {:spell, hd(s.stack).id}}])
      s = s |> act!(:pass) |> act!(:pass) |> act!(perm(two)) |> settle()
      refute on_battlefield?(s, one) or on_battlefield?(s, two)
    end

    test "not an ability of another kind of source" do
      {s, a, _} = table()
      {weaver, s} = put(s, a, "Weaver of Harmony")
      {stone, s} = put(s, a, "Mind Stone")
      s = s |> lands(a, "Forest", 3) |> activate(stone, 1)
      refute {:activate, weaver, 0} in options(s)
    end
  end

  describe "Spirit-Sister's Call" do
    setup do
      {s, a, b} = table()
      {_, s} = put(s, a, "Spirit-Sister's Call")
      {bears, s} = put(s, a, "Grizzly Bears")
      {stone, s} = put(s, a, "Mind Stone")
      {angel, s} = in_graveyard(s, a, "Serra Angel")
      {shock, s} = in_graveyard(s, a, "Shock")
      s = s |> rich(a) |> until(:end)
      %{s: s, a: a, b: b, bears: bears, stone: stone, angel: angel, shock: shock}
    end

    test "trades a permanent of the same card type for the card", c do
      assert targets(c.s) == [{:card, c.angel}]
      s = c.s |> act!(card(c.angel)) |> settle() |> act!(:yes)
      # Not the artifact, the lands or the enchantment.
      assert options(s) == [{:sacrifice, c.bears}]
      s = s |> act!({:sacrifice, c.bears}) |> settle()
      angel = the(s, c.a, "Serra Angel")
      refute on_battlefield?(s, c.bears)

      # Leaving the battlefield it's exiled, even bounced, and even with the Call gone.
      s = kill(s, c.a, angel)
      assert exiled(s, c.a) == ["Serra Angel"]
      refute "Serra Angel" in graveyard(s, c.a)
      assert graveyard(s, c.a) |> Enum.member?("Grizzly Bears")
    end

    test "nothing returns if nothing is sacrificed", c do
      s = c.s |> act!(card(c.angel)) |> settle() |> act!(:no) |> settle()
      assert on_battlefield?(s, c.bears)
      assert "Serra Angel" in graveyard(s, c.a)
    end

    test "with no permanent of that type there's nothing to choose", c do
      s = %{c.s | battlefield: Enum.reject(c.s.battlefield, &(&1.id == c.bears))}
      s = s |> act!(card(c.angel)) |> settle()
      assert s.stack == [] and s.pending == nil
      assert "Serra Angel" in graveyard(s, c.a)
    end
  end

  describe "Light-Paws, Emperor's Voice" do
    defp light_paws(library, others) do
      {s, a, b} = table()
      {paws, s} = put(s, a, "Light-Paws, Emperor's Voice")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = Enum.reduce(others, s, fn n, s -> s |> put(a, n, attached_to: bears) |> elem(1) end)
      s = Enum.reduce(library, s, fn n, s -> s |> on_top(a, n) |> elem(1) end)
      {rich(s, a), a, b, paws, bears}
    end

    test "an Aura you cast finds another of no greater mana value and a new name" do
      {s, a, _, paws, bears} =
        light_paws(["Rancor", "Planar Disruption", "Clawing Torment", "All That Glitters"], [
          "Clawing Torment"
        ])

      {aura, s} = give(s, a, "Planar Disruption")
      s = s |> cast(aura, [{:permanent, bears}]) |> settle()
      assert decision(s).kind == :may
      s = act!(s, :yes)
      found = for o <- decision(s).context.found, do: o.card.name
      # Not Planar Disruption or Clawing Torment, which they control.
      assert Enum.sort(found) == ["All That Glitters", "Rancor"]

      s =
        s |> act!({:search, Enum.find(decision(s).context.found, &(&1.card.name == "Rancor")).id})

      s = settle(s)
      assert hd(mine(s, a, "Rancor")).attached_to == paws
      assert size(s, paws) == {4, 2}
      # It wasn't cast, so it finds nothing more.
      assert s.stack == [] and s.pending == nil
    end

    test "the mana value is a limit" do
      {s, a, _, _, bears} = light_paws(["All That Glitters"], [])
      {aura, s} = give(s, a, "Rancor")
      s = s |> cast(aura, [{:permanent, bears}]) |> settle() |> act!(:yes) |> settle()
      assert s.stack == [] and mine(s, a, "All That Glitters") == []
    end
  end

  describe "Hidetsugu, Devouring Chaos" do
    test "sacrifices a creature to scry 2" do
      {s, a, _} = table()
      {ogre, s} = put(s, a, "Hidetsugu, Devouring Chaos")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> lands(a, "Swamp", 1) |> activate(ogre, 0, [{:sacrifice, bears}]) |> settle()
      assert decision(s).kind == :scry and length(decision(s).context.cards) == 2
    end

    test "exiles the top card, playable this turn, and deals its mana value in damage" do
      {s, a, b} = table()
      {ogre, s} = put(s, a, "Hidetsugu, Devouring Chaos")
      {_, s} = on_top(s, a, "Grizzly Bears")
      s = s |> rich(a) |> activate(ogre, 1) |> settle()
      assert decision(s).kind == :target
      s = s |> act!({:target, {:player, b}}) |> settle()
      assert life(s, b) == 18
      bears = hd(State.player(s, a).exile).id

      assert Enum.any?(options(s), &match?({:cast_with, ^bears, _}, &1)) or
               {:cast, bears} in options(s)

      s = until(s, :end)
      refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == bears))
    end

    test "a land deals nothing, and may be played as the turn's land" do
      {s, a, b} = table()
      {ogre, s} = put(s, a, "Hidetsugu, Devouring Chaos")
      {_, s} = on_top(s, a, "Island")
      s = s |> lands(a, "Mountain", 3) |> activate(ogre, 1) |> settle()
      assert s.pending == nil and life(s, b) == 20
      island = hd(State.player(s, a).exile).id
      assert {:play_exiled_land, island} in options(s)
    end
  end

  describe "Kairi, the Swirling Sky" do
    test "returns nonland permanents with total mana value 6 or less" do
      {s, a, b} = table()
      {kairi, s} = put(s, a, "Kairi, the Swirling Sky")
      {angel, s} = put(s, b, "Serra Angel")
      {bears, s} = put(s, b, "Grizzly Bears")
      {elves, s} = put(s, b, "Llanowar Elves")
      {dragon, s} = put(s, b, "Shivan Dragon")
      s = s |> rich(a) |> kill(a, kairi) |> act!({:modes, [0]})

      assert Enum.sort(targets(s)) ==
               Enum.sort(for(id <- [angel, bears, elves, dragon], do: {:permanent, id}))

      s = act!(s, perm(angel))
      # 5 so far: only one more fits.
      assert options(s) == [perm(elves), :done]
      s = act!(s, perm(elves))
      s = settle(s)
      assert Enum.sort(["Serra Angel", "Llanowar Elves"] -- hand(s, b)) == []
      assert on_battlefield?(s, bears) and on_battlefield?(s, dragon)
    end

    test "or mills six and takes back up to two instants and sorceries" do
      {s, a, _} = table()
      {kairi, s} = put(s, a, "Kairi, the Swirling Sky")
      assert State.permanent(s, kairi).card.ward == [3]

      s =
        Enum.reduce(
          ["Shock", "Grizzly Bears", "Divination"],
          s,
          &(&2 |> on_top(a, &1) |> elem(1))
        )

      s = s |> rich(a) |> kill(a, kairi) |> act!({:modes, [1]}) |> settle()
      assert length(graveyard(s, a)) == 6 + 2
      d = decision(s)
      names = for o <- d.context.cards, do: o.card.name
      assert Enum.sort(names) == ["Divination", "Murder", "Shock"]
      assert {:take, []} in d.options
      ids = for o <- d.context.cards, o.card.name != "Murder", do: o.id

      s =
        s
        |> act!(Enum.find(d.options, fn {:take, t} -> Enum.sort(t) == Enum.sort(ids) end))
        |> settle()

      assert ["Shock", "Divination"] -- hand(s, a) == []
    end
  end

  describe "Kyodai, Soul of Kamigawa" do
    test "another permanent is indestructible for as long as you control Kyodai" do
      {s, a, b} = table()
      {kyodai, s} = give(s, a, "Kyodai, Soul of Kamigawa")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> rich(a, 6) |> cast(kyodai) |> settle()
      kyodai = the(s, a, "Kyodai, Soul of Kamigawa")
      refute {:permanent, kyodai} in targets(s)
      s = s |> act!(perm(bears)) |> settle()
      assert has?(s, bears, :indestructible)
      s = pass_until(s, at(2, :main1))
      assert has?(s, bears, :indestructible)
      # Another player gains control of it, then the first again: it's over all the same.
      s =
        State.update_permanent(s, kyodai, &%{&1 | controller: b})
        |> State.event({:gain_control, b, kyodai})

      refute has?(s, bears, :indestructible)

      s =
        State.update_permanent(s, kyodai, &%{&1 | controller: a})
        |> State.event({:gain_control, a, kyodai})

      refute has?(s, bears, :indestructible)
    end

    test "it ends as Kyodai dies, and it gets +5/+5 for all five colours" do
      {s, a, _} = table()
      {kyodai, s} = give(s, a, "Kyodai, Soul of Kamigawa")
      {land, s} = put(s, a, "Island")
      s = s |> rich(a, 6) |> cast(kyodai) |> settle() |> act!(perm(land)) |> settle()
      kyodai = the(s, a, "Kyodai, Soul of Kamigawa")
      s = s |> activate(kyodai, 0) |> settle()
      assert size(s, kyodai) == {8, 8}
      assert has?(s, land, :indestructible)
      s = kill(s, a, kyodai)
      refute has?(s, land, :indestructible)
    end
  end

  describe "Ao, the Dawn Sky" do
    test "puts nonland permanents with total mana value 4 or less onto the battlefield" do
      {s, a, _} = table()
      {ao, s} = put(s, a, "Ao, the Dawn Sky")

      s =
        Enum.reduce(
          ["Shock", "Island", "Grizzly Bears", "Mind Stone", "Llanowar Elves", "Serra Angel"],
          s,
          &(&2 |> on_top(a, &1) |> elem(1))
        )

      n = length(State.player(s, a).library)
      s = s |> rich(a) |> kill(a, ao) |> act!({:modes, [0]}) |> settle()
      d = decision(s)
      name = Map.new(d.context.cards, &{&1.id, &1.card.name})
      sets = for {:take, ids} <- d.options, do: ids |> Enum.map(&name[&1]) |> Enum.sort()
      assert ["Grizzly Bears", "Mind Stone"] in sets and [] in sets
      refute Enum.any?(sets, &(length(&1) == 3 or "Serra Angel" in &1 or "Shock" in &1))
      refute Enum.any?(sets, &("Island" in &1))

      pair =
        Enum.find(d.options, fn {:take, ids} ->
          Enum.sort(Enum.map(ids, &name[&1])) == ["Grizzly Bears", "Mind Stone"]
        end)

      s = s |> act!(pair) |> settle()
      assert length(mine(s, a, "Grizzly Bears") ++ mine(s, a, "Mind Stone")) == 2
      assert length(State.player(s, a).library) == n - 2
    end

    test "or two +1/+1 counters on each creature and Vehicle" do
      {s, a, b} = table()
      {ao, s} = put(s, a, "Ao, the Dawn Sky")
      {bears, s} = put(s, a, "Grizzly Bears")
      {vehicle, s} = put(s, a, "Smuggler's Copter")
      {stone, s} = put(s, a, "Mind Stone")
      {theirs, s} = put(s, b, "Grizzly Bears")
      s = s |> rich(a) |> kill(a, ao) |> act!({:modes, [1]}) |> settle()

      assert for(id <- [bears, vehicle, stone, theirs], do: counters(s, id, :p1p1)) == [
               2,
               2,
               0,
               0
             ]
    end
  end

  test "Debt to the Kami: the opponent exiles a creature, or an enchantment, of their choice" do
    {s, a, b} = table()
    {one, s} = put(s, b, "Grizzly Bears")
    {two, s} = put(s, b, "Serra Angel")
    {aura, s} = put(s, b, "Spirit-Sister's Call")
    {_, s} = put(s, a, "Grizzly Bears")
    {spell, s} = give(s, a, "Debt to the Kami")
    s = rich(s, a)
    first = s |> cast_choosing(spell, [{:modes, [0]}, {:target, {:player, b}}]) |> settle()
    d = decision(first)
    assert d.player == b and Enum.sort(d.options) == [{:choose, one}, {:choose, two}]
    first = first |> act!({:choose, one}) |> settle()
    assert exiled(first, b) == ["Grizzly Bears"] and on_battlefield?(first, two)
    second = s |> cast_choosing(spell, [{:modes, [1]}, {:target, {:player, b}}]) |> finish()
    refute on_battlefield?(second, aura)
    assert exiled(second, b) == ["Spirit-Sister's Call"]
  end

  describe "Discover the Impossible" do
    defp discover(top) do
      {s, a, b} = table()
      {spell, s} = give(s, a, "Discover the Impossible")
      s = Enum.reduce(top, s, &(&2 |> on_top(a, &1) |> elem(1)))
      s = s |> rich(a) |> cast(spell) |> settle()
      assert decision(s).kind == :dig and length(decision(s).context.cards) == 5
      {s, a, b}
    end

    defp pick(s, name),
      do: {:take, [Enum.find(decision(s).context.cards, &(&1.card.name == name)).id]}

    test "casts an instant with mana value 2 or less free, or takes it" do
      {s, a, b} = discover(["Shock", "Murder", "Divination"])
      s = act!(s, pick(s, "Shock"))
      # Only its player knows what it is.
      refute match?([%{card: %{name: "Shock"}}], Doppelgang.view(s, b).players[a].exile)
      assert decision(s).kind == :may
      no = s |> act!(:no) |> settle()
      assert "Shock" in hand(no, a)
      yes = s |> act!(:yes) |> act!({:target, {:player, b}}) |> settle()
      assert life(yes, b) == 18 and "Shock" in graveyard(yes, a)
      refute "Shock" in hand(yes, a)
    end

    test "any other card goes to the hand" do
      for name <- ["Murder", "Divination"] do
        {s, a, _} = discover(["Shock", "Murder", "Divination"])
        s = s |> act!(pick(s, name)) |> settle()
        assert s.pending == nil and name in hand(s, a) and exiled(s, a) == []
      end
    end
  end

  describe "Invoke Calamity" do
    test "two instants or sorceries, 6 mana value in all, from graveyard and hand; then exiled" do
      {s, a, b} = table()
      {spell, s} = give(s, a, "Invoke Calamity")
      {shock, s} = in_graveyard(s, a, "Shock")
      {_, s} = give(s, a, "Lightning Bolt")
      {_, s} = in_graveyard(s, a, "Grizzly Bears")
      {_, s} = give(s, a, "Divination")
      s = s |> rich(a, 6) |> cast(spell) |> settle()
      d = decision(s)
      assert d.kind == :cast_among and length(d.options) == 4
      s = s |> act!({:choose, shock}) |> act!({:target, {:player, b}})
      assert decision(s).kind == :cast_among
      s = act!(s, {:choose, in_hand(s, a, "Lightning Bolt")})
      s = act!(s, {:target, {:player, b}})
      # No third; both on the stack, the second to resolve first.
      assert for(o <- s.stack, do: o.card.name) == ["Lightning Bolt", "Shock"]
      s = settle(s)
      assert life(s, b) == 20 - 5
      assert Enum.sort(exiled(s, a)) == ["Invoke Calamity", "Lightning Bolt", "Shock"]
      assert "Divination" in hand(s, a) and graveyard(s, a) == ["Grizzly Bears"]
    end

    test "the first leaves the rest of the 6 for the second" do
      {s, a, _} = table()
      {spell, s} = give(s, a, "Invoke Calamity")
      {one, s} = in_graveyard(s, a, "Divination")
      {two, s} = in_graveyard(s, a, "Invoke Despair")
      {three, s} = in_graveyard(s, a, "Divination")
      {_, s} = in_graveyard(s, a, "Invoke the Ancients")
      s = s |> rich(a, 6) |> cast(spell) |> settle()
      s = act!(s, {:choose, one})
      assert options(s) == [{:choose, three}, :done]
      refute {:choose, two} in options(s)
      n = length(hand(s, a))
      s = s |> act!({:choose, three}) |> settle()
      assert length(hand(s, a)) == n + 4
    end
  end

  test "Invoke Despair: a creature, an enchantment and a planeswalker, or 2 life and a card each" do
    {s, a, b} = table()
    {spell, s} = give(s, a, "Invoke Despair")
    {one, s} = put(s, b, "Grizzly Bears")
    {two, s} = put(s, b, "Serra Angel")
    {_, s} = put(s, b, "Narset, Parter of Veils", counters: %{loyalty: 5})
    n = length(hand(s, a)) - 1
    s = s |> rich(a, 6) |> cast(spell, [{:player, b}]) |> settle()
    d = decision(s)
    assert d.player == b and Enum.sort(d.options) == [{:sacrifice, one}, {:sacrifice, two}]
    s = s |> act!({:sacrifice, one}) |> finish()
    assert on_battlefield?(s, two) and mine(s, b, "Narset, Parter of Veils") == []
    # Only the enchantment couldn't be.
    assert life(s, b) == 18
    assert length(hand(s, a)) == n + 1
  end

  describe "Invoke Justice" do
    test "four counters among creatures and Vehicles, the one returned too" do
      {s, a, b} = table()
      {spell, s} = give(s, a, "Invoke Justice")
      {bears, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Grizzly Bears")
      {angel, s} = in_graveyard(s, a, "Serra Angel")
      s = s |> rich(a, 6) |> cast(spell, [{:card, angel}, {:player, a}]) |> settle()
      angel = the(s, a, "Serra Angel")
      assert Enum.sort(options(s)) == [{:choose, bears}, {:choose, angel}]
      s = Enum.reduce([angel, bears, angel, angel], s, &act!(&2, {:choose, &1}))
      assert counters(s, angel, :p1p1) == 3 and counters(s, bears, :p1p1) == 1
      assert counters(s, theirs, :p1p1) == 0
      assert s.pending == nil
    end

    test "with nothing to put them on it only returns the card" do
      {s, a, _} = table()
      {spell, s} = give(s, a, "Invoke Justice")
      {stone, s} = in_graveyard(s, a, "Mind Stone")
      s = s |> rich(a, 6) |> cast(spell, [{:card, stone}, {:player, a}]) |> settle()
      assert s.pending == nil and length(mine(s, a, "Mind Stone")) == 1
    end
  end

  test "Invoke the Ancients: a counter chosen for each of the two Spirits" do
    {s, a, _} = table()
    {spell, s} = give(s, a, "Invoke the Ancients")
    s = s |> rich(a, 6) |> cast(spell) |> settle()
    assert options(s) == [{:choose, :reach}, {:choose, :vigilance}, {:choose, :trample}]
    s = s |> act!({:choose, :reach}) |> act!({:choose, :trample}) |> settle()
    [one, two] = tokens(s, a)
    assert size(s, one.id) == {4, 5}
    assert has?(s, one.id, :reach) and not has?(s, one.id, :trample)
    assert has?(s, two.id, :trample) and not has?(s, two.id, :reach)
  end

  describe "Storyweave" do
    test "two +1/+1 counters on a creature of yours" do
      {s, a, _} = table()
      {spell, s} = give(s, a, "Storyweave")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> rich(a) |> cast_choosing(spell, [{:modes, [0]}, perm(bears)]) |> settle()
      assert size(s, bears) == {4, 4}
    end

    test "two lore counters, and the creature the Saga becomes enters with two counters" do
      {s, a, _} = table()
      {spell, s} = give(s, a, "Storyweave")
      {saga, s} = put(s, a, "Tribute to Horobi", counters: %{lore: 1})
      s = s |> rich(a) |> cast_choosing(spell, [{:modes, [1]}, perm(saga)]) |> finish()
      echo = the(s, a, "Echo of Death's Wail")
      assert size(s, echo) == {5, 5}
      # Only the next time.
      {weaver, s} = give(s, a, "Weaver of Harmony")
      s = s |> cast(weaver) |> settle()
      assert size(s, the(s, a, "Weaver of Harmony")) == {2, 2}
    end

    test "all that enter at once get them" do
      {s, a, _} = table()
      {spell, s} = give(s, a, "Storyweave")
      {saga, s} = put(s, a, "Spirit-Sister's Call")
      s = State.update_permanent(s, saga, &%{&1 | card: %{&1.card | subtypes: [:saga]}})
      s = s |> rich(a) |> cast_choosing(spell, [{:modes, [1]}, perm(saga)]) |> settle()
      {one, s} = in_graveyard(s, a, "Weaver of Harmony")
      {two, s} = in_graveyard(s, a, "Go-Shintai of Hidden Cruelty")
      {later, s} = in_graveyard(s, a, "Weaver of Harmony")

      s =
        for id <- [one, two], reduce: %{s | moment: s.moment + 1} do
          s -> s |> State.put_onto_battlefield(a, :graveyard, id) |> elem(1)
        end

      {third, s} =
        State.put_onto_battlefield(%{s | moment: s.moment + 1}, a, :graveyard, later)

      [one, two] = [mine(s, a, "Weaver of Harmony"), mine(s, a, "Go-Shintai of Hidden Cruelty")]
      assert Enum.sort(for(o <- one ++ two, do: Map.get(o.counters, :p1p1, 0))) == [0, 2, 2]
      assert counters(s, third.id, :p1p1) == 0
    end

    test "not another creature, nor after this turn" do
      {s, a, _} = table()
      {spell, s} = give(s, a, "Storyweave")
      {saga, s} = put(s, a, "The Kami War")
      s = s |> rich(a, 6) |> cast_choosing(spell, [{:modes, [1]}, perm(saga)])
      s = finish(s, fn d -> List.last(d.options) end)
      {bears, s} = give(s, a, "Grizzly Bears")
      s = s |> cast(bears) |> settle()
      assert size(s, the(s, a, "Grizzly Bears")) == {2, 2}
      s = pass_until(s, at(3, :main1))
      {weaver, s} = give(s, a, "Weaver of Harmony")
      s = s |> finish(fn d -> List.last(d.options) end) |> cast(weaver) |> finish()
      assert size(s, the(s, a, "Weaver of Harmony")) == {2, 2}
    end
  end

  describe "the bot" do
    defp bots(s) do
      d = decision(s)
      {choice, _} = Rules.choose(Doppelgang.view(s, d.player), d, Rules.init(d.player, []))
      assert choice in d.options
      choice
    end

    test "exiles its least valuable creature, and shares counters among its own" do
      {s, a, b} = table()
      {_, s} = put(s, b, "Serra Angel")
      {bears, s} = put(s, b, "Grizzly Bears")
      {angel, s} = put(s, a, "Serra Angel")
      {elves, s} = put(s, a, "Llanowar Elves")
      {debt, s} = give(s, a, "Debt to the Kami")
      s = rich(s, a, 6)
      paid = s |> cast_choosing(debt, [{:modes, [0]}, {:target, {:player, b}}]) |> settle()
      assert bots(paid) == {:choose, bears}

      {justice, s} = give(s, a, "Invoke Justice")
      {dragon, s} = in_graveyard(s, a, "Mind Stone")
      s = s |> act!({:cast, justice}) |> act!(card(dragon))
      assert bots(s) == {:target, {:player, a}}
      s = s |> act!({:target, {:player, a}}) |> pay() |> settle()

      s = Enum.reduce(1..4, s, fn _, s -> act!(s, bots(s)) end)
      assert counters(s, angel, :p1p1) == 2 and counters(s, elves, :p1p1) == 2
    end

    test "chooses the mode of a triggered ability that does something for it" do
      for {name, owner, mode} <- [
            {"Llanowar Elves", :theirs, 1},
            {"Serra Angel", :theirs, 1},
            {"Serra Angel", :mine, 0}
          ] do
        {s, a, b} = table()
        {_, s} = put(s, if(owner == :mine, do: a, else: b), name)
        {_, s} = put(s, a, "Life of Toshiro Umezawa", counters: %{lore: 1})
        s = pass_until(s, &(&1.turn == 3 and &1.pending != nil))
        assert bots(s) == {:modes, [mode]}
      end
    end

    test "chooses keyword counters, and what to hatch" do
      {s, a, b} = table()
      {spell, s} = give(s, a, "Invoke the Ancients")
      s = rich(s, a, 6)
      assert s |> cast(spell) |> settle() |> bots() == {:choose, :trample}
      {_, s} = put(s, b, "Serra Angel")
      assert s |> cast(spell) |> settle() |> bots() == {:choose, :reach}

      {dragon, s} = on_top(s, a, "Shivan Dragon")
      {_, s} = on_top(s, a, "Shock")
      {saga, s} = give(s, a, "The Dragon-Kami Reborn")

      assert s |> cast(saga) |> settle() |> bots() == {:take, [dragon]}
    end
  end
end
