defmodule Doppelgang.Agents.SpellsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.Spells

  test "a copy's original target that has left the battlefield is a choice worth nothing (707.10c)" do
    {s, first, _second} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    gone = s.next_id + 100

    ability = %Doppelgang.Object{
      id: s.next_id,
      card: Doppelgang.Card.get("Grizzly Bears"),
      owner: first,
      controller: first,
      ability: %{source: gone, effects: [{:return_to_hand, 0}]}
    }

    options = [target: {:permanent, gone}, target: {:permanent, bears}]
    view = Doppelgang.view(s, first)

    assert {:target, {:permanent, _}} =
             Spells.ability_target(view, ability, {:up_to, 1, :creature}, options)
  end
end
