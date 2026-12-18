defmodule Doppelgang.OnAStickR3RestBTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Oracle, State}
  alias Doppelgang.Oracle.{Effect, Quantity, Trigger}

  defp parse!(text) do
    {:ok, card, tokens} = Oracle.parse(text)
    {card, tokens}
  end

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp hand_size(s, p), do: length(State.player(s, p).hand)

  describe "abilities that trigger only once each turn" do
    test "the sentence marks the triggered ability" do
      {card, _} =
        parse!("""
        Test Vampire {2}{W}
        Creature — Vampire 2/3
        Whenever one or more other creatures you control with power 2 or less enter, draw a card. This ability triggers only once each turn.
        """)

      assert [
               %{
                 when:
                   {:enters, {:creature, [:another, {:controller, :you}, {:max_power, 2}]},
                    %{batch: true}},
                 effects: [{:draw, 1, :you}],
                 once_each_turn: true
               }
             ] = card.triggers
    end

    test "Welcoming Vampire draws for the first creature with power 2 or less, not the second" do
      {s, first, _second} = start()
      s = lands(s, first, "Forest", 4)
      {_vampire, s} = put(s, first, "Welcoming Vampire")
      {elves, s} = give(s, first, "Llanowar Elves")
      {bears, s} = give(s, first, "Grizzly Bears")
      s = main(s, first)
      before = hand_size(s, first)
      s = s |> cast(elves) |> resolve() |> resolve()
      assert hand_size(s, first) == before
      s = s |> cast(bears) |> resolve() |> resolve()
      assert hand_size(s, first) == before - 1
    end
  end

  describe "Teysa, Opulent Oligarch" do
    test "investigating for each opponent who lost life this turn creates that many Clues" do
      assert Quantity.each("for each opponent who lost life this turn") ==
               {:ok, {:if, {:happened, [{:lose_life, :opponent, %{}}], 1}, 1}}

      {card, _} =
        parse!("""
        Test Advisor {1}{W}{B}
        Creature — Human Advisor 2/3
        At the beginning of your end step, investigate for each opponent who lost life this turn.
        """)

      assert [
               %{
                 effects: [
                   {:create_tokens,
                    {:amount, {:if, {:happened, [{:lose_life, :opponent, %{}}], 1}, 1}}, "Clue"}
                 ]
               }
             ] =
               card.triggers
    end

    test "investigates for each opponent who lost life this turn" do
      {s, first, second} = start()
      {_teysa, s} = put(s, first, "Teysa, Opulent Oligarch")
      s = pass_until(s, at(1, :main1))
      s = State.update_player(s, second, &%{&1 | life: 19})
      s = State.event(s, {:lose_life, second, 1})
      s = s |> pass_until(&(&1.step == :end and &1.stack != [])) |> resolve()
      assert [_clue] = Enum.filter(s.battlefield, &(&1.card.name == "Clue"))
    end

    test "no Clue when no opponent lost life" do
      {s, first, _second} = start()
      {_teysa, s} = put(s, first, "Teysa, Opulent Oligarch")
      s = pass_until(s, &(&1.step == :end and (&1.stack != [] or &1.priority != nil)))
      s = resolve(s)
      assert [] = Enum.filter(s.battlefield, &(&1.card.name == "Clue"))
    end

    test "a Spirit for the first Clue put into a graveyard each turn, not the second" do
      {s, first, _second} = start()
      s = lands(s, first, "Plains", 4)
      {_teysa, s} = put(s, first, "Teysa, Opulent Oligarch")
      {clue, s} = put(s, first, "Plains", card: Card.get_any("Clue"))
      {clue2, s} = put(s, first, "Plains", card: Card.get_any("Clue"))
      s = pass_until(s, at(1, :main1))
      s = s |> act!({:activate, clue, 0}) |> pay() |> resolve() |> resolve()
      s = s |> act!({:activate, clue2, 0}) |> pay() |> resolve() |> resolve()
      assert [_spirit] = Enum.filter(s.battlefield, &(:spirit in &1.card.subtypes))
    end
  end

  describe "for as long as ~ remains on the battlefield (611.2b)" do
    test "the effect grammar reads the duration" do
      assert {:ok, %Effect{verb: :gain_control, duration: :source_leaves}} =
               Effect.read(
                 "gain control of target creature for as long as ~ remains on the battlefield"
               )
    end

    test "Sower of Temptation keeps control across turns, until it leaves" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 4)
      {sower, s} = give(s, first, "Sower of Temptation")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = main(s, first)
      s = s |> cast(sower) |> resolve()
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      assert State.permanent(s, bears).controller == first
      s = pass_until(s, at(2, :main1))
      assert State.permanent(s, bears).controller == first
      [on_battlefield] = Enum.filter(s.battlefield, &(&1.card.name == "Sower of Temptation"))
      s = State.destroy(s, on_battlefield)
      assert State.permanent(s, bears).controller == second
      assert s.effects == []
    end
  end

  describe "Soulherder" do
    test "\"is exiled from the battlefield\" is its own trigger event" do
      assert Trigger.read("a creature is exiled from the battlefield") ==
               {:ok, [{:exiled, :creature, %{}}]}
    end

    test "blinks another creature at end step and grows from the exile" do
      {s, first, _second} = start()
      {herder, s} = put(s, first, "Soulherder")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = pass_until(s, &(&1.step == :end and &1.stack != []))
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      s = if decision(s).kind == :may, do: act!(s, :yes), else: s
      s = resolve(s)
      refute on_battlefield?(s, bears)
      assert [_] = Enum.filter(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      assert State.permanent(s, herder).counters == %{p1p1: 1}
    end

    test "a land exiled from the battlefield isn't a creature" do
      {s, first, second} = start()
      {herder, s} = put(s, first, "Soulherder")
      {plains, s} = put(s, second, "Plains")
      s = pass_until(s, at(1, :main1))
      {_, s} = State.leave_battlefield(s, State.permanent(s, plains), :exile)
      s = resolve(pass_until(s, &(&1.stack != [] or &1.step == :main2)))
      assert State.permanent(s, herder).counters == %{}
    end
  end

  describe "Zurgo Stormrender" do
    test "\"a creature token\" is a creature that's a token" do
      {:ok, object} = Doppelgang.Oracle.Object.read("a creature token you control")

      assert Doppelgang.Oracle.Object.requirement(object) ==
               {:ok, {:creature, [:token, {:controller, :you}]}}

      {:ok, object} = Doppelgang.Oracle.Object.read("a token")
      assert Doppelgang.Oracle.Object.requirement(object) == {:ok, {:permanent, [:token]}}
    end

    test "if ... Otherwise, ...: one effect or the other as it resolves" do
      {card, _} =
        parse!("""
        Test Orc {R}{W}{B}
        Creature — Orc 3/3
        Whenever a creature token you control leaves the battlefield, draw a card if it was attacking. Otherwise, each opponent loses 1 life.
        """)

      assert [
               %{
                 effects: [
                   {:if, :was_attacking, [{:draw, 1, :you}], [{:lose_life, 1, :each_opponent}]}
                 ]
               }
             ] =
               card.triggers
    end

    defp zurgo_attacks do
      {s, first, second} = start()
      {zurgo, s} = put(s, first, "Zurgo Stormrender")
      s = to_attacks(s)
      s = s |> act!({:attack, zurgo}) |> act!(:done)
      s = pass_until(s, &(&1.stack == [] and &1.step != :declare_attackers))
      [warrior] = Enum.filter(s.battlefield, &(&1.token and :warrior in &1.card.subtypes))
      {s, first, second, warrior}
    end

    test "an attacking token leaving draws a card" do
      {s, first, _second, warrior} = zurgo_attacks()
      before = length(State.player(s, first).hand)
      s = State.destroy(s, warrior) |> pass_until(&(&1.stack != [])) |> resolve()
      assert length(State.player(s, first).hand) == before + 1
    end

    test "the token sacrificed at the end step, no longer attacking: the opponent loses 1" do
      {s, _first, second, _warrior} = zurgo_attacks()
      s = pass_until(s, &(&1.step == :end and &1.stack != []))
      s = s |> resolve() |> pass_until(&(&1.stack != [] or &1.step == :cleanup)) |> resolve()
      # 3 and 1 combat damage, then 1 for the token.
      assert life(s, second) == 15
    end
  end

  describe "connive N (701.50a)" do
    test "the effect grammar reads an amount" do
      assert {:ok, %Effect{verb: :connive, amount: 2}} = Effect.read("target creature connives 2")
      assert {:ok, %Effect{verb: :connive, amount: nil}} = Effect.read("~ connives")
    end

    test "Raffine: the attacker draws and discards one for each attacking creature" do
      {s, first, _second} = start()
      {raffine, s} = put(s, first, "Raffine, Scheming Seer")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = to_attacks(s)
      {_, s} = give(s, first, "Grizzly Bears")
      s = s |> act!({:attack, raffine}) |> act!({:attack, bears}) |> act!(:done)
      s = act!(s, {:target, {:permanent, bears}})
      s = pass_until(s, &(decision(&1).kind == :discard))
      hand = State.player(s, first).hand
      assert %{context: %{left: 2}} = decision(s)
      [plains | _] = Enum.filter(hand, &(&1.card.name == "Plains"))
      [in_hand] = Enum.filter(hand, &(&1.card.name == "Grizzly Bears"))
      s = act!(s, {:discard, in_hand.id})
      assert %{context: %{left: 1}} = decision(s)
      s = act!(s, {:discard, plains.id})
      assert State.permanent(s, bears).counters == %{p1p1: 1}
    end
  end

  describe "other permanents entering with counters (614.1c)" do
    test "Renata: each other creature you control enters with an additional +1/+1 counter" do
      {card, _} =
        parse!("""
        Test Demigod {2}{G}{G}
        Creature — Demigod 2/3
        Each other creature you control enters with an additional +1/+1 counter on it.
        """)

      assert card.others_enter_with == [
               {{:creature, [:another, {:controller, :you}]}, %{p1p1: 1}}
             ]
    end

    test "a creature cast gets the counter; an opponent's creature doesn't" do
      {s, first, second} = start()
      s = lands(s, first, "Forest", 2)
      {_renata, s} = put(s, first, "Renata, Called to the Hunt")
      {bears, s} = give(s, first, "Grizzly Bears")
      s = main(s, first)
      s = s |> cast(bears) |> resolve()
      [on_battlefield] = Enum.filter(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      assert on_battlefield.counters == %{p1p1: 1}
      assert State.entering_counters(s, %{on_battlefield | id: -1, controller: second}) == %{}
    end
  end
end
