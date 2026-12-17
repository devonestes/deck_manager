defmodule Doppelgang.OnAStickRestBTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Object, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp named(s, name), do: Enum.filter(s.battlefield, &(&1.card.name == name))

  defp bury(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  defp found(s), do: for(o <- decision(s).context.found, do: o.card.name) |> Enum.sort()

  describe "searching for a card of a kind (701.19)" do
    test "Starfield Shepherd: a basic Plains or a creature card with mana value 1 or less" do
      library = ["Grizzly Bears", "Llanowar Elves", "Plains", "Island", "Phyrexian Arena"]
      deck = List.duplicate("Island", 7) ++ library ++ List.duplicate("Island", 20)
      {s, first, _second} = start([deck, deck])
      s = lands(s, first, "Plains", 5)
      {shepherd, s} = give(s, first, "Starfield Shepherd")
      s = s |> main(first) |> cast(shepherd) |> resolve()
      assert %{kind: :search} = decision(s)
      assert found(s) == ["Llanowar Elves", "Plains"]
    end

    test "Pia, Aether Ascetic: an enchantment card, after discarding" do
      library = ["Grizzly Bears", "Phyrexian Arena", "Faith's Fetters"]
      deck = List.duplicate("Island", 7) ++ library ++ List.duplicate("Island", 20)
      {s, first, _second} = start([deck, deck])
      s = lands(s, first, "Forest", 3)
      {pia, s} = give(s, first, "Pia, Aether Ascetic")
      s = s |> main(first) |> cast(pia) |> resolve()
      assert %{kind: :may} = decision(s)
      s = act!(s, :yes)
      s = if decision(s).kind == :search, do: s, else: act!(s, hd(options(s)))
      assert %{kind: :search} = decision(s)
      assert found(s) == ["Faith's Fetters", "Phyrexian Arena"]
    end
  end

  describe "tokens" do
    test "Wurmcoil Engine: two different Phyrexian Wurms, one with each keyword" do
      {s, first, _second} = start()
      {wurmcoil, s} = put(s, first, "Wurmcoil Engine")
      s = pass_until(s, at(1, :main1))
      s = State.destroy(s, State.permanent(s, wurmcoil))
      s = s |> pass_until(&(&1.stack != [])) |> resolve()
      wurms = Enum.filter(s.battlefield, &(:wurm in &1.card.subtypes))
      assert length(wurms) == 2
      assert Enum.sort(Enum.map(wurms, & &1.card.keywords)) == [[:deathtouch], [:lifelink]]
      assert Enum.all?(wurms, &(&1.card.power == 3 and :artifact in &1.card.types))
    end

    test "Sentinel of the Nameless City: a Map token whose creature explores" do
      {s, first, _second} = start()
      s = lands(s, first, "Forest", 3)
      {sentinel, s} = give(s, first, "Sentinel of the Nameless City")
      s = s |> main(first) |> cast(sentinel) |> resolve()
      assert [map] = named(s, "Map")
      assert [%{effects: [{:explore, 0}], sorcery: true}] = map.card.abilities
    end
  end

  describe "keyword counters (122.1b)" do
    test "Qarsi Revenant's renew: a flying, a deathtouch and a lifelink counter" do
      {s, first, _} = start()
      s = lands(s, first, "Swamp", 3)
      {revenant, s} = bury(s, first, "Qarsi Revenant")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = pass_until(s, at(1, :main1))
      s = s |> act!({:activate_in_graveyard, revenant, 0}) |> act!({:target, {:permanent, bears}})
      s = s |> pay() |> resolve()
      assert State.permanent(s, bears).counters == %{flying: 1, deathtouch: 1, lifelink: 1}

      for k <- [:flying, :deathtouch, :lifelink],
          do: assert(Characteristics.has?(s, State.permanent(s, bears), k))
    end
  end
end
