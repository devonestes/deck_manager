defmodule Doppelgang.SetTmtTest do
  @moduledoc "Teenage Mutant Ninja Turtles: the rules its cards brought, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp ready(names \\ [], n \\ 3) do
    {s, me, them} = table()
    s = rich(s, me, n)
    {ids, s} = put_all(s, me, names)
    {s, me, them, ids}
  end

  defp at_permanent(id), do: {:target, {:permanent, id}}

  # Says yes to whatever may be done, and else takes the first option.
  defp yes(s), do: finish(s, fn d -> if(:yes in d.options, do: :yes, else: hd(d.options)) end)

  # Takes these answers as they come up, saying yes to the rest.
  defp choosing(s, wanted) do
    finish(s, fn d ->
      Enum.find(wanted, &(&1 in d.options)) ||
        if(:yes in d.options, do: :yes, else: hd(d.options))
    end)
  end

  defp play(s, me, name, wanted \\ []) do
    {id, s} = give(s, me, name)
    s |> act!({:cast, id}) |> choosing(wanted)
  end

  # The attack, and all that comes of it: the main phase after.
  defp hit(s, attacker, wanted \\ []), do: s |> attack([attacker]) |> onward(wanted)

  defp onward(s, wanted \\ []) do
    cond do
      s.step == :main2 and s.stack == [] and s.pending == nil ->
        s

      s.pending != nil ->
        answer = fn d ->
          Enum.find(wanted, &(&1 in d.options)) ||
            Enum.find([:yes, :no_blocks, :done], hd(d.options), &(&1 in d.options))
        end

        s |> act!(answer.(decision(s))) |> onward(wanted)

      true ->
        s |> act!(:pass) |> onward(wanted)
    end
  end

  defp tokens(s, p, subtype),
    do: for(o <- s.battlefield, o.token, o.controller == p, subtype in o.card.subtypes, do: o)

  defp attacks(s), do: pass_until(s, at(1, :declare_attackers))

  test "a Mutagen token puts a +1/+1 counter on a creature, as a sorcery" do
    {s, me, _, [bear]} = ready(["Ordinary Bear"])
    s = play(s, me, "Zoo Escapees")
    [zoo] = mine(s, me, "Zoo Escapees")
    s = State.destroy(s, State.permanent(s, zoo.id)) |> act!(:pass) |> finish()
    s = pass_until(s, at(1, :main2))
    [mutagen] = mine(s, me, "Mutagen")
    s = s |> activate(mutagen.id, 0) |> choosing([at_permanent(bear)])
    assert counters(s, bear, :p1p1) == 1
    assert mine(s, me, "Mutagen") == []
  end

  test "modular moves its counters to an artifact creature as it dies" do
    {s, me, _, [wall]} = ready(["Purple Dragon Punks"])
    s = play(s, me, "Arcbound Ravager")
    [%{id: ravager}] = mine(s, me, "Arcbound Ravager")
    assert size(s, ravager) == {1, 1}
    {art, s} = put(s, me, "Technodrome")
    s = activate(s, ravager, 0) |> choosing([{:sacrifice, art}])
    assert counters(s, ravager, :p1p1) == 2
    {art, s} = put(s, me, "Fugitive Droid")
    s = State.destroy(s, State.permanent(s, ravager)) |> act!(:pass) |> yes()
    assert counters(s, art, :p1p1) == 2
    assert counters(s, wall, :p1p1) == 0
  end

  test "graft moves a counter onto a creature that enters" do
    {s, me, _, []} = ready([], 5)
    s = play(s, me, "Cytoplast Manipulator")
    [%{id: graft}] = mine(s, me, "Cytoplast Manipulator")
    assert size(s, graft) == {2, 2}
    s = play(s, me, "Ordinary Bear")
    [bear] = mine(s, me, "Ordinary Bear")
    assert counters(s, bear.id, :p1p1) == 1 and counters(s, graft, :p1p1) == 1
  end

  test "Brilliance Unleashed returns an artifact as a 3/3 Robot with flying, a creature as it was" do
    for {name, robot?} <- [{"Turtle Van", true}, {"Technodrome", false}] do
      {s, me, them, []} = ready()
      {bear, s} = put(s, them, "Ordinary Bear")
      {_, s} = in_graveyard(s, me, name)
      s = play(s, me, "Brilliance Unleashed", [{:modes, [0, 1]}, at_permanent(bear)])
      [back] = mine(s, me, name)
      assert size(s, back.id) == {3, 3}
      assert has?(s, back.id, :flying) == robot?
      assert :robot in Characteristics.subtypes(s, back) == robot?
    end
  end

  test "Broadcast Takeover takes every artifact they have for the turn" do
    {s, me, them, []} = ready([], 4)
    {_, s} = put(s, them, "Technodrome")
    {_, s} = put(s, them, "Turtle Van", tapped: true)
    s = play(s, me, "Broadcast Takeover")
    [van] = mine(s, me, "Turtle Van")
    [drome] = mine(s, me, "Technodrome")
    assert not van.tapped and has?(s, drome.id, :haste)
    s = pass_until(s, &(&1.turn == 2))
    assert mine(s, me, "Turtle Van") == []
  end

  test "Conqueror's Flail: each colour among your permanents, and silence while it's worn" do
    {s, me, them, [flail, bear]} = ready(["Conqueror's Flail", "Ordinary Bear"])
    s = rich(s, them)
    {bolt, s} = give(s, them, "Manhole Missile")
    s = act!(s, :pass)
    assert {:cast, bolt} in options(s)
    s = act!(s, :pass) |> pass_until(at(1, :main2))
    s = activate(s, flail, 0) |> choosing([at_permanent(bear)])
    assert size(s, bear) == {5, 6}
    {_, s} = put(s, me, "Purple Dragon Punks")
    assert size(s, bear) == {6, 7}
    s = act!(s, :pass)
    refute {:cast, bolt} in options(s)
  end

  test "Courier of Comestibles makes a Food only if no card came" do
    {s, me, _, []} = ready()
    s = play(s, me, "Courier of Comestibles", [:fail_to_find])
    assert [_] = mine(s, me, "Food")
    {_, s} = on_top(s, me, "Everything Pizza")
    s = play(s, me, "Courier of Comestibles")
    assert [_] = mine(s, me, "Food")
    assert "Everything Pizza" in hand(s, me)
  end

  test "Dark Leo & Shredder: half their life with five Ninjas" do
    {s, me, them, [leo]} = ready(["Dark Leo & Shredder"])
    {_, s} = put_all(s, me, List.duplicate("Prehistoric Pet", 3))
    s = s |> attacks() |> hit(leo)
    assert [_] = tokens(s, me, :ninja)
    assert life(s, them) == div(19, 2)
  end

  test "Don & Raph: the next noncreature spell, and only that, has affinity for artifacts" do
    {s, me, _, [turtles, _, _]} =
      ready(["Don & Raph, Hard Science", "Turtle Van", "Turtle Van"], 0)

    s = s |> attacks() |> hit(turtles)
    s = lands(s, me, "Swamp", 5)
    {creature, s} = give(s, me, "Ordinary Bear")
    {spell, s} = give(s, me, "Shredder's Technique")
    refute {:cast, creature} in options(s)
    assert {:cast, spell} in options(s)
  end

  test "Karai puts the card into play only the turn her sneak cost was paid" do
    {s, me, _, [karai]} = ready(["Karai, Future of the Foot"])
    {_, s} = in_graveyard(s, me, "Ordinary Bear")
    s = s |> attacks() |> hit(karai)
    assert "Ordinary Bear" in hand(s, me)

    {s, me, _, [bear]} = ready(["Little Bear"], 4)
    {card, s} = give(s, me, "Karai, Future of the Foot")
    {_, s} = in_graveyard(s, me, "Ordinary Bear")
    s = s |> attacks() |> attack([bear])
    s = pass_until(s, &(&1.step == :declare_blockers and &1.priority == me))
    sneak = Enum.find(options(s), &match?({:cast_with, ^card, _}, &1))
    s = s |> act!(sneak) |> onward()
    assert [_] = mine(s, me, "Ordinary Bear")
  end

  test "Kitsune has two players exchange creatures" do
    {s, me, them, [mine]} = ready(["Little Bear"], 6)
    {theirs, s} = put(s, them, "Ordinary Bear")
    s = play(s, me, "Kitsune, Dragon's Daughter")
    assert State.permanent(s, mine).controller == them
    assert State.permanent(s, theirs).controller == me
  end

  test "Koya's creature stays away if she's paid for" do
    for {paid?, back} <- [{true, []}, {false, [:back]}] do
      {s, me, them, []} = ready([], 6)
      {bear, s} = put(s, them, "Ordinary Bear")
      s = play(s, me, "Koya, Death from Above", [at_permanent(bear)])
      refute on_battlefield?(s, bear)
      s = pass_until(s, at(1, :end)) |> rich(me, 6)

      s =
        finish(s, fn d ->
          cond do
            :no in d.options and not paid? -> :no
            :yes in d.options -> :yes
            true -> hd(d.options)
          end
        end)

      assert length(mine(s, them, "Ordinary Bear")) == length(back)
    end
  end

  test "Krang & Shredder exile a nonland card and cast it later for nothing" do
    {s, me, them, []} = ready([], 6)
    {_, s} = on_top(s, them, "Ordinary Bear")
    {_, s} = on_top(s, them, "Forest")
    s = play(s, me, "Krang & Shredder")
    assert length(State.player(s, them).exile) == 2
    {bear, s} = put(s, me, "Little Bear")
    s = State.destroy(s, State.permanent(s, bear))
    s = s |> pass_until(at(1, :end)) |> yes()
    assert [_] = mine(s, me, "Ordinary Bear")
  end

  test "Leatherhead gives up the hexproof counter to destroy an artifact" do
    {s, me, them, []} = ready()
    {van, s} = put(s, them, "Turtle Van")
    s = play(s, me, "Leatherhead, Swamp Stalker")
    [croc] = mine(s, me, "Leatherhead, Swamp Stalker")
    assert has?(s, croc.id, :hexproof)
    s = pass_until(s, at(3, :declare_attackers)) |> hit(croc.id)
    refute has?(s, croc.id, :hexproof)
    refute on_battlefield?(s, van)
  end

  test "Leonardo casts a small creature from the graveyard, with a finality counter" do
    {s, me, _, [_]} = ready(["Leonardo, Sewer Samurai"])
    {small, s} = in_graveyard(s, me, "Prehistoric Pet")
    {big, s} = in_graveyard(s, me, "Ordinary Bear")
    from = fn s, id -> Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == id)) end
    assert from.(s, big) == nil
    s = s |> act!(from.(s, small)) |> finish()
    [pet] = mine(s, me, "Prehistoric Pet")
    assert counters(s, pet.id, :finality) == 1
  end

  test "Madame Null pays life for counters" do
    {s, me, _, [_]} = ready(["Madame Null, Power Broker"])
    s = play(s, me, "Ordinary Bear")
    [bear] = mine(s, me, "Ordinary Bear")
    assert life(s, me) == 16 and size(s, bear.id) == {8, 9}
  end

  test "Manhole Missile puts a card away for another" do
    {s, me, them, []} = ready()
    {bear, s} = put(s, them, "Little Bear")
    {_, s} = give(s, me, "Little Bear")
    n = length(hand(s, me))
    s = play(s, me, "Manhole Missile", [at_permanent(bear)])
    refute on_battlefield?(s, bear)
    assert length(hand(s, me)) == n
  end

  test "Michelangelo puts a creature and a land from the hand onto the battlefield" do
    {s, me, _, [mikey]} = ready(["Michelangelo, Improviser"])
    {_, s} = give(s, me, "Ordinary Bear")
    {_, s} = give(s, me, "Northampton Farm")
    s = s |> attacks() |> hit(mikey)
    assert [_] = mine(s, me, "Ordinary Bear")
    assert Enum.any?(s.battlefield, &(&1.controller == me and :land in &1.card.types))
  end

  test "Mikey & Don: Mutants from the top of the library, with a counter" do
    {s, me, _, [_]} = ready(["Mikey & Don, Party Planners"], 6)
    {id, s} = on_top(s, me, "Zoo Escapees")
    refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == id))
    {id, s} = on_top(s, me, "Slithering Cryptid")
    top = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == id))
    s = s |> act!(top) |> finish()
    [cryptid] = mine(s, me, "Slithering Cryptid")
    assert counters(s, cryptid.id, :p1p1) == 1
  end

  test "Mondo Gecko becomes a colour and has hexproof from it" do
    {s, me, _, [gecko]} = ready(["Mondo Gecko"])
    {_, s} = give(s, me, "Little Bear")
    s = activate(s, gecko, 0) |> choosing([{:choose, :B}])
    o = State.permanent(s, gecko)
    assert Characteristics.colours(s, o) == [:B]
    assert Characteristics.hexproof_from?(s, o, Doppelgang.Card.get("Shredder's Technique"))
    refute Characteristics.hexproof_from?(s, o, Doppelgang.Card.get("Manhole Missile"))
  end

  test "Northampton Farm: one creature back, the others to hand" do
    {s, me, _, [farm, a, b]} = ready(["Northampton Farm", "Ordinary Bear", "Little Bear"])
    s = activate(s, farm, 1) |> choosing([at_permanent(a)])
    s = State.update_permanent(s, farm, &%{&1 | tapped: false})
    s = activate(s, farm, 1) |> choosing([at_permanent(b)])
    s = State.update_permanent(s, farm, &%{&1 | tapped: false})
    s = s |> rich(me) |> activate(farm, 2) |> finish()
    assert length(mine(s, me, "Ordinary Bear") ++ mine(s, me, "Little Bear")) == 1
    assert Enum.count(hand(s, me), &(&1 in ["Ordinary Bear", "Little Bear"])) == 1
  end

  test "Pain 101 brings the creature back tapped" do
    {s, me, _, [bear]} = ready(["Ordinary Bear"])
    s = play(s, me, "Pain 101", [at_permanent(bear)])
    assert has?(s, bear, :deathtouch)
    s = State.destroy(s, State.permanent(s, bear)) |> act!(:pass) |> finish()
    assert [%{tapped: true}] = mine(s, me, "Ordinary Bear")
  end

  test "Purple Dragon Punks' mana is for artifact spells and abilities" do
    {s, me, _, [_]} = ready(["Purple Dragon Punks"], 0)
    s = lands(s, me, "Forest", 1)
    {bear, s} = give(s, me, "Little Bear")
    {drome, s} = give(s, me, "Technodrome")
    refute {:cast, bear} in options(s)
    assert {:cast, drome} in options(s)
  end

  test "Raph & Mikey bring a creature in attacking" do
    {s, me, them, [raph]} = ready(["Raph & Mikey, Troublemakers"])
    {_, s} = on_top(s, me, "Ordinary Bear")
    {_, s} = on_top(s, me, "Forest")
    s = s |> attacks() |> hit(raph)
    assert [%{tapped: true}] = mine(s, me, "Ordinary Bear")
    assert life(s, them) == 20 - 7 - 4
  end

  test "Raphael, Most Attitude plays a card he exiled" do
    {s, me, _, [raph]} = ready(["Raphael, Most Attitude"], 6)
    {_, s} = on_top(s, me, "Ordinary Bear")
    s = play(s, me, "Little Bear")
    assert [%{id: card}] = State.player(s, me).exile
    s = s |> attacks() |> hit(raph)
    assert Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == card))
  end

  test "Raphael, Ninja Destroyer keeps the mana his wounds make" do
    {s, me, _, [raph]} = ready(["Raphael, Ninja Destroyer"], 2)
    s = play(s, me, "Manhole Missile", [at_permanent(raph)])
    assert State.player(s, me).mana[:R] == 3 or State.player(s, me).kept_mana[:R] == 3
    s = pass_until(s, at(1, :main2))
    assert State.player(s, me).mana[:R] == 3
  end

  test "Retro-Mutation leaves a 0/1 Turtle that can't attack" do
    {s, me, them, []} = ready()
    {bear, s} = put(s, them, "Ordinary Bear")
    s = State.add_counters(s, bear, :p1p1, 1, them)
    s = play(s, me, "Retro-Mutation", [at_permanent(bear)])
    o = State.permanent(s, bear)
    assert size(s, bear) == {1, 2}
    assert Characteristics.subtypes(s, o) == [:turtle]
    assert has?(s, bear, :cant_attack)
  end

  test "Shadowspear takes hexproof and indestructible away for the turn" do
    {s, me, them, [spear]} = ready(["Shadowspear"])
    {croc, s} = put(s, them, "Leatherhead, Swamp Stalker", counters: %{hexproof: 1})
    assert has?(s, croc, :hexproof)
    s = activate(s, spear, 0) |> finish()
    refute has?(s, croc, :hexproof)
    assert mine(s, me, "Shadowspear") != []
    s = pass_until(s, &(&1.turn == 2))
    assert has?(s, croc, :hexproof)
  end

  test "Shark Shredder attacks with what it takes from their graveyard" do
    {s, me, them, [shark]} = ready(["Shark Shredder, Killer Clone"])
    {_, s} = in_graveyard(s, them, "Ordinary Bear")
    s = s |> attacks() |> hit(shark)
    [bear] = mine(s, me, "Ordinary Bear")
    assert bear.tapped
    # First strike: the Bear is there for the second damage step.
    assert life(s, them) == 20 - 4 - 4
  end

  test "Shredder's Technique costs life for an enchantment, not for a creature" do
    for {name, life} <- [{"The Cloning of Shredder", 18}, {"Ordinary Bear", 20}] do
      {s, me, them, []} = ready()
      {it, s} = put(s, them, name)
      s = play(s, me, "Shredder's Technique", [at_permanent(it)])
      refute on_battlefield?(s, it)
      assert life(s, me) == life
    end
  end

  test "Splinter doubles the abilities of Ninjas" do
    {s, me, _, [_]} = ready(["Splinter, Radical Rat"], 6)
    {_, s} = put(s, me, "Dark Leo & Shredder")
    [leo] = mine(s, me, "Dark Leo & Shredder")
    s = s |> attacks() |> hit(leo.id)
    assert length(tokens(s, me, :ninja)) == 2
  end

  test "Sword of Sinew and Steel may take only the one" do
    {s, me, them, [sword, bear]} = ready(["Sword of Sinew and Steel", "Ordinary Bear"])
    {van, s} = put(s, them, "Turtle Van")
    s = activate(s, sword, 0) |> choosing([at_permanent(bear)])
    s = s |> attacks() |> hit(bear, [at_permanent(van)])
    refute on_battlefield?(s, van)
  end

  test "Tainted Treats feeds you for a small one only" do
    for {name, foods} <- [{"Ordinary Bear", 1}, {"Raph & Mikey, Troublemakers", 0}] do
      {s, me, them, []} = ready()
      {it, s} = put(s, them, name)
      s = play(s, me, "Tainted Treats", [at_permanent(it)])
      assert length(mine(s, me, "Food")) == foods
    end
  end

  test "The Cloning of Shredder: a Mutant copy now, and again with each chapter" do
    {s, me, _, []} = ready([], 5)
    {_, s} = in_graveyard(s, me, "Ordinary Bear")
    s = play(s, me, "The Cloning of Shredder")
    assert [bear] = mine(s, me, "Ordinary Bear")
    assert bear.token and :mutant in Characteristics.subtypes(s, bear)
    s = pass_until(s, at(3, :main1)) |> finish()
    assert length(mine(s, me, "Ordinary Bear")) == 2
  end

  test "The Last Ronin's Technique: tokens attack only if it was sneaked in" do
    {s, me, them, [bear]} = ready(["Ordinary Bear"], 4)
    {card, s} = give(s, me, "The Last Ronin's Technique")
    s = s |> attacks() |> attack([bear])
    s = pass_until(s, &(&1.step == :declare_blockers and &1.priority == me))
    sneak = Enum.find(options(s), &match?({:cast_with, ^card, _}, &1))
    s = s |> act!(sneak) |> onward()
    assert life(s, them) == 17
    assert Enum.count(s.battlefield, &(&1.token and &1.controller == me)) == 3
  end

  test "The Neutrinos blink a creature into the attack" do
    {s, me, them, [elves, bear]} = ready(["The Neutrinos", "Ordinary Bear"])
    s = s |> attacks() |> hit(elves, [at_permanent(bear)])
    [bear] = mine(s, me, "Ordinary Bear")
    assert bear.tapped
    assert life(s, them) == 20 - 3 - 4
  end

  test "The Ooze: a Mutagen for each counter on what left" do
    {s, me, _, [_, bear]} = ready(["The Ooze", "Ordinary Bear"])
    s = State.add_counters(s, bear, :p1p1, 3, me)
    s = State.destroy(s, State.permanent(s, bear)) |> act!(:pass) |> finish()
    assert length(mine(s, me, "Mutagen")) == 3
  end

  test "life equal to a target's mana value or power is the target's, not the source's" do
    parse = fn text ->
      {:ok, card, _} = Doppelgang.Oracle.parse(text)
      card
    end

    spell =
      parse.("Test {1}\nInstant\nDestroy target creature. You gain life equal to its mana value.")

    assert {:gain_life, {:amount, {:mana_value, 0}}, :you} in spell.spell.effects

    spell =
      parse.("Test {1}\nInstant\nDestroy target creature. You gain life equal to its power.")

    assert {:gain_life, {:amount, {:power, 0}}, :you} in spell.spell.effects
  end

  test "Trouble in Pairs: no extra turn, and a card for two attackers and for a second spell" do
    {s, me, them, []} = ready()
    {_, s} = put(s, them, "Trouble in Pairs")
    n = length(hand(s, them))
    s = play(s, me, "Little Bear")
    assert length(hand(s, them)) == n
    s = play(s, me, "Little Bear")
    assert length(hand(s, them)) == n + 1
    {[a, b], s} = put_all(s, me, ["Ordinary Bear", "Ordinary Bear"])
    s = s |> attacks() |> attack([a, b]) |> onward()
    assert length(hand(s, them)) == n + 2
    s = pass_until(%{s | extra_turns: [me]}, &(&1.turn == 2))
    assert s.active == them
  end

  test "South Wind Avatar gains the toughness of what died" do
    {s, me, _, [_, bear]} = ready(["South Wind Avatar", "Ordinary Bear"])
    s = State.destroy(s, State.permanent(s, bear)) |> act!(:pass) |> finish()
    assert life(s, me) == 25
  end

  test "Tokka & Rahzar hurt whoever pays less than a spell's mana value" do
    {s, me, them, [_]} = ready(["Tokka & Rahzar, Terrible Twos"])
    s = play(s, me, "Ordinary Bear")
    assert life(s, me) == 20 and life(s, them) == 20
    {card, s} = in_graveyard(s, me, "Ordinary Bear")
    {_, s} = State.move(s, me, :graveyard, card, :exile)
    [%{id: card}] = State.player(s, me).exile
    s = State.may_play(s, me, card, s.turn, :cast, :free)
    free = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == card))
    s = s |> act!(free) |> finish()
    assert life(s, me) == 17
  end

  test "Turtle Van doubles the counters of a Mutant that crewed it" do
    {s, me, _, [van, mutant]} = ready(["Turtle Van", "Crustacean Commando"])
    s = State.add_counters(s, mutant, :p1p1, 1, me)
    s = activate(s, van, 0) |> choosing([{:tap, mutant}])
    s = s |> attacks() |> hit(van)
    assert counters(s, mutant, :p1p1) == 4
  end

  test "Turtles in Time: whoever shuffles their hand away draws seven" do
    {s, me, them, [bear]} = ready(["Ordinary Bear"], 7)
    {_, s} = in_graveyard(s, them, "Little Bear")
    s = play(s, me, "Turtles in Time")
    refute on_battlefield?(s, bear)
    assert length(hand(s, me)) == 7 and length(hand(s, them)) == 7
    assert graveyard(s, them) == []
  end

  test "West Wind Avatar takes a token or a land" do
    {s, me, _, [avatar]} = ready(["West Wind Avatar"])
    {land, s} = put(s, me, "Forest")
    s = s |> attacks() |> hit(avatar, [{:sacrifice, land}, {:choose, land}])
    refute on_battlefield?(s, land)
    assert life(s, me) == 23
  end
end
