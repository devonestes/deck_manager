defmodule Doppelgang.GenericTriggersTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, State}

  # A permanent with this rules text (after the name and type line) under `p`'s control.
  defp put_text(s, p, rules, type_line \\ "Enchantment") do
    {:ok, attrs, _} = Doppelgang.Oracle.parse("Test Card {1}\n#{type_line}\n#{rules}\n")
    object = %Object{id: s.next_id, card: struct!(Card, attrs), owner: p, controller: p}
    {object.id, %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}}
  end

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp resolve_all(s) do
    case s.pending do
      {:order_triggers, _, _, _} -> s |> act!(hd(options(s))) |> resolve_all()
      _ when s.stack != [] -> s |> resolve() |> resolve_all()
      _ -> s
    end
  end

  defp attack_with(s, attackers) do
    s = to_attacks(s)
    s = Enum.reduce(attackers, s, &act!(&2, {:attack, &1})) |> act!(:done)
    resolve_all(s)
  end

  describe "an object event: each object it happens to" do
    test "a creature you control attacks: once for each attacker" do
      {s, first, _second} = start()
      {_, s} = put_text(s, first, "Whenever a creature you control attacks, you gain 1 life.")
      {lions, s} = put(s, first, "Savannah Lions")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = attack_with(s, [lions, bears])
      assert life(s, first) == 22
    end

    test "you attack: once for all the attackers (603.2c)" do
      {s, first, _second} = start()
      {_, s} = put_text(s, first, "Whenever you attack, you gain 1 life.")
      {lions, s} = put(s, first, "Savannah Lions")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = attack_with(s, [lions, bears])
      assert life(s, first) == 21
    end

    test "a creature you control becomes tapped: attacking taps it" do
      {s, first, _second} = start()

      {_, s} =
        put_text(s, first, "Whenever a creature you control becomes tapped, you gain 1 life.")

      {lions, s} = put(s, first, "Savannah Lions")
      s = attack_with(s, [lions])
      assert life(s, first) == 21
    end

    test "a creature enters: anyone's" do
      {s, first, second} = start()
      {_, s} = put_text(s, first, "Whenever a creature enters, you gain 1 life.")
      s = lands(s, second, "Forest", 1)
      {elves, s} = give(s, second, "Llanowar Elves")
      s = s |> pass_until(&(&1.turn == 2 and &1.step == :main1 and &1.stack == []))
      s = s |> cast(elves) |> resolve_all()
      assert life(s, first) == 21
    end

    test "another creature you control enters: \"it\" is that creature" do
      {s, first, _second} = start()

      {source, s} =
        put_text(
          s,
          first,
          "Whenever another creature you control enters, put a +1/+1 counter on it."
        )

      s = lands(s, first, "Forest", 1)
      {elves, s} = give(s, first, "Llanowar Elves")
      s = s |> main(first) |> cast(elves) |> resolve_all()
      [elves] = for o <- s.battlefield, o.card.name == "Llanowar Elves", do: o
      assert elves.counters == %{p1p1: 1}
      assert State.permanent(s, source).counters == %{}
    end
  end

  describe "leaving the battlefield looks back in time (603.10a)" do
    test "one or more creatures die: once for all those that die at once" do
      {s, first, second} = start()
      {_, s} = put_text(s, first, "Whenever one or more creatures die, you gain 3 life.")
      {rats, s} = put(s, first, "Crypt Rats")
      {_bears, s} = put(s, second, "Grizzly Bears")
      s = s |> lands(first, "Swamp", 2) |> main(first)
      s = act!(s, Enum.find(options(s), &match?({:activate, ^rats, _}, &1)))
      s = s |> act!({:x, 2}) |> pay() |> resolve_all()
      # Crypt Rats deals 2 damage to each player; both creatures die at once.
      assert life(s, first) == 20 - 2 + 3
    end

    test "a creature an opponent controls dies, not one of yours" do
      {s, first, second} = start()

      {_, s} =
        put_text(s, first, "Whenever a creature an opponent controls dies, you gain 1 life.")

      {rats, s} = put(s, first, "Crypt Rats")
      {_bears, s} = put(s, second, "Grizzly Bears")
      {_elves, s} = put(s, second, "Llanowar Elves")
      s = s |> lands(first, "Swamp", 2) |> main(first)
      s = act!(s, Enum.find(options(s), &match?({:activate, ^rats, _}, &1)))
      s = s |> act!({:x, 2}) |> pay() |> resolve_all()
      assert life(s, first) == 20 - 2 + 2
    end
  end

  describe "players' events" do
    test "a player casts an artifact spell: either player's" do
      {s, first, second} = start()
      {_, s} = put_text(s, first, "Whenever a player casts an artifact spell, you gain 1 life.")
      s = lands(s, second, "Plains", 2)
      {myr, s} = give(s, second, "Perilous Myr")
      {lions, s} = give(s, second, "Savannah Lions")
      s = s |> pass_until(&(&1.turn == 2 and &1.step == :main1 and &1.stack == []))
      s = s |> cast(myr) |> resolve_all()
      assert life(s, first) == 21
      s = s |> State.update_player(second, &%{&1 | lands_played: 0})
      s = s |> lands(second, "Plains", 1) |> cast(lions) |> resolve_all()
      assert life(s, first) == 21
    end
  end

  describe "a delayed triggered ability (603.7c)" do
    test "an instant or sorcery's \"whenever ... this turn\" is its effect" do
      {:ok, attrs, _} =
        Doppelgang.Oracle.parse("""
        Delayed Test {G}
        Sorcery
        Whenever you cast a creature spell this turn, draw a card.
        """)

      creature_spell = {:spell, [{:types, [:creature]}, {:controller, :you}]}

      assert attrs.spell.effects == [
               {:delayed,
                %{
                  when: {:cast, creature_spell, %{}},
                  targets: [],
                  effects: [{:draw, 1, :you}]
                }, :you}
             ]
    end
  end

  describe "an optional cost of {X} (107.3)" do
    test "Wildborn Preserver: pay {X} as {1} as many times as chosen, X that many" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 4)
      {preserver, s} = put(s, first, "Wildborn Preserver")
      {elves, s} = give(s, first, "Llanowar Elves")
      s = s |> main(first) |> cast(elves) |> resolve()
      s = pass_until(s, &match?(%{kind: :may}, decision(&1)))
      s = act!(s, :yes)
      assert %{kind: :pay_times, options: [{:times, 3} | _]} = decision(s)
      s = s |> act!({:times, 2}) |> pay() |> resolve()
      assert State.permanent(s, preserver).counters == %{p1p1: 2}
    end
  end
end
