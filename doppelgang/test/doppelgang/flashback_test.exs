defmodule Doppelgang.FlashbackTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, State}

  # Puts a card into `p`'s graveyard. Returns `{id, state}`.
  defp bury(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  test "Firebolt is cast again from the graveyard for its flashback cost, then exiled (702.34a)" do
    {s, first, second} = start()
    s = lands(s, first, "Mountain", 4)
    {firebolt, s} = bury(s, first, "Firebolt")
    s = main(s, first)
    refute {:flashback, firebolt} in options(s)
    s = lands(s, first, "Mountain", 1)
    assert {:flashback, firebolt} in options(s)

    s =
      s
      |> act!({:flashback, firebolt})
      |> act!({:target, {:player, second}})
      |> pay()
      |> resolve()

    assert life(s, second) == 18
    assert graveyard(s, first) == []
    assert [%{card: %{name: "Firebolt"}}] = State.player(s, first).exile
  end

  test "Deep Analysis's flashback costs 3 life as well as mana" do
    {s, first, _} = start()
    s = lands(s, first, "Island", 2)
    {analysis, s} = bury(s, first, "Deep Analysis")
    s = s |> main(first) |> act!({:flashback, analysis}) |> act!({:target, {:player, first}})
    s = s |> pay() |> resolve()
    assert life(s, first) == 17
    assert length(State.hand(s, first)) == 9
  end

  test "Bramble Wurm's ability works from the graveyard and exiles it" do
    {s, first, _} = start()
    s = lands(s, first, "Forest", 3)
    {wurm, s} = bury(s, first, "Bramble Wurm")
    s = s |> main(first) |> act!({:activate_in_graveyard, wurm, 0}) |> pay() |> resolve()
    assert life(s, first) == 25
    assert [%{card: %{name: "Bramble Wurm"}}] = State.player(s, first).exile
  end

  test "Mother Bear's ability only as a sorcery (602.5d)" do
    {s, first, second} = start()
    s = lands(s, second, "Forest", 5)
    {bear, s} = bury(s, second, "Mother Bear")
    s = pass_until(s, at(1, :main1))
    s = act!(s, :pass)
    assert s.priority == second
    refute {:activate_in_graveyard, bear, 0} in options(s)
    s = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.priority == second))
    assert {:activate_in_graveyard, bear, 0} in options(s)
    _ = first
  end

  test "the rule-based agent flashes back Firebolt at a creature it kills" do
    {s, first, second} = start()
    s = lands(s, first, "Mountain", 5)
    {firebolt, s} = bury(s, first, "Firebolt")
    {bears, s} = put(s, second, "Grizzly Bears")
    s = main(s, first)
    decision = decision(s)
    view = Doppelgang.view(s, first)
    rules = Doppelgang.Agents.Rules
    {action, config} = rules.choose(view, decision, rules.init(first, []))
    assert action == {:flashback, firebolt}
    s = act!(s, action)
    {target, _} = rules.choose(Doppelgang.view(s, first), decision(s), config)
    assert target == {:target, {:permanent, bears}}
  end
end
