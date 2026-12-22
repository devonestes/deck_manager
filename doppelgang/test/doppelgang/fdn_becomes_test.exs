defmodule Doppelgang.FdnBecomesTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Object, Oracle, State}

  defp card(text) do
    {:ok, card, _} = Oracle.parse(text)
    struct!(Card, Map.drop(card, [:faces, :whole]))
  end

  defp main(s), do: pass_until(s, at(1, :main1))

  defp put_card(s, p, card, attrs \\ []) do
    object = struct!(Object, [id: s.next_id, card: card, owner: p, controller: p] ++ attrs)
    {object.id, %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}}
  end

  defp hand(s, p, card) do
    object = %Object{id: s.next_id, card: card, owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | hand: [object | &1.hand]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  defp activate(s, id, n \\ 0) do
    [index] = for {:activate, ^id, i} <- options(s), i == n, do: i
    s |> act!({:activate, id, index}) |> pay() |> resolve()
  end

  @bear "Test Bear {1}{G}\nCreature — Bear 2/2"

  describe "an emblem with a static ability" do
    @plan "Test Plan {1}\nSorcery\nYou get an emblem with \"Creatures you control get +2/+2 and have vigilance.\""

    test "affects creatures its player controls, now and later, for the rest of the game" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 1)
      {bear, s} = put_card(s, first, card(@bear))
      {theirs, s} = put_card(s, second, card(@bear))
      {plan, s} = hand(s, first, card(@plan))
      s = main(s)
      s = cast(s, plan) |> resolve()
      {later, s} = put_card(s, first, card(@bear))

      for id <- [bear, later] do
        o = State.permanent(s, id)
        assert Characteristics.power(s, o) == 4
        assert :vigilance in Characteristics.keywords(s, o)
      end

      assert Characteristics.power(s, State.permanent(s, theirs)) == 2
    end
  end

  describe "tokens with a name" do
    @coil "Test Eater {1}\nSorcery\nCreate four 1/1 white Cat creature tokens named Test Eater's Coil."

    # (Played with Koma, World-Eater: a token is known by its name, of the cards there are.)
    test "are the tokens they describe, by that name" do
      {:ok, card, tokens} = Doppelgang.Oracle.parse(@coil)
      assert card.spell.effects == [{:create_tokens, 4, "Test Eater's Coil"}]
      assert %{"Test Eater's Coil" => %{subtypes: [:cat], power: 1, toughness: 1}} = tokens
    end
  end

  describe "a copy with a quoted ability" do
    @dupe "Test Duplicate {1}\nSorcery\nCreate a token that's a copy of target creature you control, except it has haste and \"At the beginning of the end step, sacrifice this token.\""

    test "the token has haste and is sacrificed at the end step" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 1)
      {bear, s} = put_card(s, first, card(@bear))
      {spell, s} = hand(s, first, card(@dupe))
      s = main(s)
      s = cast(s, spell, [{:permanent, bear}]) |> resolve()
      token = Enum.find(s.battlefield, &(&1.token and &1.card.name == "Test Bear"))
      assert :haste in Characteristics.keywords(s, token)
      assert length(Characteristics.triggers(s, token)) == 1
      s = pass_until(s, &(&1.step == :end))
      s = pass_until(s, &(&1.step == :cleanup or &1.turn > 1))
      refute Enum.any?(s.battlefield, &(&1.token and &1.card.name == "Test Bear"))
    end
  end

  describe "a pump that grants a quoted triggered ability" do
    @fake "Test Fake {1}\nInstant\nUntil end of turn, target creature gets +2/+0 and gains \"When this creature dies, return it to the battlefield tapped under its owner's control and you create a Treasure token.\""

    test "the creature has it until end of turn" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 1)
      {bear, s} = put_card(s, first, card(@bear))
      {spell, s} = hand(s, first, card(@fake))
      s = main(s)
      s = cast(s, spell, [{:permanent, bear}]) |> resolve()
      o = State.permanent(s, bear)
      assert Characteristics.power(s, o) == 4
      assert length(Characteristics.triggers(s, o)) == 1
    end
  end

  describe "a land that becomes a creature" do
    @sanctuary "Test Sanctuary\nLand\n{T}: Add {C}.\n{4}: This land becomes a 3/3 creature with vigilance and all creature types. It's still a land."

    test "is a creature and a land of every creature type" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 4)
      {land, s} = put_card(s, first, card(@sanctuary))
      s = main(s)
      s = activate(s, land, 1)
      o = State.permanent(s, land)
      assert :land in Characteristics.types(s, o)
      assert :creature in Characteristics.types(s, o)
      assert Characteristics.power(s, o) == 3
      assert :vigilance in Characteristics.keywords(s, o)
      assert :elf in Characteristics.subtypes(s, o)
      assert :werewolf in Characteristics.subtypes(s, o)
    end
  end

  describe "an Aura that makes a permanent a land" do
    @moon "Test Moon {U}\nEnchantment — Aura\nEnchant creature, land, or planeswalker\nEnchanted permanent is a colorless land with \"{T}: Add {C}\" and loses all other card types and abilities."

    test "it isn't a creature, but taps for mana" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 1)
      {bear, s} = put_card(s, second, card(@bear))
      {aura, s} = hand(s, first, card(@moon))
      s = main(s)
      s = cast(s, aura, [{:permanent, bear}]) |> resolve()
      o = State.permanent(s, bear)
      assert Characteristics.types(s, o) == [:land]
      refute Characteristics.type_creature?(s, o)
      assert Enum.any?(Characteristics.abilities(s, o), &(&1.kind == :mana))
    end
  end

  describe "a permanent that becomes a subtype, once" do
    @librarian "Test Librarian {G}\nCreature — Human 1/1\n{3}{G}: This creature becomes a Werewolf. Put two +1/+1 counters on it and you draw a card. Activate only once."

    test "activates once and is a Werewolf, not a Human" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 4)
      {lib, s} = put_card(s, first, card(@librarian))
      s = main(s)
      hand_size = length(State.hand(s, first))
      s = activate(s, lib)
      o = State.permanent(s, lib)
      assert Characteristics.subtypes(s, o) == [:werewolf]
      assert o.counters[:p1p1] == 2
      assert length(State.hand(s, first)) == hand_size + 1
      s = lands(s, first, "Forest", 4)
      refute Enum.any?(options(s), &match?({:activate, ^lib, _}, &1))
    end
  end

  describe "an ability that does something only if the source has a subtype" do
    @kellan "Test Kellan {R}\nCreature — Human Faerie Scout 2/1\n{1}{R}: If ~ is a Scout, it becomes a Human Faerie Detective and gains \"Whenever ~ deals combat damage to a player, you draw a card.\"\n{2}{R}: If ~ is a Detective, it becomes a 3/2 Human Faerie Rogue and gains double strike."

    test "each step works only from the one before" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 9)
      {k, s} = put_card(s, first, card(@kellan))
      s = main(s)
      s = activate(s, k, 1)
      o = State.permanent(s, k)
      assert :scout in Characteristics.subtypes(s, o)
      refute :double_strike in Characteristics.keywords(s, o)

      s = activate(s, k, 0)
      o = State.permanent(s, k)
      assert :detective in Characteristics.subtypes(s, o)
      refute :scout in Characteristics.subtypes(s, o)
      assert length(Characteristics.triggers(s, o)) == 1

      s = activate(s, k, 1)
      o = State.permanent(s, k)
      assert :rogue in Characteristics.subtypes(s, o)
      assert Characteristics.power(s, o) == 3
      assert :double_strike in Characteristics.keywords(s, o)
    end
  end

  describe "becoming prepared after a creature deals combat damage this combat" do
    @sanguinist "Test Sanguinist {1}{B}\nCreature — Vampire Cleric 2/2\nWhenever you attack, target creature gains deathtouch until end of turn. Whenever that creature deals combat damage to a player this combat, this creature becomes prepared.\n//\nCareful Study {X}{B}{B}\nSorcery\nEach opponent loses X life. You gain life equal to the life lost this way."

    test "the attacking creature's damage prepares it" do
      {s, first, second} = start()
      # Delayed abilities look their source's card up by name, so it borrows a known one.
      {sang, s} = put_card(s, first, %{card(@sanguinist) | name: "Savannah Lions"})
      s = to_attacks(s)
      s = attack(s, [sang])
      s = pass_until(s, &(&1.pending != nil or &1.step != :declare_attackers))
      s = if s.pending, do: act!(s, {:target, {:permanent, sang}}), else: s
      s = finish_combat(s)
      assert life(s, second) == 18
      assert State.permanent(s, sang).prepared
    end
  end

  describe "a trigger on conjuring cards" do
    @conductor "Test Conductor {1}{R}\nCreature — Orc Sorcerer 2/2\nWhenever you conjure one or more cards, this creature becomes prepared.\n//\nTest Wave {R}\nSorcery\nTest Wave deals 3 damage to each opponent."

    test "triggers once for the cards conjured together" do
      {s, first, _} = start()
      {c, s} = put_card(s, first, card(@conductor))
      s = main(s)
      s = State.event(s, {:conjure, first, 2})
      s = pass_until(s, &(State.permanent(&1, c).prepared or &1.turn > 1))
      assert State.permanent(s, c).prepared
    end
  end
end
