defmodule Doppelgang.OnAStickR4QuickTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  describe "Aven Interrupter" do
    test "exiles target spell, plotted; its owner pays {2} more to cast it from exile" do
      {s, first, second} = start()
      s = s |> lands(first, "Forest", 2) |> lands(second, "Plains", 3)
      {bears, s} = give(s, first, "Grizzly Bears")
      {aven, s} = give(s, second, "Aven Interrupter")
      s = s |> main(first) |> cast(bears) |> act!(:pass)
      s = cast(s, aven)
      s = s |> act!(:pass) |> act!(:pass)
      assert [{:target, {:spell, _}} = target] = options(s)
      s = s |> act!(target) |> resolve()

      assert [%{card: %{name: "Grizzly Bears"}, may_cast: {:plotted, 1}, id: bears}] =
               State.player(s, first).exile

      assert Enum.any?(s.battlefield, &(&1.card.name == "Aven Interrupter"))

      s = pass_until(s, at(3, :main1))
      assert {:cast_with, bears, :plotted} in options(s)
      s = s |> act!({:cast_with, bears, :plotted}) |> pay() |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      # Free, but {2} more from exile: both Forests.
      assert Enum.count(s.battlefield, &(&1.controller == first and &1.tapped)) == 2
    end
  end

  defp stack_library(s, p, names) do
    {objects, next} =
      Enum.map_reduce(names, s.next_id, fn name, id ->
        {%Object{id: id, card: Card.get(name), owner: p, controller: p}, id + 1}
      end)

    s
    |> State.update_player(p, &%{&1 | library: objects ++ &1.library})
    |> Map.put(:next_id, next)
  end

  describe "Wildsear, Scouring Maw" do
    test "an enchantment spell cast from hand has cascade; a creature spell doesn't" do
      {s, first, _} = start()
      {_wildsear, s} = put(s, first, "Wildsear, Scouring Maw")
      s = s |> lands(first, "Swamp", 3) |> lands(first, "Forest", 2)
      s = stack_library(s, first, ["Forest", "Phyrexian Arena", "Grizzly Bears"])
      {arena, s} = give(s, first, "Phyrexian Arena")
      s = s |> main(first) |> cast(arena)
      assert [%{ability: %{}}, %{ability: nil}] = s.stack
      s = s |> act!(:pass) |> act!(:pass)

      assert %{kind: :may, context: %{action: [{:cast_card, _, {:max_mana_value, 2, :free}}]}} =
               decision(s)

      s = s |> act!(:yes) |> pay() |> resolve()
      names = for o <- s.battlefield, o.controller == first, do: o.card.name
      assert "Grizzly Bears" in names and "Phyrexian Arena" in names

      # A creature spell from hand has no cascade.
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> State.update_player(first, &%{&1 | lands_played: 1}) |> cast(bears)
      assert [%{ability: nil}] = s.stack
    end
  end

  describe "Carnage, Crimson Chaos" do
    test "returns a creature card that must attack and is sacrificed after hitting a player" do
      {s, first, second} = start()
      s = s |> lands(first, "Swamp", 2) |> lands(first, "Mountain", 2)

      bears = %Object{
        id: s.next_id,
        card: Card.get("Grizzly Bears"),
        owner: first,
        controller: first
      }

      s = State.update_player(%{s | next_id: s.next_id + 1}, first, &%{&1 | graveyard: [bears]})
      {carnage, s} = give(s, first, "Carnage, Crimson Chaos")
      s = s |> main(first) |> cast(carnage) |> resolve()
      s = s |> act!({:target, {:card, bears.id}}) |> resolve()
      returned = Enum.find(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      assert :attacks_each_combat in Doppelgang.Characteristics.keywords(s, returned)

      # It must attack (not an option to leave out), and is sacrificed after hitting the
      # player.
      s = to_attacks(s)
      refute {:attack, returned.id} in options(s)
      s = s |> attack([]) |> finish_combat()
      assert life(s, second) == 18
      refute on_battlefield?(s, returned.id)
      assert "Grizzly Bears" in graveyard(s, first)
    end

    test "mayhem: cast from the graveyard the turn it was discarded" do
      {s, first, _} = start()
      s = s |> lands(first, "Swamp", 1) |> lands(first, "Mountain", 1)
      {carnage, s} = give(s, first, "Carnage, Crimson Chaos")
      s = main(s, first)
      refute Enum.any?(options(s), &match?({:cast_with, _, :mayhem}, &1))
      {_, s} = State.discard(s, first, carnage)

      assert [{:cast_with, _, :mayhem} = cast] =
               Enum.filter(options(s), &match?({:cast_with, _, :mayhem}, &1))

      s = s |> act!(cast) |> pay() |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.name == "Carnage, Crimson Chaos"))
    end
  end

  describe "Fallen Shinobi" do
    test "its combat damage exiles the top two of that player's library; play them free" do
      {s, first, second} = start()
      {_shinobi, s} = put(s, first, "Fallen Shinobi")
      s = s |> to_attacks() |> stack_library(second, ["Grizzly Bears", "Forest"])
      shinobi = Enum.find(s.battlefield, &(&1.card.name == "Fallen Shinobi"))
      s = s |> attack([shinobi.id]) |> finish_combat()
      assert life(s, second) == 15
      exiled = State.player(s, second).exile
      assert Enum.all?(exiled, &(&1.cast_by == first and &1.pay == :free))
      bears = Enum.find(exiled, &(&1.card.name == "Grizzly Bears"))
      forest = Enum.find(exiled, &(&1.card.name == "Forest"))
      s = pass_until(s, &(&1.step == :main2 and &1.pending == nil and &1.stack == []))
      assert {:play_exiled_land, forest.id} in options(s)
      s = s |> act!({:play_exiled_land, forest.id})

      assert %{controller: ^first, owner: ^second} =
               Enum.find(s.battlefield, &(&1.card.name == "Forest"))

      s = s |> act!({:cast_with, bears.id, :may_play}) |> pay() |> resolve()
      assert %{controller: ^first} = Enum.find(s.battlefield, &(&1.card.name == "Grizzly Bears"))
    end
  end

  describe "Nashi, Moon Sage's Scion" do
    test "exiles the top card of each library; play one, paying life rather than mana" do
      {s, first, second} = start()
      {_nashi, s} = put(s, first, "Nashi, Moon Sage's Scion")
      s = to_attacks(s)

      s =
        s |> stack_library(first, ["Lightning Bolt"]) |> stack_library(second, ["Grizzly Bears"])

      nashi = Enum.find(s.battlefield, &(&1.card.name == "Nashi, Moon Sage's Scion"))
      s = s |> attack([nashi.id]) |> finish_combat()
      assert life(s, second) == 17
      [bolt] = State.player(s, first).exile
      [bears] = State.player(s, second).exile
      s = pass_until(s, &(&1.step == :main2 and &1.pending == nil and &1.stack == []))
      opts = options(s)

      assert {:cast_with, bolt.id, :may_play} in opts and
               {:cast_with, bears.id, :may_play} in opts

      life = life(s, first)
      s = s |> act!({:cast_with, bears.id, :may_play}) |> pay() |> resolve()
      assert life(s, first) == life - 2
      assert Enum.any?(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      refute Enum.any?(options(s), &match?({:cast_with, _, :may_play}, &1))
    end
  end

  describe "Silent Hallcreeper" do
    test "each mode once: counters, then a card, then a copy of another creature" do
      {s, first, _second} = start()
      {creeper, s} = put(s, first, "Silent Hallcreeper")
      {_bears, s} = put(s, first, "Grizzly Bears")

      hit = fn s, turn ->
        s = pass_until(s, &(&1.turn == turn and &1.step == :declare_attackers))
        s = attack(s, [creeper])
        pass_until(s, &(decision(&1).kind != :priority))
      end

      s = hit.(s, 3)
      assert %{kind: :choose_modes, options: [modes: [0], modes: [1], modes: [2]]} = decision(s)
      s = s |> act!({:modes, [0]}) |> resolve()
      assert State.permanent(s, creeper).counters == %{p1p1: 2}

      s = hit.(s, 5)
      assert %{kind: :choose_modes, options: [modes: [1], modes: [2]]} = decision(s)
      hand = length(State.hand(s, first))
      s = s |> act!({:modes, [1]}) |> resolve()
      assert length(State.hand(s, first)) == hand + 1

      s = hit.(s, 7)
      assert %{kind: :choose_modes, options: [modes: [2]]} = decision(s)
      s = act!(s, {:modes, [2]})
      s = s |> act!(hd(options(s))) |> resolve()
      assert State.permanent(s, creeper).card.name == "Grizzly Bears"
    end
  end
end
