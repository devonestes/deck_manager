defmodule Doppelgang.CopyTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  # Resolves everything, putting triggers on the stack in the order offered.
  defp settle(s) do
    s = resolve(s)

    case s.pending && decision(s) do
      %{kind: :order_triggers, options: [first | _]} -> s |> act!(first) |> settle()
      _ -> s
    end
  end

  # (A token is known by its size and colour too where another token has its name.)
  defp named(s, name),
    do: Enum.filter(s.battlefield, &(&1.card.name =~ ~r/^#{name}( \d+\/\d+.*)?$/))

  describe "offspring (702.175a)" do
    test "paid, a 1/1 token copy enters, and is another creature entering" do
      {s, first, second} = start()
      {agate, s} = give(s, first, "Agate Instigator")
      s = lands(s, first, "Mountain", 4)
      s = main(s, first) |> act!({:cast, agate})
      assert %{kind: :offspring} = decision(s)
      s = s |> act!({:offspring, 1}) |> pay() |> resolve()

      assert [original, token] = named(s, "Agate Instigator")
      assert token.token and not original.token
      assert Characteristics.power_toughness(s, token) == {1, 1}
      assert Characteristics.power_toughness(s, original) == {1, 3}
      # The original's trigger sees the token enter; the token has the trigger too.
      assert life(s, second) == 19
    end

    test "not paid, no copy" do
      {s, first, _} = start()
      {agate, s} = give(s, first, "Agate Instigator")
      s = lands(s, first, "Mountain", 4)
      s = main(s, first) |> act!({:cast, agate}) |> act!({:offspring, 0}) |> pay() |> resolve()
      assert [_] = named(s, "Agate Instigator")
    end
  end

  describe "squad (702.157a)" do
    test "a copy for each time it was paid; the copies weren't cast, so make none" do
      {s, first, _} = start()
      {infiltrator, s} = give(s, first, "Sicarian Infiltrator")
      s = lands(s, first, "Island", 7)
      hand = length(State.hand(main(s, first), first))
      s = main(s, first) |> act!({:cast, infiltrator})
      assert %{kind: :squad, options: [{:squad, 2}, {:squad, 1}, {:squad, 0}]} = decision(s)
      s = s |> act!({:squad, 2}) |> pay() |> settle()
      assert [_, _, _] = named(s, "Sicarian Infiltrator")
      # Each drew a card as it entered.
      assert length(State.hand(s, first)) == hand - 1 + 3
    end
  end

  describe "prototype (702.160a, 718)" do
    test "cast prototyped it's a red 2/2 with mana value 5, and so are its copies" do
      {s, first, _} = start()
      {battalion, s} = give(s, first, "Skitterbeam Battalion")
      s = lands(s, first, "Mountain", 5)
      s = main(s, first)
      assert {:cast_with, battalion, :prototype} in options(s)
      s = s |> act!({:cast_with, battalion, :prototype}) |> pay() |> resolve()
      assert [_, _, _] = copies = named(s, "Skitterbeam Battalion")

      for o <- copies do
        assert Characteristics.power_toughness(s, o) == {2, 2}
        assert Card.mana_value(o.card) == 5
        assert Card.colours(o.card) == [:R]
      end
    end

    test "a prototyped permanent is the printed card again in its owner's graveyard" do
      {s, first, _} = start()
      {battalion, s} = give(s, first, "Skitterbeam Battalion")
      s = lands(s, first, "Mountain", 5)
      s = s |> main(first) |> act!({:cast_with, battalion, :prototype}) |> pay() |> resolve()
      [o | _] = named(s, "Skitterbeam Battalion")
      s = State.sacrifice(s, first, o)
      assert [%{card: %{power: 4, mana_cost: [9]}}] = State.player(s, first).graveyard
    end
  end

  describe "entering as a copy (707.9)" do
    test "a copy of a creature, with the exception; itself again once it leaves" do
      {s, first, second} = start()
      {bears, s} = put(s, second, "Grizzly Bears")
      {student, s} = give(s, first, "Sakashima's Student")
      s = lands(s, first, "Island", 4)
      s = s |> main(first) |> cast(student) |> resolve()
      assert %{kind: :enter_as_copy, options: [{:copy, ^bears}, :no_copy]} = decision(s)
      s = act!(s, {:copy, bears})
      [copy] = Enum.filter(s.battlefield, &(&1.controller == first and Card.creature?(&1.card)))
      assert copy.card.name == "Grizzly Bears"
      assert copy.card.subtypes == [:bear, :ninja]
      assert Characteristics.power_toughness(s, copy) == {2, 2}

      {_, s} = State.move(s, first, :battlefield, copy.id, :hand)
      assert Enum.any?(State.hand(s, first), &(&1.card.name == "Sakashima's Student"))
    end

    test "or not: a 0/0 that dies" do
      {s, first, second} = start()
      {_bears, s} = put(s, second, "Grizzly Bears")
      {student, s} = give(s, first, "Sakashima's Student")
      s = lands(s, first, "Island", 4)
      s = s |> main(first) |> cast(student) |> resolve() |> act!(:no_copy)
      assert "Sakashima's Student" in graveyard(s, first)
    end
  end

  describe "a token copy that gains haste and is sacrificed at the next end step" do
    test "Chrome Dome" do
      {s, first, _} = start()
      {dome, s} = put(s, first, "Chrome Dome")
      {relic, s} = put(s, first, "Gingerbrute")
      s = lands(s, first, "Plains", 5)
      s = s |> main(first) |> act!({:activate, dome, 0}) |> act!({:target, {:permanent, relic}})
      s = s |> pay() |> resolve()
      assert [_, token] = named(s, "Gingerbrute")
      assert token.token and Characteristics.has?(s, token, :haste)
      # The copy has Chrome Dome's +1/+0, as an artifact creature it controls.
      assert Characteristics.power_toughness(s, token) == {2, 1}
      s = pass_until(s, &(&1.step == :cleanup or &1.turn > 1))
      assert [_] = named(s, "Gingerbrute")
    end
  end

  describe "Satya, Aetherflux Genius" do
    test "an attacking copy, kept at the end step by paying energy equal to its mana value" do
      {s, first, _} = start()
      {satya, s} = put(s, first, "Satya, Aetherflux Genius")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> to_attacks() |> attack([satya]) |> act!({:target, {:permanent, bears}})
      s = settle(s)
      assert [_, token] = named(s, "Grizzly Bears")
      assert token.tapped and token.id in s.attackers
      assert State.player(s, first).energy == 2
      s = pass_until(s, &match?(%{kind: :may}, &1.pending && decision(&1)))
      assert %{options: options} = decision(s)
      s = act!(s, hd(options))
      s = resolve(s)
      assert [_, _] = named(s, "Grizzly Bears")
      assert State.player(s, first).energy == 0
    end
  end

  describe "Springheart Nantuko" do
    defp landfall(attached?) do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")

      {_nantuko, s} =
        put(s, first, "Springheart Nantuko",
          card: Card.bestowed(Card.get("Springheart Nantuko")),
          attached_to: if(attached?, do: bears)
        )

      s = lands(s, first, "Forest", 2)
      {forest, s} = give(s, first, "Forest")
      s = s |> pass_until(at(1, :main1)) |> act!({:play_land, forest})
      {s, first}
    end

    test "attached, paying makes a copy of the enchanted creature" do
      {s, _} = landfall(true)
      s = resolve(s)
      assert %{kind: :may} = decision(s)
      s = s |> act!(:yes) |> pay() |> resolve()
      assert [_, %{token: true}] = named(s, "Grizzly Bears")
      assert named(s, "Insect") == []
    end

    test "attached, not paying makes an Insect" do
      {s, _} = landfall(true)
      s = s |> resolve() |> act!(:no) |> resolve()
      assert [_] = named(s, "Grizzly Bears")
      assert [_] = named(s, "Insect")
    end

    test "not attached, an Insect without asking" do
      {s, _} = landfall(false)
      s = resolve(s)
      assert [_] = named(s, "Insect")
    end
  end

  describe "Niko, Light of Hope" do
    test "Shards are copies of the exiled creature until the next end step, when it returns" do
      {s, first, _} = start()
      {niko, s} = put(s, first, "Niko, Light of Hope")
      {bears, s} = put(s, first, "Grizzly Bears")
      {shard, s} = put(s, first, "Plains")
      s = State.update_permanent(s, shard, &%{&1 | card: Card.token("Shard"), token: true})
      s = lands(s, first, "Plains", 2)
      s = s |> main(first) |> act!({:activate, niko, 0}) |> act!({:target, {:permanent, bears}})
      s = s |> pay() |> resolve()
      refute on_battlefield?(s, bears)
      copy = State.permanent(s, shard)
      assert copy.card.name == "Grizzly Bears" and Card.creature?(copy.card)
      s = pass_until(s, &(&1.step == :end))
      assert State.permanent(s, shard).card.name == "Shard"
      s = resolve(s)
      assert [_] = named(s, "Grizzly Bears")
    end
  end
end
