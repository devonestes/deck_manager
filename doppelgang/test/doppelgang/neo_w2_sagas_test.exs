defmodule Doppelgang.NeoW2SagasTest do
  # The Sagas of Kamigawa: Neon Dynasty that turn into creatures (714, 712.8): every chapter, and
  # the back face in play.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}
  alias Doppelgang.Agents.Rules

  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp the(s, p, name), do: hd(mine(s, p, name)).id

  # Passes until the stack is empty or something is asked.
  defp settle(s) do
    if s.pending != nil or s.stack == [], do: s, else: s |> act!(:pass) |> settle()
  end

  # The Saga cast at the table, its first chapter on the stack or asking for a target.
  defp cast_saga(name, setup \\ & &1) do
    {s, a, b} = table()
    s = setup.(%{s: s, a: a, b: b}) |> then(&if is_map_key(&1, :s), do: &1.s, else: &1)
    {card, s} = give(s, a, name)
    s = s |> rich(a) |> cast(card)
    s = s |> act!(:pass) |> act!(:pass)
    {s, a, b}
  end

  # The Saga already on the battlefield with `n` lore counters, as its controller's next precombat
  # main phase comes and chapter `n + 1` triggers.
  defp chapter(name, n, setup) do
    {s, a, b} = table()
    {saga, s} = put(s, a, name, counters: %{lore: n - 1})
    {ids, s} = setup.(s, a, b)
    s = pass_until(s, &(&1.turn == 3 and (&1.stack != [] or &1.pending != nil)))
    {s, a, b, Map.put(ids, :saga, saga)}
  end

  # The back face, from the last chapter.
  defp turned(front, back, setup \\ fn s, _, _ -> {%{}, s} end) do
    {s, a, b, ids} = chapter(front, 3, setup)
    s = settle(s)
    assert mine(s, a, front) == []
    {s, a, b, Map.put(ids, :back, the(s, a, back))}
  end

  describe "Behold the Unspeakable" do
    test "I: creatures you don't control now get -2/-0 until your next turn" do
      {s, a, b} =
        cast_saga("Behold the Unspeakable", fn %{s: s, a: a, b: b} ->
          {_, s} = put(s, b, "Grizzly Bears")
          {_, s} = put(s, a, "Grizzly Bears")
          s
        end)

      s = settle(s)
      theirs = the(s, b, "Grizzly Bears")
      assert size(s, theirs) == {0, 2}
      assert size(s, the(s, a, "Grizzly Bears")) == {2, 2}
      {later, s} = put(s, b, "Serra Angel")
      assert size(s, later) == {4, 4}
      s = pass_until(s, at(2, :main2))
      assert size(s, theirs) == {0, 2}
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep))
      assert size(s, theirs) == {2, 2}
    end

    test "II: draws four with one or fewer cards in hand, else scries 2 and draws two" do
      empty = fn s, a, _ -> {%{}, State.update_player(s, a, &%{&1 | hand: []})} end

      # (The draw step's card is the one in hand.)
      {s, a, _, _} = chapter("Behold the Unspeakable", 2, empty)
      s = settle(s)
      assert length(hand(s, a)) == 5

      {s, a, _, _} = chapter("Behold the Unspeakable", 2, fn s, _, _ -> {%{}, s} end)
      n = length(hand(s, a))
      s = settle(s)
      assert decision(s).kind == :scry
      s = s |> act!(hd(options(s))) |> settle()
      assert length(hand(s, a)) == n + 2
    end

    test "III: comes back as a flying, trampling Spirit as big as your hand" do
      {s, a, _, %{back: vision}} = turned("Behold the Unspeakable", "Vision of the Unspeakable")
      n = length(hand(s, a))
      assert size(s, vision) == {n, n}
      assert has?(s, vision, :flying) and has?(s, vision, :trample)
      o = State.permanent(s, vision)
      assert Characteristics.creature?(s, o) and :enchantment in Characteristics.types(s, o)
      assert Characteristics.colours(s, o) == [:U]
      # 202.3b: the front face's mana value.
      assert Doppelgang.Card.mana_value(o.card) == 5
      # 400.7: a new object.
      assert o.summoning_sick
    end

    test "with an empty hand the 0/0 dies" do
      {s, a, _, _} =
        chapter("Behold the Unspeakable", 3, fn s, _, _ -> {%{}, s} end)

      s = State.update_player(s, a, &%{&1 | hand: []})
      s = settle(s)
      assert mine(s, a, "Vision of the Unspeakable") == []
      assert "Behold the Unspeakable" in graveyard(s, a)
    end
  end

  describe "Hidetsugu Consumes All" do
    test "I: destroys everybody's nonland permanents with mana value 1 or less" do
      {s, a, b} =
        cast_saga("Hidetsugu Consumes All", fn %{s: s, a: a, b: b} ->
          {_, s} = put(s, b, "Llanowar Elves")
          {_, s} = put(s, a, "Llanowar Elves")
          {_, s} = put(s, b, "Grizzly Bears")
          {_, s} = put(s, b, "Grizzly Bears", token: true)
          s
        end)

      s = settle(s)
      assert mine(s, a, "Llanowar Elves") == [] and mine(s, b, "Llanowar Elves") == []
      # A token that's a copy has the mana value of what it copies (202.3).
      assert length(mine(s, b, "Grizzly Bears")) == 2
      assert length(mine(s, a, "Swamp")) == 3
    end

    test "II: exiles every graveyard" do
      {s, a, b, _} =
        chapter("Hidetsugu Consumes All", 2, fn s, a, b ->
          {_, s} = in_graveyard(s, a, "Shock")
          {_, s} = in_graveyard(s, b, "Shock")
          {%{}, s}
        end)

      s = settle(s)
      assert graveyard(s, a) == [] and graveyard(s, b) == []
      assert "Shock" in exiled(s, a) and "Shock" in exiled(s, b)
    end

    test "III: a 3/3 trampler that grows once for all the damage it deals at a time" do
      {s, _, b, %{back: vessel, bears: bears}} =
        turned("Hidetsugu Consumes All", "Vessel of the All-Consuming", fn s, _, b ->
          {bears, s} = put(s, b, "Grizzly Bears")
          {%{bears: bears}, s}
        end)

      assert Enum.sort(Characteristics.colours(s, State.permanent(s, vessel))) == [:B, :R]
      s = pass_until(s, &(&1.turn == 5 and &1.step == :declare_attackers))
      s = attack(s, [vessel])
      s = s |> block([{bears, vessel}])
      # 2 to the blocker and the rest to the player.
      s =
        finish_combat(s, fn options ->
          Enum.max_by(options, fn {:assign, l} -> Map.new(l)[{:player, b}] || 0 end)
        end)

      assert life(s, b) == 19
      assert size(s, vessel) == {4, 4}
    end

    test "a player it has dealt 10 damage this turn loses the game" do
      for {counters, lost} <- [{6, false}, {7, true}] do
        {s, a, b} = table()
        s = State.update_player(s, b, &%{&1 | life: 40})
        {saga, s} = put(s, a, "Hidetsugu Consumes All", counters: %{lore: 2})
        s = pass_until(s, &(&1.turn == 3 and &1.stack != [])) |> settle()
        refute on_battlefield?(s, saga)
        vessel = the(s, a, "Vessel of the All-Consuming")
        s = State.update_permanent(s, vessel, &%{&1 | counters: %{p1p1: counters}})
        s = pass_until(s, &(&1.turn == 5 and &1.step == :declare_attackers))
        s = s |> attack([vessel])

        s =
          pass_until(
            s,
            &((&1.pending != nil and decision(&1).kind == :order_triggers) or &1.step == :main2)
          )

        s = finish(s)
        assert s.result != nil == lost
      end
    end
  end

  describe "Inventive Iteration" do
    test "I: returns up to one creature or planeswalker" do
      {s, _, b} =
        cast_saga("Inventive Iteration", fn %{s: s, b: b} ->
          {_, s} = put(s, b, "Grizzly Bears")
          {_, s} = put(s, b, "Mind Stone")
          s
        end)

      bears = the(s, b, "Grizzly Bears")
      assert options(s) == [perm(bears), :no_target]
      s = s |> act!(perm(bears)) |> settle()
      assert "Grizzly Bears" in hand(s, b)
    end

    test "II: an artifact card from your graveyard, or a card if there's none" do
      {s, a, _, _} =
        chapter("Inventive Iteration", 2, fn s, a, _ ->
          {_, s} = in_graveyard(s, a, "Mind Stone")
          {_, s} = in_graveyard(s, a, "Shock")
          {%{}, s}
        end)

      n = length(hand(s, a))
      s = finish(s)
      assert "Mind Stone" in hand(s, a)
      assert length(hand(s, a)) == n + 1

      {s, a, _, _} =
        chapter("Inventive Iteration", 2, fn s, a, _ ->
          {_, s} = in_graveyard(s, a, "Shock")
          {%{}, s}
        end)

      s = finish(s)
      assert length(hand(s, a)) == n + 1
      assert graveyard(s, a) == ["Shock"]
    end

    test "III: opponents can't cast spells of the mana value of the one you cast, until your turn" do
      {s, a, b, _} =
        turned("Inventive Iteration", "Living Breakthrough", fn s, a, b ->
          s = s |> lands(a, "Mountain", 2) |> lands(b, "Mountain", 4)
          {%{}, State.update_player(s, b, &%{&1 | hand: []})}
        end)

      {bolt, s} = give(s, a, "Lightning Bolt")
      {theirs, s} = give(s, b, "Lightning Bolt")
      {two, s} = give(s, b, "Incinerate")
      s = cast(s, bolt, [{:player, b}])
      # Its ability is above the spell, and does nothing until it resolves.
      s = act!(s, :pass)
      assert {:cast, theirs} in options(s)
      s = act!(s, :pass)
      s = act!(s, :pass)
      refute {:cast, theirs} in options(s)
      assert {:cast, two} in options(s)
      s = settle(s)
      s = pass_until(s, at(4, :main1))
      refute {:cast, theirs} in options(s)
      s = pass_until(s, &(&1.turn == 5 and &1.step == :upkeep and &1.priority == b))
      assert {:cast, theirs} in options(s)
      assert life(s, b) == 17
    end
  end

  describe "Kumano Faces Kakkazan" do
    test "I: 1 damage to each opponent and each planeswalker they control" do
      {s, a, b} =
        cast_saga("Kumano Faces Kakkazan", fn %{s: s, a: a, b: b} ->
          {_, s} = put(s, b, "Grizzly Bears")
          {_, s} = put(s, b, "Narset, Parter of Veils", counters: %{loyalty: 3})
          {_, s} = put(s, a, "Narset, Parter of Veils", counters: %{loyalty: 3})
          s
        end)

      s = settle(s)
      assert life(s, b) == 19 and life(s, a) == 20
      assert counters(s, the(s, b, "Narset, Parter of Veils"), :loyalty) == 2
      assert counters(s, the(s, a, "Narset, Parter of Veils"), :loyalty) == 3
      assert mine(s, b, "Grizzly Bears") != []
    end

    test "II: only the next creature spell this turn enters with a counter" do
      {s, a, _, _} =
        chapter("Kumano Faces Kakkazan", 2, fn s, a, _ -> {%{}, rich(s, a)} end)

      s = settle(s)
      {one, s} = give(s, a, "Grizzly Bears")
      {two, s} = give(s, a, "Serra Angel")
      s = s |> cast(one) |> settle()
      s = s |> cast(two) |> settle()
      assert size(s, the(s, a, "Grizzly Bears")) == {3, 3}
      assert size(s, the(s, a, "Serra Angel")) == {4, 4}
    end

    test "III: what your sources damaged this turn is exiled instead of dying" do
      {s, a, b, %{bears: bears, giant: giant}} =
        turned("Kumano Faces Kakkazan", "Etching of Kumano", fn s, a, b ->
          {bears, s} = put(s, b, "Grizzly Bears")
          {giant, s} = put(s, b, "Serra Angel")
          {%{bears: bears, giant: giant}, s |> lands(a, "Mountain", 1) |> lands(a, "Swamp", 3)}
        end)

      etching = the(s, a, "Etching of Kumano")
      assert size(s, etching) == {2, 2} and has?(s, etching, :haste)
      {shock, s} = give(s, a, "Shock")
      s = s |> cast(shock, [{:permanent, bears}]) |> settle()
      assert exiled(s, b) == ["Grizzly Bears"]
      refute "Grizzly Bears" in graveyard(s, b)
      # The other wasn't dealt damage.
      {murder, s} = give(s, a, "Murder")
      s = s |> cast(murder, [{:permanent, giant}]) |> settle()
      assert "Serra Angel" in graveyard(s, b)
    end

    test "a creature it trades with is exiled, though both die at once" do
      {s, a, b, %{back: etching, bears: bears}} =
        turned("Kumano Faces Kakkazan", "Etching of Kumano", fn s, _, b ->
          {bears, s} = put(s, b, "Grizzly Bears")
          {%{bears: bears}, s}
        end)

      s = pass_until(s, &(&1.step == :declare_attackers))
      s = s |> attack([etching]) |> block([{bears, etching}]) |> finish_combat()
      assert exiled(s, b) == ["Grizzly Bears"]
      assert "Kumano Faces Kakkazan" in graveyard(s, a)
    end

    test "damage dealt by the opponent's own source doesn't count" do
      {s, _, b, %{bears: bears}} =
        turned("Kumano Faces Kakkazan", "Etching of Kumano", fn s, _, b ->
          {bears, s} = put(s, b, "Grizzly Bears")
          {%{bears: bears}, lands(s, b, "Mountain", 1)}
        end)

      {shock, s} = give(s, b, "Shock")
      s = s |> act!(:pass) |> cast(shock, [{:permanent, bears}]) |> settle()
      assert "Grizzly Bears" in graveyard(s, b)
    end
  end

  describe "Life of Toshiro Umezawa" do
    test "I and II: one of the three modes each time" do
      {s, a, b} =
        cast_saga("Life of Toshiro Umezawa", fn %{s: s, b: b} ->
          s |> put(b, "Llanowar Elves") |> elem(1)
        end)

      assert decision(s).kind == :choose_modes
      assert options(s) == [{:modes, [0]}, {:modes, [1]}, {:modes, [2]}]
      s = act!(s, {:modes, [1]})
      elves = the(s, b, "Llanowar Elves")
      assert targets(s) == [{:permanent, elves}]
      s = s |> act!(perm(elves)) |> settle()
      refute on_battlefield?(s, elves)

      # No creature to target now: only the life.
      s = pass_until(s, &(&1.turn == 3 and &1.pending != nil))
      assert options(s) == [{:modes, [2]}]
      s = s |> act!({:modes, [2]}) |> settle()
      assert life(s, a) == 22
      assert life(s, b) == 20
    end

    test "II: +2/+2 until end of turn" do
      {s, a, _, %{bears: bears}} =
        chapter("Life of Toshiro Umezawa", 2, fn s, a, _ ->
          {bears, s} = put(s, a, "Grizzly Bears")
          {%{bears: bears}, s}
        end)

      s = s |> act!({:modes, [0]}) |> act!(perm(bears)) |> settle()
      assert size(s, bears) == {4, 4}
      s = pass_until(s, at(4, :upkeep))
      assert size(s, bears) == {2, 2}
      assert life(s, a) == 20
    end

    test "III: black mana for 1 life, for instants and sorceries only" do
      {s, a, _, %{back: memory}} =
        turned("Life of Toshiro Umezawa", "Memory of Toshiro", fn s, a, b ->
          {_, s} = put(s, b, "Serra Angel")
          {%{}, lands(s, a, "Swamp", 2)}
        end)

      {murder, s} = give(s, a, "Murder")
      {creature, s} = give(s, a, "Gurmag Angler")
      # Summoning sick: a creature's {T} ability (302.6).
      refute {:cast, murder} in options(s)
      s = State.update_permanent(s, memory, &%{&1 | summoning_sick: false})
      assert {:cast, murder} in options(s)
      refute {:cast, creature} in options(s)
      n = life(s, a)
      s = s |> cast(murder, [targets(act!(s, {:cast, murder})) |> hd()]) |> settle()
      assert life(s, a) == n - 1
    end
  end

  describe "Teachings of the Kirin" do
    test "I: mills three and makes a 1/1 colourless Spirit" do
      {s, a, _} = cast_saga("Teachings of the Kirin")
      s = settle(s)
      assert length(graveyard(s, a)) == 3
      [spirit] = tokens(s, a)
      assert size(s, spirit.id) == {1, 1} and Characteristics.colours(s, spirit) == []
    end

    test "II: a +1/+1 counter on a creature you control" do
      {s, _, _, %{mine: mine, theirs: theirs}} =
        chapter("Teachings of the Kirin", 2, fn s, a, b ->
          {mine, s} = put(s, a, "Grizzly Bears")
          {theirs, s} = put(s, b, "Grizzly Bears")
          {%{mine: mine, theirs: theirs}, s}
        end)

      assert targets(s) == [{:permanent, mine}]
      s = s |> act!(perm(mine)) |> settle()
      assert size(s, mine) == {3, 3} and size(s, theirs) == {2, 2}
    end

    test "III: its attack exiles a creature card for a Spirit, or another card for a counter" do
      for {mode, card} <- [{0, "Grizzly Bears"}, {1, "Shock"}] do
        {s, a, b, %{back: orochi}} =
          turned("Teachings of the Kirin", "Kirin-Touched Orochi", fn s, _, b ->
            {_, s} = in_graveyard(s, b, "Grizzly Bears")
            {_, s} = in_graveyard(s, b, "Shock")
            {%{}, s}
          end)

        s = pass_until(s, &(&1.turn == 5 and &1.step == :declare_attackers))
        s = s |> act!({:attack, orochi}) |> act!(:done)
        s = act!(s, {:modes, [mode]})
        id = Enum.find_value(State.player(s, b).graveyard, &(&1.card.name == card && &1.id))
        assert {:card, id} in targets(s)

        # The other card there is for the other mode.
        other = if card == "Shock", do: "Grizzly Bears", else: "Shock"
        found = for {:card, t} <- targets(s), {_, z} = State.locate(s, t), do: {t, z}
        assert length(found) == length(targets(s))

        refute other in for(
                 {t, _} <- found,
                 o <- State.player(s, b).graveyard,
                 o.id == t,
                 do: o.card.name
               )

        s = s |> act!({:target, {:card, id}}) |> settle()

        s =
          if mode == 1 do
            # The counter's target is chosen once the card is exiled (603.12).
            assert exiled(s, b) == [card]
            assert targets(s) == [{:permanent, orochi}]
            s |> act!(perm(orochi)) |> settle()
          else
            s
          end

        assert exiled(s, b) == [card]
        assert size(s, orochi) == if(mode == 1, do: {2, 2}, else: {1, 1})
        assert length(tokens(s, a)) == if(mode == 0, do: 1, else: 0)
      end
    end
  end

  describe "The Dragon-Kami Reborn" do
    test "I: gains 2 life, exiles one of three face down; the rest go under in any order" do
      {s, a, b} =
        cast_saga("The Dragon-Kami Reborn", fn %{s: s, a: a} ->
          {_, s} = on_top(s, a, "Shivan Dragon")
          {_, s} = on_top(s, a, "Shock")
          {_, s} = on_top(s, a, "Grizzly Bears")
          s
        end)

      s = settle(s)
      assert life(s, a) == 22
      assert decision(s).kind == :dig and length(options(s)) == 3
      dragon = Enum.find(decision(s).context.cards, &(&1.card.name == "Shivan Dragon")).id
      s = act!(s, {:take, [dragon]})
      assert decision(s).kind == :order_bottom
      s = s |> act!(hd(options(s))) |> settle()
      [o] = State.player(s, a).exile
      assert o.card.name == "Shivan Dragon" and o.counters == %{hatching: 1}
      # 406.3: its owner may look at it, and nobody else.
      assert [%{card: %{name: "Shivan Dragon"}}] = Doppelgang.view(s, a).players[a].exile
      refute match?([%{card: %{name: "Shivan Dragon"}}], Doppelgang.view(s, b).players[a].exile)
      library = for o <- State.player(s, a).library, do: o.card.name
      assert Enum.sort(Enum.take(library, -2)) == ["Grizzly Bears", "Shock"]
    end

    test "III: as the Egg or a Dragon dies, a creature spell from among those hatching, free" do
      {s, a, _, %{back: egg, dragon: dragon}} =
        turned("The Dragon-Kami Reborn", "Dragon-Kami's Egg", fn s, a, _ ->
          {dragon, s} = put(s, a, "Shivan Dragon")
          {%{dragon: dragon}, lands(s, a, "Swamp", 6)}
        end)

      s =
        for {name, counters} <- [
              {"Serra Angel", %{hatching: 1}},
              {"Shock", %{hatching: 1}},
              {"Gurmag Angler", %{hatching: 1}},
              {"Grizzly Bears", %{}}
            ],
            reduce: s do
          s ->
            {id, s} = in_graveyard(s, a, name)
            {o, s} = State.move(s, a, :graveyard, id, :exile)
            State.update_card(s, o.id, &%{&1 | counters: counters})
        end

      assert size(s, egg) == {0, 1}
      {murder, s} = give(s, a, "Murder")
      s = s |> cast(murder, [{:permanent, dragon}]) |> settle()
      assert decision(s).kind == :cast_among

      names =
        for {:choose, id} <- options(s),
            do: hd(for(o <- State.player(s, a).exile, o.id == id, do: o.card.name))

      assert Enum.sort(names) == ["Gurmag Angler", "Serra Angel"]
      s = s |> act!(hd(options(s))) |> settle()
      assert length(mine(s, a, "Serra Angel") ++ mine(s, a, "Gurmag Angler")) == 1

      # The Egg's own death too; the player may decline.
      {murder, s} = give(s, a, "Murder")
      s = s |> cast(murder, [{:permanent, egg}]) |> settle()
      assert decision(s).kind == :cast_among and length(options(s)) == 2
      s = s |> act!(:done) |> settle()
      assert length(mine(s, a, "Serra Angel") ++ mine(s, a, "Gurmag Angler")) == 1
    end
  end

  describe "The Fall of Lord Konda" do
    test "I: exiles a creature of theirs with mana value 4 or more" do
      {s, _, b} =
        cast_saga("The Fall of Lord Konda", fn %{s: s, a: a, b: b} ->
          {_, s} = put(s, b, "Serra Angel")
          {_, s} = put(s, b, "Grizzly Bears")
          {_, s} = put(s, a, "Shivan Dragon")
          {_, s} = put(s, b, "Shivan Dragon")
          {_, s} = put(s, b, "Serra Angel", token: true)
          s
        end)

      giants = for o <- mine(s, b, "Serra Angel"), do: {:permanent, o.id}
      djinn = {:permanent, the(s, b, "Shivan Dragon")}
      assert Enum.sort(targets(s)) == Enum.sort([djinn | giants])
      s = s |> act!({:target, djinn}) |> settle()
      assert exiled(s, b) == ["Shivan Dragon"]
    end

    test "II: every permanent goes back to its owner, for good" do
      {s, a, b, ids} =
        chapter("The Fall of Lord Konda", 2, fn s, a, b ->
          {stolen, s} = put(s, a, "Serra Angel", owner: b)
          {lent, s} = put(s, b, "Grizzly Bears", owner: a)
          {own, s} = put(s, b, "Mind Stone")
          {%{stolen: stolen, lent: lent, own: own}, s}
        end)

      s = settle(s)
      assert State.permanent(s, ids.stolen).controller == b
      assert State.permanent(s, ids.lent).controller == a
      assert State.permanent(s, ids.own).controller == b
      s = pass_until(s, at(4, :main1))
      assert State.permanent(s, ids.stolen).controller == b
    end

    test "III: a 1/3 defender that draws a card as it dies" do
      {s, a, _, %{back: fragment}} =
        turned("The Fall of Lord Konda", "Fragment of Konda", fn s, a, _ ->
          {%{}, lands(s, a, "Swamp", 3)}
        end)

      assert size(s, fragment) == {1, 3} and has?(s, fragment, :defender)
      n = length(hand(s, a))
      {murder, s} = give(s, a, "Murder")
      s = s |> cast(murder, [{:permanent, fragment}]) |> settle()
      assert length(hand(s, a)) == n + 1
      assert "The Fall of Lord Konda" in graveyard(s, a)
    end
  end

  describe "The Kami War" do
    test "I: exiles a nonland permanent an opponent controls" do
      {s, _, b} =
        cast_saga("The Kami War", fn %{s: s, a: a, b: b} ->
          {_, s} = put(s, b, "Mind Stone")
          {_, s} = put(s, b, "Island")
          {_, s} = put(s, a, "Grizzly Bears")
          s
        end)

      stone = the(s, b, "Mind Stone")
      assert targets(s) == [{:permanent, stone}]
      s = s |> act!(perm(stone)) |> settle()
      assert exiled(s, b) == ["Mind Stone"]
    end

    test "II: returns another nonland permanent, and the opponent discards even with none" do
      {s, _, b, %{saga: saga, bears: bears}} =
        chapter("The Kami War", 2, fn s, _, b ->
          {bears, s} = put(s, b, "Grizzly Bears")
          {%{bears: bears}, s}
        end)

      assert options(s) == [perm(bears), :no_target]
      refute {:permanent, saga} in targets(s)
      n = length(hand(s, b))
      s = s |> act!(:no_target) |> finish()
      assert length(hand(s, b)) == n - 1
      assert on_battlefield?(s, bears)
    end

    test "III: O-Kagachi, all colours; the defender chooses the card it takes back" do
      {s, a, b, %{back: kagachi}} =
        turned("The Kami War", "O-Kagachi Made Manifest", fn s, a, _ ->
          {_, s} = in_graveyard(s, a, "Shock")
          {_, s} = in_graveyard(s, a, "Shivan Dragon")
          {_, s} = in_graveyard(s, a, "Island")
          {%{}, s}
        end)

      assert length(Characteristics.colours(s, State.permanent(s, kagachi))) == 5
      s = pass_until(s, &(&1.turn == 5 and &1.step == :declare_attackers))
      s = s |> act!({:attack, kagachi}) |> act!(:done) |> settle()
      d = decision(s)
      assert d.player == b and length(d.options) == 2
      dragon = Enum.find(d.context.cards, &(&1.card.name == "Shivan Dragon")).id
      shock = Enum.find(d.context.cards, &(&1.card.name == "Shock")).id
      # The bot gives back what costs least.
      assert {{:take, [^shock]}, _} = Rules.choose(Doppelgang.view(s, b), d, Rules.init(b, []))
      s = s |> act!({:take, [dragon]}) |> settle()
      assert "Shivan Dragon" in hand(s, a)
      assert size(s, kagachi) == {12, 6}
    end
  end

  describe "The Long Reach of Night" do
    test "I, II: the opponent sacrifices a creature unless they discard a card" do
      for answer <- [:yes, :no] do
        {s, _, b} =
          cast_saga("The Long Reach of Night", fn %{s: s, b: b} ->
            s |> put(b, "Grizzly Bears") |> elem(1)
          end)

        s = settle(s)
        d = decision(s)
        assert d.kind == :may and d.player == b
        n = length(hand(s, b))
        s = s |> act!(answer) |> finish()
        assert length(hand(s, b)) == if(answer == :yes, do: n - 1, else: n)
        assert length(mine(s, b, "Grizzly Bears")) == if(answer == :yes, do: 1, else: 0)
      end
    end

    test "with no hand they sacrifice" do
      {s, _, b, _} =
        chapter("The Long Reach of Night", 2, fn s, _, b ->
          {_, s} = put(s, b, "Grizzly Bears")
          {%{}, s}
        end)

      s = State.update_player(s, b, &%{&1 | hand: []})
      s = finish(s)
      assert mine(s, b, "Grizzly Bears") == []
    end

    test "III: a 0/4 menace that gets +X/+0 for the creature cards in their graveyard" do
      {s, _, b, %{back: animus}} =
        turned("The Long Reach of Night", "Animus of Night's Reach", fn s, a, b ->
          {_, s} = in_graveyard(s, b, "Grizzly Bears")
          {_, s} = in_graveyard(s, b, "Serra Angel")
          {_, s} = in_graveyard(s, b, "Shock")
          {_, s} = in_graveyard(s, a, "Serra Angel")
          {%{}, s}
        end)

      assert size(s, animus) == {0, 4} and has?(s, animus, :menace)
      s = pass_until(s, &(&1.turn == 5 and &1.step == :declare_attackers))
      s = s |> attack([animus]) |> settle()
      assert size(s, animus) == {2, 4}
      s = finish_combat(s)
      assert life(s, b) == 18
    end
  end

  describe "Tribute to Horobi" do
    test "I, II: a black 1/1 Rat Rogue for the opponent" do
      {s, a, b} = cast_saga("Tribute to Horobi")
      s = settle(s)
      [rat] = tokens(s, b)
      assert rat.owner == b and size(s, rat.id) == {1, 1}
      assert Characteristics.subtypes(s, rat) |> Enum.sort() == [:rat, :rogue]
      assert tokens(s, a) == []
      s = s |> pass_until(&(&1.turn == 3 and &1.stack != [])) |> settle()
      assert length(tokens(s, b)) == 2
    end

    test "III: takes every Rat token as it enters, and eats creatures for cards" do
      {s, a, b} = cast_saga("Tribute to Horobi")
      s = settle(s)
      {card, s} = put(s, b, "Typhoid Rats")
      s = s |> pass_until(&(&1.turn == 5 and &1.stack != [])) |> settle()
      echo = the(s, a, "Echo of Death's Wail")
      assert size(s, echo) == {3, 3} and has?(s, echo, :flying)
      assert length(tokens(s, a)) == 2 and tokens(s, b) == []
      # Only tokens.
      assert State.permanent(s, card).controller == b

      s = pass_until(s, &(&1.step == :declare_attackers))
      n = length(hand(s, a))
      s = s |> act!({:attack, echo}) |> act!(:done) |> settle()
      assert decision(s).kind == :may
      s = act!(s, :yes)
      refute {:sacrifice, echo} in options(s)
      s = s |> act!(hd(options(s))) |> settle()
      assert length(hand(s, a)) == n + 1 and length(tokens(s, a)) == 1
    end
  end
end
