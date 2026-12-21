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
