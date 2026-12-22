defmodule Doppelgang.CardAuditO1CornersTest do
  # The 100 Ornithopters cube's cards in positions that come up seldom.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{Card, State}

  defp none(d), do: if(:no_target in d.options, do: :no_target, else: no(d))

  defp face_down(s, p, name) do
    {id, s} = put(s, p, "Grizzly Bears")
    {id, State.update_permanent(s, id, &%{&1 | card: Card.face_down(Card.get(name))})}
  end

  test "Echoing Truth on a face-down creature returns only it: it has no name" do
    {s, a, b} = table()
    {one, s} = face_down(s, b, "Serra Angel")
    {two, s} = face_down(s, b, "Mind Stone")
    {truth, s} = give(s, a, "Echoing Truth")
    s = s |> lands(a, "Island", 2) |> cast(truth, [{:permanent, one}]) |> both_pass()
    refute on_battlefield?(s, one)
    assert on_battlefield?(s, two) and "Serra Angel" in hand(s, b)
  end

  test "Echoing Truth: tokens of one name, whatever their abilities" do
    {s, a, b} = table()
    {raise, s} = give(s, a, "Raise the Alarm")
    {truth, s} = give(s, a, "Echoing Truth")
    s = s |> rich(a) |> cast(raise) |> both_pass()
    [%{id: one}, _] = mine(s, a, "Soldier")
    s = s |> cast(truth, [{:permanent, one}]) |> both_pass()
    assert mine(s, a, "Soldier") == [] and mine(s, b, "Soldier") == []
    refute "Soldier" in hand(s, a)
  end

  test "Bloodforged Battle-Axe gone in response is copied as it last was" do
    {s, a, _} = start()
    {bears, s} = put(s, a, "Grizzly Bears")
    {axe, s} = put(s, a, "Bloodforged Battle-Axe", attached_to: bears)
    s = s |> to_attacks() |> attack([bears]) |> pass_until(&(&1.stack != []))
    s = s |> buried(axe) |> finish()
    assert [%{token: true}] = mine(s, a, "Bloodforged Battle-Axe")
  end

  test "Aetherspark gone in response to its +1: the counter all the same" do
    {s, a, _} = table()
    {bears, s} = put(s, a, "Grizzly Bears")
    {spark, s} = put(s, a, "The Aetherspark", counters: %{loyalty: 4})
    s = s |> act!({:activate, spark, 0}) |> act!(permanent(bears)) |> buried(spark) |> both_pass()
    assert counters(s, bears, :p1p1) == 1
  end

  test "a double striker's damage counts twice for the Aetherspark, trampling over a blocker once" do
    {s, a, b} = start()
    {bears, s} = put(s, a, "Grizzly Bears")
    {_, s} = put(s, a, "Embercleave", attached_to: bears)
    {blocker, s} = put(s, b, "Ornithopter")
    {spark, s} = put(s, a, "The Aetherspark", attached_to: bears, counters: %{loyalty: 4})
    s = s |> to_attacks() |> attack([bears]) |> block([{blocker, bears}])
    s = play_until(s, &(&1.step == :end_of_combat), &List.last(&1.options))
    # Two hits of 3.
    assert counters(s, spark, :loyalty) == 10
  end

  test "Innkeeper's Talent doubles what the Aetherspark and Gix's Command put" do
    {s, a, _} = table()
    {bears, s} = put(s, a, "Grizzly Bears")
    {_, s} = put(s, a, "Innkeeper's Talent", class_level: 3)
    {spark, s} = put(s, a, "The Aetherspark", counters: %{loyalty: 4})
    s = s |> act!({:activate, spark, 0}) |> act!(permanent(bears)) |> both_pass()
    assert counters(s, bears, :p1p1) == 2 and counters(s, spark, :loyalty) == 6
  end

  test "Grafted Wargear on a creature that stops being one: sacrificed" do
    {s, a, _} = table()
    # A Vehicle or a land until end of turn: here the card itself changes.
    {bears, s} = put(s, a, "Grizzly Bears")
    {gear, s} = put(s, a, "Grafted Wargear", attached_to: bears)
    s = State.update_permanent(s, bears, &%{&1 | card: Card.get("Mind Stone")})
    s = s |> act!(:pass) |> finish()
    refute on_battlefield?(s, bears)
    assert State.permanent(s, gear).attached_to == nil
  end

  test "Grafted Wargear and its creature destroyed together: nothing more to sacrifice" do
    {s, a, _} = table()
    {bears, s} = put(s, a, "Grizzly Bears")
    {_, s} = put(s, a, "Grafted Wargear", attached_to: bears)
    {other, s} = put(s, a, "Mind Stone")
    {card, s} = give(s, a, "Vicious Rivalry")
    s = s |> rich(a) |> act!({:cast, card})
    s = if {:x, 3} in options(s), do: act!(s, {:x, 3}), else: s
    s = s |> pay() |> finish()
    refute on_battlefield?(s, bears) or on_battlefield?(s, other)
    assert length(graveyard(s, a)) == 4
  end

  test "Curse of Opulence may be cast on either player" do
    {s, a, b} = table()
    {card, s} = give(s, a, "Curse of Opulence")
    s = s |> lands(a, "Mountain", 1) |> act!({:cast, card})
    assert Enum.sort(options(s)) == Enum.sort([player(a), player(b)])
    s = s |> act!(player(b)) |> pay() |> both_pass()
    assert [%{attached_to: {:player, ^b}}] = mine(s, a, "Curse of Opulence")
  end

  test "Connecting the Dots stolen: the exiled cards go to their owners' hands" do
    {s, a, b} = start()
    {dots, s} = put(s, a, "Connecting the Dots")
    {bears, s} = put(s, a, "Grizzly Bears")
    s = s |> lands(b, "Mountain", 2) |> to_attacks() |> attack([bears]) |> finish()
    s = pass_until(s, at(3, :main2))
    s = State.update_permanent(s, dots, &%{&1 | controller: b})
    s = act!(s, :pass)
    hand = length(hand(s, a))
    s = s |> act!({:activate, dots, 0}) |> pay() |> both_pass()
    assert hand(s, b) == [] and length(hand(s, a)) == hand + 1
  end

  test "Sevinne's Reclamation returns an Aura attached to what its controller chooses" do
    {s, a, b} = table()
    {_, s} = put_all(s, a, ["Grizzly Bears"])
    {theirs, s} = put(s, b, "Serra Angel")
    {aura, s} = in_graveyard(s, a, "Quicksilver Dagger")
    {card, s} = give(s, a, "Sevinne's Reclamation")

    s =
      s |> lands(a, "Plains", 3) |> act!({:cast, card}) |> act!({:target, {:card, aura}}) |> pay()

    s = both_pass(s)
    assert length(options(s)) == 2
    s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "#{theirs}")))
    assert [%{attached_to: ^theirs}] = mine(s, a, "Quicksilver Dagger")
  end

  test "Lotus Bloom is suspended only when it could be cast: at sorcery speed" do
    {s, a, _} = start()
    {bloom, s} = give(s, a, "Lotus Bloom")
    assert s.step == :upkeep
    refute {:suspend, bloom} in options(s)
    s = pass_until(s, at(1, :main1))
    assert {:suspend, bloom} in options(s)
  end

  test "Berserk: a creature that attacked and was flickered isn't destroyed" do
    {s, a, _} = start()
    {bears, s} = put(s, a, "Grizzly Bears")
    s = s |> to_attacks() |> attack([bears])
    {berserk, s} = give(s, a, "Berserk")
    {blink, s} = give(s, a, "Momentary Blink")
    s = s |> rich(a)
    s = if s.pending, do: act!(s, :done), else: s
    s = if s.priority == a, do: s, else: act!(s, :pass)
    s = s |> cast(berserk, [{:permanent, bears}]) |> both_pass()
    s = s |> cast(blink, [{:permanent, bears}]) |> both_pass()
    s = pass_until(s, at(4, :upkeep))
    assert length(mine(s, a, "Grizzly Bears")) == 1
  end

  test "Blasting Station and two creatures: the trigger resolves, the Station again" do
    {s, a, b} = table()
    {station, s} = put(s, a, "Blasting Station")
    {_, s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears"])
    {thopter, s} = give(s, a, "Ornithopter")

    sacrifice = fn s ->
      s = s |> act!({:activate, station, 0}) |> act!(player(b))
      if asked?(s, :sacrifice), do: act!(s, hd(options(s))), else: s
    end

    s = s |> sacrifice.() |> both_pass() |> cast(thopter) |> both_pass() |> both_pass()
    s = s |> act!(:yes) |> sacrifice.() |> both_pass()
    assert life(s, b) == 18
  end

  test "Dowsing Device enters with four artifacts already: turned over at once" do
    {s, a, _} = table()
    {_, s} = put_all(s, a, ["Mind Stone", "Mind Stone", "Mind Stone"])
    {card, s} = give(s, a, "Dowsing Device")
    s = s |> lands(a, "Mountain", 2) |> cast(card) |> finish(&none/1)
    assert length(mine(s, a, "Geode Grotto")) == 1
  end

  test "Beseech the Mirror's exiled card is seen by its controller only" do
    {s, a, b} = table()
    {_, s} = on_top(s, a, "Bonecrusher Giant")
    {card, s} = give(s, a, "Beseech the Mirror")
    {_, s} = put(s, a, "Mind Stone")
    s = s |> lands(a, "Swamp", 4) |> act!({:cast, card}) |> act!(:bargain)
    s = if asked?(s, :sacrifice), do: act!(s, hd(options(s))), else: s
    s = s |> pay() |> both_pass() |> pick("Bonecrusher Giant")
    refute inspect(Doppelgang.View.for_player(s, b), limit: :infinity) =~ "Bonecrusher"
    s = act!(s, :no)
    refute inspect(Doppelgang.View.for_player(s, b), limit: :infinity) =~ "Bonecrusher"
    assert "Bonecrusher Giant" in hand(s, a)
  end

  test "Berserk isn't cast in a second combat phase of the turn" do
    {s, a, b} = start()
    {fear, s} = put(s, a, "Fear of Missing Out")

    s =
      Enum.reduce(["Lightning Bolt", "Mind Stone", "Grizzly Bears", "Plains"], s, fn n, s ->
        s |> in_graveyard(a, n) |> elem(1)
      end)

    s = s |> lands(a, "Forest", 1) |> to_attacks()
    {berserk, s} = give(s, a, "Berserk")
    s = s |> act!({:attack, fear}) |> act!(:done)
    s = play_until(s, &(&1.stack == [] and &1.priority == a and &1.pending == nil))
    assert {:cast, berserk} in options(s)
    combats = fn s -> Enum.count(State.this_turn(s), &(&1 == {:step, :beginning_of_combat})) end
    s = play_until(s, &(combats.(&1) == 2 and &1.priority == a))
    assert s.turn == 3 and life(s, b) == 18
    refute {:cast, berserk} in options(s)
  end

  test "Dawn's Truce: the player's hexproof ends with the turn" do
    {s, a, b} = table()
    {truce, s} = give(s, a, "Dawn's Truce")
    {bolt, s} = give(s, b, "Lightning Bolt")
    s = s |> lands(a, "Plains", 2) |> lands(b, "Mountain", 1)
    s = s |> act!({:cast, truce}) |> act!(:no_gift) |> pay() |> both_pass() |> act!(:pass)
    s = act!(s, {:cast, bolt})
    assert options(s) == [player(b)]
    s = s |> act!(player(b)) |> pay() |> finish() |> pass_until(at(2, :main1))
    {bolt, s} = give(s, b, "Lightning Bolt")
    s = act!(s, {:cast, bolt})
    assert player(a) in options(s)
  end

  test "two Grave Pacts: a chain until someone has no creature" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Grave Pact")
    {_, s} = put(s, b, "Grave Pact")
    {altar, s} = put(s, a, "Ashnod's Altar")
    {[one | _], s} = put_all(s, a, ["Ornithopter", "Ornithopter", "Ornithopter"])
    {_, s} = put_all(s, b, ["Ornithopter", "Ornithopter", "Ornithopter", "Ornithopter"])
    s = s |> act!({:activate, altar, 0, [one]}) |> finish()
    assert mine(s, a, "Ornithopter") == [] and length(mine(s, b, "Ornithopter")) == 1
  end

  test "Innkeeper's Talent's ward is still to be paid once the Talent has left" do
    {s, a, b} = table()
    {talent, s} = put(s, a, "Innkeeper's Talent", class_level: 2)
    {bears, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 1})
    {plain, s} = put(s, a, "Grizzly Bears")
    {[one, two], s} = Enum.map_reduce([1, 2], s, fn _, s -> give(s, b, "Lightning Bolt") end)
    s = s |> lands(b, "Mountain", 2) |> act!(:pass)
    s = s |> cast(two, [{:permanent, plain}]) |> both_pass()
    refute on_battlefield?(s, plain)
    s = if s.priority == b, do: s, else: act!(s, :pass)
    s = s |> cast(one, [{:permanent, bears}]) |> buried(talent) |> finish(&no/1)
    assert on_battlefield?(s, bears)
  end

  test "Sundering Vitae: an attacker tapped for convoke goes on attacking" do
    {s, a, b} = start()
    {angel, s} = put(s, a, "Serra Angel")
    {stone, s} = put(s, b, "Mind Stone")
    s = s |> to_attacks() |> act!({:attack, angel}) |> act!(:done)
    {vitae, s} = give(s, a, "Sundering Vitae")
    s = s |> lands(a, "Forest", 2) |> act!({:cast, vitae}) |> act!(permanent(stone))

    s =
      Enum.reduce_while(1..5, s, fn _, s ->
        cond do
          not asked?(s, :pay) ->
            {:halt, s}

          o = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 0) == :convoke)) ->
            {:cont, act!(s, o)}

          true ->
            {:cont, act!(s, hd(options(s)))}
        end
      end)

    assert State.permanent(s, angel).tapped
    s = finish_combat(s)
    refute on_battlefield?(s, stone)
    assert life(s, b) == 16
  end

  test "Twisted Image twice: as it was" do
    {s, a, b} = table()
    {angel, s} = put(s, b, "Colossal Dreadmaw")
    {_, s} = put(s, b, "Loxodon Warhammer", attached_to: angel)
    {[one, two], s} = Enum.map_reduce([1, 2], s, fn _, s -> give(s, a, "Twisted Image") end)
    s = lands(s, a, "Island", 2)
    s = s |> cast(one, [{:permanent, angel}]) |> both_pass()
    assert size(s, angel) == {6, 9}
    s = s |> cast(two, [{:permanent, angel}]) |> both_pass()
    assert size(s, angel) == {9, 6}
  end

  test "Shared Animosity: a Merfolk Rogue and a Human Wizard share nothing" do
    {s, a, _} = start()
    {_, s} = put(s, a, "Shared Animosity")
    {[one, two], s} = put_all(s, a, ["Thieving Skydiver", "Snapcaster Mage"])
    s = s |> to_attacks() |> act!({:attack, one}) |> act!({:attack, two}) |> act!(:done)
    power = fn s, id -> elem(size(s, id), 0) end
    before = {power.(s, one), power.(s, two)}
    s = finish(s)
    assert {power.(s, one), power.(s, two)} == before
  end
end
