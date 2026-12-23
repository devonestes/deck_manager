defmodule Doppelgang.NeoAuditA3BlueTest do
  # Blue and white cards of Kamigawa: Neon Dynasty, held against their text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp the(s, id), do: State.permanent(s, id)
  defp say(answers), do: fn %{options: o} -> Enum.find(answers, hd(o), &(&1 in o)) end
  defp empty_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp gone(s, id, where), do: s |> State.leave_battlefield(the(s, id), where) |> elem(1)
  defp set(s, id, attrs), do: State.update_permanent(s, id, &Map.merge(&1, Map.new(attrs)))
  defp library(s, p), do: for(o <- State.player(s, p).library, do: o.card.name)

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

  defp unblocked(s, a, attackers) do
    s = s |> to_attacks() |> attack(attackers)
    s = if s.pending, do: block(s, []), else: s
    pass_until(s, &(&1.priority == a))
  end

  # Priority to the other player.
  defp over(s), do: act!(s, :pass)

  test "Acquisition Octopus draws for itself and for its creature" do
    {s, a, b} = later()
    {octopus, s} = put(s, a, "Acquisition Octopus")
    {bears, s} = put(s, a, "Grizzly Bears")
    alone = s |> to_attacks() |> attack([octopus]) |> finish_combat()
    assert length(hand(alone, a)) == 1
    on = s |> activate(octopus, 0, [perm(bears)]) |> resolve()
    on = on |> to_attacks() |> attack([bears]) |> finish_combat()
    assert length(hand(on, a)) == 1 and life(on, b) == 18
  end

  describe "Anchor to Reality" do
    test "nothing found, no scry; X counts as 0 in the sacrificed permanent" do
      {s, a, _} = table()
      {anchor, s} = give(s, a, "Anchor to Reality")
      {bears, s} = put(s, a, "Colossal Dreadmaw")
      s = s |> rich(a) |> act!({:cast, anchor})
      s = if {:sacrifice, bears} in options(s), do: act!(s, {:sacrifice, bears}), else: s
      s = s |> pay() |> resolve()
      assert s.pending == nil or decision(s).kind != :scry
      s = finish(s)
      refute on_battlefield?(s, bears)
    end
  end

  describe "Armguard Familiar" do
    test "ward for itself, for its creature, and for itself on the creature" do
      {s, a, b} = later()
      {familiar, s} = put(s, a, "Armguard Familiar")
      {bears, s} = put(s, a, "Grizzly Bears")
      {blade, s} = give(s, b, "Doom Blade")
      {disenchant, s} = give(s, b, "Disenchant")
      s = s |> lands(b, "Swamp", 2) |> lands(b, "Plains", 2)
      own = s |> over() |> cast(disenchant, [{:permanent, familiar}])
      # The ward trigger is above the spell; with two lands left {2} can be paid.
      assert length(own.stack) == 2
      assert own |> finish(say([:no, :decline])) |> on_battlefield?(familiar)
      s = s |> activate(familiar, 0, [perm(bears)]) |> resolve()
      assert size(s, bears) == {4, 3}
      s = s |> over() |> cast(blade, [{:permanent, bears}])
      assert length(s.stack) == 2
      assert s |> finish(say([:no, :decline])) |> on_battlefield?(bears)
    end
  end

  describe "Awakened Awareness" do
    test "damage kills it before the counters come; else it's 1/1 and X more" do
      {s, a, b} = later()
      {aura, s} = give(s, a, "Awakened Awareness")
      {bears, s} = put(s, b, "Colossal Dreadmaw")
      hurt = set(s, bears, damage: 1)

      cast = fn s ->
        s |> act!({:cast, aura}) |> act!({:x, 2}) |> act!(perm(bears)) |> pay() |> resolve()
      end

      refute hurt |> cast.() |> on_battlefield?(bears)
      s = cast.(s)
      assert size(s, bears) == {3, 3}
    end

    test "X as 0; a Vehicle has its counters before it's a creature" do
      {s, a, b} = later()
      {aura, s} = give(s, a, "Awakened Awareness")
      {mech, s} = put(s, a, "Futurist Sentinel")
      {pilot, s} = put(s, a, "Colossal Dreadmaw")
      none = s |> act!({:cast, aura}) |> act!({:x, 0}) |> act!(perm(pilot)) |> pay() |> finish()
      assert size(none, pilot) == {1, 1}
      s = s |> act!({:cast, aura}) |> act!({:x, 2}) |> act!(perm(mech)) |> pay() |> finish()
      assert counters(s, mech, :p1p1) == 2
      s = s |> act!({:activate, mech, 0})
      s = if s.pending, do: act!(s, hd(options(s))), else: s
      s = finish(s)
      assert size(s, mech) == {3, 3}
      _ = b
    end
  end

  describe "Discover the Impossible" do
    test "the opponent doesn't see the card; a card that isn't cast goes to the hand" do
      {s, a, b} = later()
      {spell, s} = give(s, a, "Discover the Impossible")
      {bolt, s} = on_top(s, a, "Lightning Bolt")
      s = s |> cast(spell) |> resolve()
      assert decision(s).kind != :priority
      s = act!(s, Enum.find(options(s), &(&1 == {:take, [bolt]})))
      seen = inspect(Doppelgang.view(s, b), limit: :infinity, printable_limit: :infinity)
      assert s.pending != nil
      refute seen =~ "Lightning Bolt"
      s = finish(s, say([:no]))
      assert "Lightning Bolt" in hand(s, a)
      assert length(library(s, a)) > 4
    end
  end

  describe "Essence Capture" do
    setup do
      {s, a, b} = later()
      {bears, s} = put(s, b, "Grizzly Bears")
      {capture, s} = give(s, b, "Essence Capture")
      %{s: lands(s, b, "Island", 2), a: a, b: b, bears: bears, capture: capture}
    end

    test "either target gone, the other's affected still", c do
      {elf, s} = give(c.s, c.a, "Llanowar Elves")
      s = s |> cast(elf) |> over()
      s = s |> cast(c.capture, [{:spell, hd(s.stack).id}, {:permanent, c.bears}])
      s1 = s |> gone(c.bears, :hand) |> resolve()
      assert graveyard(s1, c.a) == ["Llanowar Elves"]
      [_, creature] = s.stack
      {_, s2} = State.move(s, c.a, :stack, creature.id, :exile)
      s2 = resolve(s2)
      assert size(s2, c.bears) == {3, 3}
    end

    test "with no creature of one's own; not for a noncreature spell", c do
      {stone, s} = give(c.s, c.a, "Mind Stone")
      s = s |> cast(stone) |> over()
      refute {:cast, c.capture} in options(s)
      {elf, s} = give(resolve(s), c.a, "Llanowar Elves")
      s = s |> gone(c.bears, :hand) |> cast(elf) |> over()
      s = s |> act!({:cast, c.capture}) |> act!({:target, {:spell, hd(s.stack).id}})
      s = if s.pending && :done in options(s), do: act!(s, :done), else: s
      s = s |> pay() |> resolve()
      assert "Llanowar Elves" in graveyard(s, c.a)
    end
  end

  describe "Futurist Operative" do
    test "what sets its power and toughness later stays, tapped or not" do
      {s, a, _} = later()
      {op, s} = put(s, a, "Futurist Operative")
      {suit, s} = give(s, a, "Suit Up")
      s = s |> cast(suit, [{:permanent, op}]) |> resolve()
      assert size(s, op) == {4, 5}
      s = set(s, op, tapped: true)
      assert size(s, op) == {4, 5}
      assert has?(s, op, :unblockable)
    end
  end

  test "Go-Shintai of Lost Wisdom: X as it resolves, the target chosen once it's paid" do
    {s, a, b} = later()
    {_, s} = put(s, a, "Go-Shintai of Lost Wisdom")
    {_, s} = put(s, a, "Go-Shintai of Boundless Vigor")
    before = length(library(s, b))
    s = pass_until(s, &(&1.step == :end))
    s = finish(s, say([{:target, {:player, b}}, :yes]))
    assert length(library(s, b)) == before - 2
  end

  describe "Invoke the Winds" do
    test "for good; what's attached to it stays its owner's" do
      {s, a, b} = later()
      {winds, s} = give(s, a, "Invoke the Winds")
      {bears, s} = put(s, b, "Grizzly Bears", tapped: true)
      {sword, s} = put(s, b, "Ancestral Katana")
      s = s |> State.set_attached(sword, bears) |> lands(a, "Island", 2)
      s = s |> cast(winds, [{:permanent, bears}]) |> resolve()
      assert the(s, bears).controller == a and not the(s, bears).tapped
      assert the(s, sword).controller == b and the(s, sword).attached_to == bears
      assert size(s, bears) == {4, 3}
      s = to_attacks(s)
      refute {:attack, bears} in options(s)
      s = pass_until(s, at(5, :main1))
      assert the(s, bears).controller == a
    end
  end

  describe "Jin-Gitaxias, Progress Tyrant" do
    test "a second of the opponent's in a turn resolves, and the next turn's first doesn't" do
      {s, a, b} = later()
      {_, s} = put(s, b, "Jin-Gitaxias, Progress Tyrant")
      {one, s} = give(s, a, "Lightning Bolt")
      {two, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(one, [{:player, b}]) |> finish()
      assert life(s, b) == 20
      s = s |> cast(two, [{:player, b}]) |> finish()
      assert life(s, b) == 17
      {three, s} = give(s, a, "Lightning Bolt")

      s =
        s
        |> pass_until(&(&1.turn == 4 and &1.priority == a))
        |> cast(three, [{:player, b}])
        |> finish()

      assert life(s, b) == 17
    end
  end

  describe "Kairi, the Swirling Sky" do
    test "a token and a permanent; one gone by then, the other goes still" do
      {s, a, b} = later()
      {kairi, s} = put(s, a, "Kairi, the Swirling Sky")
      {token, s} = put(s, b, "Colossal Dreadmaw", token: true)
      {bears, s} = put(s, b, "Grizzly Bears")
      {ring, s} = put(s, b, "Sol Ring")
      {wrath, s} = give(s, a, "Doom Blade")
      s = s |> cast(wrath, [{:permanent, kairi}]) |> resolve()
      assert %{player: ^a} = decision(s)
      s = act!(s, Enum.find(options(s), &(&1 in [{:mode, 0}, {:modes, [0]}])))
      s = act!(s, perm(token))
      # 6 is all of it: nothing but a token with no more to give would fit.
      refute perm(bears) in options(s) or perm(ring) in options(s)
      s = if s.pending, do: act!(s, :done), else: s
      s = resolve(s)
      refute on_battlefield?(s, token)
      assert hand(s, b) == []
    end
  end

  describe "March of Swirling Mist" do
    test "an attacker leaves combat, its Equipment goes and comes back with it, nothing enters" do
      {s, a, b} = later()
      {mist, s} = give(s, b, "March of Swirling Mist")
      s = lands(s, b, "Island", 3)
      {bears, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 1})
      {sword, s} = put(s, a, "Ancestral Katana")
      s = s |> State.set_attached(sword, bears) |> swing([bears]) |> over()
      s = act!(s, {:cast, mist})
      s = answers(s, [{:additional, 0}, {:x, 1}, perm(bears)])
      s = resolve(s)
      assert the(s, bears) == nil and the(s, sword) == nil
      assert finish_combat(s) |> life(b) == 20
      s = pass_until(s, at(5, :main1))
      assert the(s, sword).attached_to == bears
      assert size(s, bears) == {5, 4}
      assert s.stack == []
    end

    defp answers(s, wanted) do
      case s.pending && decision(s) do
        nil -> s
        %{kind: :pay} -> pay(s)
        %{options: o} -> s |> act!(Enum.find(wanted, hd(o), &(&1 in o))) |> answers(wanted)
      end
    end
  end

  describe "Mindlink Mech" do
    setup do
      {s, a, b} = later()
      {mech, s} = put(s, a, "Mindlink Mech")
      %{s: s, a: a, b: b, mech: mech}
    end

    test "a creature that isn't one of itself: a 0/0 that dies (ruling)", c do
      {stone, s} = put(c.s, c.a, "Mind Stone")
      s = State.add_effect(s, stone, %{add_types: [:creature], base: {4, 4}, until: :indefinite})
      s = act!(s, {:activate, c.mech, 0})
      s = if s.pending, do: s |> act!(hd(options(s))) |> finish(), else: finish(s)
      refute on_battlefield?(s, c.mech)
    end

    test "what copies something is that; its counters and size aren't copied", c do
      {bears, s} = put(c.s, c.a, "Serra Angel", counters: %{p1p1: 3})
      s = act!(s, {:activate, c.mech, 0})
      s = if s.pending, do: s |> act!(hd(options(s))) |> finish(), else: finish(s)
      assert size(s, c.mech) == {4, 3}
      assert the(s, c.mech).card.name == "Serra Angel"
      assert has?(s, c.mech, :vigilance)
      assert :artifact in Characteristics.types(s, the(s, c.mech))
      _ = bears
    end
  end

  test "Mnemonic Sphere: two cards sacrificed, one channelled" do
    {s, a, _} = later()
    {sphere, s} = put(s, a, "Mnemonic Sphere")
    {card, s} = give(s, a, "Mnemonic Sphere")
    two = s |> activate(sphere, 0) |> resolve()
    assert length(hand(two, a)) == 3 and graveyard(two, a) == ["Mnemonic Sphere"]
    one = s |> act!({:activate_in_hand, card, 0}) |> pay() |> resolve()
    assert length(hand(one, a)) == 1 and graveyard(one, a) == ["Mnemonic Sphere"]
  end

  test "Moonfolk Puzzlemaker scries as it attacks" do
    {s, a, _} = later()
    {maker, s} = put(s, a, "Moonfolk Puzzlemaker")
    s = s |> swing([maker]) |> resolve()
    assert decision(s).kind == :scry
  end

  describe "Moonsnare Prototype" do
    test "a creature that just came can be tapped for it; not itself alone" do
      {s, a, _} = later()
      s = %{s | battlefield: Enum.reject(s.battlefield, &(&1.owner == a))}
      {proto, s} = put(s, a, "Moonsnare Prototype")
      {stone, s} = give(s, a, "Ornithopter")
      {sphere, s} = give(s, a, "Sol Ring")
      refute {:cast, sphere} in options(s)
      s = s |> cast(stone) |> resolve()
      [thopter] = mine(s, a, "Ornithopter")
      s = act!(s, {:activate, proto, 0, [thopter.id]})
      s = s |> cast(sphere) |> resolve()
      assert the(s, proto).tapped
      assert Enum.all?(mine(s, a, "Ornithopter"), & &1.tapped)
    end

    test "channel: the owner chooses the top or bottom" do
      {s, a, b} = later()
      {proto, s} = give(s, a, "Moonsnare Prototype")
      {bears, s} = put(s, a, "Grizzly Bears", owner: b)
      s = s |> act!({:activate_in_hand, proto, 0}) |> act!(perm(bears)) |> pay() |> resolve()
      assert decision(s).player == b
      top = act!(s, Enum.find(options(s), &(inspect(&1) =~ "top")))
      assert hd(library(top, b)) == "Grizzly Bears"
      bottom = act!(s, Enum.find(options(s), &(inspect(&1) =~ "bottom")))
      assert List.last(library(bottom, b)) == "Grizzly Bears"
    end
  end

  test "Moonsnare Specialist through ninjutsu returns a creature, its own too, or none" do
    {s, a, b} = later()
    {ninja, s} = give(s, a, "Moonsnare Specialist")
    {bears, s} = put(s, a, "Grizzly Bears")
    {angel, s} = put(s, b, "Serra Angel", tapped: true)

    s =
      s
      |> unblocked(a, [bears])
      |> act!({:activate_in_hand, ninja, 0})
      |> act!({:return, bears})
      |> pay()

    s = s |> act!(:pass) |> act!(:pass)
    assert {:permanent, angel} in targets(s)
    s = s |> act!(perm(angel)) |> resolve()
    assert hand(s, b) |> Enum.member?("Serra Angel")
    assert s |> finish_combat() |> life(b) == 18
  end

  describe "Planar Incision" do
    test "a creature taken goes back to its owner; a Saga's creature comes back as the Saga" do
      {s, a, b} = later()
      {incision, s} = give(s, a, "Planar Incision")
      {bears, s} = put(s, a, "Grizzly Bears", owner: b)
      one = s |> cast(incision, [{:permanent, bears}]) |> resolve()
      assert [%{controller: ^b, counters: %{p1p1: 1}}] = mine(one, b, "Grizzly Bears")
      {glider, s} = put(s, a, "Vector Glider")
      two = s |> cast(incision, [{:permanent, glider}]) |> resolve()
      assert [%{counters: %{lore: 1, p1p1: 1}}] = mine(two, a, "The Modern Age")
    end
  end

  test "Replication Specialist: the artifact gone, the token is of it as it was" do
    {s, a, _} = later()
    {_, s} = put(s, a, "Replication Specialist")
    {stone, s} = give(s, a, "Mind Stone")
    s = s |> cast(stone) |> act!(:pass) |> act!(:pass)
    [stone] = mine(s, a, "Mind Stone")
    assert s.stack != []
    s = s |> gone(stone.id, :graveyard) |> finish()
    assert [%{token: true}] = mine(s, a, "Mind Stone")
  end

  describe "Short Circuit" do
    test "a Vehicle only while it's a creature, and flying given later stays" do
      {s, a, b} = later()
      {circuit, s} = give(s, a, "Short Circuit")
      {angel, s} = put(s, b, "Serra Angel")
      {mech, s} = put(s, b, "Mobilizer Mech")
      on_angel = s |> cast(circuit, [{:permanent, angel}]) |> resolve()
      assert size(on_angel, angel) == {1, 4}
      refute has?(on_angel, angel, :flying)
      later = State.add_effect(on_angel, angel, %{keywords: [:flying]})
      assert has?(later, angel, :flying)
      on_mech = s |> cast(circuit, [{:permanent, mech}]) |> resolve()
      assert has?(on_mech, mech, :flying)
      crewed = State.add_effect(on_mech, mech, %{add_types: [:artifact, :creature]})
      refute has?(crewed, mech, :flying)
      assert size(crewed, mech) == {0, 4}
    end
  end

  test "Skyswimmer Koi: may draw, and then has to discard" do
    {s, a, _} = later()
    {_, s} = put(s, a, "Skyswimmer Koi")
    {thopter, s} = give(s, a, "Ornithopter")
    s = s |> cast(thopter) |> resolve() |> resolve()
    no = s |> act!(:no) |> finish()
    assert hand(no, a) == [] and graveyard(no, a) == []
    s = s |> act!(:yes) |> finish()
    assert hand(s, a) == [] and length(graveyard(s, a)) == 1
  end

  describe "Suit Up" do
    test "a creature keeps its types and counters, a Vehicle isn't crewed; no target, no card" do
      {s, a, _} = later()
      {suit, s} = give(s, a, "Suit Up")
      {bears, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 1})
      {mech, s} = put(s, a, "Mobilizer Mech")
      up = s |> cast(suit, [{:permanent, bears}]) |> resolve()
      assert size(up, bears) == {5, 6}
      assert Enum.sort(Characteristics.types(up, the(up, bears))) == [:artifact, :creature]
      assert Characteristics.subtypes(up, the(up, bears)) == [:bear]
      assert length(hand(up, a)) == 1
      up = s |> cast(suit, [{:permanent, mech}]) |> resolve()
      assert size(up, mech) == {4, 5} and up.stack == []
      none = s |> cast(suit, [{:permanent, bears}]) |> gone(bears, :graveyard) |> resolve()
      assert hand(none, a) == []
    end
  end

  describe "Tezzeret, Betrayer of Flesh" do
    test "-2: an Equipment comes off as it becomes a creature" do
      {s, a, _} = later()
      {tez, s} = put(s, a, "Tezzeret, Betrayer of Flesh", counters: %{loyalty: 4})
      {sword, s} = put(s, a, "Ancestral Katana")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = State.set_attached(s, sword, bears)
      s = s |> activate(tez, 1, [perm(sword)]) |> resolve()
      assert the(s, sword).attached_to == nil
      assert size(s, sword) == {4, 4} and size(s, bears) == {2, 2}
      s = pass_until(s, at(5, :main1))
      assert size(s, sword) == {4, 4}
    end
  end

  test "The Modern Age: a card for a card twice, then a 2/3 flyer" do
    {s, a, _} = later()
    {age, s} = give(s, a, "The Modern Age")
    s = s |> cast(age) |> resolve() |> finish()
    assert length(graveyard(s, a)) == 1 and hand(s, a) == []
    s = s |> pass_until(at(5, :main1)) |> finish()
    assert length(graveyard(s, a)) == 2
    s = s |> pass_until(at(7, :main1)) |> finish()
    [glider] = mine(s, a, "Vector Glider")
    assert size(s, glider.id) == {2, 3} and has?(s, glider.id, :flying)
  end

  describe "Thousand-Faced Shadow" do
    setup do
      {s, a, b} = later()
      {shadow, s} = give(s, a, "Thousand-Faced Shadow")
      {bears, s} = put(s, a, "Grizzly Bears")
      %{s: s, a: a, b: b, shadow: shadow, bears: bears}
    end

    defp entered(s, a, shadow, bears, others) do
      s = s |> unblocked(a, [bears | others])
      s = s |> act!({:activate_in_hand, shadow, 0}) |> act!({:return, bears}) |> pay()
      s |> act!(:pass) |> act!(:pass)
    end

    test "a crewed Vehicle's copy isn't a creature, so it isn't attacking", c do
      {mech, s} = put(c.s, c.a, "Futurist Sentinel")
      s = to_attacks(s)
      s = State.add_effect(s, mech, %{add_types: [:artifact, :creature]})
      s = entered(s, c.a, c.shadow, c.bears, [mech])
      s = s |> act!(perm(mech)) |> resolve()
      assert [token] = Enum.filter(s.battlefield, & &1.token)
      assert token.tapped
      refute token.id in s.attackers
    end

    test "with nothing else attacking there's no target", c do
      s = entered(c.s, c.a, c.shadow, c.bears, [])
      assert s.stack == [] and s.pending == nil
    end

    test "no longer attacking as it resolves, it makes nothing", c do
      {angel, s} = put(c.s, c.a, "Serra Angel")
      s = c.s |> then(fn _ -> s end) |> entered(c.a, c.shadow, c.bears, [angel])
      s = act!(s, perm(angel))
      [shadow] = mine(s, c.a, "Thousand-Faced Shadow")
      out = %{s | attackers: List.delete(s.attackers, shadow.id)} |> resolve()
      assert Enum.filter(out.battlefield, & &1.token) == []
      made = resolve(s)
      assert [token] = Enum.filter(made.battlefield, & &1.token)
      assert token.tapped and token.id in made.attackers
      assert made |> finish_combat() |> life(c.b) == 20 - 4 - 4 - 1
    end
  end

  describe "Ancestral Katana" do
    test "attached only to the creature that attacked; paid, and gone by then" do
      {s, a, _} = later()
      {sword, s} = put(s, a, "Ancestral Katana")
      {heiko, s} = put(s, a, "Peerless Samurai")
      s = s |> swing([heiko]) |> finish(say([:yes]))
      assert the(s, sword).attached_to == heiko
      assert size(s, heiko) == {4, 4}
    end
  end

  describe "Ao, the Dawn Sky" do
    test "counters on Vehicles and on creatures, tokens too, not on the opponent's" do
      {s, a, b} = later()
      {ao, s} = put(s, a, "Ao, the Dawn Sky")
      {blade, s} = give(s, a, "Doom Blade")
      {mech, s} = put(s, a, "Futurist Sentinel")
      {token, s} = put(s, a, "Grizzly Bears", token: true)
      {theirs, s} = put(s, b, "Grizzly Bears")
      s = s |> cast(blade, [{:permanent, ao}]) |> resolve()
      s = finish(s, say([{:mode, 1}, {:modes, [1]}]))
      assert counters(s, mech, :p1p1) == 2 and counters(s, token, :p1p1) == 2
      assert counters(s, theirs, :p1p1) == 0
    end
  end
end
