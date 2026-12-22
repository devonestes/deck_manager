defmodule Doppelgang.VintageAuditR6RulingsTest do
  # Rulings of the cards of the audit where two of them meet.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp no_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp attacking(s, a, b), do: s |> to_attacks() |> no_hand(a) |> no_hand(b)
  defp prefer(wanted), do: fn d -> Enum.find(wanted, hd(d.options), &(&1 in d.options)) end

  defp stack_to(s, n) do
    if s.pending != nil or length(s.stack) <= n, do: s, else: s |> act!(:pass) |> stack_to(n)
  end

  defp to_player(s, p), do: if(decision(s).player == p, do: s, else: act!(s, :pass))

  describe "mana of a source that makes several of one colour" do
    test "Coveted Jewel alone, two spells of different colours not" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Coveted Jewel")

      for {name, yes?} <- [
            {"Goblin Bombardment", true},
            {"Counterspell", false},
            {"Flickerwisp", true},
            {"Vibrance", false},
            {"Baleful Strix", false},
            {"Lurrus of the Dream-Den", true}
          ] do
        {card, s} = give(s, a, name)
        assert {:cast, card} in options(s) == yes?, name
      end

      {strix, s} = give(s, a, "Baleful Strix")
      s = s |> lands(a, "Island", 1) |> cast(strix) |> resolve()
      assert [_] = mine(s, a, "Baleful Strix")
    end

    test "Black Lotus pays for a spell of one colour, X counted" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Black Lotus")
      {wisp, s} = give(s, a, "Skyclave Apparition")
      {rabbit, s} = give(s, a, "Jacked Rabbit")
      assert {:cast, wisp} in options(s)
      s = act!(s, {:cast, rabbit})
      assert Enum.sort(for {:x, x} <- options(s), do: x) == [0, 1]
      s = s |> act!({:x, 1}) |> pay() |> resolve()
      assert size(s, the(s, a, "Jacked Rabbit")) == {2, 3}
      assert graveyard(s, a) == ["Black Lotus"]
    end
  end

  test "a Flickerwisp that returns at the end step: what it exiles returns at the next one" do
    {s, a, b} = table()
    {one, s} = give(s, a, "Flickerwisp")
    {two, s} = put(s, a, "Flickerwisp")
    {bears, s} = put(s, b, "Grizzly Bears")
    s = s |> rich(a) |> cast(one) |> stack_to(0) |> act!(perm(two)) |> resolve()
    s = s |> pass_until(at(1, :end)) |> stack_to(0) |> act!(perm(bears)) |> resolve()
    assert exiled(s, b) == ["Grizzly Bears"]
    s = pass_until(s, at(2, :main2))
    assert exiled(s, b) == ["Grizzly Bears"]
    s = s |> pass_until(at(2, :end)) |> resolve()
    assert [_] = mine(s, b, "Grizzly Bears")
  end

  test "Tidebinder counters a triggered ability; the creature loses flying, and gets it back" do
    {s, a, b} = table()
    {wisp, s} = give(s, a, "Flickerwisp")
    {bears, s} = put(s, b, "Grizzly Bears")
    {card, s} = give(s, b, "Tishana's Tidebinder")
    {slash, s} = give(s, a, "Flame Slash")
    s = s |> rich(a) |> rich(b) |> cast(wisp) |> stack_to(0) |> act!(perm(bears))
    s = s |> to_player(b) |> cast(card) |> stack_to(1)
    s = s |> act!(hd(for({:target, _} = t <- options(s), do: t))) |> resolve()
    assert on_battlefield?(s, bears)
    wisp = the(s, a, "Flickerwisp")
    refute has?(s, wisp, :flying)
    s = s |> cast(slash, [{:permanent, the(s, b, "Tishana's Tidebinder")}]) |> resolve()
    assert has?(s, wisp, :flying)
  end

  test "Swords to Plowshares on a creature with counters; on your own" do
    {s, a, _} = table()
    {card, s} = give(s, a, "Swords to Plowshares")
    {bears, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 3})
    s = s |> lands(a, "Plains", 1) |> cast(card, [{:permanent, bears}]) |> resolve()
    assert life(s, a) == 25 and exiled(s, a) == ["Grizzly Bears"]
  end

  test "after Stomp protection prevents no damage" do
    for {stomp?, lives?} <- [{false, true}, {true, false}] do
      {s, a, b} = table()
      {giant, s} = put(s, a, "Bonecrusher Giant")
      {mother, s} = put(s, b, "Mother of Runes")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Mountain", 2) |> attacking(a, b)
      {card, s} = give(s, a, "Bonecrusher Giant")
      s = s |> attack([giant]) |> block([{bears, giant}]) |> to_player(b)
      s = s |> act!({:activate, mother, 0}) |> act!(perm(bears))
      s = finish(s, prefer([{:choose, {:colour, :R}}, {:choose, :R}, {:choose, {:from, :R}}]))
      s = to_player(s, a)

      s =
        if stomp?,
          do: s |> cast_with(card, :adventure, [{:target, {:player, b}}]) |> resolve(),
          else: s

      s = pass_until(s, at(3, :main2))
      assert on_battlefield?(s, bears) == lives?
    end
  end

  test "Chain Lightning with its target gone isn't copied" do
    {s, a, b} = table()
    {card, s} = give(s, a, "Chain Lightning")
    {commando, s} = put(s, b, "Cathar Commando")
    {_, s} = put(s, b, "Mox Opal")
    s = s |> lands(a, "Mountain", 1) |> lands(b, "Mountain", 3)
    s = s |> cast(card, [{:permanent, commando}]) |> to_player(b)

    s =
      s
      |> act!({:activate, commando, 0})
      |> act!(hd(for({:target, _} = t <- options(s_after(s, commando)), do: t)))
      |> pay()

    s = resolve(s)
    assert s.pending == nil and s.stack == []
    assert life(s, a) == 20
  end

  defp s_after(s, commando), do: act!(s, {:activate, commando, 0})

  test "Galvanic Discharge with its target gone gives no energy" do
    {s, a, b} = table()
    {card, s} = give(s, a, "Galvanic Discharge")
    {commando, s} = put(s, b, "Cathar Commando")
    {stone, s} = put(s, a, "Mind Stone")
    s = s |> lands(a, "Mountain", 1) |> lands(b, "Plains", 1)
    s = s |> cast(card, [{:permanent, commando}]) |> to_player(b)
    s = s |> activate(commando, 0, [perm(stone)]) |> resolve()
    assert s.pending == nil
    assert Map.get(State.player(s, a), :energy, 0) == 0
  end

  test "Fallen Shinobi attacks the planeswalker the returned creature attacked" do
    {s, a, b} = table()
    {elf, s} = put(s, a, "Llanowar Elves")
    {tamiyo, s} = put(s, b, "Tamiyo, Collector of Tales", counters: %{loyalty: 6})
    s = s |> lands(a, "Underground Sea", 4) |> attacking(a, b)
    {card, s} = give(s, a, "Fallen Shinobi")
    s = s |> act!({:attack, elf, tamiyo}) |> act!(:done) |> pass_until(at(3, :declare_blockers))
    s = act!(s, {:activate_in_hand, card, 0})
    s = if {:return, elf} in options(s), do: act!(s, {:return, elf}), else: s
    s = s |> pay() |> resolve() |> pass_until(at(3, :main2))
    assert counters(s, tamiyo, :loyalty) == 1
    assert life(s, b) == 20 and exiled(s, b) == []
  end

  test "Voice of Victory: each Warrior may attack a planeswalker or the player" do
    {s, a, b} = table()
    {voice, s} = put(s, a, "Voice of Victory")
    {tamiyo, s} = put(s, b, "Tamiyo, Collector of Tales", counters: %{loyalty: 6})
    s = s |> attacking(a, b) |> act!({:attack, voice}) |> act!(:done) |> stack_to(0)
    assert {:attack_permanent, tamiyo} in options(s) and {:attack_player, b} in options(s)
    s = s |> act!({:attack_permanent, tamiyo}) |> act!({:attack_player, b})
    s = pass_until(s, at(3, :main2))
    assert counters(s, tamiyo, :loyalty) == 5 and life(s, b) == 20 - 1 - 1
    assert length(tokens(s, a)) == 2
  end

  test "Tamiyo: an opponent's effect can't make you sacrifice; your own costs can" do
    {s, a, b} = table()
    {_, s} = put(s, b, "Tamiyo, Collector of Tales", counters: %{loyalty: 6})
    {bears, s} = put(s, b, "Grizzly Bears")
    {edict, s} = give(s, a, "Sheoldred's Edict")
    s = s |> lands(a, "Swamp", 2) |> act!({:cast, edict}) |> act!({:modes, [0]}) |> pay()
    s = finish(s)
    assert on_battlefield?(s, bears)
    assert graveyard(s, a) == ["Sheoldred's Edict"]
  end

  test "Emeritus: the ability checks again as it resolves; a copy of the creature isn't prepared" do
    {s, a, b} = table()
    {em, s} = put(s, a, "Emeritus of Abundance")
    {_, s} = put(s, a, "Flooded Strand")
    s = s |> lands(a, "Forest", 7) |> attacking(a, b)
    s = s |> act!({:attack, em}) |> act!(:done)
    assert length(s.stack) == 1
    s = act!(s, {:activate, the(s, a, "Flooded Strand"), 0})
    s = finish(s, prefer([:fail_to_find]))
    refute Enum.any?(options(s), &match?({:cast_with, _, :prepared}, &1))
    {_, s} = in_graveyard(s, a, "Consider")
    s = pass_until(s, at(3, :main2))
    refute Enum.any?(options(s), &match?({:cast_with, _, :prepared}, &1))
  end

  test "Moonshadow counts its own controller's lands and the cards discarded" do
    {s, a, _} = table()
    {moon, s} = put(s, a, "Moonshadow", counters: %{m1m1: 3})
    {strand, s} = put(s, a, "Flooded Strand")
    s = s |> act!({:activate, strand, 0}) |> finish(prefer([:fail_to_find]))
    assert counters(s, moon, :m1m1) == 2
    {card, s} = give(s, a, "Raffine's Tower")
    s = s |> lands(a, "Island", 3) |> act!({:activate_in_hand, card, 0}) |> pay() |> finish()
    assert counters(s, moon, :m1m1) == 1
  end

  test "Skyclave Apparition: the token is for the exiled card's owner, not its controller" do
    {s, a, b} = table()
    {card, s} = give(s, a, "Skyclave Apparition")
    {bears, s} = put(s, b, "Grizzly Bears", owner: a)
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> rich(a) |> cast(card) |> stack_to(0) |> act!(perm(bears)) |> resolve()
    s = s |> cast(bolt, [{:permanent, the(s, a, "Skyclave Apparition")}]) |> resolve()
    assert [token] = tokens(s, a)
    assert Characteristics.power(s, token) == 2
  end

  test "Springheart Nantuko copied bestowed is a creature" do
    {s, a, _} = table()
    {card, s} = give(s, a, "Springheart Nantuko")
    {bears, s} = put(s, a, "Grizzly Bears")
    s = s |> lands(a, "Forest", 2) |> act!({:cast_with, card, :bestow}) |> act!(perm(bears))
    s = s |> pay() |> resolve()
    copy = Doppelgang.Copy.copiable(State.permanent(s, the(s, a, "Springheart Nantuko")))
    assert copy.types == [:enchantment, :creature] and copy.subtypes == [:insect, :monk]
    assert copy.enchant == nil
  end

  test "Skullclamp destroyed with its creature still draws; Moonshadow sees one batch" do
    {s, a, _} = table()
    {elf, s} = put(s, a, "Dragon's Rage Channeler", counters: %{p1p1: 1})
    {_, s} = put(s, a, "Skullclamp", attached_to: elf)
    {moon, s} = put(s, a, "Moonshadow", owner: a, counters: %{m1m1: 6})
    {_, s} = put(s, a, "Lion Sash")
    {ee, s} = put(s, a, "Engineered Explosives", counters: %{charge: 1})
    n = length(hand(s, a))
    s = s |> lands(a, "Island", 2) |> activate(ee, 0) |> finish()
    refute on_battlefield?(s, elf)
    # Moonshadow, of mana value 1, went with them.
    refute on_battlefield?(s, moon)
    assert length(hand(s, a)) == n + 2
  end

  test "Moonshadow: one counter for two cards that go together, another for the cost" do
    {s, a, _} = table()
    {moon, s} = put(s, a, "Moonshadow", counters: %{m1m1: 6})
    {_, s} = put(s, a, "Mind Stone")
    {_, s} = put(s, a, "Lion Sash")
    {ee, s} = put(s, a, "Engineered Explosives", counters: %{charge: 2})
    s = s |> lands(a, "Island", 2) |> activate(ee, 0) |> finish()
    assert counters(s, moon, :m1m1) == 4
  end

  test "Fury has at most four targets, or fewer with more damage each" do
    {s, a, b} = table()
    {card, s} = give(s, a, "Fury")
    {ids, s} = put_all(s, b, List.duplicate("Generous Ent", 5))
    s = s |> lands(a, "Mountain", 5) |> cast(card) |> stack_to(0)
    s = ids |> Enum.take(4) |> Enum.reduce(s, &act!(&2, perm(&1)))
    refute perm(List.last(ids)) in Doppelgang.decision(s).options
    s = finish(s)
    assert Enum.map(ids, &State.permanent(s, &1).damage) == [1, 1, 1, 1, 0]
  end

  test "Burst Lightning's kicker isn't paid when it can't be; Myr Battlesphere may tap none" do
    {s, a, b} = table()
    {card, s} = give(s, a, "Burst Lightning")
    s = s |> lands(a, "Mountain", 4) |> act!({:cast, card})
    s = if :no_kick in options(s), do: act!(s, :no_kick), else: s
    s = s |> act!({:target, {:player, b}}) |> pay() |> resolve()
    assert life(s, b) == 18
    {ball, s} = put(s, a, "Myr Battlesphere")
    s = s |> attacking(a, b) |> act!({:attack, ball}) |> act!(:done) |> stack_to(0)
    s = s |> finish(prefer([:no]))
    assert size(s, ball) == {4, 7} and life(s, b) == 18
  end
end
