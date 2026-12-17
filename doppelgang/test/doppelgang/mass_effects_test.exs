defmodule Doppelgang.MassEffectsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Object, Oracle, State}

  defp effects(text) do
    {:ok, card, _} = Oracle.parse("Spell {R}\nSorcery\n" <> text)
    card.spell.effects
  end

  # A card read from its text into `p`'s hand.
  defp give_text(s, p, text) do
    {:ok, card, _} = Oracle.parse(text)
    object = %Object{id: s.next_id, card: struct!(Card, card), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | hand: [object | &1.hand]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp pt(s, id) do
    o = State.permanent(s, id)
    {Characteristics.power(s, o), Characteristics.toughness(s, o)}
  end

  defp tapped(s, id), do: State.update_permanent(s, id, &%{&1 | tapped: true})

  describe "reading any verb on each/all objects as one generic effect" do
    test "destroy, exile, tap, untap and return all of a kind" do
      assert effects("Destroy all creatures.") == [{:each, :creature, [{:destroy, :each}]}]

      assert effects("Exile all creatures with power 2 or less.") ==
               [{:each, {:creature, [{:max_power, 2}]}, [{:exile, :each}]}]

      assert effects("Untap all lands you control.") ==
               [
                 {:each, {:permanent, [{:types, [:land]}, {:controller, :you}]},
                  [{:untap, :each}]}
               ]

      assert effects("Tap all creatures your opponents control.") ==
               [{:each, {:creature, [{:controller, :opponent}]}, [{:tap, :each}]}]

      assert effects("Return all nonland permanents to their owners' hands.") ==
               [{:each, {:permanent, [{:not_type, :land}]}, [{:return_to_hand, :each}]}]
    end

    test "counters, P/T and keywords on each, the set worked out once" do
      assert effects("Put a +1/+1 counter and a flying counter on each creature you control.") ==
               [
                 {:each, {:creature, [{:controller, :you}]},
                  [{:put_counters, :p1p1, 1, :each}, {:put_counters, :flying, 1, :each}]}
               ]

      assert effects("Creatures you control get +1/+0 and gain haste until end of turn.") ==
               [
                 {:each, {:creature, [{:controller, :you}]},
                  [{:pump, 1, 0, :each}, {:grant, [:haste], :each}]}
               ]

      assert effects("Other creatures gain flying until end of turn.") ==
               [{:each, {:creature, [:another]}, [{:grant, [:flying], :each}]}]
    end

    test "damage to each object of a kind, with or without each player" do
      assert effects("~ deals 2 damage to each creature with flying.") ==
               [{:each, {:creature, [{:with, :flying}]}, [{:damage, 2, :each}]}]

      assert effects("~ deals 2 damage to each creature without flying.") ==
               [{:each, {:creature, [{:without, :flying}]}, [{:damage, 2, :each}]}]

      assert effects("~ deals 1 damage to each creature and each player.") ==
               [{:each, {:any_of, [:creature, :player]}, [{:damage, 1, :each}]}]

      assert effects("~ deals 3 damage to each player.") ==
               [{:each, :player, [{:damage, 3, :each}]}]
    end

    test "creatures a target player controls: a player target, then each of theirs" do
      {:ok, card, _} =
        Oracle.parse(
          "Spell {B}\nSorcery\nCreatures target player controls get -1/-1 until end of turn."
        )

      assert card.spell.targets == [:player]

      assert card.spell.effects == [
               {:each, {:creature, [{:controller, {:target, 0}}]}, [{:pump, -1, -1, :each}]}
             ]
    end

    test "\"those creatures ... instead\" replaces the effect on the same creatures" do
      yours = {:creature, [{:controller, :you}]}

      assert effects(
               "Creatures you control get +1/+1 until end of turn. If this spell was kicked, " <>
                 "those creatures get +2/+1 until end of turn instead."
             ) == [
               {:if, :kicked, [{:each, yours, [{:pump, 2, 1, :each}]}],
                [{:each, yours, [{:pump, 1, 1, :each}]}]}
             ]
    end
  end

  describe "leftover effects read by the Effect grammar" do
    test "restrictions, shields and protection, on one or on each" do
      assert effects("Creatures your opponents control can't block this turn.") ==
               [
                 {:each, {:creature, [{:controller, :opponent}]},
                  [{:grant, [:cant_block], :each}]}
               ]

      assert effects("Target creature can't be blocked this turn.") ==
               [{:grant, [:unblockable], 0}]

      assert effects(
               "Creatures you control can't be the target of spells or abilities your opponents control this turn."
             ) ==
               [{:each, {:creature, [{:controller, :you}]}, [{:shield_from_opponents, :each}]}]

      colours = for c <- ~w(W U B R G)a, do: {:colour, c}

      assert effects(
               "Target creature gains protection from the color of your choice until end of turn."
             ) == [{:choose_quality, colours, {:grant, [{:protection, :chosen}], 0}}]
    end

    test "sacrifices, counter unless pays, damage equal to a quantity" do
      assert effects("Each player sacrifices a creature.") == [{:sacrifice_each, 1, :creature}]

      assert effects("Target player sacrifices two nontoken creatures of their choice.") ==
               [{:sacrifice_n, 2, :nontoken_creature, 0}]

      assert effects("Counter target spell unless its controller pays {2}.") ==
               [{:counter_unless_pays, [2], 0}]

      assert effects("~ deals damage equal to the number of creatures you control to any target.") ==
               [{:damage, {:amount, {:count, {:creature, [{:controller, :you}]}}}, 0}]
    end
  end

  describe "tokens read by the Effect grammar" do
    test "the token, its name, tapped or attacking" do
      {:ok, card, _} =
        Oracle.parse(
          "Spell {W}\nSorcery\nCreate two 1/1 white Soldier creature tokens that are tapped and attacking."
        )

      assert card.spell.effects == [{:create_attacking_tokens, 2, "Soldier"}]

      {:ok, card, _} =
        Oracle.parse(
          "Spell {W}\nSorcery\nCreate X tapped 2/2 green Wolf creature tokens with trample."
        )

      assert card.spell.effects == [{:create_tapped_tokens, {:amount, :x}, "Wolf"}]
    end
  end

  describe "resolving the generic effect" do
    test "untap all creatures you control: only yours" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 1)
      {spell, s} = give_text(s, first, "Wake {R}\nInstant\nUntap all creatures you control.")
      {mine, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Grizzly Bears")
      s = s |> tapped(mine) |> tapped(theirs) |> main(first) |> cast(spell) |> resolve()
      refute State.permanent(s, mine).tapped
      assert State.permanent(s, theirs).tapped
    end

    test "return all creatures to their owners' hands" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 1)

      {spell, s} =
        give_text(s, first, "Wave {U}\nSorcery\nReturn all creatures to their owners' hands.")

      {mine, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Serra Angel")
      s = s |> main(first) |> cast(spell) |> resolve()
      refute on_battlefield?(s, mine) or on_battlefield?(s, theirs)
      assert "Serra Angel" in for(o <- State.player(s, second).hand, do: o.card.name)
      assert "Grizzly Bears" in for(o <- State.player(s, first).hand, do: o.card.name)
    end

    test "damage to each creature with a quality and each player, at once" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 1)

      {spell, s} =
        give_text(
          s,
          first,
          "Gust {R}\nSorcery\n~ deals 2 damage to each creature without flying and each player."
        )

      {bears, s} = put(s, first, "Grizzly Bears")
      {angel, s} = put(s, second, "Serra Angel")
      s = s |> main(first) |> cast(spell) |> resolve()
      refute on_battlefield?(s, bears)
      assert on_battlefield?(s, angel)
      assert {life(s, first), life(s, second)} == {18, 18}
    end

    test "creatures target player controls get -1/-1: only that player's" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 1)

      {spell, s} =
        give_text(
          s,
          first,
          "Shrink {B}\nSorcery\nCreatures target player controls get -1/-1 until end of turn."
        )

      {mine, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Serra Angel")
      s = s |> main(first) |> cast(spell, [{:player, second}]) |> resolve()
      assert pt(s, mine) == {2, 2}
      assert pt(s, theirs) == {3, 3}
    end

    test "which creatures is worked out once: a pump doesn't change who gains the keyword" do
      {s, first, _second} = start()
      s = lands(s, first, "Mountain", 1)

      {spell, s} =
        give_text(
          s,
          first,
          "Rush {R}\nInstant\nCreatures you control with power 2 or less get +2/+0 and gain " <>
            "haste until end of turn."
        )

      {bears, s} = put(s, first, "Grizzly Bears")
      {angel, s} = put(s, first, "Serra Angel")
      s = s |> main(first) |> cast(spell) |> resolve()
      assert pt(s, bears) == {4, 2}
      assert Characteristics.has?(s, State.permanent(s, bears), :haste)
      assert pt(s, angel) == {4, 4}
      refute Characteristics.has?(s, State.permanent(s, angel), :haste)
    end
  end
end
