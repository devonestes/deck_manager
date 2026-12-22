defmodule Doppelgang.CardAuditS2RedTest do
  # Red creatures of On a Stick, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp no_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp attacking(s, a, b), do: s |> to_attacks() |> no_hand(a) |> no_hand(b)

  defp until_asked(s),
    do: if(s.pending || s.stack == [], do: s, else: s |> act!(:pass) |> until_asked())

  defp graveyards(s, p, names),
    do: Enum.reduce(names, s, &elem(in_graveyard(&2, p, &1), 1))

  @four ["Grizzly Bears", "Sol Ring", "Forest", "Lightning Bolt"]

  describe "Anje's Ravager" do
    test "must attack; discards all, draws three, then madness is asked" do
      {s, a, b} = table()
      {ravager, s} = put(s, a, "Anje's Ravager")
      s = s |> lands(a, "Swamp", 1) |> attacking(a, b)
      {_, s} = give(s, a, "Big Game Hunter")
      {_, s} = give(s, a, "Divination")
      # (Its first attack was on turn 1.)
      s = State.update_player(s, a, &%{&1 | graveyard: []})
      # Declared already: no way round it.
      assert options(s) == [:done] and decision(s).context.declared == [ravager]
      s = s |> act!(:done) |> act!(:pass) |> act!(:pass)
      assert length(hand(s, a)) == 3
      assert {exiled(s, a), graveyard(s, a)} == {["Big Game Hunter"], ["Divination"]}
      s = until_asked(s)

      cast =
        finish(s, fn d ->
          Enum.find(d.options, hd(d.options), &(&1 not in [:no, :decline, :pass]))
        end)

      assert [_] = mine(cast, a, "Big Game Hunter")
      no = s |> act!(List.last(options(s))) |> finish()
      assert Enum.sort(graveyard(no, a)) == ["Big Game Hunter", "Divination"]
    end

    test "cast for its madness cost off a discard on the opponent's turn" do
      {s, a, b} = table()
      s = s |> no_hand(a) |> lands(a, "Mountain", 2) |> lands(b, "Swamp", 3)
      s = pass_until(s, at(2, :main1)) |> no_hand(a) |> no_hand(b)
      {_, s} = give(s, a, "Anje's Ravager")
      {mind, s} = give(s, b, "Mind Rot")

      s =
        s
        |> act!({:cast, mind})
        |> then(
          &if &1.pending && decision(&1).kind == :target,
            do: act!(&1, {:target, {:player, a}}),
            else: &1
        )

      s = s |> pay() |> until_asked()

      s =
        finish(s, fn d ->
          Enum.find(d.options, hd(d.options), &(&1 not in [:no, :decline, :pass]))
        end)

      assert [_] = mine(s, a, "Anje's Ravager")
    end
  end

  describe "Combustible Gearhulk" do
    setup do
      {s, a, b} = table()
      {card, s} = give(s, a, "Combustible Gearhulk")
      s = State.update_player(s, a, &%{&1 | library: Enum.take(&1.library, 5)})

      s =
        Enum.reduce(
          ["Wren's Run Hydra", "Wurmcoil Engine", "Disruptive Stormbrood"],
          s,
          &elem(on_top(&2, a, &1), 1)
        )

      s = s |> lands(a, "Mountain", 6) |> no_hand(b) |> cast(card) |> until_asked()
      %{s: s, a: a, b: b}
    end

    test "the opponent chooses: three cards for you, or damage", c do
      s =
        if decision(c.s).kind == :target,
          do: c.s |> act!({:target, {:player, c.b}}) |> until_asked(),
          else: c.s

      assert %{kind: :may, player: p} = decision(s)
      assert p == c.b
      n = length(hand(s, c.a))
      yes = s |> act!(:yes) |> finish()
      assert length(hand(yes, c.a)) == n + 3 and life(yes, c.b) == 20
      no = s |> act!(:no) |> finish()
      assert length(hand(no, c.a)) == n and length(graveyard(no, c.a)) == 3
      # Hydra 1 (X is 0), Wurmcoil 6, Stormbrood 5.
      assert life(no, c.b) == 8
    end
  end

  describe "Fear of Burning Alive" do
    test "4 to the opponent, and with delirium 4 to a creature of theirs" do
      for {types, dies?} <- [{[], false}, {@four, true}] do
        {s, a, b} = table()
        {bears, s} = put(s, b, "Grizzly Bears")
        {own, s} = put(s, a, "Grizzly Bears")
        {card, s} = give(s, a, "Fear of Burning Alive")
        s = s |> graveyards(a, types) |> lands(a, "Mountain", 6) |> cast(card) |> until_asked()
        if dies?, do: assert(targets(s) == [{:permanent, bears}]), else: assert(s.pending == nil)
        s = finish(s)

        assert life(s, b) == 16 and on_battlefield?(s, bears) == not dies? and
                 on_battlefield?(s, own)
      end
    end

    test "a spell of yours counts, combat damage or an opponent's doesn't" do
      {s, a, b} = table()
      {fear, s} = put(s, a, "Fear of Burning Alive")
      {giant, s} = put(s, b, "Wickerfolk Thresher")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> graveyards(a, @four) |> lands(a, "Mountain", 1)
      bolted = s |> cast(bolt, [{:player, b}]) |> until_asked() |> act!(perm(giant)) |> finish()
      assert State.permanent(bolted, giant).damage == 3

      s =
        attacking(s, a, b)
        |> act!({:attack, fear})
        |> act!(:done)
        |> pass_until(&(&1.pending != nil or &1.step != :declare_attackers))

      s = act!(s, :done) |> finish_combat()
      assert life(s, b) == 16 and State.permanent(s, giant).damage == 0
    end
  end

  test "Goldhound: menace, first strike, any colour, not while sick, a Treasure" do
    {s, a, b} = table()
    {hound, s} = put(s, a, "Goldhound", summoning_sick: true)
    {bolt, s} = give(s, a, "Doom Blade")
    {bears, s} = put(s, b, "Grizzly Bears")
    s = lands(s, a, "Plains", 1)
    refute {:cast, bolt} in options(s)
    ready = State.update_permanent(s, hound, &%{&1 | summoning_sick: false})
    ready = cast(ready, bolt, [{:permanent, bears}])
    refute on_battlefield?(ready, hound)
    assert has?(s, hound, :menace) and has?(s, hound, :first_strike)
    assert :treasure in Characteristics.subtypes(s, State.permanent(s, hound))
  end

  describe "Imodane's Recruiter" do
    test "those you control as it resolves get +1/+0 and haste, this turn" do
      {s, a, b} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Grizzly Bears")
      {card, s} = give(s, a, "Imodane's Recruiter")
      s = s |> lands(a, "Mountain", 5) |> cast(card) |> resolve()
      recruiter = the(s, a, "Imodane's Recruiter")
      assert size(s, bears) == {3, 2} and has?(s, bears, :haste) and size(s, theirs) == {2, 2}
      assert size(s, recruiter) == {3, 2} and has?(s, recruiter, :haste)
      {late, s} = put(s, a, "Grizzly Bears")
      assert size(s, late) == {2, 2}
      s = pass_until(s, at(2, :main1))
      assert size(s, bears) == {2, 2} and not has?(s, bears, :haste)
    end

    test "Train Troops: two Knights, then the creature from exile" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Imodane's Recruiter")
      s = s |> lands(a, "Plains", 5) |> lands(a, "Mountain", 3)
      s = s |> act!({:cast_with, card, :adventure}) |> pay() |> resolve()
      assert [one, _] = tokens(s, a)
      assert size(s, one.id) == {2, 2} and has?(s, one.id, :vigilance)

      assert Characteristics.colours(s, one) == [:W] and
               Characteristics.subtypes(s, one) == [:knight]

      [%{id: id}] = State.player(s, a).exile
      s = s |> act!({:cast_with, id, :on_adventure}) |> pay() |> resolve()
      assert size(s, one.id) == {3, 2}
    end
  end

  describe "Lizard Blades" do
    test "attached it's no creature and gives double strike; unattached it is one again" do
      {s, a, b} = table()
      {blades, s} = put(s, a, "Lizard Blades")
      {bears, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Grizzly Bears")
      s = lands(s, a, "Mountain", 4)
      refute {:activate, blades, 1} in options(s)
      s = act!(s, {:activate, blades, 0})
      assert targets(s) == [{:permanent, bears}] and theirs
      s = s |> act!(perm(bears)) |> pay() |> resolve()
      refute Characteristics.creature?(s, State.permanent(s, blades))
      assert Characteristics.subtypes(s, State.permanent(s, blades)) == [:equipment]
      assert has?(s, bears, :double_strike)
      assert {:activate, blades, 1} in options(s)
      s = s |> act!({:activate, blades, 1}) |> pay() |> resolve()
      assert Characteristics.creature?(s, State.permanent(s, blades))
      refute has?(s, bears, :double_strike)
      assert size(s, blades) == {1, 1} and has?(s, blades, :double_strike)
    end

    test "its bearer dead it's a creature that can attack; only as a sorcery" do
      {s, a, b} = table()
      {blades, s} = put(s, a, "Lizard Blades")
      {bears, s} = put(s, a, "Grizzly Bears")
      {blade, s} = give(s, b, "Doom Blade")
      s = s |> lands(a, "Mountain", 4) |> lands(b, "Swamp", 2)
      s = s |> act!({:activate, blades, 0}) |> act!(perm(bears)) |> pay() |> resolve()
      s = s |> act!(:pass) |> cast(blade, [{:permanent, bears}]) |> resolve()
      assert Characteristics.creature?(s, State.permanent(s, blades))
      s = pass_until(s, at(1, :end))
      refute Enum.any?(options(s), &match?({:activate, ^blades, _}, &1))
    end
  end

  describe "Magmakin Artillerist" do
    test "cards discarded at once are one trigger for as much; its own cycling deals 1" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Magmakin Artillerist")
      s = no_hand(s, a)
      {ox, s} = give(s, a, "Ox of Agonas")
      s = Enum.reduce(1..3, s, fn _, s -> s |> give(a, "Forest") |> elem(1) end)
      s = s |> lands(a, "Mountain", 7) |> cast(ox) |> resolve()
      assert life(s, b) == 17 and length(hand(s, a)) == 3
      {second, s} = give(s, a, "Magmakin Artillerist")
      s = s |> act!({:activate_in_hand, second, 0}) |> pay()
      # Both triggers are above the cycling ability: 1 for the discard, 1 for cycling itself.
      s = finish(s)
      assert life(s, b) == 15
    end

    test "cycled with none on the battlefield: 1" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Magmakin Artillerist")
      s = s |> lands(a, "Mountain", 2) |> act!({:activate_in_hand, card, 0}) |> pay() |> finish()
      assert life(s, b) == 19
    end
  end

  describe "Ox of Agonas" do
    test "escape: {R}{R} and eight others, a counter; the hand is replaced" do
      {s, a, _} = table()
      s = no_hand(s, a)
      {ox, s} = in_graveyard(s, a, "Ox of Agonas")
      s = s |> graveyards(a, List.duplicate("Forest", 7)) |> lands(a, "Mountain", 2)
      refute {:cast_with, ox, :escape} in options(s)
      s = s |> graveyards(a, ["Swamp", "Island"])
      {_, s} = give(s, a, "Divination")
      s = act!(s, {:cast_with, ox, :escape})
      s = Enum.reduce(1..20, s, fn _, s -> if s.pending, do: act!(s, hd(options(s))), else: s end)
      s = finish(s)
      ox = the(s, a, "Ox of Agonas")
      assert size(s, ox) == {5, 3} and length(exiled(s, a)) == 8
      assert length(hand(s, a)) == 3 and length(graveyard(s, a)) == 2
    end

    test "cast from the hand: no counter; an empty hand draws three" do
      {s, a, _} = table()
      s = no_hand(s, a)
      {ox, s} = give(s, a, "Ox of Agonas")
      s = s |> lands(a, "Mountain", 5) |> cast(ox) |> finish()
      assert size(s, the(s, a, "Ox of Agonas")) == {4, 2} and length(hand(s, a)) == 3
    end
  end

  test "Reinforced Ronin: haste, home at your end step, channel" do
    {s, a, b} = table()
    s = no_hand(s, a)
    {ronin, s} = give(s, a, "Reinforced Ronin")
    s = s |> lands(a, "Mountain", 3)
    n = length(State.player(s, a).library)
    channel = s |> act!({:activate_in_hand, ronin, 0}) |> pay() |> resolve()

    assert graveyard(channel, a) == ["Reinforced Ronin"] and
             length(State.player(channel, a).library) == n - 1

    s = s |> cast(ronin) |> resolve()
    assert has?(s, the(s, a, "Reinforced Ronin"), :haste)
    # Stolen, it goes to its owner's hand at its controller's end step.
    stolen = State.update_permanent(s, the(s, a, "Reinforced Ronin"), &%{&1 | controller: b})
    s = pass_until(s, at(2, :upkeep))
    assert "Reinforced Ronin" in hand(s, a)
    stolen = pass_until(stolen, at(2, :main1))
    assert [_] = mine(stolen, b, "Reinforced Ronin")
    assert "Reinforced Ronin" in hand(pass_until(stolen, at(3, :upkeep)), a)
  end

  test "Stingerback Terror: smaller for each card in its controller's hand" do
    {s, a, _} = table()
    {terror, s} = put(s, a, "Stingerback Terror")
    s = no_hand(s, a)
    assert size(s, terror) == {7, 7}
    s = Enum.reduce(1..3, s, fn _, s -> s |> give(a, "Forest") |> elem(1) end)
    assert size(s, terror) == {4, 4}
    s = State.update_permanent(s, terror, &%{&1 | damage: 3})
    {ox, s} = give(s, a, "Bannerhide Krushok")
    assert ox && size(s, terror) == {3, 3}
    refute on_battlefield?(act!(s, :pass), terror)
  end

  test "Stingerback Terror: plotted, cast free on a later turn, not this one" do
    {s, a, _} = table()
    s = no_hand(s, a)
    {terror, s} = give(s, a, "Stingerback Terror")
    s = s |> lands(a, "Mountain", 3) |> act!({:plot, terror}) |> pay()
    assert s.stack == [] and exiled(s, a) == ["Stingerback Terror"]
    [%{id: id}] = State.player(s, a).exile
    refute {:cast_with, id, :plotted} in options(s)
    s = pass_until(s, at(3, :main1))
    s = s |> act!({:cast_with, id, :plotted}) |> resolve()
    assert [_] = mine(s, a, "Stingerback Terror")
  end

  describe "Tersa Lightshatter" do
    test "discards up to two, draws that many" do
      for n <- 0..2 do
        {s, a, _} = table()
        s = no_hand(s, a)
        {tersa, s} = give(s, a, "Tersa Lightshatter")
        s = Enum.reduce(1..3, s, fn _, s -> s |> give(a, "Forest") |> elem(1) end)
        s = s |> lands(a, "Mountain", 3) |> cast(tersa) |> until_asked()

        s =
          Enum.reduce(1..n//1, s, fn _, s ->
            act!(s, Enum.find(options(s), &match?({_, _}, &1)))
          end)

        s = if s.pending, do: act!(s, Enum.find(options(s), &is_atom/1)), else: s
        s = resolve(s)
        assert length(graveyard(s, a)) == n and length(hand(s, a)) == 3
      end
    end

    test "attacks with seven cards in the graveyard: one at random to play this turn" do
      {s, a, b} = table()
      {tersa, s} = put(s, a, "Tersa Lightshatter")
      s = attacking(s, a, b) |> lands(a, "Mountain", 1)
      six = graveyards(s, a, List.duplicate("Lightning Bolt", 6))
      assert (six |> act!({:attack, tersa}) |> act!(:done)).stack == []

      s =
        graveyards(six, a, ["Lightning Bolt"])
        |> act!({:attack, tersa})
        |> act!(:done)
        |> resolve()

      assert exiled(s, a) == ["Lightning Bolt"] and length(graveyard(s, a)) == 6
      [%{id: id}] = State.player(s, a).exile
      assert Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == id))
      later = pass_until(s, at(4, :main1))
      refute Enum.any?(options(later), &(is_tuple(&1) and elem(&1, 1) == id))
      way = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == id))
      s = s |> act!(way) |> act!({:target, {:player, b}}) |> pay() |> resolve()
      assert life(s, b) == 17
    end
  end

  test "Wrecking Ogre: bloodrush on an attacker only, until end of turn" do
    {s, a, b} = table()
    {bears, s} = put(s, a, "Grizzly Bears")
    {idle, s} = put(s, a, "Grizzly Bears")
    s = s |> lands(a, "Mountain", 5) |> attacking(a, b)
    {ogre, s} = give(s, a, "Wrecking Ogre")
    s = s |> act!({:attack, bears}) |> act!(:done) |> act!({:activate_in_hand, ogre, 0})
    assert targets(s) == [{:permanent, bears}] and idle
    s = s |> act!(perm(bears)) |> pay() |> resolve()
    assert size(s, bears) == {5, 5} and has?(s, bears, :double_strike)
    s = finish_combat(s)
    assert life(s, b) == 10
    refute {:activate_in_hand, ogre, 0} in options(s)
  end
end
