defmodule Doppelgang.OptionalCostsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp untapped(s, p), do: Enum.count(s.battlefield, &(&1.controller == p and not &1.tapped))

  describe "buyback (702.27)" do
    test "Capsize with buyback returns to its owner's hand as it resolves" do
      {s, first, second} = start()
      {bears, s} = put(s, second, "Grizzly Bears")
      s = lands(s, first, "Island", 6)
      {capsize, s} = give(s, first, "Capsize")
      s = s |> main(first) |> act!({:cast, capsize})
      assert %{kind: :buyback, options: [:buyback, :no_buyback]} = decision(s)
      s = s |> act!(:buyback) |> act!({:target, {:permanent, bears}}) |> pay()
      assert untapped(s, first) == 0
      s = resolve(s)
      refute on_battlefield?(s, bears)
      assert Enum.any?(State.hand(s, first), &(&1.card.name == "Capsize"))
      assert graveyard(s, first) == []
    end

    test "without buyback it goes to the graveyard; buyback isn't offered if unaffordable" do
      {s, first, second} = start()
      {bears, s} = put(s, second, "Grizzly Bears")
      s = lands(s, first, "Island", 5)
      {capsize, s} = give(s, first, "Capsize")
      s = s |> main(first) |> act!({:cast, capsize})
      assert decision(s).kind == :target
      s = s |> act!({:target, {:permanent, bears}}) |> pay() |> resolve()
      assert graveyard(s, first) == ["Capsize"]
    end

    test "a countered spell with buyback goes to the graveyard" do
      {s, first, second} = start()
      {bears, s} = put(s, second, "Grizzly Bears")
      s = lands(s, first, "Island", 6)
      s = lands(s, second, "Island", 2)
      {capsize, s} = give(s, first, "Capsize")
      {counter, s} = give(s, second, "Counterspell")
      s = s |> main(first) |> act!({:cast, capsize}) |> act!(:buyback)
      s = s |> act!({:target, {:permanent, bears}}) |> pay() |> act!(:pass)
      [spell] = s.stack
      s = s |> act!({:cast, counter}) |> act!({:target, {:spell, spell.id}}) |> pay() |> resolve()
      assert graveyard(s, first) == ["Capsize"]
    end
  end

  describe "bargain (702.166)" do
    test "Candy Grapple bargained sacrifices a token and gives -5/-5" do
      {s, first, second} = start()
      {ogre, s} = put(s, second, "Grizzly Bears")
      s = lands(s, first, "Swamp", 2)
      {grapple, s} = give(s, first, "Candy Grapple")
      s = main(s, first)
      # Nothing to sacrifice: no bargain offered.
      s1 = act!(s, {:cast, grapple})
      assert decision(s1).kind == :target

      {bears, s} = put(s, first, "Grizzly Bears")
      {treasure, s} = put(s, first, "Grizzly Bears", token: true)
      s = act!(s, {:cast, grapple})
      assert %{kind: :bargain} = decision(s)
      s = s |> act!(:bargain) |> act!({:target, {:permanent, ogre}})
      assert %{kind: :sacrifice, options: [{:sacrifice, ^treasure}]} = decision(s)
      s = s |> act!({:sacrifice, treasure}) |> pay()
      assert on_battlefield?(s, bears)
      refute on_battlefield?(s, treasure)
      [spell] = s.stack
      assert spell.bargained
      s = act!(s, :pass)
      s = act!(s, :pass)
      refute on_battlefield?(s, ogre)
    end

    test "not bargained, -3/-3" do
      {s, first, second} = start()
      {wurm, s} = put(s, second, "Grizzly Bears", counters: %{p1p1: 3})
      {_token, s} = put(s, first, "Grizzly Bears", token: true)
      s = lands(s, first, "Swamp", 2)
      {grapple, s} = give(s, first, "Candy Grapple")
      s = s |> main(first) |> act!({:cast, grapple}) |> act!(:no_bargain)
      s = s |> act!({:target, {:permanent, wurm}}) |> pay() |> act!(:pass) |> act!(:pass)
      assert Characteristics.toughness(s, State.permanent(s, wurm)) == 2
    end
  end

  describe "escalate (702.120)" do
    test "Borrowed Grace: both modes cost {1}{W} more" do
      {s, first, _} = start()
      {_bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Plains", 3)
      {grace, s} = give(s, first, "Borrowed Grace")
      s = s |> main(first) |> act!({:cast, grace})
      assert decision(s).options == [{:modes, [0]}, {:modes, [1]}]

      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Plains", 5)
      {grace, s} = give(s, first, "Borrowed Grace")
      s = s |> main(first) |> act!({:cast, grace})
      assert {:modes, [0, 1]} in decision(s).options
      s = s |> act!({:modes, [0, 1]}) |> pay()
      assert untapped(s, first) == 1
      s = resolve(s)
      bears = State.permanent(s, bears)
      assert {Characteristics.power(s, bears), Characteristics.toughness(s, bears)} == {4, 4}
      _ = bears
    end
  end

  describe "spree (702.172)" do
    test "Phantom Interference: each mode adds its cost; at least one" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 2)
      s = lands(s, second, "Forest", 2)
      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.priority == second))
      {interference, s} = give(s, first, "Phantom Interference")
      {bears, s} = give(s, second, "Grizzly Bears")
      s = s |> act!({:cast, bears}) |> pay() |> act!(:pass)
      assert {:cast, interference} in options(s)
      s = act!(s, {:cast, interference})
      # {U} + {3} for the token is more than two lands make.
      assert decision(s).options == [{:modes, [1]}]
      [spell] = Enum.filter(s.stack, &(&1.card.name == "Grizzly Bears"))
      s = s |> act!({:modes, [1]}) |> act!({:target, {:spell, spell.id}}) |> pay()
      s = act!(s, :pass)
      # Second has no mana left to pay {2}.
      s = pass_until(s, &(&1.stack == []))
      assert "Grizzly Bears" in graveyard(s, second)
    end

    test "both modes" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 5)
      s = lands(s, second, "Forest", 2)
      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.priority == second))
      {interference, s} = give(s, first, "Phantom Interference")
      {bears, s} = give(s, second, "Grizzly Bears")
      s = s |> act!({:cast, bears}) |> pay() |> act!(:pass)
      s = act!(s, {:cast, interference})
      assert {:modes, [0, 1]} in decision(s).options
      spell = Enum.find(s.stack, &(&1.card.name == "Grizzly Bears"))
      s = s |> act!({:modes, [0, 1]}) |> act!({:target, {:spell, spell.id}}) |> pay()
      s = pass_until(s, &(&1.stack == []))
      assert Enum.any?(s.battlefield, &(&1.card.name == "Spirit 2/2" and &1.controller == first))
      assert "Grizzly Bears" in graveyard(s, second)
    end
  end

  describe "replicate (702.56)" do
    test "Lose Focus replicated once: a copy, which may target something else" do
      {s, first, second} = start()
      s = lands(s, second, "Island", 4)
      s = lands(s, first, "Forest", 3)
      {bears, s} = give(s, first, "Grizzly Bears")
      {focus, s} = give(s, second, "Lose Focus")
      s = s |> main(first) |> act!({:cast, bears}) |> pay()
      [spell] = s.stack
      s = act!(s, :pass)
      s = act!(s, {:cast, focus})

      assert %{kind: :replicate, options: [{:replicate, 2}, {:replicate, 1}, {:replicate, 0}]} =
               decision(s)

      s = s |> act!({:replicate, 1}) |> act!({:target, {:spell, spell.id}}) |> pay()
      # The replicate trigger goes on the stack above Lose Focus.
      assert [%{ability: %{effects: [{:copy_spell, _, 1}]}}, _, _] = s.stack
      s = s |> act!(:pass) |> act!(:pass)
      id = spell.id
      assert %{kind: :target, options: [{:target, {:spell, ^id}} | _]} = decision(s)

      s = act!(s, {:target, {:spell, spell.id}})
      assert [%{copy: true}, %{card: %{name: "Lose Focus"}, copy: false}, _] = s.stack
      # The copy resolves: first has 1 untapped Forest, can't pay {2}: countered.
      s = s |> act!(:pass) |> act!(:pass)
      assert "Grizzly Bears" in graveyard(s, first)
      s = resolve(s)
      assert graveyard(s, second) == ["Lose Focus"]
      assert s.stack == []
    end
  end
end
