defmodule Doppelgang.NeoW3EquipmentTest do
  # Equipment, artifacts and Auras of Kamigawa: Neon Dynasty, against their text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp attached(s, id), do: State.permanent(s, id).attached_to
  defp tapped?(s, id), do: State.permanent(s, id).tapped

  defp say(answers),
    do: fn %{options: options} -> Enum.find(answers, hd(options), &(&1 in options)) end

  describe "Ancestral Katana" do
    setup do
      {s, a, b} = start()
      {katana, s} = put(s, a, "Ancestral Katana")
      {samurai, s} = put(s, a, "Boggart Brute")
      {bears, s} = put(s, a, "Grizzly Bears")
      %{s: lands(s, a, "Plains", 3), a: a, b: b, katana: katana, samurai: samurai, bears: bears}
    end

    test "attacking alone, {1} attaches it", %{s: s, katana: katana, samurai: samurai} do
      before = s |> size(samurai)
      s = s |> to_attacks() |> act!({:attack, samurai}) |> act!(:done) |> finish()
      assert attached(s, katana) == samurai
      {p, t} = before
      assert size(s, samurai) == {p + 2, t + 1}
    end

    test "not with another attacker, nor for a Bear", %{s: s, samurai: samurai, bears: bears} do
      s = to_attacks(s)
      both = s |> act!({:attack, samurai}) |> act!({:attack, bears}) |> act!(:done)
      assert both.stack == []
      assert (s |> act!({:attack, bears}) |> act!(:done)).stack == []
    end

    test "without paying, nothing; gone, nothing is attached", %{s: s, katana: katana} = c do
      s = s |> to_attacks() |> act!({:attack, c.samurai}) |> act!(:done)
      no = finish(s, say([:no]))
      assert attached(no, katana) == nil
    end
  end

  describe "Automated Artificer" do
    test "its mana pays for artifact spells and any ability, not other spells" do
      {s, a, _} = table()
      {artificer, s} = put(s, a, "Automated Artificer")
      {cudgels, s} = give(s, a, "Bronze Cudgels")
      {elf, s} = give(s, a, "Llanowar Elves")
      {bankbuster, s} = give(s, a, "Mobilizer Mech")
      s = lands(s, a, "Island", 1)
      # {1}{U} with {C} for the {1}; the Island doesn't make {G}.
      assert {:cast, bankbuster} in options(s)
      refute {:cast, elf} in options(s)
      {painter, s} = give(s, a, "Goblin Motivator")
      s = lands(s, a, "Mountain", 1)
      assert {:cast, painter} in options(s)
      {boggart, s} = give(s, a, "Akki Ronin")
      refute {:cast, boggart} in options(tap_lands(s, a, "Island"))
      s = s |> tap_lands(a, "Island") |> tap_lands(a, "Mountain") |> cast(cudgels) |> resolve()
      assert length(mine(s, a, "Bronze Cudgels")) == 1
      assert tapped?(s, artificer)
    end

    defp tap_lands(s, p, name),
      do:
        Enum.reduce(
          mine(s, p, name),
          s,
          &State.update_permanent(&2, &1.id, fn o -> %{o | tapped: true} end)
        )

    test "equipping, and a channel ability from the hand" do
      {s, a, _} = table()
      {artificer, s} = put(s, a, "Automated Artificer")
      {cudgels, s} = put(s, a, "Bronze Cudgels")
      s = s |> activate(cudgels, 1, [perm(artificer)]) |> resolve()
      assert attached(s, cudgels) == artificer

      {s, a, _} = table()
      {_, s} = put(s, a, "Automated Artificer")
      {channel, s} = give(s, a, "Careful Cultivation")
      s = lands(s, a, "Forest", 1)
      assert {:activate_in_hand, channel, 0} in options(s)
      s = s |> act!({:activate_in_hand, channel, 0}) |> pay() |> resolve()
      assert [%{card: %{subtypes: [:human, :monk]}}] = tokens(s, a)
    end
  end

  test "Bronze Cudgels counts each resolution of its ability, attached or not" do
    {s, a, _} = table()
    {cudgels, s} = put(s, a, "Bronze Cudgels")
    {bears, s} = put(s, a, "Grizzly Bears")
    {other, s} = put(s, a, "Bronze Cudgels")
    s = rich(s, a)
    s = s |> activate(cudgels, 0) |> resolve()
    assert size(s, bears) == {2, 2}
    s = s |> activate(cudgels, 1, [perm(bears)]) |> resolve()
    s = s |> activate(cudgels, 0) |> resolve()
    assert size(s, bears) == {4, 2}
    s = s |> activate(cudgels, 0) |> resolve()
    assert size(s, bears) == {7, 2}
    # Another one's ability has its own count.
    s = s |> activate(other, 1, [perm(bears)]) |> resolve()
    s = s |> activate(other, 0) |> resolve()
    assert size(s, bears) == {8, 2}
    s = pass_until(s, at(2, :upkeep))
    assert size(s, bears) == {2, 2}
  end

  describe "Dragonspark Reactor" do
    test "a counter for itself and each other artifact; as much damage to both" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Dragonspark Reactor")
      {thopter, s} = give(s, a, "Ornithopter")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> rich(a) |> cast(card) |> finish() |> cast(thopter) |> finish()
      [reactor] = mine(s, a, "Dragonspark Reactor")
      assert counters(s, reactor.id, :charge) == 2
      s = activate(s, reactor.id, 0, [{:target, {:player, b}}, perm(bears)])
      assert graveyard(s, a) == ["Dragonspark Reactor"]
      s = resolve(s)
      assert life(s, b) == 18
      refute on_battlefield?(s, bears)
    end

    test "the creature is optional" do
      {s, a, b} = table()
      {reactor, s} = put(s, a, "Dragonspark Reactor", counters: %{charge: 3})
      s = s |> rich(a) |> activate(reactor, 0, [{:target, {:player, b}}]) |> resolve()
      assert life(s, b) == 17
    end
  end

  describe "Dramatist's Puppet" do
    test "one more or one less of each kind, each its own choice" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Dramatist's Puppet")
      {bears, s} = put(s, b, "Grizzly Bears", counters: %{p1p1: 2, flying: 1})
      s = s |> rich(a) |> cast(card) |> resolve() |> act!(perm(bears)) |> resolve()

      assert %{kind: :change_counter, player: ^a} = decision(s)
      assert options(s) == [{:put_counter, :flying}, {:remove_counters, :flying}]
      s = act!(s, {:remove_counters, :flying})
      assert options(s) == [{:put_counter, :p1p1}, {:remove_counters, :p1p1}]
      s = act!(s, {:put_counter, :p1p1})
      assert size(s, bears) == {5, 5}
      refute has?(s, bears, :flying)
      assert s.stack == []
    end

    test "a planeswalker's loyalty, and a permanent with no counters" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Dramatist's Puppet")
      {tez, s} = put(s, b, "Tezzeret, Betrayer of Flesh", counters: %{loyalty: 1})
      cast = s |> rich(a) |> cast(card) |> resolve()
      s = cast |> act!(perm(tez)) |> resolve() |> act!({:remove_counters, :loyalty}) |> resolve()
      refute on_battlefield?(s, tez)

      [puppet] = mine(cast, a, "Dramatist's Puppet")
      s = cast |> act!(perm(puppet.id)) |> resolve()
      assert s.stack == [] and s.pending == nil
    end
  end

  describe "Eater of Virtue" do
    test "gives the keywords of the cards it exiled, no others' and no token's" do
      {s, a, b} = table()
      {eater, s} = put(s, a, "Eater of Virtue")
      {angel, s} = put(s, a, "Serra Angel")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> State.set_attached(eater, angel) |> rich(a)
      assert size(s, angel) == {6, 4}
      {murder, s} = give(s, a, "Doom Blade")
      s = s |> cast(murder, [{:permanent, angel}]) |> resolve()
      s = finish(s)
      assert exiled(s, a) == ["Serra Angel"]
      refute has?(s, bears, :flying)
      s = s |> activate(eater, 0, [perm(bears)]) |> resolve()
      assert has?(s, bears, :flying) and has?(s, bears, :vigilance)
      refute has?(s, bears, :haste)
      assert size(s, bears) == {4, 2}

      # A new object knows nothing of it.
      {_, s} = State.leave_battlefield(s, State.permanent(s, eater), :hand)
      refute has?(s, bears, :flying)
      _ = b
    end
  end

  describe "Enormous Energy Blade" do
    test "taps what it becomes attached to, however that is" do
      {s, a, _} = table()
      {blade, s} = put(s, a, "Enormous Energy Blade")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> rich(a) |> activate(blade, 0, [perm(bears)]) |> resolve()
      assert tapped?(s, bears)
      assert size(s, bears) == {6, 2}
      # Attached there already, nothing happens.
      s = State.update_permanent(s, bears, &%{&1 | tapped: false})
      s = s |> activate(blade, 0, [perm(bears)]) |> resolve()
      refute tapped?(s, bears)
    end
  end

  describe "Mirror Box" do
    test "legendary creatures get +1/+1 and any number of the same may stay" do
      {s, a, _} = table()
      {first, s} = put(s, a, "Greasefang, Okiba Boss")
      {card, s} = give(s, a, "Greasefang, Okiba Boss")
      {box, s} = put(s, a, "Mirror Box")
      s = s |> rich(a) |> cast(card) |> resolve()
      assert [_, second] = Enum.map(mine(s, a, "Greasefang, Okiba Boss"), & &1.id)
      assert s.pending == nil
      # +1/+1 for being legendary, +1/+1 for the other one.
      assert size(s, first) == {6, 5} and size(s, second) == {6, 5}

      {_, s} = State.leave_battlefield(s, State.permanent(s, box), :graveyard)
      s = act!(s, :pass)
      assert decision(s).kind == :legend_rule
    end

    test "nontoken creatures count tokens of their name; tokens get nothing" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Mirror Box")
      {one, s} = put(s, a, "Grizzly Bears")
      {two, s} = put(s, a, "Grizzly Bears")
      {token, s} = put(s, a, "Grizzly Bears", token: true)
      {theirs, s} = put(s, b, "Grizzly Bears")
      assert size(s, one) == {4, 4} and size(s, two) == {4, 4}
      assert size(s, token) == {2, 2}
      assert size(s, theirs) == {2, 2}
    end
  end

  describe "The Reality Chip" do
    test "plays from the top of the library only while attached" do
      {s, a, _} = table()
      {chip, s} = put(s, a, "The Reality Chip")
      {bears, s} = put(s, a, "Grizzly Bears")
      {thopter, s} = on_top(s, a, "Ornithopter")
      s = rich(s, a)
      top = &Enum.filter(options(&1), fn o -> is_tuple(o) and elem(o, 1) == thopter end)
      assert top.(s) == []
      s = s |> activate(chip, 0, [perm(bears)]) |> resolve()
      refute Characteristics.creature?(s, State.permanent(s, chip))
      assert [cast] = top.(s)
      s = s |> act!(cast) |> pay() |> resolve()
      assert length(mine(s, a, "Ornithopter")) == 1

      assert Enum.any?(options(s), &match?({:play_library_land, _}, &1))
      s = s |> activate(chip, 1) |> resolve()
      refute Enum.any?(options(s), &match?({:play_library_land, _}, &1))
      assert size(s, chip) == {0, 4}
    end
  end

  describe "Replication Specialist" do
    test "copies a nontoken artifact that enters, for {1}{U}" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Replication Specialist")
      {thopter, s} = give(s, a, "Ornithopter")
      s = rich(s, a)
      no = s |> cast(thopter) |> finish(say([:no]))
      assert length(mine(no, a, "Ornithopter")) == 1
      s = s |> cast(thopter) |> finish()
      # The token doesn't set it off again.
      assert [%{token: false}, %{token: true}] = mine(s, a, "Ornithopter")
    end
  end

  describe "Scrap Welder" do
    setup do
      {s, a, b} = table()
      {welder, s} = put(s, a, "Scrap Welder")
      {three, s} = put(s, a, "Mirror Box")
      {thopter, s} = put(s, a, "Ornithopter")
      {cudgels, s} = in_graveyard(s, a, "Bronze Cudgels")
      {box, s} = in_graveyard(s, a, "Mirror Box")

      %{s: s, a: a, b: b, welder: welder, three: three, thopter: thopter}
      |> Map.merge(%{cudgels: cudgels, box: box})
    end

    test "X is the mana value of what's sacrificed, the card returned costs less", c do
      s = act!(c.s, {:activate, c.welder, 0})
      # Nothing costs less than 0, so the Ornithopter's X isn't offered.
      assert options(s) == [{:x, 3}]
      s = act!(s, {:x, 3})
      assert targets(s) == [{:card, c.cudgels}]
      s = act!(s, {:target, {:card, c.cudgels}})
      assert options(s) == [{:sacrifice, c.three}]
      s = s |> act!({:sacrifice, c.three}) |> resolve()
      [cudgels] = mine(s, c.a, "Bronze Cudgels")
      assert has?(s, cudgels.id, :haste)
      assert Enum.sort(graveyard(s, c.a)) == ["Mirror Box", "Mirror Box"]
    end

    test "can't be activated with nothing cheap enough in the graveyard", c do
      {_, s} = State.move(c.s, c.a, :graveyard, c.cudgels, :exile)
      refute {:activate, c.welder, 0} in options(s)
    end
  end

  test "Saiba Trespassers: channelled, two creatures tap and stay so a turn" do
    {s, a, b} = table()
    {card, s} = give(s, a, "Saiba Trespassers")
    {one, s} = put(s, b, "Grizzly Bears")
    {two, s} = put(s, b, "Serra Angel")
    s = rich(s, a) |> act!({:activate_in_hand, card, 0})
    s = s |> act!(perm(one)) |> act!(perm(two)) |> pay()
    assert graveyard(s, a) == ["Saiba Trespassers"]
    s = resolve(s)
    assert tapped?(s, one) and tapped?(s, two)
    s = pass_until(s, at(2, :main1))
    assert tapped?(s, one) and tapped?(s, two)
    s = pass_until(s, at(4, :main1))
    refute tapped?(s, one) or tapped?(s, two)
  end

  test "Planar Incision: back as a new object with a +1/+1 counter; a token is gone" do
    {s, a, b} = table()
    {bears, s} = put(s, b, "Grizzly Bears", counters: %{m1m1: 1})
    {card, s} = give(s, a, "Planar Incision")
    s = s |> rich(a) |> cast(card, [{:permanent, bears}]) |> resolve()
    assert [%{id: id, controller: ^b}] = mine(s, b, "Grizzly Bears")
    assert id != bears
    assert size(s, id) == {3, 3}

    {token, s} = put(s, b, "Ornithopter", token: true)
    {card, s} = give(s, a, "Planar Incision")
    s = s |> cast(card, [{:permanent, token}]) |> resolve()
    assert mine(s, b, "Ornithopter") == []
  end
end
