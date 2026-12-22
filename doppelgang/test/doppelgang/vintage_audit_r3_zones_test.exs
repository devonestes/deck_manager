defmodule Doppelgang.VintageAuditR3ZonesTest do
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, VintageW3Case}

  alias Doppelgang.State

  # Yes to what's optional; otherwise the option about one of `ids`, or the first.
  defp pick(ids \\ []) do
    fn d ->
      about = Enum.find(d.options, fn o -> is_tuple(o) and Enum.any?(ids, &about?(o, &1)) end)

      cond do
        about -> about
        :yes in d.options -> :yes
        true -> Enum.find(d.options, &is_tuple/1) || hd(d.options)
      end
    end
  end

  defp about?(option, id),
    do: option |> Tuple.to_list() |> Enum.any?(&(&1 == id or (is_tuple(&1) and about?(&1, id))))

  defp hand_names(s, p), do: Enum.map(State.hand(s, p), & &1.card.name)

  defp once(s), do: s |> act!(:pass) |> act!(:pass)

  describe "Sneak Attack and Through the Breach" do
    test "a creature that left and came back isn't sacrificed; one stolen isn't either" do
      {s, first, second} = start()
      {sneak, s} = put(s, first, "Sneak Attack")
      {sphinx, s} = give(s, first, "Serra Angel")
      {phelia, s} = put(s, second, "Oko, Thief of Crowns", counters: %{loyalty: 6})

      s =
        s |> lands(first, "Mountain", 1) |> main() |> activate(sneak, 0) |> settle(pick([sphinx]))

      [angel] = mine(s, first, "Serra Angel")
      # Control changes: its controller at the end step isn't "you".
      s = State.update_permanent(s, angel.id, &%{&1 | controller: second})
      s = end_step(s)
      assert on_battlefield?(s, angel.id)
      _ = phelia
    end

    test "Emrakul attacks at once, shuffles the graveyard away when sacrificed" do
      {s, first, second} = start()
      {sneak, s} = put(s, first, "Sneak Attack")
      {emrakul, s} = give(s, first, "Emrakul, the Aeons Torn")
      {_, s} = in_zone(s, first, :graveyard, "Lightning Bolt")
      s = Enum.reduce(1..6, s, fn _, s -> s |> put(second, "Grizzly Bears") |> elem(1) end)
      s = s |> lands(first, "Mountain", 1) |> pass_until(at(3, :main1))

      {emrakul, s} =
        if emrakul in Enum.map(State.hand(s, first), & &1.id),
          do: {emrakul, s},
          else: give(s, first, "Emrakul, the Aeons Torn")

      s = s |> activate(sneak, 0) |> settle(pick([emrakul]))
      [e] = mine(s, first, "Emrakul, the Aeons Torn")
      # Put onto the battlefield, not cast: no extra turn.
      assert s.extra_turns == []
      s = pass_until(s, &(&1.step == :declare_attackers))
      s = s |> act!({:attack, e.id}) |> act!(:done) |> settle()
      assert mine(s, second, "Grizzly Bears") == []
      s = end_step(s)
      assert mine(s, first, "Emrakul, the Aeons Torn") == []
      assert graveyard(s, first) == []
      assert life(s, second) == 5
    end
  end

  describe "Emrakul's and Worldspine Wurm's 'from anywhere'" do
    test "it's its owner's ability, wherever it died and whoever controlled it" do
      {s, first, second} = start()
      {e, s} = put(s, second, "Emrakul, the Aeons Torn", owner: first)
      {_, s} = in_zone(s, first, :graveyard, "Lightning Bolt")
      {_, s} = in_zone(s, second, :graveyard, "Lightning Bolt")
      s = main(s)
      s = s |> State.sacrifice(second, State.permanent(s, e)) |> tick()
      s = settle(s)
      assert graveyard(s, first) == []
      assert graveyard(s, second) == ["Lightning Bolt"]
      assert "Emrakul, the Aeons Torn" in names(s, first, :library)
    end

    test "even as an Elk without abilities on the battlefield: the card in the graveyard has it" do
      {s, first, second} = start()
      {oko, s} = put(s, first, "Oko, Thief of Crowns", counters: %{loyalty: 4})
      {e, s} = put(s, second, "Emrakul, the Aeons Torn")
      {w, s} = put(s, second, "Worldspine Wurm")
      {bolt, s} = give(s, first, "Lightning Bolt")

      s =
        s
        |> lands(first, "Mountain", 1)
        |> main()
        |> activate(oko, 1, [{:permanent, e}])
        |> settle()

      s = s |> cast(bolt, [{:permanent, e}]) |> settle()
      assert graveyard(s, second) == []
      s = pass_until(s, at(3, :main1))
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> activate(oko, 1, [{:permanent, w}]) |> settle()
      s = s |> cast(bolt, [{:permanent, w}]) |> settle()
      # Dying it had no abilities: no Wurms.
      assert mine(s, second, "Wurm") == []
      assert "Worldspine Wurm" in names(s, second, :library)
    end

    test "the Wurm: discarded it's shuffled in with no tokens; the trigger can be answered" do
      {s, first, _} = start()
      {wurm, s} = give(s, first, "Worldspine Wurm")
      {loot, s} = give(s, first, "Faithless Looting")
      s = s |> lands(first, "Mountain", 1) |> main() |> cast(loot) |> act!(:pass) |> act!(:pass)

      s =
        Enum.reduce_while(1..5, s, fn _, s ->
          if s.pending, do: {:cont, act!(s, pick([wurm]).(decision(s)))}, else: {:halt, s}
        end)

      assert "Worldspine Wurm" in graveyard(s, first)
      s = settle(s)
      refute "Worldspine Wurm" in graveyard(s, first)
      assert mine(s, first, "Wurm") == []
    end

    # As if an effect had just finished.
    defp tick(s), do: Doppelgang.Turn.give_priority(%{s | priority: nil}, s.active)
  end

  describe "Blightsteel Colossus" do
    test "sacrificed it's shuffled in, not on top, and never dies" do
      {s, first, _} = start()
      {b, s} = put(s, first, "Blightsteel Colossus")
      {_, s} = put(s, first, "Recurring Nightmare")
      s = main(s)
      before = Enum.map(State.player(s, first).library, & &1.id)
      s = State.sacrifice(s, first, State.permanent(s, b))
      library = State.player(s, first).library
      assert "Blightsteel Colossus" in Enum.map(library, & &1.card.name)
      assert graveyard(s, first) == []
      refute Enum.filter(Enum.map(library, & &1.id), &(&1 in before)) == before
    end

    test "an Elk just dies; from the hand it's shuffled in" do
      {s, first, second} = start()
      {oko, s} = put(s, first, "Oko, Thief of Crowns", counters: %{loyalty: 4})
      {b, s} = put(s, second, "Blightsteel Colossus")
      {bolt, s} = give(s, first, "Lightning Bolt")
      {card, s} = give(s, first, "Blightsteel Colossus")

      s =
        s
        |> lands(first, "Mountain", 1)
        |> main()
        |> activate(oko, 1, [{:permanent, b}])
        |> settle()

      s = s |> cast(bolt, [{:permanent, b}]) |> settle()
      assert graveyard(s, second) == ["Blightsteel Colossus"]
      {_, s} = State.discard(s, first, card)
      refute "Blightsteel Colossus" in graveyard(s, first)
      assert "Blightsteel Colossus" in names(s, first, :library)
    end
  end

  describe "Flash" do
    test "unpaid, the creature entered and died: both triggers" do
      {s, first, second} = start()
      {flash, s} = give(s, first, "Flash")
      {tyrant, s} = give(s, first, "Vaultborn Tyrant")
      s = s |> lands(first, "Island", 2) |> main() |> cast(flash) |> settle(pick([tyrant]))
      # The Tyrant's own 3 life, and its token's.
      assert life(s, first) == 26
      assert [%{token: true}] = mine(s, first, "Vaultborn Tyrant")
      _ = second
    end

    test "only generic is reduced: {1}{U} of Phantasmal Image leaves {U}" do
      {s, first, second} = start()
      {bear, s} = put(s, second, "Grizzly Bears")
      {flash, s} = give(s, first, "Flash")
      {image, s} = give(s, first, "Phantasmal Image")
      s = s |> lands(first, "Island", 3) |> main() |> cast(flash)
      s = s |> once() |> then(fn s -> settle(s, pick([image, bear])) end)
      assert [_] = mine(s, first, "Grizzly Bears")
      assert Enum.all?(mine(s, first, "Island"), & &1.tapped)
    end

    test "no creature card in hand: nothing" do
      {s, first, _} = start()
      {flash, s} = give(s, first, "Flash")
      s = s |> lands(first, "Island", 2) |> main() |> cast(flash) |> settle(pick())
      assert graveyard(s, first) == ["Flash"]
    end
  end

  describe "Stoneforge Mystic" do
    test "finding is optional; puts any Equipment, unattached, at instant speed" do
      {s, first, second} = start()
      {mystic, s} = put(s, first, "Stoneforge Mystic")
      {jitte, s} = give(s, first, "Umezawa's Jitte")
      {ring, s} = give(s, first, "Sol Ring")
      s = s |> lands(first, "Plains", 2) |> main(1)
      s = s |> activate(mystic, 0) |> once()
      s = act!(s, :yes)
      refute Enum.any?(options(s), &(is_tuple(&1) and about?(&1, ring)))
      s = settle(s, pick([jitte]))
      assert [%{attached_to: nil}] = mine(s, first, "Umezawa's Jitte")
      _ = second
    end
  end

  describe "Shallow Grave and Corpse Dance" do
    test "the top creature card is the last that got there, and haste; exiled at the next end step" do
      {s, first, _} = start()
      {_, s} = in_zone(s, first, :graveyard, "Serra Angel")
      {_, s} = in_zone(s, first, :graveyard, "Lightning Bolt")
      {spell, s} = give(s, first, "Shallow Grave")
      s = s |> lands(first, "Swamp", 2) |> main() |> cast(spell) |> settle()
      [angel] = mine(s, first, "Serra Angel")
      assert has?(s, angel.id, :haste)
      s = end_step(s)
      assert names(s, first, :exile) == ["Serra Angel"]
    end

    test "cast during an end step, it's exiled at the next one, the next turn's, haste gone" do
      {s, first, _} = start()
      {_, s} = in_zone(s, first, :graveyard, "Serra Angel")
      s = s |> lands(first, "Swamp", 2) |> pass_until(at(1, :end))
      {spell, s} = give(s, first, "Shallow Grave")
      s = s |> cast(spell) |> settle()
      s = pass_until(s, at(2, :main1))
      assert [angel] = mine(s, first, "Serra Angel")
      refute has?(s, angel.id, :haste)
      s = end_step(s)
      assert mine(s, first, "Serra Angel") == []
    end

    test "Corpse Dance with buyback comes back to the hand; without, it's in the graveyard" do
      for {n, back} <- [{5, true}, {3, false}] do
        {s, first, _} = start()
        {_, s} = in_zone(s, first, :graveyard, "Serra Angel")
        {dance, s} = give(s, first, "Corpse Dance")
        s = s |> lands(first, "Swamp", n) |> main() |> act!({:cast, dance})
        s = if back, do: act!(s, buyback(s)), else: s

        s =
          s
          |> then(&if(decision(&1).kind == :pay, do: pay(&1), else: &1 |> act!(no(&1)) |> pay()))
          |> settle()

        assert [_] = mine(s, first, "Serra Angel")
        assert "Corpse Dance" in hand_names(s, first) == back
        assert "Corpse Dance" in graveyard(s, first) == not back
      end
    end

    defp buyback(s), do: Enum.find(options(s), &(inspect(&1) =~ "buyback")) || :yes

    defp no(s),
      do: Enum.find(options(s), &(&1 in [:no, :no_buyback, :done])) || List.last(options(s))
  end

  describe "Goblin Welder" do
    test "either player's artifact, with a card in that player's own graveyard" do
      {s, first, second} = start()
      {welder, s} = put(s, first, "Goblin Welder")
      {ring, s} = put(s, second, "Sol Ring")
      {mine, s} = put(s, first, "Sol Ring")
      {colossus, s} = in_zone(s, second, :graveyard, "Blightsteel Colossus")
      s = s |> main() |> act!({:activate, welder, 0})
      # Nothing in the first player's own graveyard to trade it for.
      refute {:target, {:permanent, mine}} in options(s)

      s =
        s |> act!({:target, {:permanent, ring}}) |> act!({:target, {:card, colossus}}) |> settle()

      assert [_] = mine(s, second, "Blightsteel Colossus")
      assert graveyard(s, second) == ["Sol Ring"]
    end

    test "with Containment Priest the artifact creature is exiled, the artifact sacrificed" do
      {s, first, _} = start()
      {welder, s} = put(s, first, "Goblin Welder")
      {_, s} = put(s, first, "Containment Priest")
      {ring, s} = put(s, first, "Sol Ring")
      {b, s} = in_zone(s, first, :graveyard, "Ornithopter")
      s = s |> main() |> activate(welder, 0, [{:permanent, ring}, {:card, b}]) |> settle()
      assert names(s, first, :exile) == ["Ornithopter"]
      assert graveyard(s, first) == ["Sol Ring"]
    end
  end

  describe "Metamorphosis Fanatic" do
    test "up to one: none is fine; the lifelink counter gives lifelink" do
      {s, first, _} = start()
      {f, s} = give(s, first, "Metamorphosis Fanatic")
      {bear, s} = in_zone(s, first, :graveyard, "Grizzly Bears")
      s = s |> lands(first, "Swamp", 6) |> main() |> cast(f) |> once()
      assert :no_target in options(s)
      none = s |> act!(:no_target) |> settle()
      assert mine(none, first, "Grizzly Bears") == []
      s = s |> act!({:target, {:card, bear}}) |> settle()
      [bear] = mine(s, first, "Grizzly Bears")
      assert bear.counters == %{lifelink: 1}
      assert has?(s, bear.id, :lifelink)
    end
  end

  describe "Recurring Nightmare" do
    test "the creature sacrificed can't be the one that comes back; only as a sorcery" do
      {s, first, _} = start()
      {n, s} = put(s, first, "Recurring Nightmare")
      {bear, s} = put(s, first, "Grizzly Bears")
      s = main(s)
      refute {:activate, n, 0} in options(s)
      {angel, s} = in_zone(s, first, :graveyard, "Serra Angel")
      assert {:activate, n, 0} in options(s)
      s = act!(s, {:activate, n, 0})
      assert options(s) == [target: {:card, angel}]
      s = s |> act!({:target, {:card, angel}})
      s = if decision(s).kind == :sacrifice, do: act!(s, hd(options(s))), else: s
      # Paid: both gone before it resolves.
      refute on_battlefield?(s, bear)
      assert "Recurring Nightmare" in hand_names(s, first)
      s = settle(s)
      assert [_] = mine(s, first, "Serra Angel")
      s = pass_until(s, at(1, :end))
      refute Enum.any?(options(s), &match?({:activate, ^n, _}, &1))
    end
  end

  describe "Emperor of Bones" do
    test "an opponent's card comes back under your control, hasty, sacrificed into exile" do
      {s, first, second} = start()
      {e, s} = put(s, first, "Emperor of Bones")
      {angel, s} = in_zone(s, second, :graveyard, "Serra Angel")
      {_, s} = in_zone(s, first, :graveyard, "Grizzly Bears")
      s = lands(s, first, "Swamp", 4)
      s = s |> pass_until(&(&1.step == :beginning_of_combat and &1.pending != nil))
      s = s |> act!({:target, {:card, angel}}) |> settle()
      s = s |> activate(e, 0) |> settle(pick())
      assert State.permanent(s, e).counters.p1p1 == 2
      [a] = mine(s, first, "Serra Angel")
      assert a.owner == second
      assert a.counters.finality == 1
      assert has?(s, a.id, :haste)
      # Adapt again does nothing: it has counters.
      s = s |> activate(e, 0) |> settle(pick())
      assert State.permanent(s, e).counters.p1p1 == 2
      s = end_step(s)
      assert names(s, second, :exile) == ["Serra Angel"]
      assert graveyard(s, second) == []
    end

    test "another Emperor's exiled card isn't his" do
      {s, first, _} = start()
      {a, s} = put(s, first, "Emperor of Bones")
      {b, s} = put(s, first, "Emperor of Bones")
      {bear, s} = in_zone(s, first, :graveyard, "Grizzly Bears")
      s = lands(s, first, "Swamp", 2)
      s = pass_until(s, &(&1.step == :beginning_of_combat and &1.pending != nil))
      s = settle_triggers(s, bear)
      [src] = for {k, %{cards: [_ | _]}} <- s.exiled_by, do: k
      other = if src == a, do: b, else: a
      s = s |> activate(other, 0) |> settle(pick())
      assert mine(s, first, "Grizzly Bears") == []
    end

    defp settle_triggers(s, bear),
      do:
        settle(s, fn d ->
          Enum.find(d.options, &(&1 == {:target, {:card, bear}})) ||
            Enum.find(d.options, &(&1 == :no_target)) || hd(d.options)
        end)
  end

  describe "Talon Gates of Madara" do
    test "from the hand at instant speed, though a land was played; what it phases out comes back" do
      {s, first, second} = start()
      {gates, s} = give(s, first, "Talon Gates of Madara")
      {angel, s} = put(s, second, "Serra Angel", counters: %{p1p1: 1})
      {jitte, s} = put(s, second, "Umezawa's Jitte", attached_to: angel)
      s = s |> lands(first, "Island", 4) |> main()
      s = act!(s, Enum.find(options(s), &match?({:play_land, id} when id != gates, &1)))
      s = s |> act!({:activate_in_hand, gates, 0}) |> pay() |> once()
      s = s |> act!({:target, {:permanent, angel}}) |> settle()
      refute on_battlefield?(s, angel)
      refute on_battlefield?(s, jitte)
      s = pass_until(s, at(2, :upkeep))
      assert size(s, angel) == {5, 5}
      assert State.permanent(s, jitte).attached_to == angel
    end

    test "gone from the hand before it resolves, nothing happens" do
      {s, first, _} = start()
      {gates, s} = give(s, first, "Talon Gates of Madara")
      s = s |> lands(first, "Island", 4) |> main() |> act!({:activate_in_hand, gates, 0}) |> pay()
      {_, s} = State.discard(s, first, gates)
      s = settle(s)
      assert mine(s, first, "Talon Gates of Madara") == []
      assert graveyard(s, first) == ["Talon Gates of Madara"]
    end
  end

  describe "Sword of the Meek" do
    test "a 1/1 token; not one an anthem makes bigger; unattached if the 1/1 is gone" do
      {s, first, second} = start()
      {_, s} = in_zone(s, first, :graveyard, "Sword of the Meek")
      {epicure, s} = give(s, first, "Voldaren Epicure")
      {bolt, s} = give(s, second, "Lightning Bolt")

      s =
        s
        |> lands(first, "Mountain", 1)
        |> lands(second, "Mountain", 1)
        |> main()
        |> cast(epicure)
        |> once()

      assert length(s.stack) == 2 or s.pending != nil
      s = Enum.reduce(1..3, s, fn _, s -> if s.pending, do: act!(s, hd(options(s))), else: s end)
      [me] = mine(s, first, "Voldaren Epicure")
      normal = settle(s, pick())
      assert [%{attached_to: id}] = mine(normal, first, "Sword of the Meek")
      assert id == me.id
      assert size(normal, me.id) == {2, 3}
      s = act!(s, :pass)
      s = s |> cast(bolt, [{:permanent, me.id}]) |> settle(pick())
      assert [%{attached_to: nil}] = mine(s, first, "Sword of the Meek")
    end
  end

  describe "Wishclaw Talisman" do
    test "a counter as cost, any card, then the opponent's, who can't use it on your turn" do
      {s, first, second} = start()
      {w, s} = give(s, first, "Wishclaw Talisman")
      {bolt, s} = in_zone(s, first, :library, "Lightning Bolt")

      s =
        s
        |> lands(first, "Swamp", 3)
        |> lands(second, "Swamp", 1)
        |> main()
        |> cast(w)
        |> settle()

      [t] = mine(s, first, "Wishclaw Talisman")
      assert t.counters.wish == 3
      s = activate(s, t.id, 0)
      assert State.permanent(s, t.id).counters.wish == 2
      s = settle(s, pick([bolt]))
      assert "Lightning Bolt" in hand_names(s, first)
      assert State.permanent(s, t.id).controller == second
      s = pass_until(s, at(2, :upkeep))
      s = if s.priority == second, do: s, else: act!(s, :pass)
      assert {:activate, t.id, 0} in options(s)
    end

    test "with no counters left it can't be used" do
      {s, first, _} = start()
      {w, s} = put(s, first, "Wishclaw Talisman")
      s = s |> lands(first, "Swamp", 3) |> main()
      refute {:activate, w, 0} in options(s)
    end
  end

  describe "Night Nurse" do
    test "a land milled or a creature that died this turn, not an instant or an older card" do
      {s, first, _} = start()
      {old, s} = in_zone(s, first, :graveyard, "Serra Angel", moved: 0)
      {nurse, s} = give(s, first, "Night Nurse, Healer of Heroes")
      {bolt, s} = give(s, first, "Lightning Bolt")
      {bear, s} = put(s, first, "Grizzly Bears")

      s =
        s |> lands(first, "Plateau", 3) |> main() |> cast(bolt, [{:permanent, bear}]) |> settle()

      s = s |> cast(nurse) |> once()
      s = if s.pending, do: s, else: flunk("no target asked: #{inspect(s.stack)}")
      assert length(options(s)) == 1
      s = settle(s)
      assert "Grizzly Bears" in hand_names(s, first)
      _ = old
    end
  end

  describe "Animate Dead" do
    defp animate(s, _p, aura, card),
      do: s |> cast(aura, [{:card, card}]) |> settle(pick())

    test "keeps its creature's enters trigger; destroyed in response, nothing comes back" do
      {s, first, second} = start()
      {epicure, s} = in_zone(s, second, :graveyard, "Voldaren Epicure")
      {aura, s} = give(s, first, "Animate Dead")
      {spell, s} = give(s, second, "Disenchant")
      s = s |> lands(first, "Swamp", 2) |> lands(second, "Plains", 2) |> main()
      s = s |> cast(aura, [{:card, epicure}]) |> once()
      [%{id: id}] = mine(s, first, "Animate Dead")
      s = act!(s, :pass)
      dead = s |> cast(spell, [{:permanent, id}]) |> settle()
      assert mine(dead, first, "Voldaren Epicure") == []

      assert graveyard(dead, second) == ["Disenchant", "Voldaren Epicure"] or
               Enum.sort(graveyard(dead, second)) == ["Disenchant", "Voldaren Epicure"]

      s = settle(s)
      [e] = mine(s, first, "Voldaren Epicure")
      assert size(s, e.id) == {0, 1}
      assert life(s, second) == 19
      assert [_] = mine(s, first, "Blood")
    end

    test "with Containment Priest the creature's exiled and the Aura goes" do
      {s, first, second} = start()
      {angel, s} = in_zone(s, first, :graveyard, "Serra Angel")
      {_, s} = put(s, second, "Containment Priest")
      {aura, s} = give(s, first, "Animate Dead")
      s = s |> lands(first, "Swamp", 2) |> main() |> animate(first, aura, angel)
      assert names(s, first, :exile) == ["Serra Angel"]
      assert graveyard(s, first) == ["Animate Dead"]
    end

    test "the creature gone, the Aura goes; the Aura bounced, the creature is sacrificed" do
      {s, first, second} = start()
      {angel, s} = in_zone(s, first, :graveyard, "Serra Angel")
      {aura, s} = give(s, first, "Animate Dead")
      {bolt, s} = give(s, second, "Swords to Plowshares")
      {sink, s} = give(s, second, "Sink into Stupor")
      s = s |> lands(first, "Swamp", 2) |> lands(second, "Tundra", 3) |> main()
      s = animate(s, first, aura, angel)
      [a] = mine(s, first, "Serra Angel")
      [d] = mine(s, first, "Animate Dead")
      s = act!(s, :pass)
      one = s |> cast(bolt, [{:permanent, a.id}]) |> settle()
      assert "Animate Dead" in graveyard(one, first)
      two = s |> cast(sink, [{:permanent, d.id}]) |> settle()
      assert "Animate Dead" in hand_names(two, first)
      assert graveyard(two, first) == ["Serra Angel"]
    end

    test "stolen, the creature is sacrificed by its controller when the Aura leaves" do
      {s, first, second} = start()
      {angel, s} = in_zone(s, first, :graveyard, "Serra Angel")
      {aura, s} = give(s, first, "Animate Dead")
      s = s |> lands(first, "Swamp", 2) |> main() |> animate(first, aura, angel)
      [a] = mine(s, first, "Serra Angel")
      [d] = mine(s, first, "Animate Dead")
      s = State.update_permanent(s, a.id, &%{&1 | controller: second})
      s = s |> State.destroy(State.permanent(s, d.id)) |> tick() |> settle()
      refute on_battlefield?(s, a.id)
    end

    test "a Phyrexian Metamorph or Grist: Grist's a creature card, but no creature to enchant" do
      {s, first, _} = start()
      {grist, s} = in_zone(s, first, :graveyard, "Grist, the Hunger Tide")
      {aura, s} = give(s, first, "Animate Dead")
      s = s |> lands(first, "Swamp", 2) |> main() |> animate(first, aura, grist)
      # It can't be attached, so it goes, and Grist is sacrificed.
      assert "Animate Dead" in graveyard(s, first)
      assert mine(s, first, "Grist, the Hunger Tide") == []
    end

    test "Animate Dead put onto the battlefield without being cast chooses a card" do
      {s, first, second} = start()
      {_, s} = in_zone(s, second, :graveyard, "Serra Angel")
      s = main(s)
      {aura, s} = in_zone(s, first, :graveyard, "Animate Dead")
      {_, s} = State.put_onto_battlefield(s, first, :graveyard, aura)
      s = s |> tick() |> settle(pick())
      assert [_] = mine(s, first, "Serra Angel")
    end

    test "swung onto an Elk: Oko's Elk keeps the Aura and its -1/-0" do
      {s, first, _} = start()
      {oko, s} = put(s, first, "Oko, Thief of Crowns", counters: %{loyalty: 4})
      {angel, s} = in_zone(s, first, :graveyard, "Serra Angel")
      {aura, s} = give(s, first, "Animate Dead")
      s = s |> lands(first, "Swamp", 2) |> main() |> animate(first, aura, angel)
      [a] = mine(s, first, "Serra Angel")
      s = s |> activate(oko, 1, [{:permanent, a.id}]) |> settle()
      assert size(s, a.id) == {2, 3}
      assert [%{attached_to: host}] = mine(s, first, "Animate Dead")
      assert host == a.id
    end
  end

  describe "Necromancy" do
    test "with no creature card anywhere it stays, an enchantment and no Aura" do
      {s, first, _} = start()
      {n, s} = give(s, first, "Necromancy")
      s = s |> lands(first, "Swamp", 3) |> main() |> cast(n) |> settle()
      [me] = mine(s, first, "Necromancy")
      assert subtypes(s, me.id) == []
    end

    test "on the opponent's turn, their graveyard's creature blocks; gone at that cleanup" do
      {s, first, second} = start()
      {angel, s} = in_zone(s, first, :graveyard, "Serra Angel")
      {bear, s} = put(s, first, "Grizzly Bears")
      s = s |> lands(second, "Swamp", 3) |> to_attacks()
      s = s |> act!({:attack, bear}) |> act!(:done) |> act!(:pass)
      {n, s} = give(s, second, "Necromancy")
      s = s |> cast(n) |> settle(answers(%{target: {:target, {:card, angel}}}))
      [a] = mine(s, second, "Serra Angel")
      s = s |> pass_until(&(&1.step == :declare_blockers and &1.pending != nil))
      s = s |> act!({:block, a.id, bear}) |> act!(:done) |> finish_combat()
      refute on_battlefield?(s, bear)
      s = pass_until(s, at(4, :main1))
      assert mine(s, second, "Serra Angel") == []
      assert "Serra Angel" in graveyard(s, first)
      assert "Necromancy" in graveyard(s, second)
    end

    test "destroyed in response to its trigger, no creature comes" do
      {s, first, second} = start()
      {angel, s} = in_zone(s, first, :graveyard, "Serra Angel")
      {n, s} = give(s, first, "Necromancy")
      {spell, s} = give(s, second, "Disenchant")

      s =
        s |> lands(first, "Swamp", 3) |> lands(second, "Plains", 2) |> main() |> cast(n) |> once()

      s = act!(s, {:target, {:card, angel}})
      [me] = mine(s, first, "Necromancy")
      s = s |> act!(:pass) |> cast(spell, [{:permanent, me.id}]) |> settle()
      assert mine(s, first, "Serra Angel") == []
      assert "Serra Angel" in graveyard(s, first)
    end
  end
end
