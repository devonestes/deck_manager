defmodule Doppelgang.RuleZonesCardsTest do
  # Copies, searches and cards revealed from a library.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Card, Characteristics, State}

  defp zone(s, p, zone), do: for(o <- Map.fetch!(State.player(s, p), zone), do: o.card.name)

  defp at_player(q),
    do: fn d -> Enum.find(d.options, hd(d.options), &(&1 == {:target, {:player, q}})) end

  defp yes(%{options: options}), do: if(:yes in options, do: :yes, else: hd(options))

  # Finds the cards of these names, in order.
  defp find(s, names) do
    Enum.reduce(names, s, fn name, s ->
      s = to_search(s)
      %{context: %{found: found}} = decision(s)
      act!(s, {:search, Enum.find(found, &(&1.card.name == name)).id})
    end)
  end

  defp to_search(s) do
    cond do
      s.pending == nil -> s |> act!(:pass) |> to_search()
      decision(s).kind == :search -> s
      true -> s |> act!(yes(decision(s))) |> to_search()
    end
  end

  describe "copies" do
    test "of a creature spell become tokens, but for what's said of them" do
      {s, first, _} = table()
      {_, s} = put(s, first, "Tawnos, the Toymaker")
      {beast, s} = give(s, first, "Blastoderm")
      s = s |> rich(first) |> cast(beast) |> finish(&yes/1)
      assert [copy, own] = Enum.sort_by(mine(s, first, "Blastoderm"), &(not &1.token))
      assert copy.token and :artifact in copy.card.types
      refute own.token or :artifact in own.card.types
    end

    test "of an instant, red now" do
      {s, first, second} = table()
      {growth, s} = give(s, first, "Lightning Bolt")
      {fork, s} = give(s, first, "Fork")
      s = s |> rich(first) |> cast(growth, [{:player, second}])
      [%{id: spell}] = s.stack
      s = s |> cast(fork, [{:spell, spell}]) |> finish()
      assert life(s, second) == 14
    end

    test "of the next instant or sorcery spell" do
      {s, first, second} = table()
      {shaman, s} = put(s, first, "Tzaangor Shaman")
      s = rich(s, first)
      s = s |> to_attacks() |> attack([shaman]) |> pass_until(at(3, :main2))
      before = life(s, second)
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> cast(bolt, [{:player, second}]) |> finish()
      assert life(s, second) == before - 6
    end

    test "made by another player: the caster's opponent, a spell's controller, a permanent's" do
      {s, first, second} = table()
      {_, s} = put(s, first, "Hive Mind")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> rich(first) |> cast(bolt, [{:player, second}])

      s =
        finish(s, fn d ->
          if d.player == second and {:target, {:player, first}} in d.options,
            do: {:target, {:player, first}},
            else: hd(d.options)
        end)

      assert {life(s, first), life(s, second)} == {17, 17}

      {s, first, second} = table()
      {theirs, s} = put(s, second, "Sol Ring")
      {mine, s} = put(s, first, "Sol Ring")
      {chain, s} = give(s, first, "Chain of Acid")
      s = s |> rich(first) |> cast(chain, [{:permanent, theirs}])

      s =
        finish(s, fn d ->
          Enum.find(
            d.options,
            yes(d),
            &(&1 == {:target, {:permanent, mine}} and d.player == second)
          )
        end)

      refute on_battlefield?(s, theirs) or on_battlefield?(s, mine)
    end

    test "of a card, three times" do
      {s, first, second} = table()
      {bolt, s} = in_graveyard(s, second, "Lightning Bolt")
      {deluge, s} = give(s, first, "Mnemonic Deluge")

      s = s |> rich(first) |> cast(deluge, [{:card, bolt}])

      s =
        finish(s, fn d ->
          Enum.find(
            d.options,
            hd(d.options),
            &(match?({:choose, _}, &1) or &1 == {:target, {:player, second}})
          )
        end)

      assert life(s, second) == 11
      assert "Mnemonic Deluge" in zone(s, first, :exile)
    end

    test "of equipped creature, not legendary, with haste" do
      {s, first, _} = table()
      {karador, s} = put(s, first, "Karador, Ghost Chieftain")
      {_, s} = put(s, first, "Helm of the Host", attached_to: karador)
      s = pass_until(s, &(&1.turn == 1 and &1.step == :declare_attackers))

      assert %{token: true} =
               token = Enum.find(mine(s, first, "Karador, Ghost Chieftain"), & &1.token)

      refute :legendary in token.card.supertypes
      assert Characteristics.has?(s, token, :haste)
    end

    test "of what entered, and not of itself" do
      {s, first, _} = table()
      {sarkhan, s} = put(s, first, "Sarkhan, Soul Aflame")
      {dragon, s} = give(s, first, "Shivan Dragon")
      s = s |> rich(first) |> cast(dragon) |> finish(&yes/1)
      assert %{card: %{name: "Sarkhan, Soul Aflame"} = card} = State.permanent(s, sarkhan)
      assert size(s, sarkhan) == {5, 5}
      assert :legendary in card.supertypes
    end

    test "of a creature card in a graveyard as it enters" do
      {s, first, second} = table()
      {_, s} = in_graveyard(s, second, "Serra Angel")
      {voq, s} = give(s, first, "Voq, Torchbearer")
      s = s |> rich(first) |> cast(voq)
      s = finish(s, fn d -> Enum.find(d.options, yes(d), &match?({:copy, _}, &1)) end)
      assert [%{id: id} = angel] = mine(s, first, "Serra Angel")
      assert Characteristics.has?(s, angel, :menace) and size(s, id) == {4, 4}
    end
  end

  describe "searches" do
    test "for a creature card with little power" do
      {s, first, _} = table()
      {_, s} = on_top(s, first, "Serra Angel")
      {_, s} = on_top(s, first, "Grizzly Bears")
      {recruiter, s} = give(s, first, "Imperial Recruiter")
      s = s |> rich(first) |> cast(recruiter) |> to_search()
      assert Enum.all?(decision(s).context.found, &(&1.card.power <= 2))
      s = s |> find(["Grizzly Bears"]) |> finish()
      assert "Grizzly Bears" in hand(s, first)
    end

    test "for cards that go on top, shuffled first, in the order found" do
      {s, first, _} = table()
      {_, s} = on_top(s, first, "Serra Angel")
      {_, s} = on_top(s, first, "Grizzly Bears")
      {dawn, s} = give(s, first, "Congregation at Dawn")
      s = s |> rich(first) |> cast(dawn) |> find(["Serra Angel", "Grizzly Bears"])

      s =
        finish(s, fn d ->
          if :fail_to_find in d.options, do: :fail_to_find, else: hd(d.options)
        end)

      assert ["Serra Angel", "Grizzly Bears" | _] = zone(s, first, :library)
    end

    test "for two cards, one here and the other there" do
      {s, first, _} = table()
      {_, s} = on_top(s, first, "Serra Angel")
      {_, s} = on_top(s, first, "Grizzly Bears")
      {orders, s} = give(s, first, "Jarad's Orders")
      s = s |> rich(first) |> cast(orders) |> find(["Serra Angel", "Grizzly Bears"]) |> finish()
      assert "Serra Angel" in hand(s, first)
      assert "Grizzly Bears" in graveyard(s, first)
    end

    test "of another player's library" do
      {s, first, second} = table()
      {_, s} = on_top(s, second, "Serra Angel")
      {extract, s} = give(s, first, "Extract")

      s =
        s
        |> rich(first)
        |> cast(extract, [{:player, second}])
        |> find(["Serra Angel"])
        |> finish()

      assert zone(s, second, :exile) == ["Serra Angel"]
    end

    test "for every card named as the spell countered" do
      {s, first, second} = table()
      {bolt, s} = give(s, first, "Lightning Bolt")
      {_, s} = in_graveyard(s, first, "Lightning Bolt")
      {_, s} = on_top(s, first, "Lightning Bolt")
      {quash, s} = give(s, second, "Quash")
      s = s |> rich(first) |> rich(second) |> cast(bolt, [{:player, second}]) |> act!(:pass)
      [%{id: spell}] = s.stack
      s = s |> cast(quash, [{:spell, spell}]) |> finish()
      assert zone(s, first, :exile) == List.duplicate("Lightning Bolt", 3)
      assert life(s, second) == 20
    end

    test "for every card of a name chosen as it resolves" do
      {s, first, second} = table()
      {_, s} = in_graveyard(s, second, "Serra Angel")
      {_, s} = in_graveyard(s, second, "Serra Angel")
      {memoricide, s} = give(s, first, "Memoricide")

      s =
        s
        |> rich(first)
        |> cast(memoricide, [{:player, second}])
        |> finish(fn d ->
          Enum.find(
            d.options,
            hd(d.options),
            &(&1 == {:choose, "Serra Angel"} or match?({:search, _}, &1))
          )
        end)

      assert zone(s, second, :exile) == ["Serra Angel", "Serra Angel"]
    end

    test "by the player it's said of" do
      {s, first, second} = table()
      {_, s} = on_top(s, second, "Forest")
      {favor, s} = give(s, first, "Fertilid's Favor")
      s = s |> rich(first) |> act!({:cast, favor}) |> act!({:target, {:player, second}})

      s =
        s
        |> act!(Enum.find(options(s), hd(options(s)), &(&1 in [:done, :no_target])))
        |> pay()
        |> to_search()

      assert decision(s).player == second
      s = s |> find(["Forest"]) |> finish()
      assert [%{tapped: true}] = mine(s, second, "Forest")
    end
  end

  describe "cards an opponent chooses among" do
    test "of three found, alike or not: the one chosen to the hand, the others to the graveyard" do
      {s, first, second} = table()
      {_, s} = on_top(s, first, "Serra Angel")
      {_, s} = on_top(s, first, "Serra Angel")
      {_, s} = on_top(s, first, "Grizzly Bears")
      {spell, s} = give(s, first, "Intuition")
      s = s |> rich(first) |> cast(spell, [{:player, second}])

      s =
        finish(s, fn d ->
          names =
            for o <- Map.get(d.context || %{}, :found, []), into: %{}, do: {o.id, o.card.name}

          Enum.find(d.options, hd(d.options), fn
            {:search, id} -> names[id] in ["Serra Angel", "Grizzly Bears"]
            _ -> false
          end)
        end)

      found = Enum.filter(hand(s, first), &(&1 in ["Serra Angel", "Grizzly Bears"]))
      gone = graveyard(s, first) -- ["Intuition"]
      assert length(found) == 1
      assert Enum.sort(found ++ gone) == ["Grizzly Bears", "Serra Angel", "Serra Angel"]
    end

    test "of four with different names" do
      {s, first, second} = table()
      {_, s} = on_top(s, first, "Serra Angel")
      {_, s} = on_top(s, first, "Serra Angel")
      {spell, s} = give(s, first, "Gifts Ungiven")
      s = s |> rich(first) |> cast(spell, [{:player, second}]) |> to_search_offer()
      %{options: options, context: context} = decision(s)
      one = Enum.find(context.found, &(&1.card.name == "Serra Angel"))
      assert {:search, one.id} in options
      s = act!(s, {:search, one.id})
      refute Enum.any?(decision(s).context.found, &(&1.card.name == "Serra Angel"))
    end
  end

  defp to_search_offer(s) do
    if s.pending == nil, do: s |> act!(:pass) |> to_search_offer(), else: s
  end

  describe "cards revealed" do
    test "until there's a creature card, put onto the battlefield, the rest shuffled in" do
      {s, first, second} = table()
      {bear, s} = put(s, second, "Grizzly Bears")
      {_, s} = on_top(s, second, "Serra Angel")
      {_, s} = on_top(s, second, "Lightning Bolt")
      {spell, s} = give(s, first, "Transmogrify")
      n = length(State.player(s, second).library)
      s = s |> rich(first) |> cast(spell, [{:permanent, bear}]) |> finish()
      assert [_] = mine(s, second, "Serra Angel")
      assert zone(s, second, :exile) == ["Grizzly Bears"]
      assert length(State.player(s, second).library) == n - 1
    end

    test "until there's a creature card, under the caster's control, the rest milled" do
      {s, first, second} = table()
      {_, s} = on_top(s, second, "Serra Angel")
      {_, s} = on_top(s, second, "Lightning Bolt")
      {spell, s} = give(s, first, "Telemin Performance")
      s = s |> rich(first) |> cast(spell, [{:player, second}]) |> finish()
      assert [%{owner: ^second}] = mine(s, first, "Serra Angel")
      assert graveyard(s, second) == ["Lightning Bolt"]
    end

    test "the top one: one way if it's a creature card, another otherwise" do
      for {name, where} <- [{"Grizzly Bears", :battlefield}, {"Lightning Bolt", :graveyard}] do
        {s, first, _} = table()
        {zoologist, s} = put(s, first, "Zoologist")
        {_, s} = on_top(s, first, name)
        s = s |> rich(first) |> activate(zoologist, 0) |> finish()

        if where == :battlefield,
          do: assert([_] = mine(s, first, name)),
          else: assert(graveyard(s, first) == [name])
      end
    end

    test "for the spell put on the bottom of its owner's library, one that's no land cast instead" do
      {s, first, second} = table()
      {_, s} = put(s, first, "Neera, Wild Mage")
      {_, s} = on_top(s, first, "Lightning Bolt")
      {_, s} = on_top(s, first, "Forest")
      {bear, s} = give(s, first, "Grizzly Bears")
      s = s |> rich(first) |> cast(bear)

      s =
        finish(s, fn d ->
          Enum.find(
            d.options,
            yes(d),
            &(match?({:choose, _}, &1) or &1 == {:target, {:player, second}})
          )
        end)

      assert life(s, second) == 17
      assert mine(s, first, "Grizzly Bears") == []
      assert Enum.sort(Enum.take(zone(s, first, :library), -2)) == ["Forest", "Grizzly Bears"]
    end

    test "the top one, onto the battlefield if it's cheap, else to the hand" do
      for {name, where} <- [{"Grizzly Bears", :battlefield}, {"Serra Angel", :hand}] do
        {s, first, _} = table()
        {reshaper, s} = put(s, first, "Matter Reshaper")
        {_, s} = on_top(s, first, name)
        s = s |> State.destroy(State.permanent(s, reshaper)) |> act!(:pass) |> finish(&yes/1)

        if where == :battlefield,
          do: assert([_] = mine(s, first, name)),
          else: assert(name in hand(s, first))
      end
    end

    test "the top one's mana value" do
      {s, first, _} = table()
      {_, s} = on_top(s, first, "Grizzly Bears")
      {signs, s} = give(s, first, "Interpret the Signs")
      before = length(hand(s, first)) - 1
      s = s |> rich(first) |> cast(signs)
      # Kept on top.
      s =
        finish(s, fn d ->
          Enum.max_by(d.options, &if(match?({:scry, _, _}, &1), do: length(elem(&1, 1)), else: 0))
        end)

      top =
        Enum.find_value(s.events, fn e ->
          with {:revealed_top, _, n} <- e, do: n, else: (_ -> nil)
        end)

      assert length(hand(s, first)) == before + top
    end

    test "the top one, may be, for each opponent's life" do
      {s, first, second} = table()
      {_, s} = put(s, first, "Baneful Omen")
      {_, s} = on_top(s, first, "Serra Angel")
      s = pass_until(s, &(&1.step == :end and &1.pending != nil))
      s = finish(s, &yes/1)
      assert life(s, second) == 15
      assert hd(zone(s, first, :library)) == "Serra Angel"
    end

    test "tapped and attacking, for one exiled" do
      {s, first, second} = table()
      {squad, s} = put(s, first, "Fireflux Squad")
      {bear, s} = put(s, first, "Grizzly Bears")
      {_, s} = on_top(s, first, "Serra Angel")
      s = to_attacks(s)
      {_, s} = on_top(s, first, "Serra Angel")
      s = s |> act!({:attack, squad}) |> act!({:attack, bear}) |> act!(:done)

      s =
        finish(s, fn d -> Enum.find(d.options, yes(d), &(&1 == {:target, {:permanent, bear}})) end)

      assert [%{tapped: true} = angel] = mine(s, first, "Serra Angel")
      assert angel.id in s.attackers
      assert zone(s, first, :exile) == ["Grizzly Bears"]
      assert life(s, second) == 20
    end

    test "each player's top one, a token for each that's no land, then each draws" do
      {s, first, second} = table()
      {_, s} = on_top(s, first, "Serra Angel")
      {_, s} = on_top(s, second, "Forest")
      {charge, s} = give(s, first, "Selvala's Charge")
      s = s |> rich(first) |> cast(charge) |> finish()
      assert [_] = mine(s, first, "Elephant")
      assert "Serra Angel" in hand(s, first) and "Forest" in hand(s, second)
    end

    test "of the hand, as many as they like" do
      {s, first, second} = table()
      {seer, s} = put(s, first, "Cinder Seer")
      {_, s} = give(s, first, "Lightning Bolt")
      {_, s} = give(s, first, "Shivan Dragon")
      s = s |> rich(first) |> act!({:activate, seer, 0})

      s =
        finish(s, fn d ->
          if d.kind in [:pay, :target],
            do: at_player(second).(d),
            else: Enum.find(d.options, hd(d.options), &match?({:choose, _}, &1))
        end)

      assert life(s, second) in 17..18
    end

    test "for a creature that has haste and is sacrificed" do
      {s, first, _} = table()
      {_, s} = put(s, first, "Killer Instinct")
      s = pass_until(s, &(&1.turn == 2 and &1.step == :end))
      {_, s} = on_top(s, first, "Serra Angel")
      s = pass_until(s, at(3, :draw))
      assert [angel] = mine(s, first, "Serra Angel")
      assert Characteristics.has?(s, angel, :haste)
      s = pass_until(s, &(&1.turn == 4))
      assert "Serra Angel" in graveyard(s, first)
      _ = Card
    end
  end
end
