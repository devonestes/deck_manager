defmodule Doppelgang.Agents.AttackNoiseTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.{Consider, Rules}

  @forests List.duplicate("Forest", 40)

  # A value model that reads one input only.
  defp only(name, weight) do
    i = Enum.find_index(Doppelgang.Value.names(), &(&1 == name))
    %{columns: [i], mean: [0.0], sd: [1.0], weights: [0.0, weight]}
  end

  test "the margin is two standard errors of the difference between the guesses, never under 0.01" do
    # The guesses agree: the measured spread alone, counted as one guess more.
    assert_in_delta Consider.margin(2.0, 0.04, [0.03, 0.03, 0.03]), 0.02, 0.0001
    # They don't: more is asked for than the one margin for every position.
    assert Consider.margin(2.0, 0.04, [0.2, -0.05, 0.0]) > 0.1
    # More guesses that agree: less is asked for, down to the least.
    assert Consider.margin(2.0, 0.04, List.duplicate(0.03, 40)) == 0.01
    # One guess says nothing of the spread: the one margin.
    assert Consider.margin(2.0, 0.04, [0.03]) == 0.04
  end

  test "a small gain every guess agrees on is attacked for; by the one margin it is not" do
    # Nothing is hidden that matters (both decks are lands), so every guess says the same: two damage.
    {s, me, _them} = start([@forests, @forests])
    {bear, s} = put(s, me, "Grizzly Bears")
    s = to_attacks(s)
    view = Doppelgang.view(s, me)
    d = decision(s)
    assert {:attack, bear} in d.options

    # Worth some 0.03 of a win to this network: under the one margin of 0.04.
    seat =
      &Rules.init(
        me,
        &1 ++
          [
            deck: ["Grizzly Bears" | @forests],
            opponent_deck: @forests,
            consider: true,
            consider_attacks: true,
            consider_model: only("life difference", 0.06)
          ]
      )

    assert Consider.attack(view, d, [], seat.([])) == nil
    assert Consider.attack(view, d, [], seat.(attack_noise: 2.0)) == [bear]
    # And what is no gain at all is not attacked for.
    flat = [consider_model: only("life difference", 0.0)]
    assert Consider.attack(view, d, [], seat.(flat ++ [attack_noise: 2.0])) == nil
  end
end
