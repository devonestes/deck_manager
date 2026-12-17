defmodule Doppelgang.OtherPlayersCardsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, State}

  defp bury(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  defp to_main2(s), do: pass_until(s, at(3, :main2))

  defp bears(s), do: Enum.find(s.battlefield, &(&1.card.name == "Grizzly Bears"))

  test "Thief of Sanity exiles one of the top three of that player's library for its controller to cast" do
    {s, first, second} =
      start(List.duplicate(List.duplicate("Grizzly Bears", 60), 2))

    {thief, s} = put(s, first, "Thief of Sanity")
    s = s |> lands(first, "Swamp", 2) |> to_attacks() |> attack([thief])
    s = pass_until(s, &(&1.pending != nil))

    assert %{kind: :dig, player: ^first, options: options} = decision(s)
    assert length(options) == 3
    graveyard = length(State.player(s, second).graveyard)
    s = act!(s, hd(options))
    assert length(State.player(s, second).graveyard) == graveyard + 2
    assert [exiled] = State.player(s, second).exile

    assert %{owner: ^second, cast_by: ^first, any_type: true, may_cast: {:may_cast, :exiled}} =
             exiled

    # Two Swamps pay for {1}{G}: mana of any type can be spent to cast it.
    s = to_main2(s)
    assert {:cast_with, exiled.id, :may_cast} in options(s)
    refute {:cast_with, exiled.id, :may_cast} in Doppelgang.Casting.options(s, second)
    s = s |> act!({:cast_with, exiled.id, :may_cast}) |> pay() |> resolve()
    assert %{owner: ^second, controller: ^first} = bears(s)
  end

  test "Tinybones casts a nonland permanent card from that player's graveyard, with any mana" do
    {s, first, second} = start()
    {tinybones, s} = put(s, first, "Tinybones, the Pickpocket")
    {card, s} = bury(s, second, "Grizzly Bears")
    {_land, s} = bury(s, second, "Forest")
    s = s |> lands(first, "Swamp", 2) |> to_attacks() |> attack([tinybones])
    s = pass_until(s, &(&1.pending != nil))

    # 115.1: only the nonland permanent card can be the target.
    assert %{kind: :target, options: [{:target, {:card, ^card}}]} = decision(s)
    s = s |> act!({:target, {:card, card}}) |> resolve()
    assert %{kind: :may} = decision(s)
    s = s |> act!(:yes) |> pay() |> resolve()
    assert %{owner: ^second, controller: ^first} = bears(s)
    refute "Grizzly Bears" in graveyard(s, second)
  end

  test "Transcendent Dragon counters a spell into exile, then its controller may cast it free" do
    {s, first, second} = start()
    {bolt, s} = give(s, first, "Lightning Bolt")
    {dragon, s} = give(s, first, "Transcendent Dragon")
    s = s |> lands(first, "Mountain", 1) |> lands(first, "Island", 6)
    s = pass_until(s, at(1, :main1))
    s = cast(s, bolt, [{:player, second}])
    s = s |> act!({:cast, dragon}) |> pay()
    s = s |> act!(:pass) |> act!(:pass)
    # The Dragon resolves; its trigger targets the Bolt.
    s = s |> act!({:target, {:spell, Enum.find(s.stack, &(&1.card.name == "Lightning Bolt")).id}})
    s = s |> act!(:pass) |> act!(:pass)
    assert %{kind: :may} = decision(s)
    assert [%{card: %{name: "Lightning Bolt"}}] = State.player(s, first).exile
    s = s |> act!(:yes) |> act!({:target, {:player, second}}) |> resolve()
    assert life(s, second) == 17
    assert graveyard(s, first) == ["Lightning Bolt"]
  end
end
