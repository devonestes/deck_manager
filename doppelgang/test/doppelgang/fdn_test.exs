defmodule Doppelgang.FdnTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, Oracle, State}

  defp card(text) do
    {:ok, card, _} = Oracle.parse(text)
    struct!(Card, card)
  end

  defp hand(s, p, card) do
    object = %Object{id: s.next_id, card: card, owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | hand: [object | &1.hand]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  describe "can't be countered" do
    @wurm "Test Wurm {U}\nCreature — Wurm 1/1\nThis spell can't be countered."

    test "Counterspell does nothing to it" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Island")
      s = lands(s, second, "Island", 2)
      {wurm, s} = hand(s, first, card(@wurm))
      {_, s} = give(s, second, "Counterspell")
      s = pass_until(s, at(1, :main1))
      s = cast(s, wurm)
      [spell] = s.stack
      s = act!(s, :pass)

      [counter | _] =
        for o <- State.player(s, second).hand, o.card.name == "Counterspell", do: o.id

      s = cast(s, counter, [{:spell, spell.id}]) |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.name == "Test Wurm"))
      refute "Test Wurm" in graveyard(s, first)
    end
  end

  describe "ward with a life cost" do
    test "reads as a payable action" do
      c = card("Test Lich {B}\nCreature — Zombie 1/1\nWard—Pay 2 life.")
      assert c.ward == {:action, [{:pay_life, 2}]}
    end
  end

  describe "additional costs" do
    test "discarding a card is paid as the spell is cast" do
      thrill =
        card(
          "Test Thrill {R}\nInstant\nAs an additional cost to cast this spell, discard a card.\nDraw two cards."
        )

      assert thrill.additional_costs == [{:discard_a, :any}]

      {s, first, _} = start()
      s = lands(s, first, "Mountain", 1)
      {spell, s} = hand(s, first, thrill)
      {_, s} = give(s, first, "Plains")
      s = pass_until(s, at(1, :main1))
      hand_before = length(State.player(s, first).hand)
      s = act!(s, {:cast, spell})
      s = if decision(s).kind == :pay, do: s, else: act!(s, hd(options(s)))
      s = s |> pay() |> resolve()
      assert length(State.player(s, first).hand) == hand_before - 2 + 2
      assert length(State.player(s, first).graveyard) == 2
    end
  end

  describe "loses life unless" do
    test "the opponent loses 5 life unless they discard a card" do
      quandary =
        card(
          "Test Quandary {1}\nEnchantment\nWhenever an opponent casts a spell, that player loses 5 life unless they discard a card."
        )

      {s, first, second} = start()
      {_, s} = put(s, first, "Plains")
      s = put_card(s, first, quandary)
      s = lands(s, second, "Island", 1)
      {bolt, s} = give(s, second, "Opt")
      {_, s} = give(s, second, "Island")
      s = pass_until(s, &(&1.active == second and &1.step == :main1 and &1.priority != nil))
      s = act!(s, {:cast, bolt})
      s = pay(s)
      assert length(s.stack) == 2
      s = s |> act!(:pass) |> act!(:pass)
      assert decision(s).kind == :may
      declined = act!(s, :no) |> resolve()
      assert life(declined, second) == 15
      paid = act!(s, :yes)
      paid = if decision(paid).kind == :discard, do: act!(paid, hd(options(paid))), else: paid
      paid = resolve(paid)
      assert life(paid, second) == 20
      assert "Plains" in graveyard(paid, second)
    end
  end

  describe "a clause about the creature after \"and\"" do
    test "draws a card and can't be blocked this turn" do
      gourmand =
        card(
          "Test Gourmand {1}{B}\nCreature — Vampire 2/2\nWhenever this creature attacks, you may sacrifice another creature. If you do, draw a card and this creature can't be blocked this turn."
        )

      {s, first, _} = start()
      {id, s} = put(s, first, "Savannah Lions", card: gourmand)
      {_, s} = put(s, first, "Savannah Lions")
      s = to_attacks(s)
      hand = length(State.player(s, first).hand)
      s = s |> act!({:attack, id}) |> act!(:done)
      s = pass_until(s, &(&1.pending != nil or decision(&1).kind == :may))
      s = act!(s, :yes)
      s = if decision(s).kind == :sacrifice, do: act!(s, hd(options(s))), else: s
      s = resolve(s)
      assert length(State.player(s, first).hand) == hand + 1
      assert :unblockable in Doppelgang.Characteristics.keywords(s, State.permanent(s, id))
    end
  end

  describe "a counter put on the permanent after \"and\"" do
    test "draws a card and puts a soul counter on it" do
      amulet =
        card(
          "Test Amulet {2}\nArtifact\n{1}, {T}, Sacrifice a creature: Draw a card and put a soul counter on this artifact. Activate only as a sorcery."
        )

      {s, first, _} = start()
      {id, s} = put(s, first, "Plains", card: amulet)
      {_, s} = put(s, first, "Savannah Lions")
      s = lands(s, first, "Plains", 1)
      s = pass_until(s, at(1, :main1))
      hand = length(State.player(s, first).hand)
      s = act!(s, {:activate, id, 0})
      s = s |> then(&if decision(&1).kind == :sacrifice, do: act!(&1, hd(options(&1))), else: &1)
      s = s |> pay() |> resolve()
      assert length(State.player(s, first).hand) == hand + 1
      assert State.permanent(s, id).counters[:soul] == 1
    end
  end

  describe "a token with its own name" do
    test "creates a legendary named token" do
      token = Card.token("Scion of the Deep")
      assert token.supertypes == [:legendary]
      assert {token.power, token.toughness} == {8, 8}

      {s, first, _} = start()
      {id, s} = put(s, first, "Kiora, the Rising Tide")

      s =
        State.update_player(
          s,
          first,
          &%{
            &1
            | graveyard:
                for(
                  i <- 1..7,
                  do: %Object{
                    id: 900 + i,
                    card: Card.get("Plains"),
                    owner: first,
                    controller: first
                  }
                )
          }
        )

      s = to_attacks(s)
      s = s |> act!({:attack, id}) |> act!(:done)
      s = pass_until(s, &(&1.pending != nil))
      s = act!(s, :yes) |> resolve()
      scion = Enum.find(s.battlefield, &(&1.card.name == "Scion of the Deep"))
      assert scion
      assert :legendary in Doppelgang.Characteristics.supertypes(s, scion)
    end
  end

  describe "a cost that is less for some target" do
    test "only targets that leave the cost payable are offered" do
      {s, first, second} = start()
      {tapped, s} = put(s, second, "Savannah Lions", tapped: true)
      {untapped, s} = put(s, second, "Savannah Lions")
      s = lands(s, first, "Plains", 2)
      {rebuke, s} = give(s, first, "Luminous Rebuke")
      s = pass_until(s, at(1, :main1))
      s = act!(s, {:cast, rebuke})
      assert {:target, {:permanent, tapped}} in options(s)
      refute {:target, {:permanent, untapped}} in options(s)
    end
  end

  defp put_card(s, p, card) do
    object = %Object{id: s.next_id, card: card, owner: p, controller: p}
    %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}
  end
end
