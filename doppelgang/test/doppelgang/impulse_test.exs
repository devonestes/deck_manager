defmodule Doppelgang.ImpulseTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, State}

  # Seven Plains to draw, then these on top of the library.
  defp start_with(top) do
    deck = List.duplicate("Plains", 7) ++ top ++ List.duplicate("Plains", 20)
    start([deck, deck])
  end

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp ready(card, lands, top) do
    {s, first, second} = start_with(top)
    s = Enum.reduce(lands, s, fn {name, n}, s -> lands(s, first, name, n) end)
    {id, s} = give(s, first, card)
    {main(s, first), first, second, id}
  end

  defp exiled(s, p), do: State.player(s, p).exile
  defp exiled_id(s, p, name), do: Enum.find(exiled(s, p), &(&1.card.name == name)).id

  describe "exile the top cards; you may play them (impulse draw)" do
    test "Reckless Impulse: cast and play them until the end of your next turn" do
      {s, first, _, impulse} =
        ready("Reckless Impulse", [{"Mountain", 4}], ["Lightning Bolt", "Mountain"])

      s = s |> cast(impulse) |> resolve()

      assert Enum.map(exiled(s, first), & &1.card.name) |> Enum.sort() == [
               "Lightning Bolt",
               "Mountain"
             ]

      bolt = exiled_id(s, first, "Lightning Bolt")
      mountain = exiled_id(s, first, "Mountain")
      assert {:cast_with, bolt, :may_play} in options(s)
      # This turn's land play is used already.
      refute {:play_exiled_land, mountain} in options(s)

      # On their next turn (turn 3) both are still playable.
      s = s |> pass_until(at(3, :main1))
      assert {:cast_with, bolt, :may_play} in options(s)
      assert {:play_exiled_land, mountain} in options(s)
      s = act!(s, {:play_exiled_land, mountain})
      assert Enum.count(s.battlefield, &(&1.card.name == "Mountain")) == 5
      refute Enum.any?(options(s), &match?({:play_exiled_land, _}, &1))

      # After that turn, no longer.
      s = pass_until(s, at(5, :main1))
      refute Enum.any?(options(s), &match?({:cast_with, _, :may_play}, &1))
      # The permission went with the card's leaving exile, or with its turn.
      assert [%{card: %{name: "Lightning Bolt"}, may_cast: {:may_play, 3}}] = exiled(s, first)
    end

    test "casting an exiled card follows the normal timing rules" do
      {s, first, second, impulse} =
        ready("Reckless Impulse", [{"Mountain", 4}], ["Grizzly Bears", "Lightning Bolt"])

      s = s |> cast(impulse) |> resolve()
      bears = exiled_id(s, first, "Grizzly Bears")
      bolt = exiled_id(s, first, "Lightning Bolt")
      s = pass_until(s, &(&1.turn == 2 and &1.step == :upkeep and &1.priority == first))
      # An instant on the opponent's turn, but not a creature.
      assert {:cast_with, bolt, :may_play} in options(s)
      refute {:cast_with, bears, :may_play} in options(s)
      s = s |> act!({:cast_with, bolt, :may_play}) |> act!({:target, {:player, second}}) |> pay()
      s = pass_until(s, &(&1.stack == []))
      assert life(s, second) == 17
      assert "Lightning Bolt" in graveyard(s, first)
    end

    test "Seize Opportunity: the second mode pumps up to two creatures" do
      {s, first, _, seize} = ready("Seize Opportunity", [{"Mountain", 3}], [])
      {bears, s} = put(s, first, "Grizzly Bears")
      s = act!(s, {:cast, seize})
      s = act!(s, {:modes, [1]})
      s = s |> act!({:target, {:permanent, bears}}) |> pay()
      s = resolve(s)
      assert Doppelgang.Characteristics.power(s, State.permanent(s, bears)) == 4
    end
  end

  describe "a card exiled to be played only this turn" do
    test "Dark-Dweller Oracle: it can't be played on a later turn" do
      {s, first, _, oracle} = ready("Dark-Dweller Oracle", [{"Mountain", 4}], ["Shock"])
      s = s |> cast(oracle) |> resolve()
      {bears, s} = put(s, first, "Grizzly Bears")
      oracle = Enum.find(s.battlefield, &(&1.card.name == "Dark-Dweller Oracle")).id
      s = act!(s, {:activate, oracle, 0})
      s = s |> act!({:sacrifice, bears}) |> pay() |> resolve()
      shock = exiled_id(s, first, "Shock")
      assert {:cast_with, shock, :may_play} in options(s)
      s = pass_until(s, &(&1.turn == 2 and &1.step == :upkeep and &1.priority == first))
      refute {:cast_with, shock, :may_play} in options(s)
    end
  end

  describe "boast (702.142)" do
    test "only if it attacked this turn, and only once each turn" do
      {s, first, _} = start_with(["Plains", "Plains", "Plains"])
      s = lands(s, first, "Mountain", 3)
      {walker, s} = put(s, first, "Tuskeri Firewalker")
      boast? = fn s -> Enum.any?(options(s), &match?({:activate, ^walker, _}, &1)) end
      s = pass_until(s, at(3, :main1))
      refute boast?.(s)

      s = s |> to_attacks() |> attack([walker])
      assert boast?.(s)
      s = s |> act!({:activate, walker, 0}) |> pay() |> resolve()
      assert [%{card: %{name: "Plains"}}] = exiled(s, first)
      refute boast?.(s)
    end
  end

  describe "cast-from-exile triggers" do
    test "Clockwork Percussionist: when it dies, exile the top card until your next turn" do
      {s, first, second, _} = ready("Mountain", [{"Mountain", 1}], ["Lightning Bolt"])
      {drummer, s} = put(s, first, "Clockwork Percussionist")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = lands(s, second, "Mountain", 1)
      s = s |> act!(:pass)
      s = s |> act!({:cast, bolt}) |> act!({:target, {:permanent, drummer}}) |> pay()
      s = pass_until(s, &(&1.stack == [] and &1.priority == first))
      assert "Clockwork Percussionist" in graveyard(s, first)
      assert [%{card: %{name: "Lightning Bolt"}}] = exiled(s, first)
    end

    test "Scholar of Combustion: cast an instant or sorcery from exile, not play a land" do
      {s, first, second, scholar} = ready("Scholar of Combustion", [{"Mountain", 5}], [])

      object = %Object{
        id: s.next_id,
        card: Card.get("Lightning Bolt"),
        owner: first,
        controller: first
      }

      s = State.update_player(s, first, &%{&1 | graveyard: [object | &1.graveyard]})
      s = %{s | next_id: s.next_id + 1}
      s = s |> cast(scholar) |> act!(:pass) |> act!(:pass)
      s = act!(s, {:target, {:card, object.id}})
      s = resolve(s)
      bolt = exiled_id(s, first, "Lightning Bolt")
      assert [%{id: ^bolt, may_cast: {:may_cast, 3}}] = exiled(s, first)
      s = s |> act!({:cast_with, bolt, :may_cast}) |> act!({:target, {:player, second}}) |> pay()
      s = resolve(s)
      assert life(s, second) == 17
    end
  end
end
