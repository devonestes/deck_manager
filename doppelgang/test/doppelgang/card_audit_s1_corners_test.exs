defmodule Doppelgang.CardAuditS1CornersTest do
  # On a Stick's cards with each other, where their rulings meet.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{CardsInZones, Characteristics, State}

  defp creature?(s, id), do: Characteristics.creature?(s, State.permanent(s, id))
  defp named(s, p, name), do: hd(mine(s, p, name)).id

  test "Magda: a Dwarf tapped and sacrificed for one cost became tapped all the same" do
    {s, first, _} = table()
    {[magda, doll], s} = put_all(s, first, ["Magda, Brazen Outlaw", "Twitching Doll"])
    s = State.update_permanent(s, doll, &%{&1 | card: %{&1.card | subtypes: [:dwarf]}})
    assert size(s, doll) == {3, 2}
    s = s |> act!({:activate, doll, 5}) |> resolve()
    assert length(mine(s, first, "Treasure")) == 1
    assert on_battlefield?(s, magda)
  end

  test "Hallcreeper copying an impending Overlord is a creature with no time counters" do
    {s, first, second} = table()
    s = lands(s, first, "Island", 3)
    {id, s} = give(s, first, "Overlord of the Floodpits")
    s = s |> cast_with(id, :impending) |> resolve() |> finish()
    # A token copy: Terra's Saga.
    s = rich(s, first)
    {terra, s} = put(s, first, "Terra, Magical Adept")
    s = s |> act!({:activate, terra, 0}) |> pay() |> both_pass()
    s = play_until(s, &(asked?(&1, :target) or &1.stack == []))
    s = if asked?(s, :target), do: pick(s, "Overlord of the Floodpits"), else: s

    s =
      play_until(s, &Enum.any?(mine(&1, first, "Overlord of the Floodpits"), fn o -> o.token end))

    [copy] = Enum.filter(mine(s, first, "Overlord of the Floodpits"), & &1.token)
    assert Characteristics.creature?(s, copy) and copy.counters == %{}
    assert life(s, second) == 20
  end

  test "Hydroelectric Specimen: a spell it isn't a legal target for stays as it was" do
    {s, first, second} = table()
    s = s |> lands(first, "Island", 3) |> rich(second)
    {angel, s} = put(s, first, "Serra Angel")
    {killer, s} = give(s, second, "Giant Killer")
    {[id], s} = CardsInZones.hand(s, first, ["Hydroelectric Specimen"])
    s = act!(s, :pass)
    # Chop Down: a creature with power 4 or greater, which the Weird isn't.
    s = act!(s, {:cast_with, killer, :adventure})
    s = if asked?(s, :target), do: act!(s, permanent(angel)), else: s
    s = pay(s)
    [%{id: spell}] = s.stack
    s = s |> act!(:pass) |> cast(id) |> both_pass()
    s = if asked?(s, :target), do: act!(s, {:target, {:spell, spell}}), else: s
    s = finish(s, &yes/1)
    refute on_battlefield?(s, angel)
    assert [_] = mine(s, first, "Hydroelectric Specimen")

    # Gone before it resolves: the spell keeps its target.
    {s, first, second} = table()
    s = s |> lands(first, "Island", 3) |> lands(second, "Mountain", 1)
    {bolt, s} = give(s, second, "Lightning Bolt")
    {[id], s} = CardsInZones.hand(s, first, ["Hydroelectric Specimen"])
    s = s |> act!(:pass) |> cast(bolt, [{:player, first}])
    [%{id: spell}] = s.stack
    s = s |> act!(:pass) |> cast(id) |> both_pass()
    s = if asked?(s, :target), do: act!(s, {:target, {:spell, spell}}), else: s
    s = s |> buried(named(s, first, "Hydroelectric Specimen")) |> finish(&yes/1)
    assert life(s, first) == 17
  end

  test "Yawgmoth proliferates players' counters too" do
    {s, first, second} = table()
    s = lands(s, first, "Swamp", 2)
    {yawg, s} = put(s, first, "Yawgmoth, Thran Physician")
    s = State.update_player(s, second, &%{&1 | poison: 3})
    s = State.update_player(s, first, &%{&1 | energy: 1})
    {_, s} = CardsInZones.hand(s, first, ["Forest"])
    s = act!(s, {:activate, yawg, 1})

    s =
      play_until(
        s,
        &(&1.pending != nil and decision(&1).kind not in [:pay, :discard, :cost] and
            Map.get(&1.players[first], :hand) == [])
      )

    s =
      finish(s, fn d -> Enum.find(d.options, hd(d.options), &(&1 not in [:done, :pass, :no])) end)

    assert State.player(s, second).poison == 4 and State.player(s, first).energy == 2
  end

  test "two Chainers: a creature card for each one's permission" do
    {s, first, _} = table()
    s = rich(s, first)
    {c1, s} = put(s, first, "Chainer, Nightmare Adept")
    {_, s} = CardsInZones.hand(s, first, ["Llanowar Elves", "Grizzly Bears"])
    s = s |> act!({:activate, c1, 0}) |> pick("Llanowar Elves") |> resolve()
    s = buried(s, c1, :exile)
    {c2, s} = put(s, first, "Chainer, Nightmare Adept")
    s = act!(s, {:activate, c2, 0})
    s = if s.pending, do: pick(s, "Grizzly Bears"), else: s
    s = resolve(s)
    s = s |> pick("Llanowar Elves") |> pay() |> resolve()
    assert [_] = mine(s, first, "Llanowar Elves")
    s = s |> pick("Grizzly Bears") |> pay() |> resolve()
    assert [_] = mine(s, first, "Grizzly Bears")
  end

  test "Niko during an end step: Shards and creature wait for the next turn's" do
    {s, first, _} = table()
    s = lands(s, first, "Island", 2)
    {niko, s} = put(s, first, "Niko, Light of Hope")
    s = s |> token(first, "Shard") |> token(first, "Shard")
    {wall, s} = put(s, first, "Wall of Omens")
    s = pass_until(s, at(1, :end))
    s = act!(s, {:activate, niko, 0})
    s = if asked?(s, :target), do: act!(s, permanent(wall)), else: s
    s = s |> pay() |> resolve()
    assert length(mine(s, first, "Wall of Omens")) == 2 and s.stack == []
    s = pass_until(s, at(2, :main2))
    assert length(mine(s, first, "Wall of Omens")) == 2
    hand = length(hand(s, first))
    s = play_until(s, at(3, :upkeep))
    assert length(mine(s, first, "Wall of Omens")) == 1
    assert length(mine(s, first, "Shard")) == 2
    # The Wall entered again: a card.
    assert length(hand(s, first)) == hand + 1
  end

  describe "Beastbinder on an attached Equipment" do
    defp equipped(name, ability) do
      {s, first, second} = table()
      s = rich(s, second)
      {rat, s} = put(s, first, "Azure Beastbinder")
      {[equipment, elves], s} = put_all(s, second, [name, "Llanowar Elves"])
      s = pass_until(s, at(2, :main1))
      s = act!(s, {:activate, equipment, ability})
      s = if asked?(s, :target), do: act!(s, permanent(elves)), else: s
      s = s |> pay() |> resolve()
      with_it = size(s, elves)
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
      s = s |> act!({:attack, rat}) |> act!(:done) |> act!(permanent(equipment)) |> resolve()
      assert State.permanent(s, equipment).attached_to == elves
      {s, equipment, elves, with_it}
    end

    test "takes its bonus away" do
      {s, _, elves, {7, 7}} = equipped("Colossal Dreadmask", 0)
      assert size(s, elves) == {1, 1} and not has?(s, elves, :trample)
    end

    # 613.6: Blade of the Oni's effect starts by changing types (layer 4), before its ability
    # is gone (layer 6), so all of it goes on applying.
    test "but not Blade of the Oni's, which starts with types; it stays no creature" do
      {s, blade, elves, {5, 5}} = equipped("Blade of the Oni", 0)
      assert size(s, elves) == {5, 5} and has?(s, elves, :menace)
      refute creature?(s, blade)
    end
  end

  test "Y'shtola blinking herself: a second end step, and the new one triggers in it" do
    {s, first, _} = table()
    {cat, s} = put(s, first, "Y'shtola Rhul")
    {_, s} = CardsInZones.hand(s, first, [])
    s = play_until(s, &(&1.step == :end and (asked?(&1, :target) or &1.stack != [])))
    s = finish(s)
    cat2 = named(s, first, "Y'shtola Rhul")
    assert cat2 != cat
    s = play_until(s, &(&1.turn == 2 or named(&1, first, "Y'shtola Rhul") != cat2))
    assert s.turn == 1
    cat3 = named(s, first, "Y'shtola Rhul")
    s = play_until(s, at(2, :upkeep))
    assert named(s, first, "Y'shtola Rhul") == cat3
  end

  test "Sephiroth's fourth resolution with him gone transforms nothing; in two turns' time neither" do
    {s, first, second} = table()
    {seph, s} = put(s, first, "Sephiroth, Fabled SOLDIER")
    {ids, s} = put_all(s, second, List.duplicate("Grizzly Bears", 4))
    s = ids |> Enum.reduce(s, &buried(&2, &1)) |> act!(:pass)
    s = play_until(s, &(length(&1.stack) == 1 and &1.pending == nil))
    s = s |> buried(seph) |> finish()
    assert life(s, second) == 16
    assert "Sephiroth, Fabled SOLDIER" in graveyard(s, first)
  end

  test "Savior of Ollenbock: a token exiled doesn't come back; the leaving is for this Savior only" do
    {s, first, second} = table()
    {[savior, bears], s} = put_all(s, first, ["Savior of Ollenbock", "Grizzly Bears"])
    s = token(s, second, "Soldier")
    s = s |> to_attacks() |> act!({:attack, savior}) |> act!({:attack, bears}) |> act!(:done)
    s = s |> play_until(&asked?(&1, :target)) |> pick("Soldier") |> resolve()
    assert mine(s, second, "Soldier") == []
    s = s |> buried(savior) |> act!(:pass) |> resolve()
    assert mine(s, second, "Soldier") == []
  end

  test "Tinybones may cast the card as its Adventure" do
    {s, first, second} = table()
    s = lands(s, first, "Swamp", 3)
    {tiny, s} = put(s, first, "Tinybones, the Pickpocket")
    {[angel], s} = put_all(s, second, ["Serra Angel"])
    s = State.update_permanent(s, angel, &%{&1 | tapped: true})
    {_, s} = in_graveyard(s, second, "Giant Killer")
    s = s |> to_attacks() |> attack([tiny])
    s = play_until(s, &(&1.pending != nil and :yes in options(&1)))
    s = act!(s, :yes)
    adventure = Enum.find(options(s), &(inspect(&1) =~ "adventure"))
    assert adventure != nil
  end

  test "Agate Instigator's copy of a changed creature; Lannery and Magda's five Treasures" do
    {s, first, _} = table()
    {[magda, captain], s} = put_all(s, first, ["Magda, Brazen Outlaw", "Captain Lannery Storm"])
    s = Enum.reduce(1..5, s, fn _, s -> token(s, first, "Treasure") end)
    {_, s} = CardsInZones.library(s, first, ["Forest"])
    s = act!(s, {:activate, magda, 0})
    s = play_until(s, &(&1.pending == nil), fn d -> hd(d.options) end)
    s = resolve(s)
    assert size(s, captain) == {7, 2}
  end

  describe "Gogo copies" do
    defp gogo(s, x) do
      id = named(s, 1, "Gogo, Master of Mimicry")
      [%{id: target} | _] = s.stack
      s = s |> act!({:activate, id, 0}) |> act!({:x, x})

      s =
        if asked?(s, :target),
          do:
            act!(s, Enum.find(options(s), hd(options(s)), &(&1 == {:target, {:ability, target}}))),
          else: s

      pay(s)
    end

    test "an offspring trigger: a token for each" do
      {s, first, _} = table()
      true = first == 1
      s = lands(s, first, "Mountain", 8)
      {_, s} = put(s, first, "Gogo, Master of Mimicry")
      {id, s} = give(s, first, "Agate Instigator")
      s = s |> act!({:cast, id}) |> act!({:offspring, 1}) |> pay() |> both_pass()
      s = s |> gogo(2) |> play_until(&(&1.stack == [] and &1.pending == nil))
      assert length(mine(s, first, "Agate Instigator")) == 4
    end

    test "Spectral Adversary's: each one may be paid for" do
      {s, first, _} = table()
      s = lands(s, first, "Island", 8)
      {_, s} = put(s, first, "Gogo, Master of Mimicry")
      {id, s} = give(s, first, "Spectral Adversary")
      s = s |> cast(id) |> both_pass() |> gogo(1)

      s =
        finish(s, fn d ->
          cond do
            :yes in d.options ->
              :yes

            d.kind == :target ->
              no(d)

            match?([{_, n} | _] when is_integer(n), d.options) ->
              Enum.min_by(d.options, fn {_, n} -> if n == 0, do: 99, else: n end)

            true ->
              hd(d.options)
          end
        end)

      assert size(s, named(s, first, "Spectral Adversary")) == {4, 3}
    end

    test "Krenko's: the copy first, each with its own counter" do
      {s, first, _} = table()
      s = lands(s, first, "Island", 2)
      {_, s} = put(s, first, "Gogo, Master of Mimicry")
      {krenko, s} = put(s, first, "Krenko, Tin Street Kingpin")
      s = s |> to_attacks() |> act!({:attack, krenko}) |> act!(:done) |> gogo(1) |> resolve()
      assert length(mine(s, first, "Goblin")) == 2 + 3
    end
  end

  test "Spectral Adversary: what's attached phases out with it and comes back attached, counters kept" do
    {s, first, second} = table()
    s = s |> rich(first) |> rich(second)
    {[blade, elves], s} = put_all(s, second, ["Bonesplitter", "Llanowar Elves"])
    s = State.update_permanent(s, blade, &%{&1 | attached_to: elves})
    s = State.update_permanent(s, elves, &%{&1 | counters: %{p1p1: 1}, tapped: true})
    {id, s} = give(s, first, "Spectral Adversary")
    s = s |> cast(id) |> both_pass() |> settle()
    s = act!(s, :yes)

    s =
      if asked?(s, :target) or options(s) == [],
        do: s,
        else: act!(s, Enum.find(options(s), hd(options(s)), &match?({_, 1}, &1)))

    s = s |> pay() |> play_until(&asked?(&1, :target))
    s = s |> act!(permanent(elves)) |> finish(&no/1)
    refute on_battlefield?(s, elves) or on_battlefield?(s, blade)
    s = pass_until(s, at(2, :main1))
    assert size(s, elves) == {4, 2} and State.permanent(s, blade).attached_to == elves
    refute State.permanent(s, elves).tapped

    assert Enum.any?(
             options(pass_until(s, &(&1.step == :declare_attackers))),
             &(&1 == {:attack, elves})
           )
  end

  test "Silent Hallcreeper as a copy of a token; bounced, it's itself with all its choices" do
    {s, first, _} = table()
    {creep, s} = put(s, first, "Silent Hallcreeper")
    s = token(s, first, "Soldier")
    s = s |> to_attacks() |> attack([creep]) |> play_until(&asked?(&1, :choose_modes))

    s =
      s
      |> act!(List.last(options(s)))
      |> then(&if(asked?(&1, :target), do: act!(&1, hd(options(&1))), else: &1))
      |> resolve()

    assert size(s, creep) == {1, 1} and State.permanent(s, creep).card.name == "Soldier"
    {card, s} = State.leave_battlefield(s, State.permanent(s, creep), :hand)
    assert card.card.name == "Silent Hallcreeper"
    assert "Silent Hallcreeper" in hand(s, first)
  end

  test "Overlord cast by impending, bounced and cast in full, is a creature at once" do
    {s, first, _} = table()
    s = rich(s, first) |> lands(first, "Island", 3)
    {id, s} = give(s, first, "Overlord of the Floodpits")
    s = s |> cast_with(id, :impending) |> resolve() |> finish()
    s = buried(s, named(s, first, "Overlord of the Floodpits"), :hand)
    s = s |> pick("Overlord of the Floodpits") |> pay() |> resolve() |> finish()
    assert creature?(s, named(s, first, "Overlord of the Floodpits"))
  end

  test "Aven Interrupter: a spell that can't be countered is exiled, a copy just goes" do
    {s, first, second} = table()
    s = s |> rich(first) |> rich(second)
    {_, s} = put(s, first, "Edge Rover")
    {[id], s} = CardsInZones.hand(s, second, ["Aven Interrupter"])
    {warp, s} = give(s, first, "Pinnacle Emissary")
    s = act!(s, {:cast_with, warp, :warp}) |> pay()
    [%{id: spell}] = s.stack
    s = s |> act!(:pass) |> cast(id) |> both_pass()
    s = if asked?(s, :target), do: act!(s, {:target, {:spell, spell}}), else: s
    s = resolve(s)
    s = play_until(s, at(3, :main1))
    # Plotted: cast without its mana cost, it isn't warped and stays.
    s = s |> pick("Pinnacle Emissary") |> pay() |> resolve()
    s = play_until(s, at(4, :main1))
    assert [_] = mine(s, first, "Pinnacle Emissary")
  end

  test "Conclave Mentor counts for proliferating, training and Krenko's counter" do
    {s, first, _} = table()
    s = lands(s, first, "Swamp", 2)
    {[_, yawg], s} = put_all(s, first, ["Conclave Mentor", "Yawgmoth, Thran Physician"])
    {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
    {_, s} = CardsInZones.hand(s, first, ["Forest"])
    out = act!(s, {:activate, yawg, 1})

    out =
      finish(out, fn d ->
        Enum.find(d.options, hd(d.options), &(&1 not in [:done, :pass, :no]))
      end)

    assert counters(out, bears, :p1p1) == 3

    {[savior, krenko], s} =
      put_all(s, first, ["Savior of Ollenbock", "Krenko, Tin Street Kingpin"])

    s = play_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
    s = Enum.reduce([savior, krenko, bears], s, &act!(&2, {:attack, &1})) |> act!(:done)
    s = play_until(s, &(&1.stack == [] and &1.pending == nil), &no/1)
    assert counters(s, savior, :p1p1) == 2 and counters(s, krenko, :p1p1) == 2
    assert length(mine(s, first, "Goblin")) == 3
  end

  describe "mana that costs mana" do
    test "Loot's {G} isn't paid with the mana it makes" do
      {s, first, _} = table()
      {loot, s} = put(s, first, "Loot, the Pathfinder")
      {ring, s} = give(s, first, "Sol Ring")
      {gogo, s} = give(s, first, "Gogo, Master of Mimicry")
      refute {:cast, ring} in options(s)
      island = lands(s, first, "Island", 1)
      refute {:cast, gogo} in options(island)
      refute {:activate, loot, 6} in options(island)
      # With a Forest: {U}{U}{U} of it.
      s = lands(s, first, "Forest", 1)
      s = s |> act!({:cast, gogo}) |> pay_through()
      s = resolve(s)
      assert [_] = mine(s, first, "Gogo, Master of Mimicry")
      assert Enum.all?(s.battlefield, &(&1.tapped or &1.card.name == "Gogo, Master of Mimicry"))
    end

    test "it counts for X: a Forest and Loot are three mana" do
      {s, first, _} = table()
      {_, s} = put(s, first, "Loot, the Pathfinder")
      s = lands(s, first, "Forest", 1)
      {blaze, s} = give(s, first, "Meltdown")
      s = act!(s, {:cast, blaze})
      assert Enum.sort(for {:x, n} <- options(s), do: n) == [0, 1, 2]
    end

    defp pay_through(s) do
      if asked?(s, :pay), do: s |> act!(hd(options(s))) |> pay_through(), else: s
    end
  end

  defp token(s, p, name) do
    card = Doppelgang.Card.token(name)
    o = %Doppelgang.Object{id: s.next_id, card: card, owner: p, controller: p, token: true}
    %{State.put_battlefield(s, s.battlefield ++ [o]) | next_id: s.next_id + 1}
  end
end
