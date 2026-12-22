defmodule Doppelgang.VintageAuditR6WhiteBlueTest do
  # White and blue cards of the Vintage Cube, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp library(s, p), do: State.player(s, p).library

  defp until(s, step), do: pass_until(s, &(&1.step == step and &1.turn == s.turn))

  # Passes until both have done nothing with an empty stack, stopping at any choice.
  defp stack_to(s, n) do
    if s.pending != nil or length(s.stack) <= n, do: s, else: s |> act!(:pass) |> stack_to(n)
  end

  # The permanent of that name `p` controls (a card's id changes as it changes zones).
  defp the(s, p, name), do: hd(mine(s, p, name)).id

  # The triggered abilities in the order offered first.
  defp ordered(s) do
    if s.pending != nil and decision(s).kind == :order_triggers,
      do: s |> act!(hd(options(s))) |> ordered(),
      else: s
  end

  describe "Thraben Inspector, Cathar Commando" do
    test "investigates; the Clue is sacrificed for {2} without tapping" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Thraben Inspector")
      s = s |> rich(a) |> cast(card) |> finish()
      [clue] = tokens(s, a)
      assert Characteristics.types(s, clue) |> Enum.to_list() == [:artifact]
      n = length(hand(s, a))
      s = s |> activate(clue.id, 0) |> finish()
      assert length(hand(s, a)) == n + 1
      assert tokens(s, a) == []
    end

    test "Commando is sacrificed as a cost, for an artifact or enchantment only" do
      {s, a, b} = table()
      {commando, s} = put(s, a, "Cathar Commando", summoning_sick: true)
      {bears, s} = put(s, b, "Grizzly Bears")
      {stone, s} = put(s, b, "Mind Stone")
      s = s |> rich(a) |> act!({:activate, commando, 0})
      refute {:permanent, bears} in targets(s)
      s = s |> act!(perm(stone)) |> pay()
      refute on_battlefield?(s, commando)
      s = resolve(s)
      refute on_battlefield?(s, stone)
    end
  end

  describe "Jacked Rabbit" do
    test "enters with X counters, draws only if X is 5 or more, and makes Rabbits for its power" do
      for {x, drawn} <- [{4, 0}, {5, 1}] do
        {s, a, _} = table()
        {card, s} = give(s, a, "Jacked Rabbit")
        n = length(hand(s, a)) - 1
        s = s |> rich(a) |> act!({:cast, card}) |> act!({:x, x}) |> pay()
        s = stack_to(s, 0) |> finish()
        [rabbit] = mine(s, a, "Jacked Rabbit")
        assert size(s, rabbit.id) == {1 + x, 2 + x}
        assert length(hand(s, a)) == n + drawn
      end
    end

    test "its attack counts its power as the ability resolves" do
      {s, a, _} = table()
      {rabbit, s} = put(s, a, "Jacked Rabbit", counters: %{p1p1: 2})
      s = s |> to_attacks() |> act!({:attack, rabbit}) |> act!(:done) |> resolve()
      assert length(tokens(s, a)) == 3
      assert Enum.all?(tokens(s, a), &(size(s, &1.id) == {1, 1} and not &1.tapped))
    end
  end

  describe "Lion Sash" do
    test "a counter only for a permanent card, from any graveyard" do
      {s, a, b} = table()
      {sash, s} = put(s, a, "Lion Sash")
      {land, s} = in_graveyard(s, b, "Plains")
      {bolt, s} = in_graveyard(s, a, "Lightning Bolt")
      s = s |> lands(a, "Plains", 4) |> activate(sash, 0, [{:target, {:card, land}}]) |> resolve()
      assert counters(s, sash, :p1p1) == 1
      s = s |> activate(sash, 0, [{:target, {:card, bolt}}]) |> resolve()
      assert counters(s, sash, :p1p1) == 1
      assert exiled(s, b) == ["Plains"] and exiled(s, a) == ["Lightning Bolt"]
      assert size(s, sash) == {2, 2}
    end

    test "attached it isn't a creature and gives a bonus for each counter; it can be unattached" do
      {s, a, b} = table()
      {sash, s} = put(s, a, "Lion Sash", counters: %{p1p1: 2}, summoning_sick: true)
      {bears, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Plains", 4) |> act!({:activate, sash, 1})
      assert targets(s) == [{:permanent, bears}]
      refute {:permanent, theirs} in targets(s)
      s = s |> act!(perm(bears)) |> pay() |> resolve()
      assert size(s, bears) == {4, 4}
      assert Enum.to_list(Characteristics.types(s, State.permanent(s, sash))) == [:artifact]
      refute :cat in Characteristics.subtypes(s, State.permanent(s, sash))
      s = s |> activate(sash, 2) |> resolve()
      assert size(s, bears) == {2, 2}
      assert size(s, sash) == {3, 3}
      refute {:activate, sash, 2} in options(s)
    end
  end

  test "Luminarch Aspirant: a counter at your combat, itself a legal target, not the opponent's turn" do
    {s, a, b} = start()
    {asp, s} = put(s, a, "Luminarch Aspirant")
    {theirs, s} = put(s, b, "Grizzly Bears")
    s = pass_until(s, &(&1.pending != nil and &1.step == :beginning_of_combat))
    assert targets(s) == [{:permanent, asp}]
    refute {:permanent, theirs} in targets(s)
    s = s |> act!(perm(asp)) |> resolve()
    assert size(s, asp) == {2, 2}
    s = pass_until(s, at(2, :main2))
    assert size(s, asp) == {2, 2}
  end

  describe "Voice of Victory" do
    test "opponents can't cast in your turn, and can in theirs" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Voice of Victory")
      {bolt, s} = give(s, b, "Lightning Bolt")
      {mine, s} = give(s, a, "Lightning Bolt")
      s = s |> lands(b, "Mountain", 1) |> lands(a, "Mountain", 1)
      assert {:cast, mine} in options(s)
      s = act!(s, :pass)
      refute {:cast, bolt} in options(s)
      s = pass_until(s, at(2, :main1))
      assert {:cast, bolt} in options(s)
    end

    test "two tapped and attacking Warriors, sacrificed at the next end step" do
      {s, a, b} = table()
      {voice, s} = put(s, a, "Voice of Victory")
      s = s |> to_attacks() |> act!({:attack, voice}) |> act!(:done) |> resolve()
      warriors = tokens(s, a)
      assert length(warriors) == 2 and Enum.all?(warriors, & &1.tapped)
      s = s |> act!(:pass) |> act!(:pass)
      s = if s.pending, do: act!(s, :done), else: s
      s = finish_combat(s)
      assert life(s, b) == 20 - 1 - 2
      s = pass_until(s, at(4, :upkeep))
      assert tokens(s, a) == []
      assert on_battlefield?(s, voice)
    end
  end

  describe "Flickerwisp" do
    test "another permanent, a land too, returns under its owner's control at the next end step" do
      {s, a, b} = table()
      {wisp, s} = give(s, a, "Flickerwisp")
      {stolen, s} = put(s, a, "Grizzly Bears", owner: b, counters: %{p1p1: 1})
      s = s |> rich(a) |> cast(wisp) |> stack_to(0)
      refute {:permanent, the(s, a, "Flickerwisp")} in targets(s)
      assert {:permanent, hd(mine(s, a, "Island")).id} in targets(s)
      s = s |> act!(perm(stolen)) |> resolve()
      refute on_battlefield?(s, stolen)
      s = s |> until(:end) |> resolve()
      assert [bears] = mine(s, b, "Grizzly Bears")
      assert bears.counters == %{}
    end

    test "a token doesn't return" do
      {s, a, b} = table()
      {wisp, s} = give(s, a, "Flickerwisp")
      {bears, s} = put(s, b, "Grizzly Bears", token: true)
      s = s |> rich(a) |> cast(wisp) |> stack_to(0) |> act!(perm(bears)) |> resolve()
      s = s |> until(:end) |> resolve()
      assert mine(s, b, "Grizzly Bears") == []
      assert exiled(s, b) == []
    end
  end

  describe "Skyclave Apparition" do
    setup do
      {s, a, b} = table()
      {apparition, s} = give(s, a, "Skyclave Apparition")
      {bears, s} = put(s, b, "Grizzly Bears")
      {titan, s} = put(s, b, "Myr Battlesphere")
      {token, s} = put(s, b, "Grizzly Bears", token: true)
      {mine, s} = put(s, a, "Grizzly Bears")
      {island, s} = put(s, b, "Island")
      {bolt, s} = give(s, a, "Lightning Bolt")
      {bolt2, s} = give(s, a, "Lightning Bolt")
      s = s |> rich(a) |> cast(apparition) |> stack_to(0)

      %{s: s, a: a, b: b, apparition: apparition, bears: bears, bolts: {bolt, bolt2}}
      |> Map.put(:illegal, [titan, token, mine, island])
    end

    test "its targets, and the token its leaving gives the card's owner", c do
      for id <- c.illegal, do: refute({:permanent, id} in targets(c.s))
      assert :no_target in options(c.s)
      s = c.s |> act!(perm(c.bears)) |> resolve()
      assert exiled(s, c.b) == ["Grizzly Bears"]

      s =
        s
        |> cast(elem(c.bolts, 0), [{:permanent, the(s, c.a, "Skyclave Apparition")}])
        |> resolve()

      assert [illusion] = tokens(s, c.b) -- mine(s, c.b, "Grizzly Bears")
      assert size(s, illusion.id) == {2, 2}
      assert Characteristics.colours(s, illusion) |> Enum.to_list() == [:U]
      assert exiled(s, c.b) == ["Grizzly Bears"]
    end

    test "gone before its ability resolves: the exile happens, no token", c do
      s = act!(c.s, perm(c.bears))
      s = cast(s, elem(c.bolts, 0), [{:permanent, the(s, c.a, "Skyclave Apparition")}])
      s = resolve(s)
      assert mine(s, c.a, "Skyclave Apparition") == []
      assert exiled(s, c.b) == ["Grizzly Bears"]
      assert tokens(s, c.b) -- mine(s, c.b, "Grizzly Bears") == []
    end

    test "no target: no token when it leaves", c do
      s = c.s |> act!(:no_target) |> resolve()

      s =
        s
        |> cast(elem(c.bolts, 0), [{:permanent, the(s, c.a, "Skyclave Apparition")}])
        |> resolve()

      assert tokens(s, c.b) -- mine(s, c.b, "Grizzly Bears") == []
    end
  end

  describe "Solitude" do
    test "evoked for another white card, exiles, its controller gains the power, then it's sacrificed" do
      {s, a, b} = table()
      {solitude, s} = give(s, a, "Solitude")
      {white, s} = give(s, a, "Mana Tithe")
      {blue, s} = give(s, a, "Consider")
      {bears, s} = put(s, b, "Grizzly Bears", counters: %{p1p1: 1})
      s = act!(s, {:cast_with, solitude, :evoke})
      refute {:exile, blue} in options(s)
      refute {:exile, solitude} in options(s)
      s = if s.pending, do: act!(s, {:exile, white}), else: s
      assert "Mana Tithe" in exiled(s, a)
      s = s |> stack_to(0) |> ordered() |> act!(perm(bears)) |> finish()
      assert exiled(s, b) == ["Grizzly Bears"]
      assert life(s, b) == 23
      assert "Solitude" in graveyard(s, a)
    end

    test "can't be evoked with itself as the only white card" do
      {s, a, _} = table()
      s = State.update_player(s, a, &%{&1 | hand: []})
      {solitude, s} = give(s, a, "Solitude")
      refute {:cast_with, solitude, :evoke} in options(s)
    end
  end

  describe "Eagles of the North" do
    test "creatures you control as it resolves, themselves too" do
      {s, a, b} = table()
      {eagles, s} = give(s, a, "Eagles of the North")
      {bears, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Grizzly Bears")
      s = s |> rich(a) |> cast(eagles) |> finish()
      eagles = the(s, a, "Eagles of the North")
      assert size(s, eagles) == {4, 3} and has?(s, eagles, :first_strike)
      assert size(s, bears) == {3, 2} and has?(s, bears, :first_strike)
      assert size(s, theirs) == {2, 2}
      s = pass_until(s, at(2, :upkeep))
      assert size(s, bears) == {2, 2} and not has?(s, bears, :first_strike)
    end

    test "Plainscycling finds any Plains, a dual land too" do
      {s, a, _} = table()
      {eagles, s} = give(s, a, "Eagles of the North")
      {tundra, s} = on_top(s, a, "Tundra")
      {island, s} = on_top(s, a, "Island")
      s = s |> lands(a, "Plains", 1) |> act!({:activate_in_hand, eagles, 0}) |> pay()
      assert "Eagles of the North" in graveyard(s, a)
      s = resolve(s)
      refute {:search, island} in options(s)
      s = act!(s, {:search, tundra})
      assert "Tundra" in hand(s, a)
    end
  end

  describe "Overlord of the Mistmoors" do
    test "impending: four time counters, no creature until the last is gone, one off each of your end steps" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Overlord of the Mistmoors")
      s = s |> lands(a, "Plains", 4) |> cast_with(card, :impending) |> finish()
      card = the(s, a, "Overlord of the Mistmoors")
      assert counters(s, card, :time) == 4
      assert Enum.to_list(Characteristics.types(s, State.permanent(s, card))) == [:enchantment]
      assert [t, _] = tokens(s, a)
      assert size(s, t.id) == {2, 1} and has?(s, t.id, :flying)
      s = pass_until(s, at(2, :upkeep))
      assert counters(s, card, :time) == 3
      s = pass_until(s, at(3, :upkeep))
      assert counters(s, card, :time) == 3
      s = pass_until(s, at(8, :upkeep))
      assert size(s, card) == {6, 6}
      s = pass_until(s, &(&1.turn == 9 and &1.step == :declare_attackers))
      s = s |> act!({:attack, card}) |> act!(:done) |> resolve()
      assert length(tokens(s, a)) == 4
    end

    test "impending it's no Avatar Horror; a copy of it is, with no time counters" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Overlord of the Mistmoors")
      s = s |> lands(a, "Plains", 4) |> cast_with(card, :impending) |> finish()
      overlord = State.permanent(s, the(s, a, "Overlord of the Mistmoors"))
      assert Characteristics.subtypes(s, overlord) == []
      copy = Doppelgang.Copy.copiable(overlord)
      assert copy.types == [:enchantment, :creature] and copy.subtypes == [:avatar, :horror]
      refute copy.impended
    end

    test "cast for its mana cost it's a creature with no counters" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Overlord of the Mistmoors")
      s = s |> lands(a, "Plains", 7) |> cast(card) |> finish()
      card = the(s, a, "Overlord of the Mistmoors")
      assert size(s, card) == {6, 6} and counters(s, card, :time) == 0
      assert length(tokens(s, a)) == 2
    end
  end

  describe "tutors to the top" do
    test "Enlightened, Mystical and Vampiric Tutor" do
      for {tutor, legal, illegal, lost} <- [
            {"Enlightened Tutor", ["Mind Stone", "Goblin Bombardment"], ["Consider"], 0},
            {"Mystical Tutor", ["Consider", "Preordain"], ["Mind Stone"], 0},
            {"Vampiric Tutor", ["Consider", "Mind Stone", "Island"], [], 2}
          ] do
        {s, a, _} = table()
        {card, s} = give(s, a, tutor)
        {yes, s} = Enum.map_reduce(legal, s, &on_top(&2, a, &1))
        {no, s} = Enum.map_reduce(illegal, s, &on_top(&2, a, &1))
        s = s |> rich(a) |> cast(card) |> resolve()
        for id <- yes, do: assert({:search, id} in options(s))
        for id <- no, do: refute({:search, id} in options(s))
        s = s |> act!({:search, hd(yes)}) |> finish()
        assert hd(library(s, a)).card.name == hd(legal)
        assert life(s, a) == 20 - lost
      end
    end
  end

  describe "countering unless they pay" do
    test "Mana Tithe, Mana Leak, Miscalculation: paid, or declined" do
      for {name, n} <- [{"Mana Tithe", 1}, {"Mana Leak", 3}, {"Miscalculation", 2}] do
        for pay? <- [true, false] do
          {s, a, b} = table()
          {bears, s} = give(s, a, "Grizzly Bears")
          {counter, s} = give(s, b, name)
          s = s |> rich(b) |> lands(a, "Forest", 2 + n) |> cast(bears) |> act!(:pass)
          s = cast(s, counter, [{:spell, hd(s.stack).id}]) |> act!(:pass)
          s = act!(s, :pass)
          assert s.pending
          assert decision(s).player == a
          s = if pay?, do: pay_mana(s), else: act!(s, :decline)
          s = finish(s)
          assert mine(s, a, "Grizzly Bears") != [] == pay?
        end
      end
    end

    defp pay_mana(s) do
      if s.pending do
        option =
          Enum.find(options(s), &match?({:pay, _}, &1)) ||
            Enum.find(options(s), &match?({:activate, _, _}, &1))

        s |> act!(option) |> pay_mana()
      else
        s
      end
    end

    test "Counterspell counters any spell" do
      {s, a, b} = table()
      {bears, s} = give(s, a, "Grizzly Bears")
      {counter, s} = give(s, b, "Counterspell")
      s = s |> lands(b, "Island", 2) |> lands(a, "Forest", 2) |> cast(bears) |> act!(:pass)
      s = s |> cast(counter, [{:spell, hd(s.stack).id}]) |> finish()
      assert graveyard(s, a) == ["Grizzly Bears"]
    end

    test "Lose Focus replicated twice: two copies that may take new targets, and it can be cast with none" do
      {s, a, b} = table()
      {bears, s} = give(s, a, "Grizzly Bears")
      {card, s} = give(s, b, "Lose Focus")
      s = s |> lands(b, "Island", 4) |> lands(a, "Forest", 6) |> cast(bears) |> act!(:pass)
      bear_spell = hd(s.stack).id
      s = act!(s, {:cast, card})
      s = Enum.reduce(1..5, s, fn _, s -> replicate_step(s, bear_spell) end)
      assert length(s.stack) == 3
      s = finish(s, fn d -> if :decline in d.options, do: :decline, else: hd(d.options) end)
      assert graveyard(s, a) == ["Grizzly Bears"]
      assert graveyard(s, b) == ["Lose Focus"]
    end

    defp replicate_step(s, spell) do
      case s.pending && decision(s) do
        nil -> s
        %{kind: :target} -> act!(s, {:target, {:spell, spell}})
        %{kind: :pay} -> pay(s)
        %{kind: kind} when kind in [:priority] -> s
        %{options: options} -> act!(s, Enum.find(options, hd(options), &(&1 == {:replicate, 2})))
      end
    end

    test "Miscalculation cycles" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Miscalculation")
      n = length(hand(s, a))
      s = s |> lands(a, "Island", 2) |> act!({:activate_in_hand, card, 0}) |> pay() |> resolve()
      assert length(hand(s, a)) == n
      assert graveyard(s, a) == ["Miscalculation"]
    end
  end

  test "Abandoned Air Temple: tapped without a basic land; counters on each creature of yours" do
    {s, a, b} = table()
    {temple, s} = give(s, a, "Abandoned Air Temple")
    s = act!(s, {:play_land, temple})
    assert hd(mine(s, a, "Abandoned Air Temple")).tapped

    {s, a, b} = {elem(table(), 0), a, b}
    {temple, s} = give(s, a, "Abandoned Air Temple")
    {mine, s} = put(s, a, "Grizzly Bears")
    {theirs, s} = put(s, b, "Grizzly Bears")
    s = s |> lands(a, "Plains", 4) |> act!({:play_land, temple})
    temple = the(s, a, "Abandoned Air Temple")
    refute State.permanent(s, temple).tapped
    s = s |> activate(temple, 1) |> resolve()
    assert size(s, mine) == {3, 3} and size(s, theirs) == {2, 2}
    # A nonbasic land with a basic land type isn't basic.
    {s, a, _} = table()
    {temple, s} = give(s, a, "Abandoned Air Temple")
    s = s |> lands(a, "Tundra", 1) |> act!({:play_land, temple})
    assert hd(mine(s, a, "Abandoned Air Temple")).tapped
  end

  test "Witch Enchanter destroys only an opponent's; its back is a land, tapped or for 3 life" do
    {s, a, b} = table()
    {card, s} = give(s, a, "Witch Enchanter")
    {mine, s} = put(s, a, "Mind Stone")
    {theirs, s} = put(s, b, "Mind Stone")
    base = rich(s, a)
    s = base |> cast(card) |> stack_to(0)
    assert targets(s) == [{:permanent, theirs}]
    s = finish(s)
    refute on_battlefield?(s, theirs)
    assert on_battlefield?(s, mine)

    for {answer, tapped, lost} <- [{{:pay_life, 3}, false, 3}, {:decline, true, 0}] do
      s = base |> act!({:play_land_back, card}) |> act!(answer)
      [land] = mine(s, a, "Witch-Blessed Meadow")
      assert land.tapped == tapped and life(s, a) == 20 - lost
      assert Enum.to_list(Characteristics.types(s, land)) == [:land]
      refute {:play_land, hd(State.hand(s, a)).id} in options(s)
    end
  end

  test "Faerie Mastermind: the opponent's second card in a turn, once, even entering between" do
    {s, a, b} = table()
    {fae, s} = put(s, a, "Faerie Mastermind")
    {whisper, s} = give(s, b, "Night's Whisper")
    s = s |> lands(b, "Swamp", 2) |> rich(a) |> pass_until(at(2, :main1))
    {n, m} = {length(hand(s, a)), length(hand(s, b))}
    # They drew for the turn: the first of the two cards is their second.
    s = s |> cast(whisper) |> finish()
    assert length(hand(s, a)) == n + 1
    assert length(hand(s, b)) == m + 1
    # Each player draws: their fourth card, no more triggers.
    s = s |> act!(:pass) |> activate(fae, 0) |> finish()
    assert length(hand(s, a)) == n + 2
    assert length(hand(s, b)) == m + 2
  end

  describe "Malcolm, Alluring Scoundrel" do
    defp malcolm(counters, card) do
      {s, a, b} = table()
      {malcolm, s} = put(s, a, "Malcolm, Alluring Scoundrel", counters: %{chorus: counters})
      s = State.update_player(s, a, &%{&1 | hand: []})
      s = s |> to_attacks()
      s = State.update_player(s, a, &%{&1 | hand: []})
      {id, s} = give(s, a, card)
      s = s |> act!({:attack, malcolm}) |> act!(:done)
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind not in [:block]))
      {s, a, b, malcolm, id}
    end

    test "at four counters the discarded card may be cast free, a sorcery too" do
      {s, a, b, malcolm, id} = malcolm(3, "Chain Lightning")
      s = act!(s, {:discard, id})
      assert counters(s, malcolm, :chorus) == 4
      assert :yes in options(s) and :no in options(s)
      s = act!(s, :yes)
      s = s |> act!({:target, {:player, b}}) |> finish(&List.last(&1.options))
      assert life(s, b) == 20 - 2 - 3
      assert graveyard(s, a) == ["Chain Lightning"]
    end

    test "at three it's only discarded" do
      {s, a, _, malcolm, id} = malcolm(2, "Lightning Bolt")
      s = s |> act!({:discard, id})
      assert counters(s, malcolm, :chorus) == 3
      assert s.pending == nil
      assert graveyard(s, a) == ["Lightning Bolt"]
    end

    test "a land can't be cast" do
      {s, a, _, _, id} = malcolm(3, "Island")
      s = act!(s, {:discard, id})
      s = if s.pending, do: act!(s, :yes), else: s
      s = finish(s)
      assert graveyard(s, a) == ["Island"]
    end

    test "gone, with four counters on it when it was last there, the card may still be cast" do
      {s, a, b} = table()
      {malcolm, s} = put(s, a, "Malcolm, Alluring Scoundrel", counters: %{chorus: 4})
      s = s |> lands(b, "Mountain", 1) |> to_attacks()
      {bolt, s} = give(s, b, "Lightning Bolt")
      s = State.update_player(s, a, &%{&1 | hand: []})
      {id, s} = give(s, a, "Chain Lightning")
      s = s |> act!({:attack, malcolm}) |> act!(:done)
      s = pass_until(s, &(&1.stack != []))
      s = if decision(s).player == a, do: act!(s, :pass), else: s
      s = s |> cast(bolt, [{:permanent, malcolm}])
      s = pass_until(s, &(&1.pending != nil)) |> act!({:discard, id})
      assert s.pending && :yes in options(s)
    end
  end

  describe "Brazen Borrower" do
    test "Petty Theft returns their nonland permanent, then the Borrower is cast from exile" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Brazen Borrower")
      {mine, s} = put(s, a, "Mind Stone")
      {land, s} = put(s, b, "Island")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Island", 5) |> act!({:cast_with, card, :adventure})
      refute {:permanent, mine} in targets(s) or {:permanent, land} in targets(s)
      s = s |> act!(perm(bears)) |> pay() |> resolve()
      assert "Grizzly Bears" in hand(s, b)
      assert exiled(s, a) == ["Brazen Borrower"]
      s = s |> cast_with(hd(State.player(s, a).exile).id, :on_adventure) |> resolve()
      assert [_] = mine(s, a, "Brazen Borrower")
    end

    test "blocks only fliers" do
      {s, a, b} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {strix, s} = put(s, a, "Baleful Strix")
      {borrower, s} = put(s, b, "Brazen Borrower")
      s = s |> to_attacks() |> attack([bears, strix])
      assert {:block, borrower, strix} in options(s)
      refute {:block, borrower, bears} in options(s)
    end
  end

  describe "Tishana's Tidebinder" do
    test "counters an ability; its artifact has none for as long as Tidebinder stays" do
      {s, a, b} = table()
      {clamp, s} = put(s, a, "Skullclamp")
      {bears, s} = put(s, a, "Grizzly Bears")
      {card, s} = give(s, b, "Tishana's Tidebinder")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> rich(a) |> rich(b) |> activate(clamp, 0, [perm(bears)]) |> act!(:pass)
      s = s |> cast(card) |> act!(:pass) |> act!(:pass)
      assert decision(s).kind == :target
      [t] = for({:target, _} = t <- options(s), do: t)
      s = s |> act!(t) |> resolve()
      assert State.permanent(s, clamp).attached_to == nil
      refute {:activate, clamp, 0} in options(s)
      refute {:activate, clamp, 0} in options(s)
      s = s |> cast(bolt, [{:permanent, the(s, b, "Tishana's Tidebinder")}]) |> resolve()
      assert {:activate, clamp, 0} in options(s)
    end

    test "a land's ability is countered and nothing more; with nothing to counter it just enters" do
      {s, a, b} = table()
      {strand, s} = put(s, a, "Horizon Canopy")
      {card, s} = give(s, b, "Tishana's Tidebinder")
      n = length(hand(s, a))
      s = s |> rich(a) |> rich(b) |> activate(strand, 2) |> act!(:pass)
      s = s |> cast(card) |> act!(:pass) |> act!(:pass)
      s = s |> finish(&hd(&1.options))
      assert length(hand(s, a)) == n
      assert [_] = mine(s, b, "Tishana's Tidebinder")
    end

    test "gone before it resolves: countered, but the source keeps its abilities" do
      {s, a, b} = table()
      {clamp, s} = put(s, a, "Skullclamp")
      {bears, s} = put(s, a, "Grizzly Bears")
      {card, s} = give(s, b, "Tishana's Tidebinder")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> rich(a) |> rich(b) |> activate(clamp, 0, [perm(bears)]) |> act!(:pass)
      s = s |> cast(card) |> act!(:pass) |> act!(:pass)
      [t] = for({:target, _} = t <- options(s), do: t)
      s = act!(s, t)
      s = if decision(s).player == b, do: act!(s, :pass), else: s
      s = s |> cast(bolt, [{:permanent, the(s, b, "Tishana's Tidebinder")}]) |> resolve()
      assert State.permanent(s, clamp).attached_to == nil
      assert {:activate, clamp, 0} in options(s)
    end
  end

  describe "Subtlety" do
    test "a creature spell's owner chooses the top or bottom; it isn't countered" do
      for {place, at} <- [{:top, 0}, {:bottom, -1}] do
        {s, a, b} = table()
        {bears, s} = give(s, a, "Grizzly Bears")
        {card, s} = give(s, b, "Subtlety")
        {blue, s} = give(s, b, "Consider")
        s = s |> lands(a, "Forest", 2) |> cast(bears) |> act!(:pass)
        s = act!(s, {:cast_with, card, :evoke})
        s = if {:exile, blue} in options(s), do: act!(s, {:exile, blue}), else: s
        s = s |> stack_to(1) |> ordered()
        s = s |> act!(hd(for({:target, _} = t <- options(s), do: t)))
        s = pass_until(s, &(&1.pending != nil))
        assert decision(s).player == a
        s = act!(s, place)
        assert Enum.at(library(s, a), at).card.name == "Grizzly Bears"
        assert finish(s) |> graveyard(b) == ["Subtlety"]
      end
    end

    test "an instant isn't a legal target, nor is a creature on the battlefield" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Grizzly Bears")
      {bolt, s} = give(s, a, "Lightning Bolt")
      {card, s} = give(s, b, "Subtlety")
      s = s |> lands(a, "Mountain", 1) |> rich(b) |> cast(bolt, [{:player, b}]) |> act!(:pass)
      s = s |> cast(card) |> act!(:pass) |> act!(:pass)
      if s.pending, do: assert(targets(s) == [])
    end
  end

  test "Consider and Preordain look, then draw" do
    {s, a, _} = table()
    {card, s} = give(s, a, "Consider")
    {_, s} = on_top(s, a, "Island")
    {_, s} = on_top(s, a, "Swamp")
    s = s |> lands(a, "Island", 2) |> cast(card) |> resolve()
    s = act!(s, Enum.find(options(s), &(&1 not in [:pass, :no]))) |> finish()
    assert "Island" in hand(s, a) or "Swamp" in hand(s, a)
    assert length(graveyard(s, a)) in [1, 2]
    {card, s} = give(s, a, "Preordain")
    n = length(library(s, a))
    s = s |> cast(card) |> finish()
    assert length(library(s, a)) == n - 1
  end

  describe "Paradoxical Outcome" do
    test "any number of yours, a card only for those returned to your hand" do
      {s, a, b} = table()
      {stone, s} = put(s, a, "Mind Stone")
      {stolen, s} = put(s, a, "Skullclamp", owner: b)
      {theirs, s} = put(s, b, "Mind Stone")
      {token, s} = put(s, a, "Grizzly Bears", token: true)
      {card, s} = give(s, a, "Paradoxical Outcome")
      s = s |> lands(a, "Island", 4) |> act!({:cast, card})
      ids = for {:permanent, id} <- targets(s), do: id
      assert Enum.sort(ids) == Enum.sort([stone, stolen])
      refute theirs in ids or token in ids
      s = s |> act!(perm(stone)) |> act!(perm(stolen))
      s = if :done in options(s), do: act!(s, :done), else: s
      n = length(hand(s, a))
      s = s |> pay() |> finish()
      # The stone and one card for it.
      assert length(hand(s, a)) == n + 2
      assert "Skullclamp" in hand(s, b)
    end
  end

  test "Tinker sacrifices an artifact as a cost, and finds only artifacts, or none" do
    {s, a, _} = table()
    {card, s} = give(s, a, "Tinker")
    s = lands(s, a, "Island", 3)
    refute {:cast, card} in options(s)
    {stone, s} = put(s, a, "Mind Stone")
    {sphere, s} = on_top(s, a, "Myr Battlesphere")
    {bears, s} = on_top(s, a, "Grizzly Bears")
    s = act!(s, {:cast, card})
    s = if {:sacrifice, stone} in options(s), do: act!(s, {:sacrifice, stone}), else: s
    s = pay(s)
    refute on_battlefield?(s, stone)
    s = resolve(s)
    refute {:search, bears} in options(s)
    assert :fail_to_find in options(s)
    s = s |> act!({:search, sphere}) |> finish()
    assert [_] = mine(s, a, "Myr Battlesphere")
    assert length(tokens(s, a)) == 4
  end

  test "Treasure Cruise delves for generic mana only" do
    {s, a, _} = table()
    {card, s} = give(s, a, "Treasure Cruise")
    s = Enum.reduce(1..9, s, fn _, s -> elem(in_graveyard(s, a, "Consider"), 1) end)
    refute {:cast, card} in options(s)
    s = s |> lands(a, "Island", 1)
    n = length(hand(s, a))
    s = s |> act!({:cast, card})
    s = delve(s) |> finish()
    assert length(hand(s, a)) == n - 1 + 3
    assert length(exiled(s, a)) == 7
  end

  defp delve(s) do
    case Enum.find(options(s), &(is_tuple(&1) and elem(&1, 0) in [:delve, :pay])) ||
           hd(options(s)) do
      _ when s.pending == nil -> s
      option -> if decision(s).kind == :pay, do: s |> act!(option) |> delve(), else: s
    end
  end

  describe "Cryogen Relic" do
    test "draws entering and leaving; the stun counter may have no target" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Cryogen Relic")
      {tapped, s} = put(s, b, "Grizzly Bears", tapped: true)
      {untapped, s} = put(s, b, "Llanowar Elves")
      n = length(hand(s, a)) - 1
      s = s |> lands(a, "Island", 4) |> cast(card) |> finish()
      assert length(hand(s, a)) == n + 1
      s = act!(s, {:activate, the(s, a, "Cryogen Relic"), 0})
      assert :no_target in options(s)
      refute {:permanent, untapped} in targets(s)
      s = s |> act!(perm(tapped)) |> pay() |> finish()
      assert length(hand(s, a)) == n + 2
      assert counters(s, tapped, :stun) == 1
      s = pass_until(s, at(2, :upkeep))
      assert State.permanent(s, tapped).tapped
      assert counters(s, tapped, :stun) == 0
    end
  end

  describe "Proft's Eidetic Memory" do
    test "draws; no hand limit; cards drawn this turn minus one, before it was there too" do
      {s, a, _} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {whisper, s} = give(s, a, "Night's Whisper")
      {card, s} = give(s, a, "Proft's Eidetic Memory")
      s = s |> rich(a) |> cast(whisper) |> finish() |> cast(card) |> finish()
      s = pass_until(s, &(&1.pending != nil))
      assert decision(s).kind == :target
      s = s |> act!(perm(bears)) |> resolve()
      assert counters(s, bears, :p1p1) == 2
      n = length(hand(s, a))
      assert n > 7
      s = pass_until(s, at(2, :upkeep))
      assert length(hand(s, a)) == n
    end

    test "with one card drawn it doesn't trigger" do
      {s, a, _} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, a, "Proft's Eidetic Memory")
      s = pass_until(s, at(3, :main2))
      assert counters(s, bears, :p1p1) == 0
    end
  end
end
