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

  # A game with 34 tokens took five seconds an attack: whether each has flying is asked of the game without the
  # static abilities that ask it, and what each is found anew every time the question went from one to the other.
  test "a lord of those with flying doesn't make a big board's size count twice" do
    {s, first, _} = start()
    {_, s} = put(s, first, "Empyrean Eagle")
    # (Its flying, and type, may depend on the game.)
    {squire, s} = put(s, first, "Skyknight Squire", counters: %{p1p1: 3})

    work = fn elves ->
      s = Enum.reduce(1..elves, s, fn _, s -> elem(put(s, first, "Llanowar Elves"), 1) end)

      ask = fn ->
        for _ <- 1..3, o <- s.battlefield, do: Characteristics.power_toughness(s, o)
      end

      {:reductions, before} = Process.info(self(), :reductions)
      sizes = ask.()
      {:reductions, later} = Process.info(self(), :reductions)
      assert Enum.frequencies(sizes) == %{{1, 1} => 3 * elves, {2, 3} => 3, {5, 5} => 3}
      later - before
    end

    work.(5)
    assert work.(160) < 8 * work.(40)

    # What was said of the board before isn't said of the next.
    grounded = State.update_permanent(s, squire, &%{&1 | counters: %{p1p1: 2}})
    assert Characteristics.power_toughness(s, State.permanent(s, squire)) == {5, 5}
    assert Characteristics.power_toughness(grounded, State.permanent(grounded, squire)) == {3, 3}
    assert Characteristics.power_toughness(s, State.permanent(s, squire)) == {5, 5}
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
