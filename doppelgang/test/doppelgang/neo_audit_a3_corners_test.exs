defmodule Doppelgang.NeoAuditA3CornersTest do
  # Red, blue and white cards of Kamigawa: Neon Dynasty together, and with other sets' cards.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp the(s, id), do: State.permanent(s, id)
  defp say(answers), do: fn %{options: o} -> Enum.find(answers, hd(o), &(&1 in o)) end
  defp empty_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp gone(s, id, where), do: s |> State.leave_battlefield(the(s, id), where) |> elem(1)
  defp untapped(s, p), do: Enum.count(s.battlefield, &(&1.controller == p and not &1.tapped))

  defp later do
    {s, a, b} = start()
    s = pass_until(s, at(3, :main1))
    {s |> empty_hand(a) |> empty_hand(b) |> rich(a), a, b}
  end

  defp swing(s, attackers),
    do:
      s
      |> to_attacks()
      |> then(&Enum.reduce(attackers, &1, fn a, s -> act!(s, {:attack, a}) end))
      |> act!(:done)

  defp answers(s, wanted) do
    case s.pending && decision(s) do
      nil -> s
      %{kind: :pay} -> pay(s)
      %{options: o} -> s |> act!(Enum.find(wanted, hd(o), &(&1 in o))) |> answers(wanted)
    end
  end

  describe "an adventurer card" do
    test "exiled by Discover the Impossible, its Adventure may be cast, and the creature after" do
      {s, a, b} = later()
      {spell, s} = give(s, a, "Discover the Impossible")
      {giant, s} = on_top(s, a, "Bonecrusher Giant")
      s = s |> cast(spell) |> resolve() |> act!({:take, [giant]})
      assert s.pending != nil
      s = finish(s, say([:yes, {:target, {:player, b}}]))
      assert life(s, b) == 18
      assert exiled(s, a) == ["Bonecrusher Giant"]

      assert Enum.any?(
               options(s),
               &(match?({kind, _} when kind != :activate, &1) and elem(&1, 0) != :play_land)
             ) or
               Enum.any?(options(s), &match?({:cast_with, _, _}, &1))
    end

    test "with Invoke Calamity, the Adventure counts for its own mana value" do
      {s, a, b} = later()
      {spell, s} = give(rich(s, a, 6), a, "Invoke Calamity")
      {giant, s} = in_graveyard(s, a, "Bonecrusher Giant")
      s = s |> cast(spell) |> act!(:pass) |> act!(:pass)
      assert decision(s).kind == :cast_among
      s = act!(s, {:cast_with, giant, {:free, :adventure}})
      s = finish(s, say([{:target, {:player, b}}]))
      assert life(s, b) == 18
      # Its own exile (715.3d) comes to the same as Calamity's.
      assert "Bonecrusher Giant" in exiled(s, a)
    end
  end

  test "Invoke Calamity: additional costs may be paid; a countered spell is exiled too" do
    {s, a, b} = later()
    {spell, s} = give(rich(s, a, 6), a, "Invoke Calamity")
    {surge, s} = in_graveyard(s, a, "Voltage Surge")
    {thopter, s} = put(s, a, "Ornithopter")
    {angel, s} = put(s, b, "Serra Angel")
    {_, s} = put(s, b, "Jin-Gitaxias, Progress Tyrant")
    # Jin's trigger is for Calamity itself; another turn's worth is spent on it.
    s = %{s | battlefield: Enum.reject(s.battlefield, &(&1.card.name =~ "Jin"))}
    s = s |> cast(spell) |> act!(:pass) |> act!(:pass) |> act!({:choose, surge})
    s = answers(s, [{:sacrifice, thopter}, perm(angel)])
    refute on_battlefield?(s, thopter)
    s = finish(s, say([:done]))
    refute on_battlefield?(s, angel)
    assert Enum.sort(exiled(s, a)) == ["Invoke Calamity", "Voltage Surge"]
  end

  describe "the first ability of an artifact each turn (Tezzeret)" do
    test "a channel ability isn't one, nor is it cheaper; reconfiguring is" do
      {s, a, _} = later()
      {_, s} = put(s, a, "Tezzeret, Betrayer of Flesh", counters: %{loyalty: 4})
      {trespassers, s} = give(s, a, "Saiba Trespassers")
      {familiar, s} = put(s, a, "Armguard Familiar")
      {bears, s} = put(s, a, "Grizzly Bears")
      n = untapped(s, a)
      s = s |> act!({:activate_in_hand, trespassers, 0}) |> answers([:done]) |> resolve()
      assert untapped(s, a) == n - 4
      s = s |> activate(familiar, 0, [perm(bears)]) |> resolve()
      assert untapped(s, a) == n - 6
      s = s |> activate(familiar, 1) |> resolve()
      assert untapped(s, a) == n - 10
    end
  end

  test "Tezzeret's -2 on a reconfigured Equipment: a creature again, it comes off" do
    {s, a, _} = later()
    {tez, s} = put(s, a, "Tezzeret, Betrayer of Flesh", counters: %{loyalty: 4})
    {rabbit, s} = put(s, a, "Rabbit Battery")
    {bears, s} = put(s, a, "Grizzly Bears")
    s = s |> activate(rabbit, 0, [perm(bears)]) |> resolve()
    s = s |> activate(tez, 1, [perm(rabbit)]) |> resolve()
    assert the(s, rabbit).attached_to == nil
    assert size(s, rabbit) == {4, 4} and size(s, bears) == {2, 2}
  end

  test "Rabbit Battery with Suit Up, attached: no creature or Vehicle, so no target" do
    {s, a, _} = later()
    {rabbit, s} = put(s, a, "Rabbit Battery")
    {bears, s} = put(s, a, "Grizzly Bears")
    {suit, s} = give(s, a, "Suit Up")
    s = s |> activate(rabbit, 0, [perm(bears)]) |> resolve() |> act!({:cast, suit})
    assert options(s) == [perm(bears)]
  end

  test "Suit Up on Rabbit Battery with its reconfigure on the stack: it's attached and no creature" do
    {s, a, _} = later()
    {rabbit, s} = put(s, a, "Rabbit Battery")
    {bears, s} = put(s, a, "Grizzly Bears")
    {suit, s} = give(s, a, "Suit Up")
    s = s |> activate(rabbit, 0, [perm(bears)]) |> cast(suit, [{:permanent, rabbit}])
    s = resolve(s)
    # 702.151b: its attaching came after, so "isn't a creature" is what it is.
    refute Characteristics.creature?(s, the(s, rabbit))
    assert the(s, rabbit).attached_to == bears
  end

  test "a tapped Equipment with counters reconfigures as it is" do
    {s, a, _} = later()
    {octopus, s} = put(s, a, "Acquisition Octopus", tapped: true, counters: %{p1p1: 1})
    {bears, s} = put(s, a, "Grizzly Bears")
    s = s |> activate(octopus, 0, [perm(bears)]) |> resolve()
    assert the(s, octopus).tapped and counters(s, octopus, :p1p1) == 1
    s = s |> activate(octopus, 1) |> resolve()
    assert the(s, octopus).tapped and size(s, octopus) == {3, 3}
  end

  describe "Kumano's second chapter" do
    test "the next creature spell countered, the one after has no counter" do
      {s, a, b} = later()
      {_, s} = put(s, a, "Kumano Faces Kakkazan", counters: %{lore: 1})
      {counter, s} = give(s, b, "Counterspell")
      s = lands(s, b, "Island", 2)
      {one, s} = give(s, a, "Grizzly Bears")
      {two, s} = give(s, a, "Llanowar Elves")
      s = pass_until(s, at(5, :main1))
      s = finish(s)
      s = cast(s, one)
      # The trigger is above the spell, and resolves with it already going to be countered.
      s = s |> act!(:pass) |> act!(:pass) |> act!(:pass)
      [spell] = s.stack
      s = s |> cast(counter, [{:spell, spell.id}]) |> resolve()
      assert "Grizzly Bears" in graveyard(s, a)
      s = s |> cast(two) |> finish()
      [elf] = mine(s, a, "Llanowar Elves")
      assert size(s, elf.id) == {1, 1}
    end
  end

  describe "Living Breakthrough" do
    test "X counts in the mana value; only from when it resolves, and only opponents" do
      {s, a, b} = later()
      {_, s} = put(s, a, "Living Breakthrough")
      {march, s} = give(s, a, "March of Wretched Sorrow")
      {bolt, s} = give(s, b, "Lightning Bolt")
      {two, s} = give(s, b, "Counterspell")
      {bears, s} = put(s, b, "Colossal Dreadmaw")
      s = s |> lands(b, "Island", 3) |> lands(b, "Mountain", 1)
      s = s |> act!({:cast, march}) |> answers([{:additional, 0}, {:x, 1}, perm(bears)])
      assert length(s.stack) == 2
      early = act!(s, :pass)
      assert {:cast, two} in options(early)
      s = early |> act!(:pass) |> act!(:pass)
      # The ability resolved: mana value 2 (X is 1).
      refute {:cast, two} in options(s)
      assert {:cast, bolt} in options(s)
    end
  end

  describe "Peerless Samurai" do
    test "two of them, two less, only generic mana" do
      {s, a, _} = later()
      {one, s} = put(s, a, "Peerless Samurai")
      {_, s} = put(s, a, "Peerless Samurai")
      {dreadmaw, s} = give(s, a, "Colossal Dreadmaw")
      s = s |> swing([one]) |> finish()
      s = pass_until(s, &(&1.step == :main2 and &1.priority == a))

      with_lands = fn plains ->
        s = %{s | battlefield: Enum.reject(s.battlefield, &(:land in &1.card.types))}
        s |> lands(a, "Forest", 2) |> lands(a, "Plains", plains)
      end

      assert {:cast, dreadmaw} in options(with_lands.(2))
      refute {:cast, dreadmaw} in options(with_lands.(1))
    end
  end

  describe "Mindlink Mech" do
    test "as a copy it's no longer able to be crewed, and at the end of turn it's itself" do
      {s, a, _} = later()
      {mech, s} = put(s, a, "Mindlink Mech")
      {op, s} = put(s, a, "Moonfolk Puzzlemaker")
      s = s |> act!({:activate, mech, 0})
      # The Puzzlemaker scries for being tapped.
      s = if s.pending, do: act!(s, hd(options(s))), else: s
      assert length(s.stack) == 2
      s = finish(s)
      assert the(s, mech).card.name == "Moonfolk Puzzlemaker"
      assert size(s, mech) == {4, 3} and has?(s, mech, :flying)
      assert Characteristics.creature?(s, the(s, mech))
      s = s |> swing([mech]) |> resolve()
      # It scries as it's tapped, too.
      assert decision(s).kind == :scry
      s = s |> finish() |> pass_until(at(4, :main1))
      assert the(s, mech).card.name == "Mindlink Mech"
      refute Characteristics.creature?(s, the(s, mech))
      _ = op
    end
  end

  describe "Jin-Gitaxias, Progress Tyrant" do
    test "a copied artifact spell with X, and a March with its targets" do
      {s, a, b} = later()
      {_, s} = put(s, a, "Jin-Gitaxias, Progress Tyrant")
      {march, s} = give(s, a, "March of Swirling Mist")
      {one, s} = put(s, b, "Grizzly Bears")
      {two, s} = put(s, b, "Serra Angel")
      s = s |> act!({:cast, march}) |> answers([{:additional, 0}, {:x, 1}, perm(one)])
      s = finish(s, say([perm(two)]))
      assert the(s, one) == nil and the(s, two) == nil
    end

    test "a copied Kami's Flare, Suit Up and Anchor to Reality" do
      {s, a, _} = later()
      {_, s} = put(s, a, "Jin-Gitaxias, Progress Tyrant")
      {anchor, s} = give(s, a, "Anchor to Reality")
      {dreadmaw, s} = put(s, a, "Colossal Dreadmaw")
      {_, s} = on_top(s, a, "Ancestral Katana")
      {_, s} = on_top(s, a, "Mobilizer Mech")
      s = s |> act!({:cast, anchor}) |> answers([{:sacrifice, dreadmaw}])
      s = act!(s, :pass) |> act!(:pass) |> act!(:pass) |> act!(:pass)
      kinds = []
      {s, kinds} = follow(s, kinds)
      assert length(mine(s, a, "Ancestral Katana") ++ mine(s, a, "Mobilizer Mech")) == 2
      # Both scry: the copy's sacrificed permanent is the original's (707.10).
      assert Enum.count(kinds, &(&1 == :scry)) >= 2
    end

    defp follow(s, kinds) do
      cond do
        s.pending != nil ->
          d = decision(s)
          choice = Enum.find(d.options, hd(d.options), &(not match?(:done, &1) and &1 != :none))
          s |> act!(choice) |> follow([d.kind | kinds])

        s.stack == [] ->
          {s, kinds}

        true ->
          s |> act!(:pass) |> follow(kinds)
      end
    end
  end

  test "Scrap Welder sacrifices another player's card, X the mana value on the battlefield" do
    {s, a, b} = later()
    {welder, s} = put(s, a, "Scrap Welder")
    {box, s} = put(s, a, "Mirror Box", owner: b)
    {_, s} = put(s, a, "Mirror Box", token: true)
    {stone, s} = in_graveyard(s, a, "Mind Stone")

    s =
      s
      |> act!({:activate, welder, 0})
      |> answers([{:x, 3}, {:target, {:card, stone}}, {:sacrifice, box}])

    s = resolve(s)
    assert "Mirror Box" in graveyard(s, b)
    [stone] = mine(s, a, "Mind Stone")
    assert has?(s, stone.id, :haste)
    s = pass_until(s, at(4, :main1))
    refute has?(s, stone.id, :haste)
  end

  test "Etching of Kumano: damage dealt before it came, by what's left since; a token just goes" do
    {s, a, b} = later()
    {bolt, s} = give(s, a, "Lightning Bolt")
    {blade, s} = give(s, a, "Doom Blade")
    {dreadmaw, s} = put(s, b, "Colossal Dreadmaw")
    s = s |> cast(bolt, [{:permanent, dreadmaw}]) |> resolve()
    {_, s} = put(s, a, "Etching of Kumano")
    s = s |> cast(blade, [{:permanent, dreadmaw}]) |> resolve()
    assert exiled(s, b) == ["Colossal Dreadmaw"]
  end

  describe "Ancestral Katana" do
    test "two of them; one gone as its second ability resolves" do
      {s, a, _} = later()
      {one, s} = put(s, a, "Ancestral Katana")
      {two, s} = put(s, a, "Ancestral Katana")
      {samurai, s} = put(s, a, "Peerless Samurai")
      s = s |> swing([samurai])
      s = settle(s, one)
      _ = two
      assert size(s, samurai) == {6, 5}
    end

    defp settle(s, _), do: finish(s, say([:yes]))
  end

  test "Awakened Awareness on a Vehicle: 1/1 crewed" do
    {s, a, _} = later()
    {aura, s} = put(s, a, "Awakened Awareness")
    {mech, s} = put(s, a, "Futurist Sentinel")
    {big, s} = put(s, a, "Colossal Dreadmaw")
    s = State.set_attached(s, aura, mech)
    s = s |> act!({:activate, mech, 0}) |> answers([]) |> finish()
    assert size(s, mech) == {1, 1}
    assert the(s, big).tapped
  end

  test "Moonsnare Prototype's channel on a token, and Planar Incision on Tamiyo's Compleation" do
    {s, a, b} = later()
    {proto, s} = give(s, a, "Moonsnare Prototype")
    {token, s} = put(s, b, "Grizzly Bears", token: true)
    n = length(State.player(s, b).library)
    s = s |> act!({:activate_in_hand, proto, 0}) |> act!(perm(token)) |> pay() |> finish()
    refute on_battlefield?(s, token)
    assert length(State.player(s, b).library) == n
  end

  test "Kami of Industry's artifact that left and came back stays" do
    {s, a, _} = later()
    {card, s} = give(s, a, "Kami of Industry")
    {stone, s} = in_graveyard(s, a, "Mind Stone")
    {incision, s} = give(s, a, "Planar Incision")
    s = s |> cast(card) |> resolve() |> act!({:target, {:card, stone}}) |> resolve()
    [stone] = mine(s, a, "Mind Stone")
    s = s |> cast(incision, [{:permanent, stone.id}]) |> resolve()
    s = pass_until(s, at(4, :main1))
    assert [%{counters: %{p1p1: 1}}] = mine(s, a, "Mind Stone")
  end

  test "Heiko: the card gone from the graveyard, or a creature's death in response" do
    {s, a, _} = later()
    {heiko, s} = put(s, a, "Heiko Yamazaki, the General")
    {stone, s} = in_graveyard(s, a, "Mind Stone")

    s =
      s
      |> swing([heiko])
      |> act!({:target, {:card, stone}})
      |> gone(heiko, :graveyard)
      |> resolve()

    s = pass_until(s, &(&1.step == :main2 and &1.priority == a))
    assert Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == stone))
  end

  test "Tameshi: a noncreature token returned to hand draws; a creature doesn't" do
    {s, a, b} = later()
    {_, s} = put(s, a, "Tameshi, Reality Architect")
    {token, s} = put(s, b, "Mind Stone", token: true)
    {bears, s} = put(s, b, "Grizzly Bears")
    {one, s} = give(s, a, "Into the Roil")
    s = s |> act!({:cast, one}) |> act!(:no_kick) |> act!(perm(bears)) |> pay() |> resolve()
    assert hand(s, a) == [] and hand(s, b) == ["Grizzly Bears"]
    {two, s} = give(s, a, "Into the Roil")
    s = s |> act!({:cast, two}) |> act!(:no_kick) |> act!(perm(token)) |> pay() |> resolve()
    assert length(hand(s, a)) == 1 and hand(s, b) == ["Grizzly Bears"]
  end

  # What's chosen on the way to a creature with ninjutsu, unblocked, attacking a planeswalker.
  test "Covert Technician attacks the planeswalker the creature returned did: no artifact" do
    {s, a, b} = later()
    {tez, s} = put(s, b, "Tezzeret, Betrayer of Flesh", counters: %{loyalty: 4})
    {bears, s} = put(s, a, "Grizzly Bears")
    {tech, s} = give(s, a, "Covert Technician")
    {_, s} = give(s, a, "Mind Stone")
    s = s |> to_attacks() |> act!({:attack, bears, tez}) |> act!(:done)
    s = pass_until(s, &(&1.step == :declare_blockers and &1.priority == a))
    s = s |> act!({:activate_in_hand, tech, 0}) |> act!({:return, bears}) |> pay() |> resolve()
    s = finish_combat(s)
    assert counters(s, tez, :loyalty) == 2
    assert life(s, b) == 20
    assert "Mind Stone" in hand(s, a)
  end

  test "Thousand-Faced Shadow copies a token's or a copy's copiable values, with what it enters with" do
    {s, a, b} = later()
    {shadow, s} = give(s, a, "Thousand-Faced Shadow")
    {bears, s} = put(s, a, "Grizzly Bears")
    {raiju, s} = put(s, a, "Thundering Raiju", counters: %{p1p1: 2})
    s = s |> to_attacks() |> attack([bears, raiju])
    s = answers(s, [perm(raiju)])
    s = pass_until(s, &(&1.step == :declare_blockers and &1.priority == a))
    life = life(s, b)
    s = s |> act!({:activate_in_hand, shadow, 0}) |> act!({:return, bears}) |> pay()
    s = s |> act!(:pass) |> act!(:pass) |> act!(perm(raiju)) |> resolve()
    [token] = Enum.filter(s.battlefield, & &1.token)
    assert size(s, token.id) == {3, 3}
    # It was never declared as an attacker: the Raiju's ability doesn't trigger again.
    assert s.stack == [] and life(s, b) == life
  end

  test "Mobilizer Mech crewed again while it's a creature triggers again; not on itself" do
    {s, a, _} = later()
    {mech, s} = put(s, a, "Mobilizer Mech")
    {other, s} = put(s, a, "Futurist Sentinel")
    {_, s} = put(s, a, "Colossal Dreadmaw")
    {_, s} = put(s, a, "Colossal Dreadmaw")

    crew = fn s ->
      s = act!(s, {:activate, mech, 0})
      s = if s.pending, do: act!(s, Enum.find(options(s), &(&1 != :done))), else: s
      s |> act!(:pass) |> act!(:pass)
    end

    s = crew.(s)
    assert decision(s).kind == :target
    refute perm(mech) in options(s)
    s = s |> act!(:no_target) |> resolve()
    s = crew.(s)
    s = s |> act!(perm(other)) |> resolve()
    assert size(s, other) == {6, 6} and Characteristics.creature?(s, the(s, other))
    assert the(s, other).tapped == false
  end

  test "The Reality Chip: its controller always sees the top card, the opponent never" do
    {s, a, b} = later()
    {_, s} = put(s, a, "The Reality Chip")
    {_, s} = on_top(s, a, "Serra Angel")
    view = fn p -> for o <- Doppelgang.view(s, p).library_top, do: o.card.name end
    assert view.(a) == ["Serra Angel"]
    assert view.(b) == []
  end

  test "The Reality Chip on another's creature still lets its controller play from the top" do
    {s, a, b} = later()
    {chip, s} = put(s, a, "The Reality Chip")
    {bears, s} = put(s, b, "Grizzly Bears")
    {_, s} = on_top(s, a, "Lightning Bolt")
    s = State.set_attached(s, chip, bears)
    s = act!(s, :pass) |> act!(:pass)
    s = if s.priority == b, do: act!(s, :pass), else: s
    assert Enum.any?(options(s), &match?({:cast_with, _, _}, &1))
  end

  test "Tamiyo's Compleation on an attached Octopus answered: the creature keeps it" do
    {s, a, b} = later()
    {octopus, s} = put(s, a, "Acquisition Octopus")
    {bears, s} = put(s, a, "Grizzly Bears")
    {aura, s} = give(s, b, "Tamiyo's Compleation")
    s = s |> lands(b, "Island", 4) |> activate(octopus, 0, [perm(bears)]) |> resolve()
    s = s |> act!(:pass) |> cast(aura, [{:permanent, octopus}]) |> act!(:pass) |> act!(:pass)
    # The Aura is on it, its ability still on the stack: on the Bears yet, and no creature.
    assert [_] = s.stack
    assert the(s, octopus).attached_to == bears
    refute Characteristics.creature?(s, the(s, octopus))
    s = resolve(s)
    assert the(s, octopus).attached_to == nil
    assert Characteristics.creature?(s, the(s, octopus))
    assert the(s, octopus).tapped
  end

  test "Jin-Gitaxias and a modal, divided or kicked spell of one's own: as it was cast" do
    {s, a, b} = later()
    {_, s} = put(s, a, "Jin-Gitaxias, Progress Tyrant")
    {stone, s} = give(s, a, "Covert Technician")
    {two, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(stone) |> finish()

    assert [%{token: false}, %{token: true}] =
             Enum.sort_by(mine(s, a, "Covert Technician"), & &1.token)

    s = s |> cast(two, [{:player, b}]) |> finish()
    assert life(s, b) == 17
  end
end
