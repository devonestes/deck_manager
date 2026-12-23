defmodule Doppelgang.NeoW1CostsTest do
  # Kamigawa: Neon Dynasty: what makes spells cost more or less for each target (Hinata), and
  # the next spell (Peerless Samurai).
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Casting, Object, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp castable?(s, id), do: {:cast, id} in options(s)
  defp tapped(s, p), do: Enum.count(s.battlefield, &(&1.controller == p and &1.tapped))

  # What's still to be paid.
  defp cost(s), do: Enum.sort(decision(s).context.cost)

  # Hinata for `who` (0 the first player), and the first player's `n` lands of a kind.
  defp hinata(whose, {land, n}) do
    {s, a, b} = table()

    s =
      Enum.reduce(whose, s, fn i, s ->
        s |> put(Enum.at([a, b], i), "Hinata, Dawn-Crowned") |> elem(1)
      end)

    {lands(s, a, land, n), a, b}
  end

  # Only this in the hand.
  defp only(s, p, name) do
    s = State.update_player(s, p, &%{&1 | hand: []})
    give(s, p, name)
  end

  describe "Hinata, Dawn-Crowned" do
    test "your spells cost {1} less for each target, generic mana only" do
      {s, a, b} = hinata([0], {"Swamp", 1})
      {bears, s} = put(s, b, "Grizzly Bears")
      {blade, s} = only(s, a, "Doom Blade")
      s = s |> act!({:cast, blade}) |> act!(perm(bears))
      assert cost(s) == [:B]
      s = s |> pay() |> resolve()
      refute on_battlefield?(s, bears)

      {s, a, b} = hinata([0], {"Mountain", 1})
      {bolt, s} = only(s, a, "Lightning Bolt")
      s = s |> act!({:cast, bolt}) |> act!({:target, {:player, b}})
      assert cost(s) == [:R]
    end

    test "opponents' spells cost {1} more for each target, and need the mana for it" do
      {s, a, b} = hinata([1], {"Mountain", 1})
      {bolt, s} = only(s, a, "Lightning Bolt")
      {stone, s} = give(s, a, "Ornithopter")
      refute castable?(s, bolt)
      # No target, no more to pay.
      assert castable?(s, stone)
      s = lands(s, a, "Mountain", 1)
      s = s |> act!({:cast, bolt}) |> act!({:target, {:player, b}})
      assert cost(s) == [1, :R]
      assert s |> pay() |> resolve() |> life(b) == 17
    end

    test "one for each player: more and less come to nothing" do
      {s, a, b} = hinata([0, 1], {"Mountain", 1})
      {bolt, s} = only(s, a, "Lightning Bolt")
      s = s |> act!({:cast, bolt}) |> act!({:target, {:player, b}})
      assert cost(s) == [:R]
    end

    test "the same creature twice is one target (ruling)" do
      {s, a, _} = hinata([1], {"Mountain", 4})
      {thopter, s} = put(s, a, "Ornithopter")
      {bears, s} = put(s, a, "Grizzly Bears")
      {entry, s} = only(s, a, "Explosive Entry")
      # {1}{R}: the artifact, and then a creature.
      s = s |> act!({:cast, entry}) |> act!(perm(thopter))
      assert s |> act!(perm(thopter)) |> cost() == [2, :R]
      assert s |> act!(perm(bears)) |> cost() == [3, :R]

      # With mana for one target only, it has to be the same one.
      {s, a, _} = hinata([1], {"Mountain", 3})
      {thopter, s} = put(s, a, "Ornithopter")
      {_, s} = put(s, a, "Grizzly Bears")
      {entry, s} = only(s, a, "Explosive Entry")
      s = s |> act!({:cast, entry}) |> act!(perm(thopter))
      assert Enum.sort(options(s)) == [:no_target, perm(thopter)]
    end

    test "two targets that have to be chosen" do
      {s, a, _} = hinata([1], {"Island", 4})
      {flicker, s} = only(s, a, "Ghostly Flicker")
      refute castable?(s, flicker)
      s = s |> lands(a, "Island", 1) |> act!({:cast, flicker})
      s = s |> act!(hd(options(s))) |> then(&act!(&1, hd(options(&1))))
      assert cost(s) == [4, :U]
    end

    test "an \"up to\" target that couldn't be paid for isn't offered" do
      {s, a, b} = hinata([1], {"Plains", 5})
      {bears, s} = put(s, a, "Grizzly Bears")
      {other, s} = put(s, b, "Grizzly Bears")
      {young, s} = only(s, a, "When We Were Young")
      s = s |> act!({:cast, young}) |> act!(perm(bears))
      assert options(s) == [:no_target]
      s = s |> act!(:no_target)
      assert cost(s) == [4, :W]
      s = s |> pay() |> resolve()
      assert size(s, bears) == {4, 4}
      assert size(s, other) == {2, 2}
    end

    test "with you, targets it's too dear without have to be chosen" do
      {s, a, b} = hinata([0], {"Plains", 2})
      {bears, s} = put(s, a, "Grizzly Bears")
      {other, s} = put(s, b, "Grizzly Bears")
      {young, s} = only(s, a, "When We Were Young")
      s = act!(s, {:cast, young})
      refute :no_target in options(s)
      s = act!(s, perm(bears))
      refute :no_target in options(s)
      s = act!(s, perm(other))
      assert cost(s) == [1, :W]
      s = s |> pay() |> resolve()
      assert size(s, other) == {4, 4}

      {s, a, b} = hinata([0], {"Plains", 1})
      {_, s} = put(s, b, "Grizzly Bears")
      {_, s} = put(s, b, "Grizzly Bears")
      {young, s} = only(s, a, "When We Were Young")
      refute castable?(s, young)
    end

    test "X is worth more with a target for each" do
      {s, a, b} = hinata([0], {"Island", 1})
      {bears, s} = Enum.map_reduce(1..3, s, fn _, s -> put(s, b, "Grizzly Bears") end)
      {march, s} = only(s, a, "March of Swirling Mist")
      s = s |> act!({:cast, march}) |> act!({:additional, 0})
      # Hinata herself is one more.
      assert options(s) == for(x <- 4..0//-1, do: {:x, x})
      s = act!(s, {:x, 3})
      s = Enum.reduce(bears, s, &act!(&2, perm(&1)))
      assert cost(s) == [:U]
      s = s |> pay() |> resolve()
      assert Enum.all?(bears, &(not on_battlefield?(s, &1)))
    end

    test "with X more dear, too: no X its targets couldn't be paid for" do
      {s, a, b} = hinata([1], {"Plains", 4})
      {_, s} = put(s, b, "Ornithopter")
      {light, s} = only(s, a, "March of Otherworldly Light")
      s = s |> act!({:cast, light}) |> act!({:additional, 0})
      assert options(s) == for(x <- 2..0//-1, do: {:x, x})
      s = s |> act!({:x, 2}) |> act!(hd(for t <- targets(s |> act!({:x, 2})), do: {:target, t}))
      assert cost(s) == [3, :W]
    end

    test "modes: only those whose targets could be paid for" do
      {s, a, b} = hinata([1], {"Swamp", 4})
      {_, s} = put(s, a, "Mind Stone", tapped: true)
      {_, s} = put(s, a, "Oblivion Ring")
      {_, s} = put(s, b, "Grizzly Bears")
      {_, s} = in_graveyard(s, a, "Serra Angel")
      {transfer, s} = only(s, a, "Soul Transfer")
      four = act!(s, {:cast, transfer})
      assert Enum.sort(options(four)) == [{:modes, [0]}, {:modes, [1]}]
      s = s |> lands(a, "Swamp", 1) |> act!({:cast, transfer})
      assert {:modes, [0, 1]} in options(s)
    end

    test "damage divided among any number of targets" do
      {s, a, b} = hinata([1], {"Mountain", 7})
      {bears, s} = Enum.map_reduce(1..3, s, fn _, s -> put(s, b, "Grizzly Bears") end)
      {pyro, s} = only(s, a, "Pyrokinesis")
      s = s |> act!({:cast, pyro}) |> act!(perm(hd(bears)))
      # {4}{R}{R}, {1} for the one target and no mana for another.
      assert options(s) == [:done]
      s = act!(s, :done)
      assert cost(s) == [5, :R, :R]
    end

    test "abilities don't cost more" do
      {s, a, _} = hinata([1], {"Swamp", 1})
      {sword, s} = put(s, a, "Bonesplitter")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = activate(s, sword, 0, [perm(bears)]) |> resolve()
      assert State.permanent(s, sword).attached_to == bears
      assert tapped(s, a) == 1
    end

    test "the cost goes up with a sacrifice still to come, which has to leave it payable" do
      {s, a, b} = hinata([1], {"Mountain", 1})
      {stone, s} = put(s, a, "Mind Stone")
      {thopter, s} = put(s, a, "Ornithopter")
      {angel, s} = put(s, b, "Serra Angel")
      {surge, s} = only(s, a, "Voltage Surge")
      s = s |> act!({:cast, surge}) |> act!({:additional, 0}) |> act!(perm(angel))
      # {1}{R}: the Mind Stone's mana is needed.
      assert options(s) == [{:sacrifice, thopter}]
      s = s |> act!({:sacrifice, thopter}) |> pay() |> resolve()
      refute on_battlefield?(s, angel)
      assert State.permanent(s, stone).tapped
    end
  end

  describe "Peerless Samurai" do
    test "a Samurai attacking alone makes the next spell, only that one, cost {1} less" do
      {s, a, _} = table()
      {samurai, s} = put(s, a, "Peerless Samurai")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> lands(a, "Swamp", 2) |> pass_until(at(3, :declare_attackers))
      {one, s} = give(s, a, "Doom Blade")
      {two, s} = give(s, a, "Doom Blade")

      both = s |> act!({:attack, samurai}) |> act!({:attack, bears}) |> act!(:done)
      assert both.stack == []

      s = s |> act!({:attack, samurai}) |> act!(:done)
      assert [%Object{}] = s.stack
      s = s |> act!(:pass) |> act!(:pass)
      s = s |> act!({:cast, one}) |> act!(perm(bears))
      assert cost(s) == [:B]
      s = s |> pay() |> resolve()
      refute castable?(s, two)
      s = s |> lands(a, "Swamp", 1) |> act!({:cast, two}) |> act!(perm(samurai))
      assert cost(s) == [1, :B]
    end

    test "not after the turn" do
      {s, a, _} = table()
      {samurai, s} = put(s, a, "Peerless Samurai")
      {_, s} = put(s, a, "Grizzly Bears")
      s = s |> lands(a, "Swamp", 1) |> pass_until(at(3, :declare_attackers))
      s = s |> act!({:attack, samurai}) |> act!(:done) |> act!(:pass) |> act!(:pass)
      {blade, s} = give(s, a, "Doom Blade")
      assert castable?(s, blade)
      s = pass_until(s, &(&1.turn == 4 and &1.priority == a))
      {blade, s} = give(s, a, "Doom Blade")
      refute castable?(s, blade)
    end
  end

  describe "a March cast without paying its mana cost" do
    test "X is 0 (107.3b), whatever's exiled for it; not with nothing that small to target" do
      {s, a, b} = table()
      {_, s} = put(s, b, "Serra Angel")
      {light, s} = only(s, a, "March of Otherworldly Light")
      {_, s} = give(s, a, "Savannah Lions")
      card = Enum.find(State.hand(s, a), &(&1.id == light))
      refute Casting.castable?(s, a, card, :free)
      {thopter, s} = put(s, b, "Ornithopter")
      assert Casting.castable?(s, a, card, :free)
      s = s |> Casting.cast_by_effect(a, light, :free) |> act!({:additional, 1})
      assert targets(s) == [{:permanent, thopter}]
      s = finish(s, &hd(&1.options))
      refute on_battlefield?(s, thopter)
    end
  end

  describe "Network Terminal" do
    test "neither it nor the artifact tapped with it can make the {1}" do
      {s, a, _} = table()
      {terminal, s} = put(s, a, "Network Terminal")
      {_, s} = put(s, a, "Mind Stone")
      # (Its mana ability is one for each colour.)
      refute {:activate, terminal, 5} in options(s)
      {thopter, s} = put(s, a, "Ornithopter", summoning_sick: true)
      s = act!(s, {:activate, terminal, 5})
      assert options(s) == [{:tap, thopter}]
      s = s |> act!({:tap, thopter}) |> pay() |> resolve()
      assert decision(s).kind == :discard
    end
  end
end
