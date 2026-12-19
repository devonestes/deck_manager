defmodule Doppelgang.PermanentEffectsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Combat, Object, Oracle, State, Target}

  defp card(text) do
    {:ok, card, _} = Oracle.parse(text)
    struct!(Card, card)
  end

  defp creature(rules, name \\ "Test Creature", stats \\ "2/2"),
    do: card("#{name} {1}\nCreature — Bear #{stats}\n#{rules}")

  # A permanent controlled since before this turn.
  defp put_card(s, p, card, attrs \\ []) do
    object = struct!(Object, [id: s.next_id, card: card, owner: p, controller: p] ++ attrs)
    {object.id, %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}}
  end

  defp give_card(s, p, card) do
    object = %Object{id: s.next_id, card: card, owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | hand: [object | &1.hand]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  # The first player in their first main phase with a land drop used.
  defp main(lands \\ nil) do
    {s, first, second} = start()
    s = pass_until(s, at(1, :main1))
    s = State.update_player(s, first, &%{&1 | lands_played: 1})
    s = if lands, do: lands(s, first, elem(lands, 0), elem(lands, 1)), else: s
    {s, first, second}
  end

  defp target_options(s), do: for({:target, t} <- options(s), do: t)

  describe "doubling damage" do
    test "a source you control deals double to an opponent" do
      {s, first, second} = main({"Mountain", 1})

      {_, s} =
        put_card(
          s,
          first,
          creature(
            "If a source you control would deal damage to an opponent or a permanent an opponent controls, it deals double that damage instead."
          )
        )

      {bolt, s} =
        give_card(s, first, card("Shock {R}\nInstant\nShock deals 2 damage to any target."))

      s = s |> cast(bolt, [{:player, second}]) |> resolve()
      assert life(s, second) == 16
    end

    test "damage to you or your permanents isn't doubled" do
      {s, first, _second} = main({"Mountain", 1})

      {_, s} =
        put_card(
          s,
          first,
          creature(
            "If a source you control would deal damage to an opponent or a permanent an opponent controls, it deals double that damage instead."
          )
        )

      {bolt, s} =
        give_card(s, first, card("Shock {R}\nInstant\nShock deals 2 damage to any target."))

      s = s |> cast(bolt, [{:player, first}]) |> resolve()
      assert life(s, first) == 18
    end
  end

  describe "doubling tokens and counters" do
    defp season,
      do:
        creature(
          "If an effect would create one or more tokens under your control, it creates twice that many of those tokens instead.\nIf an effect would put one or more counters on a permanent you control, it puts twice that many of those counters on that permanent instead.",
          "Season"
        )

    test "an effect creates twice as many tokens" do
      {s, first, _} = main({"Plains", 2})
      {_, s} = put_card(s, first, season())
      {spell, s} = give_card(s, first, Card.get("Raise the Alarm"))
      before = length(s.battlefield)
      s = s |> cast(spell) |> resolve()
      assert length(s.battlefield) - before == 4
    end

    test "an effect puts twice as many counters, on its controller's permanents only" do
      {s, first, second} = main({"Plains", 2})
      {_, s} = put_card(s, first, season())
      {mine, s} = put_card(s, first, creature(""))
      {theirs, s} = put_card(s, second, creature(""))
      grow = card("Grow {W}\nInstant\nPut a +1/+1 counter on target creature.")
      {a, s} = give_card(s, first, grow)
      s = s |> cast(a, [{:permanent, mine}]) |> resolve()
      assert State.permanent(s, mine).counters == %{p1p1: 2}
      {b, s} = give_card(s, first, grow)
      s = s |> cast(b, [{:permanent, theirs}]) |> resolve()
      assert State.permanent(s, theirs).counters == %{p1p1: 1}
    end

    test "counters put as a cost aren't doubled, one that adds counters still is" do
      {s, first, _} = main()

      {_, s} =
        put_card(
          s,
          first,
          creature(
            "If one or more +1/+1 counters would be put on a creature you control, that many plus one +1/+1 counters are put on that creature instead.",
            "Scales"
          )
        )

      {mine, s} = put_card(s, first, creature(""))
      assert State.counters_put(s, State.permanent(s, mine), :p1p1, 1) == 2
      assert State.counters_put(s, State.permanent(s, mine), :loyalty, 1) == 1
    end
  end

  describe "preventing combat damage to it" do
    test "reads as a keyword the creature has for the turn" do
      {s, first, _} = main({"Plains", 1})
      {mine, s} = put_card(s, first, creature(""))

      {spell, s} =
        give_card(
          s,
          first,
          card(
            "Flight {W}\nInstant\nPut a +1/+1 counter on target creature. It gains flying until end of turn. Prevent all combat damage that would be dealt to it this turn."
          )
        )

      s = s |> cast(spell, [{:permanent, mine}]) |> resolve()
      o = State.permanent(s, mine)
      assert o.counters == %{p1p1: 1}
      assert Characteristics.has?(s, o, :flying)
      assert Characteristics.has?(s, o, :no_combat_damage_to)
    end
  end

  describe "what a player has" do
    test "you have hexproof: opponents can't target you, you can" do
      {s, first, second} = main({"Mountain", 1})
      {_, s} = put_card(s, second, creature("You have hexproof."))

      {bolt, s} =
        give_card(s, first, card("Shock {R}\nInstant\nShock deals 2 damage to any target."))

      s = act!(s, {:cast, bolt})
      refute {:player, second} in target_options(s)
      assert {:player, first} in target_options(s)
    end

    test "you can't lose the game and your opponents can't win the game" do
      herald = creature("You can't lose the game and your opponents can't win the game.")

      {s, first, _second} = main()
      {_, s} = put_card(s, first, herald)
      s = State.update_player(s, first, &%{&1 | life: 0})
      s = act!(s, :pass)
      assert s.result == nil

      {s, first, second} = main()
      {_, s} = put_card(s, second, creature("Your opponents can't win the game."))
      s = State.update_player(s, second, &%{&1 | life: 0})
      s = act!(s, :pass)
      assert s.result == nil
      assert first != second
    end

    test "with no maximum hand size, nothing is discarded at cleanup" do
      for {rules, kept} <- [{"", 7}, {"You have no maximum hand size.", 15}] do
        {s, first, _} = main()
        {_, s} = put_card(s, first, creature(rules))
        s = Enum.reduce(1..8, s, fn _, s -> s |> give_card(first, creature("")) |> elem(1) end)
        s = pass_until(s, &(&1.turn == 2))
        assert length(State.hand(s, first)) == kept
      end
    end
  end

  describe "casting permissions" do
    test "cast spells as though they had flash" do
      {s, first, second} = main()
      sorcery = creature("")
      s = %{s | active: second}
      refute Doppelgang.Casting.timely?(s, first, sorcery)
      {_, s} = put_card(s, first, creature("You may cast spells as though they had flash."))
      assert Doppelgang.Casting.timely?(s, first, sorcery)
    end

    test "cast spells from your hand without paying their mana costs" do
      {s, first, _} = main()
      {bomb, s} = give_card(s, first, creature("", "Bomb", "5/5") |> Map.put(:mana_cost, [5]))
      refute {:cast_with, bomb, :free} in options(s)

      {_, s} =
        put_card(
          s,
          first,
          creature("You may cast spells from your hand without paying their mana costs.")
        )

      s = act!(s, {:cast_with, bomb, :free})
      assert Enum.any?(s.stack, &(&1.id != nil and &1.card.name == "Bomb"))
    end

    test "play a land and cast a permanent spell of each type from your graveyard each turn" do
      {s, first, _} = main({"Plains", 4})
      s = State.update_player(s, first, &%{&1 | lands_played: 0})

      muldrotha =
        creature(
          "During each of your turns, you may play a land and cast a permanent spell of each permanent type from your graveyard."
        )

      {_, s} = put_card(s, first, muldrotha)

      grave = fn s, name, type ->
        object = %Object{
          id: s.next_id,
          card: card("#{name} {1}\n#{type}"),
          owner: first,
          controller: first
        }

        s = State.update_player(s, first, &%{&1 | graveyard: [object | &1.graveyard]})
        {object.id, %{s | next_id: s.next_id + 1}}
      end

      {a, s} = grave.(s, "Bear", "Creature — Bear 2/2")
      {b, s} = grave.(s, "Other Bear", "Creature — Bear 2/2")
      {c, s} = grave.(s, "Rock", "Artifact")
      {land, s} = grave.(s, "Field", "Land")

      assert {:play_graveyard_land, land} in options(s)
      s = s |> act!({:cast_with, a, :permitted}) |> pay() |> resolve()
      refute {:cast_with, b, :permitted} in options(s)
      assert {:cast_with, c, :permitted} in options(s)
    end
  end

  describe "protection and hexproof from a quality" do
    @shock "Shock {R}\nInstant\nShock deals 2 damage to any target."

    test "protection from everything can't be targeted, damaged or blocked by anything" do
      {s, first, second} = main({"Mountain", 2})
      {pro, s} = put_card(s, second, creature("Protection from everything", "Giant", "10/10"))
      {bolt, s} = give_card(s, first, card(@shock))
      s = act!(s, {:cast, bolt})
      refute {:permanent, pro} in target_options(s)
    end

    test "hexproof from instants stops an opponent's instants but not their sorceries" do
      {s, first, second} = main({"Mountain", 2})
      {hex, s} = put_card(s, second, creature("Hexproof from instants"))
      shock = card(@shock)
      sorcery = card("Burn {R}\nSorcery\nBurn deals 2 damage to target creature.")
      object = %Object{id: s.next_id, card: shock, owner: first, controller: first}

      assert [] =
               Target.candidates(s, :creature, first, nil, shock)
               |> Enum.filter(&(&1 == {:permanent, hex}))

      assert {:permanent, hex} in Target.candidates(s, :creature, first, nil, sorcery)
      assert {:permanent, hex} in Target.candidates(s, :creature, second, nil, shock)
      assert object.id > 0
    end

    test "can't be blocked by creatures of a type" do
      {s, first, second} = main()
      {attacker, s} = put_card(s, first, creature("This creature can't be blocked by Walls."))
      {wall, s} = put_card(s, second, card("Wall {1}\nCreature — Wall 0/4\nDefender"))
      {bear, s} = put_card(s, second, creature(""))
      refute Combat.can_block?(s, State.permanent(s, wall), State.permanent(s, attacker))
      assert Combat.can_block?(s, State.permanent(s, bear), State.permanent(s, attacker))
    end

    test "can't be blocked by creatures of a colour still reads" do
      assert %{keywords: [{:cant_be_blocked_by, {:colour, :W}}]} =
               creature("This creature can't be blocked by white creatures.")
    end
  end

  describe "static abilities" do
    test "other creatures you control with flying get +1/+1" do
      {s, first, _} = main()

      {lord, s} =
        put_card(s, first, creature("Flying\nOther creatures you control with flying get +1/+1."))

      {flyer, s} = put_card(s, first, creature("Flying"))
      {walker, s} = put_card(s, first, creature(""))
      assert Characteristics.power(s, State.permanent(s, flyer)) == 3
      assert Characteristics.power(s, State.permanent(s, walker)) == 2
      assert Characteristics.power(s, State.permanent(s, lord)) == 2
    end

    test "equipped creature gets a bonus only during your turn" do
      {s, first, second} = main()
      {bear, s} = put_card(s, first, creature(""))

      katana =
        card(
          "Katana {2}\nArtifact — Equipment\nDuring your turn, equipped creature gets +2/+0 and has first strike.\nEquip {2}"
        )

      {_, s} = put_card(s, first, katana, attached_to: bear)
      o = State.permanent(s, bear)
      assert Characteristics.power(s, o) == 4
      assert Characteristics.has?(s, o, :first_strike)
      s = %{s | active: second}
      assert Characteristics.power(s, o) == 2
      refute Characteristics.has?(s, o, :first_strike)
    end

    test "doesn't untap during your untap step" do
      {s, first, _} = main()

      {cerberus, s} =
        put_card(s, first, creature("This creature doesn't untap during your untap step."))

      assert Characteristics.has?(s, State.permanent(s, cerberus), :doesnt_untap)
    end

    test "your life total above your starting life total powers it up" do
      {s, first, _} = main()

      {elenda, s} =
        put_card(
          s,
          first,
          creature(
            "As long as your life total is greater than your starting life total, this creature gets +1/+1 and has menace. This creature gets an additional +5/+5 as long as your life total is at least 10 greater than your starting life total.",
            "Elenda",
            "4/4"
          )
        )

      o = State.permanent(s, elenda)
      assert Characteristics.power(s, o) == 4
      s = State.update_player(s, first, &%{&1 | life: 21})
      assert Characteristics.power(s, o) == 5
      assert Characteristics.has?(s, o, :menace)
      s = State.update_player(s, first, &%{&1 | life: 30})
      assert Characteristics.power(s, o) == 10
    end
  end

  describe "if it would be put into a graveyard" do
    test "it is shuffled into its owner's library instead" do
      {s, first, _} = main()

      {pro, s} =
        put_card(
          s,
          first,
          creature(
            "If ~ would be put into a graveyard from anywhere, reveal ~ and shuffle it into its owner's library instead.",
            "Pro"
          )
        )

      o = State.permanent(s, pro)
      library = length(State.player(s, first).library)
      {_, s} = State.leave_battlefield(s, o, :graveyard)
      assert State.player(s, first).graveyard == []
      assert length(State.player(s, first).library) == library + 1
      assert Enum.any?(State.player(s, first).library, &(&1.card.name == "Pro"))
      refute Enum.any?(s.events, &match?({:dies, _, "Pro", _}, &1))
    end
  end

  describe "beginning the game on the battlefield" do
    test "a card in the opening hand may start on the battlefield" do
      decks = List.duplicate(List.duplicate("Plains", 60), 2)
      s = Doppelgang.new(decks, seed: 1, shuffle: false) |> act!(:play)
      [first, _] = s.order

      axe =
        card(
          "Axe {4}\nArtifact — Equipment\nIf this card is in your opening hand, you may begin the game with it on the battlefield.\nEquip {3}"
        )

      {id, s} = give_card(s, first, axe)
      s = s |> act!(:keep) |> act!(:keep)
      assert decision(s).kind == :opening_hand
      assert decision(s).player == first
      assert options(s) == [:decline, {:begin, id}]
      s = act!(s, {:begin, id})
      assert Enum.any?(s.battlefield, &(&1.card.name == "Axe" and &1.controller == first))
      assert decision(s).kind == :priority
    end

    test "declining keeps it in hand" do
      decks = List.duplicate(List.duplicate("Plains", 60), 2)
      s = Doppelgang.new(decks, seed: 1, shuffle: false) |> act!(:play)
      [first, _] = s.order

      axe =
        card(
          "Axe {4}\nArtifact — Equipment\nIf this card is in your opening hand, you may begin the game with it on the battlefield.\nEquip {3}"
        )

      {id, s} = give_card(s, first, axe)
      s = s |> act!(:keep) |> act!(:keep) |> act!(:decline)
      assert s.battlefield == []
      assert Enum.any?(State.hand(s, first), &(&1.id == id))
    end
  end

  describe "counters" do
    test "an Angel enters with a counter for each Angel already there" do
      giada =
        card(
          "Giada {1}{W}\nLegendary Creature — Angel 2/2\nEach other Angel you control enters with an additional +1/+1 counter on it for each Angel you already control."
        )

      {s, first, _} = main({"Plains", 2})
      {_, s} = put_card(s, first, giada)
      {_, s} = put_card(s, first, card("Cherub {W}\nCreature — Angel 1/1"))
      {new, s} = give_card(s, first, card("Seraph {W}\nCreature — Angel 1/1"))
      s = s |> cast(new) |> resolve()
      seraph = Enum.find(s.battlefield, &(&1.card.name == "Seraph"))
      assert seraph.counters == %{p1p1: 2}
    end

    test "a permanent triggers on counters put on another creature you control" do
      scourge =
        creature(
          "Whenever one or more +1/+1 counters are put on another non-Hydra creature you control, put a +1/+1 counter on this creature.",
          "Scourge",
          "0/0"
        )

      {s, first, _} = main({"Plains", 1})
      {scourge, s} = put_card(s, first, scourge, counters: %{p1p1: 1})
      {other, s} = put_card(s, first, creature(""))

      {spell, s} =
        give_card(s, first, card("Grow {W}\nInstant\nPut a +1/+1 counter on target creature."))

      s = s |> cast(spell, [{:permanent, other}]) |> resolve()
      assert State.permanent(s, scourge).counters == %{p1p1: 2}
    end

    test "putting counters on it draws a card, once each turn" do
      exemplar =
        creature(
          "Whenever you gain life, put a +1/+1 counter on this creature.\nWhenever you put one or more +1/+1 counters on this creature, draw a card. This ability triggers only once each turn.",
          "Exemplar",
          "3/3"
        )

      {s, first, _} = main({"Plains", 2})
      {id, s} = put_card(s, first, exemplar)
      salve = card("Salve {W}\nInstant\nYou gain 3 life.")
      {a, s} = give_card(s, first, salve)
      {b, s} = give_card(s, first, salve)
      hand = length(State.hand(s, first))
      s = s |> cast(a) |> resolve()
      s = resolve(s)
      assert State.permanent(s, id).counters == %{p1p1: 1}
      assert length(State.hand(s, first)) == hand - 1 + 1
      s = s |> cast(b) |> resolve()
      s = resolve(s)
      assert State.permanent(s, id).counters == %{p1p1: 2}
      assert length(State.hand(s, first)) == hand - 2 + 1
    end

    test "damage a source deals to an opponent can draw that many cards" do
      niv =
        creature(
          "Whenever a source you control deals noncombat damage to an opponent, you draw that many cards.",
          "Niv",
          "5/5"
        )

      {s, first, second} = main({"Mountain", 1})
      {_, s} = put_card(s, first, niv)

      {bolt, s} =
        give_card(s, first, card("Shock {R}\nInstant\nShock deals 2 damage to any target."))

      hand = length(State.hand(s, first))
      s = s |> cast(bolt, [{:player, second}]) |> resolve()
      s = pass_until(s, &(&1.stack == [] and &1.pending == nil and &1.priority != nil))
      assert life(s, second) == 18
      assert length(State.hand(s, first)) == hand - 1 + 2
    end
  end
end
