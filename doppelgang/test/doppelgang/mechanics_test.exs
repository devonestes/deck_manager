defmodule Doppelgang.MechanicsTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, Mechanics}

  defp mech(name, key), do: Map.get(Mechanics.features(Card.get(name)), {:mech, key}, 0.0)

  test "raid is read from an attacked-this-turn condition" do
    assert mech("Gorehorn Raider", :raid) == 1.0
    assert mech("Gorehorn Raider", :morbid) == 0.0
  end

  test "morbid is read from a creature-died-this-turn condition" do
    assert mech("Brimstone Volley", :morbid) == 1.0
    assert mech("Brimstone Volley", :raid) == 0.0
  end

  test "threshold is read from a seven-card graveyard condition" do
    assert mech("Billowing Shriekmass", :threshold) == 1.0
  end

  test "power 4 or greater filters and big bodies" do
    assert mech("Courageous Goblin", :power4) == 1.0
    assert mech("Cackling Prowler", :big_body) == 1.0
    assert mech("Cackling Prowler", :morbid) == 1.0
  end

  test "spell-cast triggers and landfall" do
    assert mech("Archmage of Runes", :spells_cast) == 1.0
    assert mech("Tatyova, Benthic Druid", :landfall) == 1.0
    assert mech("Elvish Archdruid", :tribal) > 0.0
  end

  test "colours, types and mana value are features too" do
    f = Mechanics.features(Card.get("Brimstone Volley"))
    assert f[{:colour, :R}] == 1.0
    assert f[{:type, :instant}] == 1.0
    assert f[{:mv, 3}] == 1.0
  end
end
