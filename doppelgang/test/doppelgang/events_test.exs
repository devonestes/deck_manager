defmodule Doppelgang.EventsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Events, Object, Oracle, State}

  defp card(text) do
    {:ok, card, _} = Oracle.parse(text)
    struct!(Card, card)
  end

  defp enchantment(rules), do: card("Phyrexian Arena {2}\nEnchantment\n#{rules}")

  defp put_card(s, p, card) do
    object = %Object{id: s.next_id, card: card, owner: p, controller: p}

    {object.id, %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}}
  end

  describe "apply/2" do
    test "gaining, losing and paying life change the total and record the event" do
      {s, first, _} = start()
      s = s |> Events.apply({:gain_life, first, 3}) |> Events.apply({:lose_life, first, 1})
      s = Events.apply(s, {:pay_life, first, 2})
      assert life(s, first) == 20

      assert [{:pay_life, ^first, 2}, {:lose_life, ^first, 1}, {:gain_life, ^first, 3} | _] =
               s.events
    end

    test "damage to a player changes life without recording a life event" do
      {s, first, _} = start()
      events = length(s.events)
      s = Events.apply(s, {:damage_life, first, 4})
      assert life(s, first) == 16
      assert length(s.events) == events
    end
  end

  describe "life gain replacement" do
    test "reads \"plus N\" and \"twice that much\" wordings" do
      assert [%{event: :gain_life, whose: :you, change: {:plus, 1}}] =
               enchantment("If you would gain life, you gain that much life plus 1 instead.").replacements

      assert [%{whose: :you, change: {:plus, 2}}] =
               enchantment("If you would gain life, you gain that much life plus two instead.").replacements

      assert [%{whose: :you, change: {:plus, 1}}] =
               enchantment("If you would gain life, you gain 1 life plus that much life instead.").replacements

      assert [%{whose: :you, change: {:times, 2}}] =
               enchantment("If you would gain life, you gain twice that much life instead.").replacements

      assert [%{whose: :opponent, change: {:times, 2}}] =
               enchantment(
                 "If an opponent would gain life, that player gains twice that much life instead."
               ).replacements
    end

    test "unreadable replacement text still raises" do
      assert {:error, "Phyrexian Arena", _} =
               Oracle.parse(
                 "Phyrexian Arena {2}\nEnchantment\nIf you would gain life, you gain that much life minus 1 instead."
               )
    end

    test "changes only the controller's gain, once per effect" do
      {s, first, second} = start()

      {_, s} =
        put_card(
          s,
          first,
          enchantment("If you would gain life, you gain that much life plus 1 instead.")
        )

      s = Events.apply(s, {:gain_life, first, 3})
      s = Events.apply(s, {:gain_life, second, 3})
      assert life(s, first) == 24
      assert life(s, second) == 23
      assert {:gain_life, ^first, 4} = Enum.at(s.events, 1)
    end

    test "several effects: additions first, then multiplication" do
      {s, first, _} = start()

      {_, s} =
        put_card(
          s,
          first,
          enchantment("If you would gain life, you gain twice that much life instead.")
        )

      {_, s} =
        put_card(
          s,
          first,
          enchantment("If you would gain life, you gain that much life plus 1 instead.")
        )

      assert life(Events.apply(s, {:gain_life, first, 3}), first) == 20 + 8
    end

    test "an opponent's effect applies to us only when it says an opponent" do
      {s, first, second} = start()

      {_, s} =
        put_card(
          s,
          second,
          enchantment(
            "If an opponent would gain life, that player gains twice that much life instead."
          )
        )

      assert life(Events.apply(s, {:gain_life, first, 3}), first) == 26
      assert life(Events.apply(s, {:gain_life, second, 3}), second) == 23
    end

    test "a life-gain spell gains the replaced amount in a game" do
      {s, first, _} = start()
      s = pass_until(s, at(1, :main1))
      s = State.update_player(s, first, &%{&1 | lands_played: 1})

      {_, s} =
        put_card(
          s,
          first,
          enchantment("If you would gain life, you gain that much life plus 1 instead.")
        )

      s = lands(s, first, "Plains", 2)
      spell = card("Healing Salve {W}\nInstant\nYou gain 3 life.")
      object = %Object{id: s.next_id, card: spell, owner: first, controller: first}
      s = State.update_player(s, first, &%{&1 | hand: [object | &1.hand]})
      s = %{s | next_id: s.next_id + 1}
      s = s |> cast(object.id) |> resolve()
      assert life(s, first) == 24
    end
  end
end
