defmodule Doppelgang.Agents.TacticsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State
  alias Doppelgang.Agents.{Consider, Rules, Tactics}

  defp choice(s, opts) do
    decision = decision(s)
    view = Doppelgang.view(s, decision.player)
    {action, _} = Rules.choose(view, decision, Rules.init(decision.player, opts))
    assert action in decision.options
    action
  end

  # The first main phase with the land drop already made.
  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp creatures(s, p, name, n),
    do: Enum.reduce(1..n//1, s, fn _, s -> s |> put(p, name) |> elem(1) end)

  test "every tactic is named" do
    assert Enum.sort(Tactics.all()) ==
             Enum.sort(
               ~w(timing wipe threaten alpha ramp modes unblockable walker sacrifice sink targets flash evoke hold bluff thrown patient free life worth resolve)a
             )
  end

  describe "board wipes" do
    test "cast when it takes much more of their worth than ours, not otherwise" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 4)
      {_bears, s} = put(s, first, "Grizzly Bears")
      s = creatures(s, second, "Serra Angel", 2)
      {wipe, s} = give(s, first, "Day of Judgment")
      s = main(s, first)

      assert choice(s, tactics: [:wipe]) == {:cast, wipe}
      refute choice(s, tactics: []) == {:cast, wipe}
    end

    test "kept when our board is the stronger one" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 4)
      s = creatures(s, first, "Serra Angel", 2)
      s = creatures(s, second, "Grizzly Bears", 2)
      {wipe, s} = give(s, first, "Day of Judgment")
      s = main(s, first)

      refute choice(s, tactics: [:wipe]) == {:cast, wipe}
    end

    test "kept against a single creature" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 4)
      s = creatures(s, second, "Serra Angel", 1)
      {wipe, s} = give(s, first, "Day of Judgment")
      s = main(s, first)

      refute choice(s, tactics: [:wipe]) == {:cast, wipe}
    end
  end

  describe "control until end of turn" do
    test "cast when the stolen creature makes the attack lethal, and takes theirs" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 4)
      {_bears, s} = put(s, first, "Grizzly Bears")
      {angel, s} = put(s, second, "Serra Angel")
      {steal, s} = give(s, first, "Involuntary Employment")
      s = s |> main(first) |> State.update_player(second, &%{&1 | life: 5})

      assert choice(s, tactics: [:threaten]) == {:cast, steal}
      s = act!(s, {:cast, steal})
      assert choice(s, tactics: [:threaten]) == {:target, {:permanent, angel}}
    end

    test "not cast for a small gain when their life is high" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 4)
      {_bears, s} = put(s, first, "Grizzly Bears")
      {_bears, s} = put(s, second, "Grizzly Bears")
      {steal, s} = give(s, first, "Involuntary Employment")
      s = main(s, first)

      refute choice(s, tactics: [:threaten]) == {:cast, steal}
    end
  end

  describe "a boost for every creature" do
    test "cast before combat when the attack becomes lethal, not for a small gain" do
      {s, first, second} = start()
      s = lands(s, first, "Forest", 5)
      s = creatures(s, first, "Grizzly Bears", 3)
      {_blocker, s} = put(s, second, "Grizzly Bears")
      {boost, s} = give(s, first, "Overrun")
      s = main(s, first)

      lethal = State.update_player(s, second, &%{&1 | life: 10})
      assert choice(lethal, tactics: [:alpha]) == {:cast, boost}
      refute choice(lethal, tactics: []) == {:cast, boost}

      high = State.update_player(s, second, &%{&1 | life: 40})
      refute choice(high, tactics: [:alpha]) == {:cast, boost}
    end
  end

  describe "land from a spell" do
    test "cast when out of lands in hand, with the land mode chosen" do
      {s, first, _second} = start()
      s = lands(s, first, "Forest", 3)
      s = State.update_player(s, first, &%{&1 | hand: []})
      {spell, s} = give(s, first, "Bushwhack")
      s = main(s, first)

      assert choice(s, tactics: [:ramp]) == {:cast, spell}
      s = act!(s, {:cast, spell})
      assert {:modes, [0]} = choice(s, tactics: [:ramp])
    end

    test "kept with plenty of lands on the battlefield" do
      {s, first, _second} = start()
      s = lands(s, first, "Forest", 6)
      s = State.update_player(s, first, &%{&1 | hand: []})
      {spell, s} = give(s, first, "Bushwhack")
      s = main(s, first)

      refute choice(s, tactics: [:ramp]) == {:cast, spell}
    end
  end

  describe "making a creature unblockable" do
    test "used on the attacker a blocker could stop, and on ours" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 4)
      {passage, s} = put(s, first, "Rogue's Passage")
      {bears, s} = put(s, first, "Grizzly Bears")
      {_wall, s} = put(s, second, "Grizzly Bears")
      s = to_attacks(s)
      s = s |> act!({:attack, bears}) |> act!(:done)

      option = {:activate, passage, 1}
      assert choice(s, tactics: [:unblockable]) == option
      refute choice(s, tactics: []) == option

      s = act!(s, option)
      assert choice(s, tactics: [:unblockable, :targets]) == {:target, {:permanent, bears}}
    end
  end

  describe "the lookahead" do
    test "doesn't imagine a team boost in a main phase with the timing rule on" do
      {s, first, _second} = start()
      s = lands(s, first, "Forest", 5)
      s = creatures(s, first, "Grizzly Bears", 2)
      {boost, s} = give(s, first, "Overrun")
      s = main(s, first)
      view = Doppelgang.view(s, first)
      options = [{:cast, boost}]

      assert Consider.plays(view, options) == options
      assert Consider.plays(view, options, %{tactics: [:timing]}) == []
    end
  end

  describe "planeswalkers" do
    test "creatures stay home to block what could attack it" do
      {s, first, second} = start()
      {_walker, s} = put(s, first, "Vivien Reid", counters: %{loyalty: 5})
      s = creatures(s, first, "Grizzly Bears", 2)
      s = creatures(s, second, "Grizzly Bears", 2)
      s = to_attacks(s)
      view = Doppelgang.view(s, first)

      plan =
        for o <- view.battlefield, o.controller == first, o.card.name == "Grizzly Bears", do: o

      assert Tactics.guard_walker(plan, view, %{tactics: [:walker]}) == []
      assert Tactics.guard_walker(plan, view, %{tactics: []}) == plan
    end
  end

  describe "mana sinks" do
    test "spare mana makes the opponent discard in the second main phase, with nothing to cast" do
      {s, first, _second} = start()
      s = lands(s, first, "Swamp", 5)
      {tiny, s} = put(s, first, "Tinybones, Bauble Burglar")

      s =
        s
        |> pass_until(at(1, :main2))
        |> State.update_player(first, &%{&1 | hand: [], lands_played: 1})

      assert choice(s, tactics: [:sink]) == {:activate, tiny, 0}
      refute choice(s, tactics: []) == {:activate, tiny, 0}
    end
  end

  describe "optional sacrifices" do
    test "a cheap creature goes for a card, a good one stays" do
      {s, first, _second} = start()
      {_gourmand, s} = put(s, first, "Vampire Gourmand")
      action = [sacrifice_one: {:creature, [:another]}]
      context = %{action: action, effects: action ++ [{:draw, 1, :you}], source: 0}

      {_, cheap} = put(s, first, "Cat Collector")
      refute Tactics.sacrifice?(Doppelgang.view(cheap, first), context, %{tactics: []})

      view = Doppelgang.view(cheap, first)
      assert Tactics.sacrifice?(view, context, %{tactics: [:sacrifice], fodder: 100.0})
      refute Tactics.sacrifice?(view, context, %{tactics: [:sacrifice], fodder: 0.1})

      {_, big} = put(s, first, "Serra Angel")
      refute Tactics.sacrifice?(Doppelgang.view(big, first), context, %{tactics: [:sacrifice]})
    end
  end

  describe "danger" do
    test "what would get through our blockers within the threshold of our life" do
      {s, first, second} = start()
      s = creatures(s, second, "Serra Angel", 2)
      s = State.update_player(s, first, &%{&1 | life: 8})
      view = Doppelgang.view(s, first)

      assert Tactics.in_danger?(view, %{danger: 4})

      safe = State.update_player(s, first, &%{&1 | life: 20})
      refute Tactics.in_danger?(Doppelgang.view(safe, first), %{danger: 4})
    end
  end
end
