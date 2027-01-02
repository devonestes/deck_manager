defmodule Doppelgang.Agents.PlayFixesTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, State}
  alias Doppelgang.Agents.Rules

  defp choice(s, opts \\ []) do
    decision = decision(s)

    {action, _} =
      Rules.choose(
        Doppelgang.view(s, decision.player),
        decision,
        Rules.init(decision.player, opts)
      )

    assert action in decision.options
    action
  end

  defp main(s, p, step \\ :main1),
    do: s |> pass_until(at(1, step)) |> State.update_player(p, &%{&1 | lands_played: 1})

  # `first` attacks with a creature and `second` blocks with one, and it's `second`'s turn to
  # act with the blocks declared.
  defp blocked(attacker, blocker, extra \\ []) do
    {s, first, second} = start()
    s = lands(s, second, "Forest", 4)
    {a, s} = put(s, first, attacker)
    {b, s} = put(s, second, blocker)
    {trick, s} = give(s, second, "Giant Growth")
    s = Enum.reduce(extra, s, fn name, s -> give(s, second, name) |> elem(1) end)
    s = pass_until(s, at(1, :declare_attackers))
    s = attack(s, [a])
    s = block(s, [{b, a}])
    s = pass_until(s, &(&1.step == :declare_blockers and &1.priority == second))
    {s, trick, a, b, second}
  end

  defp choice_at_priority(s, p) do
    s = pass_until(s, &(&1.priority == p and &1.pending == nil))
    choice(s)
  end

  defp refute_cast_on_theirs(s, p, trick) do
    s = pass_until(s, &(&1.priority == p and &1.pending == nil))

    case choice(s) do
      {:cast, ^trick} -> flunk("cast with only their creatures")
      _ -> :ok
    end
  end

  describe "boltwave-style burn with no target" do
    test "is cast at the face when that's lethal, and doesn't crash otherwise" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 4)
      {bolt, s} = give(s, first, "Boltwave")
      s = main(s, first)
      assert choice(s) != {:cast, bolt}
      s = State.update_player(s, second, &%{&1 | life: 3})
      assert choice(s) == {:cast, bolt}
    end
  end

  describe "tricks help our own creatures" do
    test "a pump spell on the stack goes on our creature, not theirs" do
      {s, trick, _a, b, _second} = blocked("Grizzly Bears", "Grizzly Bears")
      assert choice(s) == {:cast, trick}
      s = act!(s, {:cast, trick})
      assert choice(s) == {:target, {:permanent, b}}
    end

    test "with nothing of ours to help, a target is still never chosen over our own creature" do
      {s, first, second} = start()
      s = lands(s, second, "Forest", 2)
      {_theirs, s} = put(s, first, "Serra Angel")
      {mine, s} = put(s, second, "Grizzly Bears")
      {trick, s} = give(s, second, "Giant Growth")
      s = pass_until(s, at(1, :end))
      s = act!(s, :pass)
      assert Doppelgang.decision(s).player == second
      s = act!(s, {:cast, trick})
      assert choice(s) == {:target, {:permanent, mine}}
    end

    test "never cast with only their creatures to target, in any step of either turn" do
      {s, first, second} = start()
      s = lands(s, second, "Forest", 3)
      {_theirs, s} = put(s, first, "Serra Angel")
      {trick, s} = give(s, second, "Giant Growth")

      s = pass_until(s, at(1, :declare_attackers))
      s = attack(s, [Enum.find(s.battlefield, &(&1.card.name == "Serra Angel")).id])
      assert {:cast, trick} != choice_at_priority(s, second)

      s = pass_until(s, at(1, :end))
      assert {:cast, trick} != choice_at_priority(s, second)
      refute_cast_on_theirs(s, second, trick)
    end

    test "on our own turn it targets our creature or isn't cast" do
      {s, first, second} = start()
      s = lands(s, first, "Forest", 3)
      {mine, s} = put(s, first, "Grizzly Bears")
      {_theirs, s} = put(s, second, "Serra Angel")
      {trick, s} = give(s, first, "Giant Growth")

      for step <- [:main1, :main2] do
        s = main(s, first, step)

        if choice(s) == {:cast, trick} do
          assert choice(act!(s, {:cast, trick})) == {:target, {:permanent, mine}}
        end
      end
    end

    test "an unblocked or blocking creature of theirs is never the target" do
      {s, trick, a, b, second} = blocked("Grizzly Bears", "Grizzly Bears")
      s = act!(s, {:cast, trick})
      assert {:target, {:permanent, target}} = choice(s)
      assert target == b and target != a and second != nil
    end

    test "a team pump is cast once blocks make it matter" do
      {s, first, second} = start()
      s = lands(s, second, "Plains", 5)
      {a, s} = put(s, first, "Grizzly Bears")
      {b, s} = put(s, second, "Grizzly Bears")
      {claws, s} = give(s, second, "Claws Out")
      s = pass_until(s, at(1, :declare_attackers))
      s = attack(s, [a])
      s = block(s, [{b, a}])
      s = pass_until(s, &(&1.step == :declare_blockers and &1.priority == second))
      assert choice(s) == {:cast, claws}
    end
  end

  describe "auras" do
    test "ones that make a creature worse are removal, ones that help are pumps" do
      for name <- ["Witness Protection", "Imprisoned in the Moon", "Weakstone's Subjugation"],
          do: assert(Card.role(Card.get(name)) == :removal, name)

      for name <- ["Rancor", "Armadillo Cloak"], do: assert(Card.role(Card.get(name)) == :pump)
    end

    test "an aura that strips a creature goes on their best creature" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 2)
      {_mine, s} = put(s, first, "Grizzly Bears")
      {angel, s} = put(s, second, "Serra Angel")
      {aura, s} = give(s, first, "Witness Protection")
      s = main(s, first)
      assert choice(s) == {:cast, aura}
      s = act!(s, {:cast, aura})
      assert choice(s) == {:target, {:permanent, angel}}
    end
  end

  describe "planeswalkers" do
    test "every planeswalker the engine knows enters with loyalty" do
      for name <- Card.core() ++ Enum.take_random(Card.known(), 2000),
          card = Card.get(name),
          :planeswalker in card.types,
          do: assert(Map.get(card.enters_with, :loyalty, 0) > 0, name)
    end

    test "are cast in the first main phase and used with the plus ability" do
      {s, first, _second} = start()
      s = lands(s, first, "Forest", 5)
      {walker, s} = give(s, first, "Vivien Reid")
      s = main(s, first)
      assert choice(s) == {:cast, walker}
      s = s |> cast(walker) |> resolve()
      assert {:activate, id, 0} = choice(s)
      assert Doppelgang.State.permanent(s, id).counters[:loyalty] == 5
    end
  end

  describe "damage divided among targets" do
    test "an activated ability divides its damage to kill both creatures" do
      {s, first, second} = start()
      {walker, s} = put(s, first, "Chandra, Flameshaper", counters: %{loyalty: 6})
      {_angel, s} = put(s, second, "Serra Angel")
      {_bears, s} = put(s, second, "Grizzly Bears")
      s = main(s, first)
      s = act!(s, {:activate, walker, 2})
      s = play_out(s, 12)
      assert for(o <- s.battlefield, o.controller == second, do: o.card.name) == []
    end
  end

  describe "Fury's divided damage" do
    defp mine(s, p), do: for(o <- s.battlefield, o.controller == p, do: o.card.name)

    test "goes to their creatures, never its own" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 5)
      {_angel, s} = put(s, second, "Serra Angel")
      {_bears, s} = put(s, second, "Grizzly Bears")
      {_own, s} = put(s, first, "Grizzly Bears")
      {fury, s} = give(s, first, "Fury")
      s = s |> main(first) |> act!({:cast, fury}) |> play_out(20)

      assert Enum.sort(mine(s, first)) == [
               "Fury",
               "Grizzly Bears",
               "Mountain",
               "Mountain",
               "Mountain",
               "Mountain",
               "Mountain"
             ]

      refute "Serra Angel" in mine(s, second)
    end

    test "with nothing of theirs to hit it picks a survivor of its own, not itself" do
      {s, first, _second} = start()
      s = lands(s, first, "Mountain", 5)
      {_own, s} = put(s, first, "Serra Angel")
      {fury, s} = give(s, first, "Fury")
      s = s |> main(first) |> act!({:cast, fury}) |> play_out(20)
      assert "Fury" in mine(s, first)
    end
  end

  defp play_out(s, 0), do: s

  defp play_out(s, n) do
    if s.stack == [] and s.pending == nil, do: s, else: play_out(act!(s, choice(s)), n - 1)
  end

  describe "burn" do
    test "kills a two-drop on its own turn" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 1)
      {bears, s} = put(s, second, "Grizzly Bears")
      {burst, s} = give(s, first, "Burst Lightning")
      s = main(s, first)
      assert choice(s) == {:cast, burst}
      s = act!(s, {:cast, burst})
      assert choice(s) == {:target, {:permanent, bears}}
    end

    test "kicked when that kills what the plain burn can't, not when it would waste the kicker" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 5)
      {giant, s} = put(s, second, "Serra Angel")
      {burst, s} = give(s, first, "Burst Lightning")
      s = main(s, first)
      assert choice(s) == {:cast, burst}
      s = act!(s, {:cast, burst})
      assert decision(s).kind == :kicker
      assert choice(s) == :kick
      s = act!(s, :kick)
      assert {:target, {:permanent, ^giant}} = choice(s)
    end

    test "plain burn when it already kills" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 5)
      {_bears, s} = put(s, second, "Grizzly Bears")
      {burst, s} = give(s, first, "Burst Lightning")
      s = main(s, first)
      s = act!(s, {:cast, burst})
      assert decision(s).kind == :kicker
      assert choice(s) == :no_kick
    end
  end

  describe "creatures that cost a creature" do
    test "are cast when they're worth much more than the creature given up" do
      {s, first, _second} = start()
      s = lands(s, first, "Swamp", 6)
      {_token, s} = put(s, first, "Grizzly Bears")
      {arbiter, s} = give(s, first, "Arbiter of Woe")
      s = main(s, first, :main2)
      assert choice(s) == {:cast, arbiter}
    end
  end
end
