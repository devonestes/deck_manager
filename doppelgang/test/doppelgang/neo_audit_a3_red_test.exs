defmodule Doppelgang.NeoAuditA3RedTest do
  # Red cards of Kamigawa: Neon Dynasty, held against their text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp the(s, id), do: State.permanent(s, id)
  defp say(answers), do: fn %{options: o} -> Enum.find(answers, hd(o), &(&1 in o)) end
  defp empty_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})

  # The first player's second turn, with nothing in hand and all the mana they want.
  defp later do
    {s, a, b} = start()
    s = pass_until(s, at(3, :main1))
    {s |> empty_hand(a) |> rich(a), a, b}
  end

  defp swing(s, attackers),
    do:
      s
      |> to_attacks()
      |> then(&Enum.reduce(attackers, &1, fn a, s -> act!(s, {:attack, a}) end))
      |> act!(:done)

  defp cast_from_yard(s),
    do:
      for(
        o <- options(s),
        is_tuple(o) and elem(o, 0) in [:cast, :cast_with, :cast_from_graveyard, :flashback],
        do: o
      )

  describe "Heiko Yamazaki, the General" do
    test "attacking alone, an artifact card may be cast from the graveyard, for its cost, once it's a main phase" do
      {s, a, _} = later()
      {heiko, s} = put(s, a, "Heiko Yamazaki, the General")
      {stone, s} = in_graveyard(s, a, "Mind Stone")
      {_bolt, s} = in_graveyard(s, a, "Lightning Bolt")
      s = swing(s, [heiko])
      assert targets(s) == [{:card, stone}]
      s = s |> act!({:target, {:card, stone}}) |> resolve()
      # Mind Stone isn't an instant.
      refute Enum.any?(cast_from_yard(s), &(elem(&1, 1) == stone))
      s = pass_until(s, &(&1.step == :main2 and &1.priority == a))
      assert [cast] = Enum.filter(cast_from_yard(s), &(elem(&1, 1) == stone))
      untapped = Enum.count(s.battlefield, &(not &1.tapped))
      s = s |> act!(cast) |> pay() |> resolve()
      assert [_] = mine(s, a, "Mind Stone")
      assert Enum.count(s.battlefield, &(not &1.tapped)) == untapped - 1
    end

    test "not next turn, and not when two attack" do
      {s, a, _} = later()
      {heiko, s} = put(s, a, "Heiko Yamazaki, the General")
      {bears, s} = put(s, a, "Grizzly Bears")
      {stone, s} = in_graveyard(s, a, "Mind Stone")
      assert swing(s, [heiko, bears]).pending == nil
      s = s |> swing([heiko]) |> act!({:target, {:card, stone}}) |> resolve()
      s = pass_until(s, at(5, :main1))
      refute Enum.any?(cast_from_yard(s), &(elem(&1, 1) == stone))
    end
  end

  describe "Kami of Industry" do
    setup do
      {s, a, b} = table()
      {card, s} = give(s, a, "Kami of Industry")
      {box, s} = in_graveyard(s, a, "Mirror Box")
      {_, s} = in_graveyard(s, a, "Wurmcoil Engine")
      %{s: rich(s, a), a: a, b: b, card: card, box: box}
    end

    test "a cheap artifact comes back with haste till the next end step", c do
      s = c.s |> cast(c.card) |> resolve()
      assert targets(s) == [{:card, c.box}]
      s = s |> act!({:target, {:card, c.box}}) |> resolve()
      [box] = mine(s, c.a, "Mirror Box")
      assert has?(s, box.id, :haste)
      s = pass_until(s, at(2, :upkeep))
      assert graveyard(s, c.a) |> Enum.member?("Mirror Box")
    end

    test "somebody else's by then, it isn't sacrificed", c do
      s = c.s |> cast(c.card) |> resolve() |> act!({:target, {:card, c.box}}) |> resolve()
      [box] = mine(s, c.a, "Mirror Box")
      {winds, s} = give(s, c.b, "Invoke the Winds")
      _ = winds
      s = State.update_permanent(s, box.id, &%{&1 | controller: c.b})
      s = pass_until(s, at(2, :upkeep))
      assert on_battlefield?(s, box.id)
    end
  end

  test "Kindled Fury: first strike and +1/+0 this turn" do
    {s, a, _} = table()
    {fury, s} = give(s, a, "Kindled Fury")
    {bears, s} = put(s, a, "Grizzly Bears")
    s = s |> rich(a) |> cast(fury, [{:permanent, bears}]) |> resolve()
    assert size(s, bears) == {3, 2} and has?(s, bears, :first_strike)
    s = pass_until(s, at(2, :upkeep))
    assert size(s, bears) == {2, 2}
    refute has?(s, bears, :first_strike)
  end

  test "Kami's Flare at a planeswalker; the controller's 2 as it's modified on resolution" do
    {s, a, b} = table()
    {flare, s} = give(s, a, "Kami's Flare")
    {tez, s} = put(s, b, "Tezzeret, Betrayer of Flesh", counters: %{loyalty: 4})
    {bears, s} = put(s, a, "Grizzly Bears")
    s = s |> rich(a) |> cast(flare, [{:permanent, tez}])
    s = State.update_permanent(s, bears, &%{&1 | counters: %{m1m1: 1}})
    s = resolve(s)
    assert counters(s, tez, :loyalty) == 1
    assert life(s, b) == 18
  end

  describe "Kumano Faces Kakkazan" do
    test "II: the counter comes with whatever else it enters with, on the next creature spell" do
      {s, a, _} = table()
      {kumano, s} = s |> empty_hand(a) |> rich(a) |> give(a, "Kumano Faces Kakkazan")
      s = s |> cast(kumano) |> resolve()
      {bears, s} = give(s, a, "Grizzly Bears")
      s = pass_until(s, at(3, :main1))
      s = s |> resolve() |> cast(bears) |> finish()
      [bears] = mine(s, a, "Grizzly Bears")
      assert size(s, bears.id) == {3, 3}
      s = s |> pass_until(at(5, :main1)) |> resolve()
      [etching] = mine(s, a, "Etching of Kumano")
      assert size(s, etching.id) == {2, 2} and has?(s, etching.id, :haste)
      assert the(s, etching.id).card.mana_value == 1
      assert Characteristics.colours(s, the(s, etching.id)) == [:R]
    end

    test "III: what your spell damaged this turn is exiled, though it dies otherwise; not a token of theirs" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Etching of Kumano")
      {bolt, s} = give(s, a, "Lightning Bolt")
      {blade, s} = give(s, a, "Doom Blade")
      {other, s} = give(s, a, "Doom Blade")
      {dreadmaw, s} = put(s, b, "Colossal Dreadmaw")
      {angel, s} = put(s, b, "Serra Angel")
      s = rich(s, a)
      s = s |> cast(bolt, [{:permanent, dreadmaw}]) |> resolve()
      s = s |> cast(blade, [{:permanent, dreadmaw}]) |> resolve()
      s = s |> cast(other, [{:permanent, angel}]) |> resolve()
      assert exiled(s, b) == ["Colossal Dreadmaw"]
      assert graveyard(s, b) == ["Serra Angel"]
    end
  end

  describe "March of Reckless Joy" do
    test "X as 0 or a library smaller than X" do
      {s, a, _} = table()
      {march, s} = give(s, a, "March of Reckless Joy")
      s = s |> empty_hand(a)
      {march2, s} = give(s, a, "March of Reckless Joy")
      _ = march
      s = State.update_player(s, a, &%{&1 | library: Enum.take(&1.library, 2)})
      s = rich(s, a)
      s = s |> act!({:cast, march2}) |> act!({:additional, 0})
      s = s |> act!({:x, 3}) |> finish_casting() |> resolve()
      assert length(exiled(s, a)) == 2
      assert s.result == nil
    end

    defp finish_casting(s) do
      case s.pending && decision(s) do
        nil -> s
        %{kind: :pay} -> pay(s)
        %{options: o} -> s |> act!(if :done in o, do: :done, else: hd(o)) |> finish_casting()
      end
    end
  end

  describe "Rabbit Battery" do
    setup do
      {s, a, b} = later()
      {rabbit, s} = put(s, a, "Rabbit Battery")
      {bears, s} = put(s, a, "Grizzly Bears")
      %{s: s, a: a, b: b, rabbit: rabbit, bears: bears}
    end

    test "not on itself; attached, it's no creature and no Rabbit, off again it's a creature",
         c do
      s = act!(c.s, {:activate, c.rabbit, 0})
      assert targets(s) == [{:permanent, c.bears}]
      s = s |> act!(perm(c.bears)) |> pay() |> resolve()
      assert size(s, c.bears) == {3, 3} and has?(s, c.bears, :haste)
      refute Characteristics.creature?(s, the(s, c.rabbit))
      assert Characteristics.subtypes(s, the(s, c.rabbit)) == [:equipment]
      assert Characteristics.types(s, the(s, c.rabbit)) == [:artifact]
      s = s |> activate(c.rabbit, 1) |> resolve()
      assert size(s, c.bears) == {2, 2} and size(s, c.rabbit) == {1, 1}
      assert Characteristics.subtypes(s, the(s, c.rabbit)) == [:equipment, :rabbit]
      refute {:activate, c.rabbit, 1} in options(s)
    end

    test "its creature gone, it's a creature again", c do
      s = c.s |> activate(c.rabbit, 0, [perm(c.bears)]) |> resolve()
      {blade, s} = give(s, c.a, "Doom Blade")
      s = s |> cast(blade, [{:permanent, c.bears}]) |> resolve()
      assert Characteristics.creature?(s, the(s, c.rabbit))
      assert the(s, c.rabbit).attached_to == nil
    end

    test "the Equipment on it falls off as it stops being a creature, its counters stay unused",
         c do
      {sling, s} = put(c.s, c.a, "Simian Sling")
      s = s |> activate(sling, 0, [perm(c.rabbit)]) |> resolve()
      assert size(s, c.rabbit) == {2, 2}
      s = s |> activate(c.rabbit, 0, [perm(c.bears)]) |> resolve() |> settle()
      assert the(s, sling).attached_to == nil
      assert Characteristics.creature?(s, the(s, sling))
    end

    test "its target someone else's as it resolves, it stays a creature", c do
      s = activate(c.s, c.rabbit, 0, [perm(c.bears)])
      s = State.update_permanent(s, c.bears, &%{&1 | controller: c.b})
      s = resolve(s)
      assert the(s, c.rabbit).attached_to == nil
      assert Characteristics.creature?(s, the(s, c.rabbit))
    end

    test "only as a sorcery", c do
      s = swing(c.s, [c.bears])
      refute Enum.any?(options(s), &match?({:activate, id, _} when id == c.rabbit, &1))
    end
  end

  defp settle(s), do: if(s.priority, do: act!(s, :pass), else: s)

  test "Scrapyard Steelbreaker sacrifices another artifact, not itself" do
    {s, a, _} = table()
    {breaker, s} = put(s, a, "Scrapyard Steelbreaker")
    s = rich(s, a)
    refute {:activate, breaker, 0} in options(s)
    {stone, s} = put(s, a, "Ornithopter")
    s = act!(s, {:activate, breaker, 0})
    s = if {:sacrifice, stone} in options(s), do: act!(s, {:sacrifice, stone}), else: s
    s = s |> pay() |> resolve()
    assert size(s, breaker) == {5, 5}
    refute on_battlefield?(s, stone)
  end

  describe "Seismic Wave" do
    test "2 to one, 1 to each nonartifact creature, all at once" do
      {s, a, b} = table()
      {wave, s} = give(s, a, "Seismic Wave")
      {bears, s} = put(s, b, "Grizzly Bears")
      {angel, s} = put(s, b, "Serra Angel")
      {elf, s} = put(s, b, "Llanowar Elves")
      {thopter, s} = put(s, b, "Ornithopter")
      {own, s} = put(s, a, "Llanowar Elves")
      s = s |> rich(a) |> cast(wave, [{:permanent, angel}, {:player, b}]) |> resolve()
      assert the(s, angel).damage == 3
      assert the(s, bears).damage == 1
      refute on_battlefield?(s, elf)
      assert the(s, thopter).damage == 0
      assert the(s, own).damage == 0
    end

    test "the first target gone, the creatures still take theirs" do
      {s, a, b} = table()
      {wave, s} = give(s, a, "Seismic Wave")
      {bears, s} = put(s, b, "Grizzly Bears")
      {elf, s} = put(s, b, "Llanowar Elves")
      s = s |> rich(a) |> cast(wave, [{:permanent, bears}, {:player, b}])
      {_, s} = State.leave_battlefield(s, the(s, bears), :hand)
      s = resolve(s)
      refute on_battlefield?(s, elf)
    end
  end

  describe "Simian Sling" do
    test "blocked itself, or its creature: that one deals the damage" do
      {s, a, b} = later()
      {sling, s} = put(s, a, "Simian Sling")
      {wall, s} = put(s, b, "Serra Angel")
      alone = s |> to_attacks() |> attack([sling]) |> block([{wall, sling}]) |> resolve()
      assert life(alone, b) == 19

      {link, s} = put(s, a, "Healer's Hawk")
      s = s |> activate(sling, 0, [perm(link)]) |> resolve()
      s = s |> to_attacks() |> attack([link]) |> block([{wall, link}]) |> resolve()
      assert life(s, b) == 19
      # Healer's Hawk's lifelink: it dealt the damage.
      assert life(s, a) == 21
    end
  end

  test "Ninja's Kunai deals the damage of the ability it gives, not the creature that has it" do
    {s, a, b} = later()
    {kunai, s} = put(s, a, "Ninja's Kunai")
    {hawk, s} = put(s, a, "Healer's Hawk")
    s = State.set_attached(s, kunai, hawk)
    s = s |> activate(hawk, 0, [{:target, {:player, b}}]) |> resolve()
    assert life(s, b) == 17
    # The Hawk has lifelink, the Kunai doesn't.
    assert life(s, a) == 20
  end

  describe "Tempered in Solitude" do
    test "the top card may be played this turn, a land in the main phase; not when two attack" do
      {s, a, _} = later()
      {_, s} = put(s, a, "Tempered in Solitude")
      {bears, s} = put(s, a, "Grizzly Bears")
      {elf, s} = put(s, a, "Llanowar Elves")
      {_bolt, s} = on_top(s, a, "Lightning Bolt")
      assert swing(s, [bears, elf]).stack == []
      s = s |> swing([bears]) |> resolve()
      assert exiled(s, a) == ["Lightning Bolt"]
      play = &Enum.filter(options(&1), fn o -> match?({:cast_with, _, :may_play}, o) end)
      assert [_] = play.(s)
      s = pass_until(s, at(4, :upkeep))
      s = pass_until(s, &(&1.priority == a))
      assert play.(s) == []
    end
  end

  describe "The Shattered States Era" do
    test "I takes a creature for the turn, II gives +1/+0, III a 3/3 that can attack" do
      {s, a, b} = later()
      {era, s} = give(s, a, "The Shattered States Era")
      {angel, s} = put(s, b, "Serra Angel", tapped: true)
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> cast(era) |> resolve() |> act!(perm(angel)) |> resolve()
      assert the(s, angel).controller == a
      refute the(s, angel).tapped
      assert has?(s, angel, :haste)
      s = pass_until(s, at(4, :upkeep))
      assert the(s, angel).controller == b
      s = s |> pass_until(at(5, :main1)) |> resolve()
      assert size(s, bears) == {3, 2}
      {late, s} = put(s, a, "Grizzly Bears")
      assert size(s, late) == {2, 2}
      s = s |> pass_until(at(7, :main1)) |> resolve()
      [conqueror] = mine(s, a, "Nameless Conqueror")
      s = pass_until(s, &(&1.step == :declare_attackers))
      assert {:attack, conqueror.id} in options(s)
      assert conqueror.card.mana_value == 5
    end
  end

  describe "Thundering Raiju" do
    setup do
      {s, a, b} = later()
      {raiju, s} = put(s, a, "Thundering Raiju")
      {bears, s} = put(s, a, "Grizzly Bears")
      %{s: s, a: a, b: b, raiju: raiju, bears: bears}
    end

    test "the counter is on before it counts, and it doesn't count itself", c do
      s = c.s |> swing([c.raiju])
      other = s |> act!(perm(c.bears)) |> resolve()
      assert size(other, c.bears) == {3, 3} and life(other, c.b) == 19
      own = s |> act!(perm(c.raiju)) |> resolve()
      assert life(own, c.b) == 20
    end

    test "no target left, no damage; itself gone, it still deals it", c do
      {elf, s} = put(c.s, c.a, "Llanowar Elves", counters: %{p1p1: 1})
      s = s |> swing([c.raiju]) |> act!(perm(c.bears))
      {_, gone} = State.leave_battlefield(s, the(s, c.bears), :hand)
      assert life(resolve(gone), c.b) == 20
      {_, gone} = State.leave_battlefield(s, the(s, c.raiju), :graveyard)
      assert life(resolve(gone), c.b) == 18
      _ = elf
    end
  end

  test "Towashi Songshaper grows for another artifact of yours, tokens too, not itself" do
    {s, a, b} = table()
    {card, s} = give(s, a, "Towashi Songshaper")
    {thopter, s} = give(s, a, "Ornithopter")
    s = s |> rich(a) |> cast(card) |> resolve()
    [shaper] = mine(s, a, "Towashi Songshaper")
    assert s.stack == []
    s = s |> cast(thopter) |> finish()
    assert size(s, shaper.id) == {3, 2}
    s = pass_until(s, at(2, :main1))
    assert size(s, shaper.id) == {2, 2}
    _ = b
  end

  test "Unstoppable Ogre: the target can't block this turn" do
    {s, a, b} = later()
    {ogre, s} = give(s, a, "Unstoppable Ogre")
    {angel, s} = put(s, b, "Serra Angel")
    {bears, s} = put(s, a, "Grizzly Bears")
    s = s |> cast(ogre) |> resolve() |> act!(perm(angel)) |> resolve()
    s = s |> to_attacks() |> attack([bears]) |> finish_combat()
    assert life(s, b) == 18
  end

  describe "Voltage Surge" do
    test "copied by Jin-Gitaxias, the copy deals 4 too" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Jin-Gitaxias, Progress Tyrant")
      {surge, s} = give(s, a, "Voltage Surge")
      {thopter, s} = put(s, a, "Ornithopter")
      {one, s} = put(s, b, "Colossal Dreadmaw")
      s = s |> rich(a) |> act!({:cast, surge})
      s = drive(s, [{:sacrifice, thopter}, {:cost, 0}, perm(one)])
      refute on_battlefield?(s, thopter)
      s = finish(s, say([:keep]))
      refute on_battlefield?(s, one)
    end

    # Answers what's asked while casting with whichever of these fits.
    defp drive(s, answers) do
      case s.pending && decision(s) do
        nil -> s
        %{kind: :pay} -> pay(s)
        %{options: o} -> s |> act!(Enum.find(answers, hd(o), &(&1 in o))) |> drive(answers)
      end
    end
  end
end
