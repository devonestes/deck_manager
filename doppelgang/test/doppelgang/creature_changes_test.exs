defmodule Doppelgang.CreatureChangesTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Object, Oracle, State}

  # A game with 124 copies of Bloodforged Battle-Axe took over two seconds a decision, as what
  # makes something a creature was found anew for each permanent, and ran out of time.
  test "asking which permanents are creatures on a big board looks at the statics once" do
    {s, first, _} = start()

    work = fn axes ->
      s = Enum.reduce(1..axes, s, fn _, s -> elem(put(s, first, "Bloodforged Battle-Axe"), 1) end)
      ask = fn -> Enum.count(s.battlefield, &Characteristics.type_creature?(s, &1)) end
      {:reductions, before} = Process.info(self(), :reductions)
      assert ask.() == 0
      {:reductions, later} = Process.info(self(), :reductions)
      later - before
    end

    work.(5)
    # Four times the board: about four times the work, not sixteen.
    assert work.(160) < 8 * work.(40)
  end

  @moon "Test Moon {U}\nEnchantment — Aura\nEnchant creature, land, or planeswalker\nEnchanted permanent is a colorless land with \"{T}: Add {C}\" and loses all other card types and abilities."

  test "the answer follows the state when an Aura comes and goes" do
    {s, first, _} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    {:ok, card, _} = Oracle.parse(@moon)
    moon = struct!(Card, Map.drop(card, [:faces, :whole]))
    moon = %Object{id: s.next_id, card: moon, owner: first, controller: first, attached_to: bears}
    with_moon = State.put_battlefield(s, s.battlefield ++ [moon])
    creature? = &Characteristics.type_creature?(&1, State.permanent(&1, bears))

    assert creature?.(s)
    refute creature?.(with_moon)
    assert creature?.(s)
    refute creature?.(with_moon)
    assert creature?.(State.put_battlefield(with_moon, s.battlefield))
  end
end
