defmodule Doppelgang.NextNamedSystemsTest do
  # Day and night, Rooms, morph, soulbond, Roles, vanishing, gained suspend and harmonize.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Card, Characteristics, State}

  defp perm(id), do: {:permanent, id}

  defp later do
    {s, a, b} = start()
    s = pass_until(s, at(3, :main1))
    s = State.update_player(s, a, &%{&1 | hand: []})
    {rich(s, a), a, b}
  end

  defp named(s, id), do: State.permanent(s, id).card.name
  defp yes(d), do: if(:yes in d.options, do: :yes, else: hd(d.options))

  describe "day and night (702.145, 731)" do
    test "a turn without spells makes it night, and two spells make it day again" do
      {s, a, b} = later()
      assert s.day_night == nil
      {wolf, s} = give(s, a, "Outland Liberator")
      s = s |> cast(wolf) |> resolve()
      [%{id: wolf}] = mine(s, a, "Outland Liberator")
      assert s.day_night == :day
      # The first player cast a spell in their turn: still day on the second's.
      s = pass_until(s, at(4, :main1))
      assert s.day_night == :day
      # The second player cast nothing in theirs.
      s = pass_until(s, at(5, :upkeep))
      assert s.day_night == :night
      assert named(s, wolf) == "Frenzied Trapbreaker"
      assert size(s, wolf) == {3, 3}
      # One spell isn't enough to make it day; two are.
      s = s |> rich(a) |> pass_until(at(5, :main1))
      {bolt, s} = give(s, a, "Lightning Bolt")
      {again, s} = give(s, a, "Lightning Bolt")
      one = s |> cast(bolt, [{:player, b}]) |> resolve() |> pass_until(at(6, :main1))
      assert one.day_night == :night
      two = s |> cast(bolt, [{:player, b}]) |> resolve()
      two = two |> cast(again, [{:player, b}]) |> resolve() |> pass_until(at(6, :upkeep))
      assert two.day_night == :day
      assert named(two, wolf) == "Outland Liberator"
    end

    test "at night a daybound creature enters transformed" do
      {s, a, _b} = later()
      s = %{s | day_night: :night}
      {wolf, s} = give(s, a, "Reckless Stormseeker")
      s = s |> cast(wolf) |> resolve()
      [slasher] = mine(s, a, "Storm-Charged Slasher")
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :target))
      s = s |> act!({:target, perm(slasher.id)}) |> resolve()
      assert size(s, slasher.id) == {5, 4}
      assert has?(s, slasher.id, :trample)
      # In another zone it's its front face.
      {_, s} = State.leave_battlefield(s, State.permanent(s, slasher.id), :hand)
      assert "Reckless Stormseeker" in hand(s, a)
    end
  end

  describe "Rooms (709.5)" do
    test "a half cast is unlocked as it enters; the other for its cost, as a sorcery" do
      {s, a, b} = later()
      s = rich(s, a)
      {bears, s} = put(s, b, "Grizzly Bears")
      {room, s} = give(s, a, "Meat Locker")
      s = s |> cast(room) |> resolve()
      s = s |> act!({:target, perm(bears)}) |> resolve()
      assert counters(s, bears, :stun) == 2
      [%{id: room, card: card}] = mine(s, a, "Meat Locker")
      assert Card.mana_value(card) == 3
      assert hand(s, a) == []
      assert {:unlock_door, room, "Drowned Diner"} in options(s)
      s = s |> act!({:unlock_door, room, "Drowned Diner"}) |> pay()
      assert Card.mana_value(State.permanent(s, room).card) == 8
      s = finish(s)
      assert length(hand(s, a)) == 2
      refute Enum.any?(options(s), &match?({:unlock_door, _, _}, &1))
      # Not twice for the first door.
      assert counters(s, bears, :stun) == 2
    end

    test "cast as its other half, only that one's abilities work" do
      {s, a, _b} = later()
      {studio, s} = give(s, a, "Painter's Studio")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> cast_with(studio, :split) |> resolve()
      assert s.stack == []
      [%{card: card}] = mine(s, a, "Painter's Studio")
      assert card.doors == ["Defaced Gallery"]
      assert Card.mana_value(card) == 2
      s = s |> to_attacks_now() |> act!({:attack, bears}) |> act!(:done) |> resolve()
      assert size(s, bears) == {3, 2}
    end

    test "a static ability of a locked door does nothing until it's unlocked" do
      {s, a, _b} = later()
      s = lands(s, a, "Island", 3)
      {furnace, s} = put(s, a, "Roaring Furnace")
      s = State.update_permanent(s, furnace, &%{&1 | card: Card.room(&1.card, [])})
      refute State.player_has?(s, a, :no_max_hand_size)
      assert Card.colours(State.permanent(s, furnace).card) == []
      s = s |> act!({:unlock_door, furnace, "Steaming Sauna"}) |> pay()
      assert State.player_has?(s, a, :no_max_hand_size)
      n = length(hand(s, a))
      s = s |> pass_until(at(4, :main1))
      assert length(hand(s, a)) == n + 1
    end

    test "back in a hand it's the whole card; put onto the battlefield both doors are locked" do
      {s, a, _b} = later()
      {suite, s} = give(s, a, "Surgical Suite")
      {_, s} = in_graveyard(s, a, "Grizzly Bears")
      s = s |> cast(suite) |> resolve() |> finish()
      assert length(mine(s, a, "Grizzly Bears")) == 1
      [room] = mine(s, a, "Surgical Suite")
      {_, s} = State.leave_battlefield(s, room, :hand)
      [card] = for o <- State.hand(s, a), do: o.card
      assert card == Card.get("Surgical Suite")
      assert Card.mana_value(card) == 6
      {_, s} = State.put_onto_battlefield(s, a, :hand, hd(State.hand(s, a)).id, [])
      assert hd(mine(s, a, "Surgical Suite")).card.doors == []
    end
  end

  defp to_attacks_now(s),
    do: pass_until(s, &(&1.step == :declare_attackers and &1.pending != nil))

  describe "morph (702.37)" do
    test "cast face down for {3}, turned up for its cost, with its mana" do
      {s, a, b} = later()
      {mystic, s} = give(s, a, "Rattleclaw Mystic")
      s = s |> act!({:cast_with, mystic, :morph})
      assert decision(s).context.cost == [3]
      s = pay(s)
      # The opponent sees a face-down spell, and then a 2/2.
      refute inspect(Doppelgang.View.for_player(s, b).stack) =~ "Rattleclaw"
      s = resolve(s)
      [down] = for o <- s.battlefield, o.card.face_down, do: o
      assert size(s, down.id) == {2, 2}
      assert Characteristics.abilities(s, down) == []
      view = Doppelgang.View.for_player(s, b)
      refute inspect(Enum.find(view.battlefield, &(&1.id == down.id))) =~ "Rattleclaw"
      s = s |> act!({:turn_face_up, down.id}) |> pay()
      assert named(s, down.id) == "Rattleclaw Mystic"
      s = resolve(s)
      assert State.player(s, a).mana |> Map.values() |> Enum.sum() == 3
    end

    test "countered, it's its card again" do
      {s, a, b} = later()
      s = lands(s, b, "Island", 2)
      {mystic, s} = give(s, a, "Rattleclaw Mystic")
      {counter, s} = give(s, b, "Counterspell")
      s = s |> act!({:cast_with, mystic, :morph}) |> pay() |> act!(:pass)
      s = s |> cast(counter, [{:spell, hd(s.stack).id}]) |> resolve()
      assert graveyard(s, a) == ["Rattleclaw Mystic"]
    end

    test "a guess of the hidden cards takes a face-down spell as one of them" do
      {s, a, b} = start()
      s = pass_until(s, at(3, :main1))
      s = rich(s, a)
      deck = ["Rattleclaw Mystic" | List.duplicate("Plains", 59)]
      # One of its Plains is a Rattleclaw Mystic.
      {mystic, s} =
        {hd(State.hand(s, a)).id,
         State.update_player(s, a, fn p ->
           [first | rest] = p.hand
           %{p | hand: [%{first | card: Card.get("Rattleclaw Mystic")} | rest]}
         end)}

      s = s |> act!({:cast_with, mystic, :morph}) |> pay()
      s = %{s | battlefield: Enum.reject(s.battlefield, &(&1.id > 120))}
      view = Doppelgang.View.for_player(s, b)
      decks = %{a => deck, b => List.duplicate("Plains", 60)}
      guess = Doppelgang.Determinize.sample(view, decks, :rand.seed_s(:exsss, 1)) |> elem(0)
      assert hd(guess.stack).card.original != nil
    end
  end

  describe "soulbond (702.95)" do
    test "paired as either enters, both have the ability, till one leaves" do
      {s, a, b} = later()
      {bears, s} = put(s, a, "Grizzly Bears")
      {lookout, s} = give(s, a, "Tandem Lookout")
      s = s |> cast(lookout) |> resolve() |> finish(&yes/1)
      [%{id: lookout}] = mine(s, a, "Tandem Lookout")
      assert Characteristics.paired?(s, State.permanent(s, bears))
      s = s |> to_attacks_now() |> attack([bears])
      s = if s.pending, do: block(s, []), else: s
      s = s |> finish_combat() |> resolve()
      assert life(s, b) == 18
      assert length(hand(s, a)) == 1
      {_, s} = State.leave_battlefield(s, State.permanent(s, lookout), :graveyard)
      refute Characteristics.paired?(s, State.permanent(s, bears))
      # Another that enters later may be paired with a new Lookout only.
      assert Characteristics.triggers(s, State.permanent(s, bears)) == []
    end

    test "a creature that enters later may be paired with it" do
      {s, a, _b} = later()
      {lookout, s} = put(s, a, "Tandem Lookout")
      {bears, s} = give(s, a, "Grizzly Bears")
      s = s |> cast(bears) |> resolve() |> resolve()
      assert options(s) == [:yes, :no]
      s = act!(s, :yes)
      assert Characteristics.paired?(s, State.permanent(s, lookout))
      {lions, s} = give(s, a, "Savannah Lions")
      s = s |> cast(lions) |> resolve()
      assert s.stack == []
    end
  end

  test "Young Hero Role: a second Role replaces the first, and it grows small attackers" do
    {s, a, _b} = later()
    {bears, s} = put(s, a, "Grizzly Bears")
    {one, s} = put(s, a, "Embereth Veteran")
    {two, s} = put(s, a, "Embereth Veteran")
    make = fn s, id -> s |> activate(id, 0, [{:target, perm(bears)}]) |> resolve() end
    s = make.(s, one)
    [role] = mine(s, a, "Young Hero Role")
    assert role.attached_to == bears
    s = make.(s, two)
    [other] = mine(s, a, "Young Hero Role")
    assert other.id != role.id
    s = s |> to_attacks_now() |> act!({:attack, bears}) |> act!(:done) |> resolve()
    assert size(s, bears) == {3, 3}
  end

  describe "vanishing (702.63)" do
    test "Flesh Duplicate's copy lasts three turns" do
      {s, a, _b} = later()
      {bears, s} = put(s, a, "Grizzly Bears")
      {duplicate, s} = give(s, a, "Flesh Duplicate")
      s = s |> cast(duplicate) |> resolve() |> act!({:copy, bears})
      [copy] = for o <- mine(s, a, "Grizzly Bears"), o.id != bears, do: o
      assert counters(s, copy.id, :time) == 3
      s = pass_until(s, at(5, :main1))
      assert counters(s, copy.id, :time) == 2
      s = pass_until(s, at(7, :main1))
      assert counters(s, copy.id, :time) == 1
      s = pass_until(s, at(9, :main1))
      refute on_battlefield?(s, copy.id)
      assert on_battlefield?(s, bears)
    end
  end

  test "Epochrasite comes back from exile after three upkeeps, bigger and with haste" do
    {s, a, _b} = later()
    {rasite, s} = give(s, a, "Epochrasite")
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(rasite) |> resolve()
    [%{id: rasite}] = mine(s, a, "Epochrasite")
    assert size(s, rasite) == {1, 1}
    s = s |> cast(bolt, [perm(rasite)]) |> finish()
    [card] = State.player(s, a).exile
    assert card.counters == %{time: 3}
    s = pass_until(s, at(7, :main1))
    assert hd(State.player(s, a).exile).counters == %{time: 1}
    s = pass_until(s, &(&1.turn == 9 and &1.pending != nil))
    s = s |> act!(:yes) |> resolve()
    [back] = mine(s, a, "Epochrasite")
    assert size(s, back.id) == {4, 4}
    refute back.summoning_sick
  end

  describe "harmonize (702.180)" do
    test "cast from the graveyard, a creature's power off its cost, then exiled" do
      {s, a, _b} = start()
      s = pass_until(s, at(3, :main1))
      s = State.update_player(s, a, &%{&1 | hand: []})
      s = ~w(Forest Island Mountain Island) |> Enum.reduce(s, &lands(&2, a, &1, 1))
      {card, s} = in_graveyard(s, a, "Divination")
      {mage, s} = give(s, a, "Songcrafter Mage")
      s = s |> cast(mage) |> resolve() |> act!({:target, {:card, card}}) |> resolve()
      [%{id: mage}] = mine(s, a, "Songcrafter Mage")
      # {2}{U} with one Island: only by tapping the Mage, power 3.
      cast = {:cast_with, card, :granted_harmonize}
      assert cast in options(s)
      s = act!(s, cast)
      assert options(s) == [{:harmonize, mage}]
      s = s |> act!({:harmonize, mage}) |> pay() |> resolve()
      assert length(hand(s, a)) == 2
      assert State.permanent(s, mage).tapped
      assert Enum.map(State.player(s, a).exile, & &1.card.name) == ["Divination"]
    end
  end

  test "random games with every one of these cards finish without a fault" do
    names =
      "../../priv/cards/next_named.txt"
      |> Path.expand(__DIR__)
      |> File.read!()
      |> String.split(~r/\n\s*\n/, trim: true)
      |> Enum.reject(&String.starts_with?(&1, "#"))
      |> Enum.map(&(&1 |> String.split("\n") |> hd() |> String.replace(~r/\s*\{.*$/, "")))
      |> Enum.reject(&Card.land?(Card.get(&1)))

    for {chunk, i} <- names |> Enum.chunk_every(24) |> Enum.with_index() do
      lands = Enum.flat_map(~w(Plains Island Swamp Mountain Forest), &List.duplicate(&1, 7))
      deck = Enum.take(chunk ++ lands ++ lands, 60)

      result =
        Doppelgang.Game.play(
          [deck, deck],
          [{Doppelgang.Agents.Random, []}, {Doppelgang.Agents.Rules, []}],
          seed: i + 1
        )

      assert result != nil
    end
  end
end
