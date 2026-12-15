defmodule Doppelgang.LandsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Knowledge, Mana, State}
  alias Doppelgang.Agents.Rules

  defp main(s), do: pass_until(s, at(1, :main1))

  # A deck whose library (after a seven-card hand of Plains) starts with these cards.
  defp deck(library),
    do: List.duplicate("Plains", 7) ++ library ++ List.duplicate("Plains", 53 - length(library))

  defp mana_options(s, id), do: for({:activate, ^id, i} <- options(s), do: i)

  defp crack(s, fetch) do
    [i] = mana_options(s, fetch)
    act!(s, {:activate, fetch, i})
  end

  # Its land drop made already, so the agent's next choice isn't a land.
  defp main_after_land(s, p),
    do: s |> main() |> State.update_player(p, &%{&1 | lands_played: 1})

  defp rules_choice(s, opts \\ []) do
    decision = decision(s)
    view = Doppelgang.view(s, decision.player)
    {action, _} = Rules.choose(view, decision, Rules.init(decision.player, opts))
    assert action in decision.options
    action
  end

  describe "dual lands (305.6)" do
    test "a dual land has both basic land types' mana abilities and isn't basic" do
      tundra = Card.get("Tundra")
      assert Card.land?(tundra) and tundra.supertypes == []
      assert [%{kind: :mana, add: %{W: 1}}, %{kind: :mana, add: %{U: 1}}] = tundra.abilities
    end

    test "it makes one mana, of either colour: alone it can't pay {W}{U}" do
      {s, first, _} = start()
      s = lands(s, first, "Tundra", 1)
      refute Mana.affordable?(s, first, [:W, :U])
      assert Mana.affordable?(s, first, [:W])
      assert Mana.affordable?(s, first, [:U])
      s = lands(s, first, "Plains", 1)
      assert Mana.affordable?(s, first, [:W, :U])
      refute Mana.affordable?(s, first, [:U, :U])
    end

    test "Counterspell can be cast with a Tundra and an Island, not with a Tundra and a Plains" do
      {s, first, _} = start()
      s = s |> lands(first, "Tundra", 1) |> lands(first, "Plains", 1)
      refute Mana.affordable?(s, first, [:U, :U])
      s = lands(s, first, "Island", 1)
      assert Mana.affordable?(s, first, [:U, :U])
    end

    test "paying offers only taps that leave the rest of the cost payable" do
      {s, first, _} = start()
      {tundra, s} = put(s, first, "Tundra")
      {island, s} = put(s, first, "Island")
      {point, s} = give(s, first, "Pressure Point")
      {lions, s} = put(s, first, "Savannah Lions")
      s = s |> main() |> act!({:cast, point}) |> act!({:target, {:permanent, lions}})
      # {1}{W}: the Tundra must make the white, so tapping it for blue isn't offered.
      assert {:activate, tundra, 0} in options(s)
      refute {:activate, tundra, 1} in options(s)
      assert {:activate, island, 0} in options(s)
    end
  end

  describe "fetch lands" do
    test "cracking one taps and sacrifices it and costs 1 life; the ability uses the stack" do
      {s, first, _} = start([deck(["Tundra"]), deck(["Tundra"])])
      {strand, s} = put(s, first, "Flooded Strand")
      s = main(s) |> crack(strand)
      assert life(s, first) == 19
      refute on_battlefield?(s, strand)
      assert "Flooded Strand" in graveyard(s, first)
      assert [%{ability: %{effects: [{:search_land, [:plains, :island]}]}}] = s.stack
    end

    test "it finds a land with either type, once per name, or nothing (701.19b)" do
      {s, first, _} = start(List.duplicate(deck(["Tundra", "Tundra", "Island", "Swamp"]), 2))
      {strand, s} = put(s, first, "Flooded Strand")
      s = main(s) |> crack(strand) |> resolve()
      assert %{kind: :search, player: ^first, context: %{found: found}} = decision(s)
      assert Enum.map(found, & &1.card.name) |> Enum.sort() == ["Island", "Plains", "Tundra"]
      assert :fail_to_find in options(s)
    end

    test "the land enters untapped, can be tapped at once, isn't a land drop, and the library is shuffled" do
      {s, first, _} = start([deck(["Tundra"]), deck(["Tundra"])])
      {strand, s} = put(s, first, "Flooded Strand")
      s = main(s) |> crack(strand) |> resolve()
      %{context: %{found: found}} = decision(s)
      tundra = Enum.find(found, &(&1.card.name == "Tundra"))
      s = act!(s, {:search, tundra.id})

      land = Enum.find(s.battlefield, &(&1.card.name == "Tundra"))
      refute land.tapped
      assert mana_options(s, land.id) == [0, 1]
      assert State.player(s, first).lands_played == 0
      assert {:shuffle, first} in Doppelgang.events(s)
      assert {:put_onto_battlefield, first, "Tundra", land.id} in Doppelgang.events(s)
      refute Enum.any?(State.player(s, first).library, &(&1.card.name == "Tundra"))
    end

    test "with nothing to find, the library is still shuffled" do
      {s, first, _} = start([List.duplicate("Swamp", 60), List.duplicate("Swamp", 60)])
      {strand, s} = put(s, first, "Flooded Strand")
      s = main(s) |> crack(strand) |> resolve()
      assert decision(s).kind == :priority
      assert {:shuffle, first} in Doppelgang.events(s)
    end

    test "a player can't pay more life than they have (119.4)" do
      {s, first, _} = start([deck(["Tundra"]), deck(["Tundra"])])
      {strand, s} = put(s, first, "Flooded Strand")
      s = main(s)
      assert mana_options(s, strand) == [0]
      s = State.update_player(s, first, &%{&1 | life: 0})
      assert Doppelgang.Activation.options(s, first) == []
    end

    test "card counting sees one fewer land among the hidden cards" do
      deck = deck(["Tundra"])
      {s, first, second} = start([deck, deck])
      {strand, s} = put(s, first, "Flooded Strand")
      s = main(s) |> crack(strand) |> resolve()
      %{context: %{found: found}} = decision(s)
      s = act!(s, {:search, Enum.find(found, &(&1.card.name == "Tundra")).id})
      unseen = Knowledge.unseen(Doppelgang.view(s, second), first, deck ++ ["Flooded Strand"])
      refute Map.has_key?(unseen, "Tundra")
    end
  end

  describe "the rule-based agent" do
    test "cracks a fetch land at once and fetches the dual land" do
      deck = deck(["Island", "Tundra"]) ++ ["Flooded Strand"]
      {s, first, _} = start([deck, deck])
      {strand, s} = put(s, first, "Flooded Strand")
      s = main_after_land(s, first)
      assert {:activate, ^strand, 0} = rules_choice(s, deck: deck)
      s = s |> act!({:activate, strand, 0}) |> resolve()
      {:search, id} = rules_choice(s, deck: deck)
      assert Enum.find(decision(s).context.found, &(&1.id == id)).card.name == "Tundra"
    end

    test "doesn't crack one with nothing left to find, or for its last life" do
      deck = List.duplicate("Swamp", 59) ++ ["Flooded Strand"]
      {s, first, _} = start([deck, deck])
      {_strand, s} = put(s, first, "Flooded Strand")
      s = main_after_land(s, first)
      assert rules_choice(s, deck: deck) == :pass

      deck = deck(["Tundra"]) ++ ["Flooded Strand"]
      {s, first, _} = start([deck, deck])
      {_strand, s} = put(s, first, "Flooded Strand")
      s = s |> main_after_land(first) |> State.update_player(first, &%{&1 | life: 1})
      assert rules_choice(s, deck: deck) == :pass
    end

    test "pays {W} with a Plains rather than a Tundra" do
      {s, first, _} = start()
      {_tundra, s} = put(s, first, "Tundra")
      {plains, s} = put(s, first, "Plains")
      {lions, s} = give(s, first, "Savannah Lions")
      s = s |> pass_until(at(1, :main2)) |> act!({:cast, lions})
      assert rules_choice(s) == {:activate, plains, 0}
    end

    test "pays {1}{W} with two Plains and keeps its Tundra" do
      {s, first, _} = start()
      {tundra, s} = put(s, first, "Tundra")
      s = lands(s, first, "Plains", 2)
      {knight, s} = give(s, first, "Youthful Knight")
      s = s |> pass_until(at(1, :main2)) |> act!({:cast, knight})
      s = Enum.reduce(1..4, s, fn _, s -> act!(s, rules_choice(s)) end)
      assert Enum.any?(s.stack, &(&1.card.name == "Youthful Knight"))
      refute State.permanent(s, tundra).tapped
    end
  end
end
