defmodule Doppelgang.VintageAuditR4SpellsTest do
  # The Vintage Cube's modal spells, removal and hand attack, against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{MadeUp, State}

  defp player(p), do: {:target, {:player, p}}
  defp permanent(id), do: {:target, {:permanent, id}}
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp yes(d), do: if(:yes in d.options, do: :yes, else: hd(d.options))
  defp hold(s, p, names), do: Enum.reduce(names, s, &(&2 |> give(p, &1) |> elem(1)))

  # The top of the stack resolves, as far as the first choice.
  defp both_pass(s), do: s |> act!(:pass) |> act!(:pass)

  defp empty_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})

  describe "Deep-Cavern Bat" do
    test "you may decline; the card comes back when the Bat is stolen and dies" do
      {s, first, second} = table()
      s = s |> rich(first) |> empty_hand(second) |> hold(second, ["Time Walk", "Forest"])
      {bat, s} = give(s, first, "Deep-Cavern Bat")
      s = s |> cast(bat) |> both_pass() |> act!(player(second)) |> both_pass()
      declined = s |> act!(:no) |> resolve()
      assert Enum.sort(hand(declined, second)) == ["Forest", "Time Walk"]

      s = s |> act!(:yes) |> finish()
      assert exiled(s, second) == ["Time Walk"]
      [%{id: id}] = mine(s, first, "Deep-Cavern Bat")
      s = State.update_permanent(s, id, &%{&1 | controller: second})
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> cast(bolt, [permanent(id)] |> Enum.map(&elem(&1, 1))) |> resolve()
      assert "Time Walk" in hand(s, second)
    end
  end

  test "Tidehollow Sculler must exile a card, and only a nonland one" do
    {s, first, second} = table()

    s =
      s |> rich(first) |> empty_hand(second) |> hold(second, ["Time Walk", "Sol Ring", "Forest"])

    {card, s} = give(s, first, "Tidehollow Sculler")
    s = s |> cast(card) |> both_pass() |> act!(player(second)) |> both_pass()
    assert decision(s).player == first
    assert length(options(s)) == 2 and Enum.all?(options(s), &match?({:choose, _}, &1))
  end

  describe "Mystic Confluence" do
    test "doesn't resolve if its only target is gone: no cards" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {bears, s} = put(s, second, "Grizzly Bears")
      {spell, s} = give(s, first, "Mystic Confluence")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = cast_choosing(s, spell, [{:modes, [3, 6, 7]}, permanent(bears)])
      before = length(hand(s, first))
      s = s |> act!(:pass) |> cast(bolt, [{:permanent, bears}]) |> resolve()
      assert length(hand(s, first)) == before
      assert "Mystic Confluence" in graveyard(s, first)
    end

    test "one legal target left: that one, and the card" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {[a, b], s} = put_all(s, second, ["Grizzly Bears", "Llanowar Elves"])
      {spell, s} = give(s, first, "Mystic Confluence")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = cast_choosing(s, spell, [{:modes, [3, 4, 6]}, permanent(a), permanent(b)])
      before = length(hand(s, first))
      s = s |> act!(:pass) |> cast(bolt, [{:permanent, a}]) |> resolve()
      assert length(hand(s, first)) == before + 1
      refute on_battlefield?(s, b)
    end

    test "a spell whose controller pays {3} once isn't countered by a single mode; twice needs {6}" do
      {s, first, second} = table()
      s = s |> lands(first, "Forest", 6) |> rich(second)
      {bears, s} = give(s, first, "Grizzly Bears")
      {spell, s} = give(s, second, "Mystic Confluence")
      s = s |> cast(bears) |> act!(:pass)
      target = {:target, {:spell, hd(s.stack).id}}
      pays = fn d -> Enum.find(d.options, &(&1 not in [:decline, :no])) end

      one = s |> cast_choosing(spell, [{:modes, [0, 6, 7]}, target]) |> finish(pays)
      assert [_] = mine(one, first, "Grizzly Bears")

      two = s |> cast_choosing(spell, [{:modes, [0, 1, 6]}, target, target]) |> finish(pays)
      assert mine(two, first, "Grizzly Bears") == []
    end
  end

  describe "Fiery Confluence" do
    test "each mode is damage of its own: a 1/1 dies to it only after all of it, prowess or not" do
      {s, first, second} = table()
      s = rich(s, first)
      {[bears, giant], s} = put_all(s, second, ["Grizzly Bears", "Giant Spider"])
      {mine, s} = put(s, first, "Grizzly Bears")
      {spell, s} = give(s, first, "Fiery Confluence")
      s = s |> cast_choosing(spell, [{:modes, [0, 1, 3]}]) |> resolve()
      refute on_battlefield?(s, bears) or on_battlefield?(s, mine)
      assert State.permanent(s, giant).damage == 2
      assert life(s, second) == 18 and life(s, first) == 20
    end

    test "with its only target gone nothing happens; the same artifact may be chosen twice" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {mite, s} = put(s, second, "Haywire Mite")
      {spell, s} = give(s, first, "Fiery Confluence")
      twice = cast_choosing(s, spell, [{:modes, [3, 6, 7]}, permanent(mite), permanent(mite)])
      assert twice |> resolve() |> life(second) == 20
      {ring, s} = put(s, second, "Sol Ring")
      s = cast_choosing(s, spell, [{:modes, [3, 4, 6]}, permanent(mite)])
      s = s |> act!(:pass)
      # Exiles something in response, itself the cost.
      s = s |> activate(mite, 0, [permanent(ring)]) |> finish()
      # The Mite's 2 life and no damage.
      assert life(s, second) == 22
    end
  end

  describe "Flame of Anor" do
    test "two modes stay chosen though the Wizard leaves; the target of one gone, the other happens" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {wizard, s} = put(s, first, "Faerie Seer")
      {bears, s} = put(s, second, "Grizzly Bears")
      {spell, s} = give(s, first, "Flame of Anor")
      {bolt, s} = give(s, second, "Lightning Bolt")
      {bolt2, s} = give(s, second, "Lightning Bolt")
      s = cast_choosing(s, spell, [{:modes, [0, 2]}, player(first), permanent(bears)])
      before = length(hand(s, first))
      s = s |> act!(:pass) |> cast(bolt, [{:permanent, wizard}]) |> act!(:pass) |> act!(:pass)
      s = s |> act!(:pass) |> cast(bolt2, [{:permanent, bears}]) |> resolve()
      assert length(hand(s, first)) == before + 2
    end
  end

  describe "ward and magecraft" do
    test "Sedgemoor Witch: 3 life or it's countered; not for less than 3 life; not for its controller" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {witch, s} = put(s, second, "Sedgemoor Witch")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = cast(s, bolt, [{:permanent, witch}])
      assert length(s.stack) == 2
      s = both_pass(s)
      paid = s |> act!(:yes) |> resolve()
      assert life(paid, first) == 17 and not on_battlefield?(paid, witch)
      declined = s |> act!(:no) |> resolve()
      assert life(declined, first) == 20 and on_battlefield?(declined, witch)

      # Their own spell makes a Pest, and no ward.
      {growth, s} = give(declined, second, "Giant Growth")
      s = s |> act!(:pass) |> cast(growth, [{:permanent, witch}])
      assert length(s.stack) == 2
      s = resolve(s)
      assert [pest] = mine(s, second, "Pest")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> pass_until(&(&1.priority == first)) |> cast(bolt, [{:permanent, pest.id}])
      assert s |> resolve() |> life(second) == 21
    end

    test "Witherbloom Apprentice: each spell, copies too; not creatures or the opponent's" do
      {s, first, second} = table()
      s = s |> rich(first, 5) |> rich(second)
      {_, s} = put(s, first, "Witherbloom Apprentice")
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> cast(bears) |> resolve()
      assert life(s, second) == 20
      {ritual, s} = give(s, first, "Brain Freeze")
      s = s |> cast(ritual, [{:player, second}])
      s = finish(s)
      # Cast, and a storm copy for the Bears.
      assert life(s, second) == 18 and life(s, first) == 22
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> act!(:pass) |> cast(bolt, [{:player, first}]) |> resolve()
      assert life(s, first) == 19 and life(s, second) == 18
    end
  end

  test "Tarfire is a Goblin card, kindred its card type, whatever zone it's in" do
    {s, first, second} = table()
    s = rich(s, first)
    {goyf, s} = put(s, first, "Nethergoyf")
    {fire, s} = give(s, first, "Tarfire")
    s = s |> cast(fire, [{:player, second}]) |> resolve()
    assert life(s, second) == 18
    # Kindred and instant.
    assert size(s, goyf) == {2, 3}
  end

  test "Stern Scolding: power or toughness 2 or less, creature spells only" do
    {s, first, second} = table()
    s = s |> rich(first, 5) |> lands(second, "Island", 2)

    for {name, legal} <- [
          {"Grizzly Bears", true},
          {"Serra Angel", false},
          {"Birds of Paradise", true},
          # 0/4, and 4/1.
          {"Concealing Curtains", true},
          {"Lightning Bolt", false}
        ] do
      {card, s} = give(s, first, name)
      {scolding, s} = give(s, second, "Stern Scolding")
      s = cast(s, card, if(name == "Lightning Bolt", do: [{:player, second}], else: []))
      s = act!(s, :pass)
      assert {:cast, scolding} in options(s) == legal, name

      if legal do
        s = s |> cast(scolding, [{:spell, hd(s.stack).id}]) |> resolve()
        assert name in graveyard(s, first)
      end
    end
  end

  describe "Fatal Push" do
    test "any creature is a target; 2 or less dies, 4 or less with revolt, a token's leaving counting" do
      {s, first, second} = table()
      s = rich(s, first)

      {[bears, giant, serra], s} =
        put_all(s, second, ["Grizzly Bears", "Giant Spider", "Serra Angel"])

      {push, s} = give(s, first, "Fatal Push")
      cast = fn s, id -> s |> cast(push, [{:permanent, id}]) |> resolve() end
      refute s |> cast.(bears) |> on_battlefield?(bears)
      assert s |> cast.(giant) |> on_battlefield?(giant)
      assert s |> cast.(serra) |> on_battlefield?(serra)

      # A Treasure sacrificed for mana.
      {_, treasured} = MadeUp.into(s, first, :battlefield, Doppelgang.Card.token("Treasure"))
      [%{id: treasure}] = mine(treasured, first, "Treasure")
      treasured = State.update_permanent(treasured, treasure, &%{&1 | token: true})
      treasured = act!(treasured, {:activate, treasure, 0})
      refute treasured |> cast.(giant) |> on_battlefield?(giant)
      assert treasured |> cast.(serra) |> on_battlefield?(serra)
    end

    test "a permanent the opponent lost isn't revolt; one in response is" do
      {s, first, second} = table()
      s = rich(s, first)
      {[giant, bears], s} = put_all(s, second, ["Giant Spider", "Grizzly Bears"])
      {bolt, s} = give(s, first, "Lightning Bolt")
      {push, s} = give(s, first, "Fatal Push")
      s = s |> cast(bolt, [{:permanent, bears}]) |> resolve()
      assert s |> cast(push, [{:permanent, giant}]) |> resolve() |> on_battlefield?(giant)

      {safekeeper, s} = put(s, first, "Sylvan Safekeeper")
      s = cast(s, push, [{:permanent, giant}])
      land = hd(mine(s, first, "Plains")).id
      s = act!(s, {:activate, safekeeper, 0})
      s = s |> act!(permanent(safekeeper)) |> act!({:sacrifice, land}) |> resolve()
      refute on_battlefield?(s, giant)
    end
  end

  test "Damnation: indestructible stays, regeneration doesn't help" do
    {s, first, second} = table()
    s = rich(s, first)
    {bears, s} = put(s, second, "Grizzly Bears")
    s = %{s | effects: [%{object: bears, shield: :regenerate} | s.effects]}
    {myr, s} = put(s, second, "Darksteel Myr")
    {spell, s} = give(s, first, "Damnation")
    s = s |> cast(spell) |> resolve()
    refute on_battlefield?(s, bears)
    assert on_battlefield?(s, myr)
  end

  describe "Winds of Abandon" do
    test "overloaded, one search for each creature exiled, tapped; hexproof is no help; yours stay" do
      deck = List.duplicate("Forest", 60)
      {s, first, second} = start([deck, deck])
      s = s |> pass_until(at(1, :main1)) |> rich(first)
      {[a, b, c], s} = put_all(s, second, ["Grizzly Bears", "Hexdrinker", "Llanowar Elves"])
      s = State.update_permanent(s, b, &%{&1 | counters: %{level: 8}})
      {mine, s} = put(s, first, "Grizzly Bears")
      {spell, s} = give(s, first, "Winds of Abandon")
      before = length(State.player(s, second).library)
      s = s |> cast_with(spell, :overload) |> finish()
      refute Enum.any?([a, b, c], &on_battlefield?(s, &1))
      assert on_battlefield?(s, mine)
      found = mine(s, second, "Forest")
      assert length(found) == 3 and Enum.all?(found, & &1.tapped)
      assert length(State.player(s, second).library) == before - 3
    end

    test "its target's controller searches, for a basic only" do
      {s, first, second} = table()
      s = rich(s, first)
      {bears, s} = put(s, second, "Grizzly Bears")
      {mine, s} = put(s, first, "Grizzly Bears")
      {spell, s} = give(s, first, "Winds of Abandon")
      refute permanent(mine) in options(act!(s, {:cast, spell}))
      s = s |> cast(spell, [{:permanent, bears}]) |> both_pass()
      assert decision(s).player == second
      s = finish(s)
      assert exiled(s, second) == ["Grizzly Bears"]
      assert [%{tapped: true}] = mine(s, second, "Plains")
    end
  end

  describe "Boomerang Basics" do
    test "a card only for a permanent you controlled, though another owns it" do
      {s, first, second} = table()
      s = rich(s, first)
      {theirs, s} = put(s, second, "Grizzly Bears")
      {stolen, s} = put(s, second, "Giant Spider")
      s = State.update_permanent(s, stolen, &%{&1 | controller: first})
      {spell, s} = give(s, first, "Boomerang Basics")
      n = length(hand(s, first))

      one = s |> cast(spell, [{:permanent, theirs}]) |> resolve()
      assert length(hand(one, first)) == n - 1
      two = s |> cast(spell, [{:permanent, stolen}]) |> resolve()
      assert length(hand(two, first)) == n
      assert "Giant Spider" in hand(two, second)
      land = hd(mine(s, first, "Plains")).id
      refute permanent(land) in options(act!(s, {:cast, spell}))
    end
  end

  describe "Sunfall" do
    test "incubate as many as were exiled, tokens too; {2} makes a creature of that size" do
      {s, first, second} = table()
      s = rich(s, first)
      {_, s} = put_all(s, second, ["Grizzly Bears", "Darksteel Myr"])
      {_, s} = put(s, first, "Grizzly Bears")
      {spell, s} = give(s, first, "Sunfall")
      s = s |> cast(spell) |> resolve()
      assert [%{id: id}] = mine(s, first, "Incubator")
      assert counters(s, id, :p1p1) == 3
      refute Doppelgang.Characteristics.creature?(s, State.permanent(s, id))
      s = s |> activate(id, 0) |> resolve()
      assert size(s, id) == {3, 3}
      types = Doppelgang.Characteristics.types(s, State.permanent(s, id))
      assert Enum.sort(types) == [:artifact, :creature]
    end

    test "with no creatures, an Incubator with no counters" do
      {s, first, _} = table()
      s = rich(s, first)
      {spell, s} = give(s, first, "Sunfall")
      s = s |> cast(spell) |> resolve()
      assert [%{id: id}] = mine(s, first, "Incubator")
      assert counters(s, id, :p1p1) == 0
      # Transformed, it dies of its toughness.
      s = s |> activate(id, 0) |> resolve()
      refute on_battlefield?(s, id)
    end
  end

  describe "Crop Rotation" do
    test "needs a land to sacrifice, and finds any land, untapped" do
      {s, first, _} = table()
      {spell, s} = give(s, first, "Crop Rotation")
      {elves, s} = put(s, first, "Llanowar Elves")
      refute {:cast, spell} in options(s)
      {_, s} = on_top(s, first, "Tolarian Academy")
      s = lands(s, first, "Forest", 1)
      [%{id: forest}] = mine(s, first, "Forest")
      s = act!(s, {:cast, spell})
      # The Forest can be tapped for the mana and then sacrificed.
      s = finish_paying(s, elves, forest)
      assert mine(s, first, "Forest") == []

      s =
        finish(s, fn d ->
          Enum.find(d.options, fn
            {:search, id} ->
              Enum.any?(d.context.found, &(&1.id == id and &1.card.name == "Tolarian Academy"))

            _ ->
              false
          end) || hd(d.options)
        end)

      assert [%{tapped: false}] = mine(s, first, "Tolarian Academy")
    end

    defp finish_paying(s, elves, forest) do
      case decision(s) do
        %{kind: :sacrifice} ->
          s |> act!({:sacrifice, forest}) |> finish_paying(elves, forest)

        %{kind: :pay, options: options} ->
          option =
            Enum.find(options, &match?({:pay, _}, &1)) ||
              Enum.find(options, &match?({:activate, ^elves, _}, &1)) || hd(options)

          s |> act!(option) |> finish_paying(elves, forest)

        _ ->
          s
      end
    end
  end

  describe "Green Sun's Zenith" do
    test "a green creature card of X or less; then back into the library, or the graveyard countered" do
      {s, first, second} = table()
      s = s |> lands(first, "Forest", 4) |> rich(second)

      s =
        for(
          n <- [
            "Serra Angel",
            "Quakestrider Ceratops",
            "Baloth Prime",
            "Grizzly Bears",
            "Nadu, Winged Wisdom",
            "Sowing Mycospawn",
            "Giant Growth"
          ],
          do: n
        )
        |> Enum.reduce(s, &(&2 |> on_top(first, &1) |> elem(1)))

      {spell, s} = give(s, first, "Green Sun's Zenith")
      cast = s |> act!({:cast, spell}) |> act!({:x, 3}) |> pay()
      s = both_pass(cast)
      found = for c <- decision(s).context.found, do: c.card.name
      # Mycospawn has devoid, and costs 4 as Baloth Prime does.
      assert Enum.sort(found) == ["Grizzly Bears", "Nadu, Winged Wisdom"]
      done = s |> act!(hd(options(s))) |> finish()
      assert graveyard(done, first) == []
      assert Enum.any?(State.player(done, first).library, &(&1.card.name == "Green Sun's Zenith"))
      failed = s |> act!(:fail_to_find) |> finish()

      assert Enum.any?(
               State.player(failed, first).library,
               &(&1.card.name == "Green Sun's Zenith")
             )

      {counterspell, s} = give(cast, second, "Counterspell")
      s = s |> act!(:pass) |> cast(counterspell, [{:spell, hd(s.stack).id}]) |> resolve()
      assert graveyard(s, first) == ["Green Sun's Zenith"]
    end
  end

  describe "Baubles" do
    test "used in your own upkeep, the card comes in the next turn's upkeep, once" do
      for name <- ["Urza's Bauble", "Mishra's Bauble"] do
        {s, first, second} = start()
        {bauble, s} = put(s, first, name)
        n = length(hand(s, first))
        s = s |> activate(bauble, 0, [player(second)]) |> resolve()
        s = pass_until(s, at(1, :main1))
        assert length(hand(s, first)) == n
        s = pass_until(s, at(2, :draw))
        assert length(hand(s, first)) == n + 1
      end
    end
  end

  test "Revealing Eye: nothing discarded, nothing drawn" do
    {s, first, second} = table()
    s = s |> rich(first) |> empty_hand(second) |> hold(second, ["Time Walk", "Forest"])
    {id, s} = put(s, first, "Concealing Curtains")
    refute {:attack, id} in options(s)
    s = s |> activate(id, 0) |> both_pass() |> act!(player(second)) |> both_pass()
    s = s |> act!(:no) |> resolve()
    assert Enum.sort(hand(s, second)) == ["Forest", "Time Walk"]
    assert decision(s).kind == :priority
  end

  test "Cloak and Dagger: their creature or your own? Only the chosen opponent's" do
    {s, first, second} = table()
    s = s |> rich(first) |> empty_hand(second) |> hold(second, ["Time Walk"])
    {mine, s} = put(s, first, "Grizzly Bears")
    {bears, s} = put(s, second, "Grizzly Bears")
    {card, s} = give(s, first, "Cloak and Dagger, Entwined")
    s = s |> cast(card) |> both_pass() |> act!(player(second))
    refute permanent(mine) in options(s)
    s = s |> act!(permanent(bears)) |> both_pass()
    # Declining exiles neither.
    declined = s |> act!(:no) |> resolve()
    assert on_battlefield?(declined, bears) and hand(declined, second) == ["Time Walk"]
    _ = yes(decision(s))
  end
end
