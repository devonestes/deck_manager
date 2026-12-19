defmodule Doppelgang.SearchTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, Oracle, State}

  defp effects(text) do
    {:ok, card, _} = Oracle.parse("Seeker {2}\nSorcery\n#{text}")
    card.spell.effects
  end

  describe "reading a search (701.19)" do
    test "a card of any kind is a requirement with no filters" do
      assert [{:search_card, [[]], :hand}] =
               effects("Search your library for a card, put it into your hand, then shuffle.")

      assert [{:search_card, [[]], :graveyard}] =
               effects(
                 "Search your library for any card, put that card into your graveyard, then shuffle."
               )
    end

    test "a count is one search for each card" do
      assert [{:search_land, %{types: :any, basic: true}, :battlefield_tapped} = land, land] =
               effects(
                 "Search your library for up to two basic land cards, put them onto the battlefield tapped, then shuffle."
               )

      assert [_, _, _] =
               effects(
                 "Search your library for up to three artifact cards, reveal them, put them into your graveyard, then shuffle."
               )
    end

    test "a kind of card: subtype, supertype, keyword, mana value" do
      assert [{:search_card, [[subtypes: [:equipment]]], :battlefield}] =
               effects(
                 "Search your library for an Equipment card, put it onto the battlefield, then shuffle."
               )

      assert [{:search_card, [[types: [:creature], supertype: :legendary]], :hand}] =
               effects(
                 "Search your library for a legendary creature card, reveal it, put it into your hand, then shuffle."
               )

      assert [{:search_card, [[types: [:creature], with: :defender]], :hand}] =
               effects(
                 "Search your library for a creature card with defender, reveal it, and put it into your hand, then shuffle."
               )

      assert [{:search_card, [[:permanent, {:not_type, :land}, {:max_mana_value, 3}]], :hand}] =
               effects(
                 "Search your library for a nonland permanent card with mana value 3 or less, put it into your hand, then shuffle."
               )
    end

    test "alternatives are one search for any of them" do
      assert [{:search_card, [[types: [:instant]], [types: [:sorcery]]], :hand}] =
               effects(
                 "Search your library for an instant or sorcery card, put it into your hand, then shuffle."
               )

      assert [{:search_card, [[subtypes: [:bird]], [{:types, [:land]} | _]], :hand}] =
               effects(
                 "Search your library for a Bird or basic land card, reveal it, put it into your hand, then shuffle."
               )
    end

    test "a card of each kind is a search for each" do
      assert [
               {:search_card, [[subtypes: [:aura]]], :hand},
               {:search_card, [[subtypes: [:equipment]]], :hand}
             ] =
               effects(
                 "Search your library for an Aura card and/or an Equipment card, reveal them, put them into your hand, then shuffle."
               )
    end

    test "named as the card is" do
      assert [{:search_card, [[named: :self]], :battlefield_tapped}] =
               effects(
                 "Search your library for a card named ~, put it onto the battlefield tapped, then shuffle."
               )
    end

    test "what the engine can't check is unreadable, not misread" do
      assert {:error, _, _} =
               Oracle.parse(
                 "Seeker {2}\nSorcery\nSearch your library for a creature card with mana value less than X, put it onto the battlefield, then shuffle."
               )
    end
  end

  describe "resolving a search" do
    defp cast_search(text, library, name \\ "Seeker") do
      {s, first, _} = start([library, library])
      {:ok, card, _} = Oracle.parse("#{name} {2}\nSorcery\n#{text}")
      object = %Object{id: s.next_id, card: struct!(Card, card), owner: first, controller: first}
      s = State.update_player(s, first, &%{&1 | hand: [object | &1.hand]})
      s = %{s | next_id: s.next_id + 1}
      s = lands(s, first, "Plains", 2)
      s = s |> pass_until(at(1, :main1)) |> State.update_player(first, &%{&1 | lands_played: 1})
      {s |> cast(object.id) |> act!(:pass) |> act!(:pass), first}
    end

    defp deck(names),
      do: List.duplicate("Plains", 12) ++ names ++ List.duplicate("Plains", 48 - length(names))

    test "a tutor finds any card into the hand" do
      {s, first} =
        cast_search(
          "Search your library for a card, put it into your hand, then shuffle.",
          deck(["Grizzly Bears"])
        )

      assert %{kind: :search, context: %{found: found}} = decision(s)
      assert Enum.sort(Enum.map(found, & &1.card.name)) == ["Grizzly Bears", "Plains"]
      bears = Enum.find(found, &(&1.card.name == "Grizzly Bears"))
      s = act!(s, {:search, bears.id})
      assert Enum.any?(State.player(s, first).hand, &(&1.card.name == "Grizzly Bears"))
      assert {:shuffle, first} in Doppelgang.events(s)
    end

    test "a kind of card goes onto the battlefield" do
      {s, _first} =
        cast_search(
          "Search your library for a creature card with mana value 2 or less, put it onto the battlefield, then shuffle.",
          deck(["Grizzly Bears", "Serra Angel", "Llanowar Elves"])
        )

      assert %{kind: :search, context: %{found: found}} = decision(s)
      assert Enum.sort(Enum.map(found, & &1.card.name)) == ["Grizzly Bears", "Llanowar Elves"]
      elves = Enum.find(found, &(&1.card.name == "Llanowar Elves"))
      s = act!(s, {:search, elves.id})
      assert Enum.any?(s.battlefield, &(&1.card.name == "Llanowar Elves"))
    end

    test "up to two basic lands enter tapped, one search for each" do
      {s, _first} =
        cast_search(
          "Search your library for up to two basic land cards, put them onto the battlefield tapped, then shuffle.",
          deck(["Forest", "Forest", "Island"])
        )

      forest = Enum.find(decision(s).context.found, &(&1.card.name == "Forest"))
      s = act!(s, {:search, forest.id})
      island = Enum.find(decision(s).context.found, &(&1.card.name == "Island"))
      s = act!(s, {:search, island.id})

      assert [%{tapped: true}, %{tapped: true}] =
               Enum.filter(s.battlefield, &(&1.card.name in ["Forest", "Island"]))
    end

    test "a card named as the source is found by that name" do
      {s, _first} =
        cast_search(
          "Search your library for a card named ~, put it into your hand, then shuffle.",
          deck(["Llanowar Elves", "Grizzly Bears"]),
          "Grizzly Bears"
        )

      assert [%{card: %{name: "Grizzly Bears"}}] = decision(s).context.found
    end

    test "a card goes into the graveyard" do
      {s, first} =
        cast_search(
          "Search your library for a card, put it into your graveyard, then shuffle.",
          deck(["Grizzly Bears"])
        )

      bears = Enum.find(decision(s).context.found, &(&1.card.name == "Grizzly Bears"))
      s = act!(s, {:search, bears.id})
      assert "Grizzly Bears" in graveyard(s, first)
    end
  end
end
