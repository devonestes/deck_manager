defmodule Doppelgang.CreatureTypesTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Rules, Scenario}

  test "a creature type can be named even when no creature is in sight" do
    {s, first, _} = Scenario.start([List.duplicate("Mountain", 60), List.duplicate("Island", 60)])
    types = Rules.creature_types(s, first)
    assert types != []
    assert :human in types
  end
end

defmodule Doppelgang.SpellTargetingFilterTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Scenario, State, Target}

  # "Counter target spell that targets you or a permanent you control" asked a card for a
  # stack filter and crashed.
  test "a spell can be required to target you or a permanent you control" do
    {s, first, _} = Scenario.start([List.duplicate("Mountain", 60), List.duplicate("Island", 60)])
    filter = {:targets, [:you, {:permanent, [controller: :you]}]}
    assert Target.candidates(s, {:spell, [filter]}, first, nil, nil) == []
    assert %State{} = s
  end
end
