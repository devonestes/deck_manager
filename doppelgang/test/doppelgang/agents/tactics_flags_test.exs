defmodule Doppelgang.Agents.TacticsFlagsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.Tactics

  defp config(tactics), do: %{tactics: tactics}

  # Their Grizzly Bears attack into ours; we hold Disfigure after blocks.
  defp blocked do
    {s, first, second} = start()
    {attacker, s} = put(s, first, "Grizzly Bears")
    {blocker, s} = put(s, second, "Grizzly Bears")
    s = to_attacks(s)
    {disfigure, s} = give(s, second, "Disfigure")
    s = lands(s, second, "Swamp", 2)
    s = attack(s, [attacker])
    s = block(s, [{blocker, attacker}])
    s = if Doppelgang.decision(s).player == second, do: s, else: act!(s, :pass)

    {Doppelgang.view(s, second), Doppelgang.decision(s).options, disfigure}
  end

  test "-X/-X goes on the creature of theirs in a block it changes the fight for" do
    {view, options, disfigure} = blocked()
    assert {:cast, ^disfigure} = Tactics.priority(view, options, config([:hold]))
    refute Tactics.priority(view, options, config([]))
  end

  describe "an ability that destroys a permanent with only ours to hit" do
    alias Doppelgang.{Card, Object}
    alias Doppelgang.Agents.Spells

    defp commando_view(artifact_card) do
      {s, first, _second} = start()
      {commando, s} = put(s, first, "Cathar Commando")
      s = lands(s, first, "Plains", 2)

      mine = %Object{id: s.next_id, card: artifact_card, owner: first, controller: first}
      s = %{Doppelgang.State.put_battlefield(s, s.battlefield ++ [mine]) | next_id: s.next_id + 1}
      s = pass_until(s, &(&1.step == :main1 and &1.active == first and &1.priority != nil))
      {Doppelgang.view(s, first), {:activate, commando, 0}}
    end

    test "is discouraged when the artifact is a plain one of ours, whatever the tactics" do
      {view, option} = commando_view(Card.get("Filigree Familiar"))
      assert Spells.hits_only_ours?(view, option)
    end

    test "is still taken when the permanent's death leaves much more behind than it is worth" do
      card = Card.get("Clockwork Percussionist")

      card = %{
        card
        | triggers: [%{when: {:dies, :self, %{}}, targets: [], effects: [{:draw, 8, :you}]}]
      }

      {view, option} = commando_view(card)
      refute Spells.hits_only_ours?(view, option)
    end
  end
end
