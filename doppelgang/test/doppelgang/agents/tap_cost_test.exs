defmodule Doppelgang.Agents.TapCostTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.{Rules, Student}

  @deck Enum.flat_map(1..20, fn _ -> ["Forest", "Grizzly Bears"] end)

  # A value model that finds every position alike, and a network for choices that likes power; `taught?` if it has had
  # lessons of whom to tap.
  defp likes_power(taught?) do
    nets = Student.widen(%{})
    net = Doppelgang.Net.unpack(nets.choice)
    reads = %{"power" => 1.0, "is_tap_cost" => if(taught?, do: 0.1, else: 0.0)}
    row = for name <- Student.names(), do: Map.get(reads, name, 0.0)
    net = Doppelgang.Net.pack(%{net | w1: [row | tl(net.w1)], w2: [5.0 | tl(net.w2)]})
    %{columns: [0], mean: [0.0], sd: [1.0], weights: [0.0, 0.0], student: %{nets | choice: net}}
  end

  test "who is tapped for a cost is the networks' choice, not that of a fixed rule" do
    {s, me, _} = start([@deck, @deck])
    s = pass_until(s, at(3, :main1))
    {ship, s} = put(s, me, "Pinnacle Kill-Ship", counters: %{charge: 3})
    {wall, s} = put(s, me, "Wall of Omens", summoning_sick: true)
    {big, s} = put(s, me, "Colossal Dreadmaw", summoning_sick: true)
    [station] = for {:activate, ^ship, _} = o <- options(s), do: o
    s = act!(s, station)
    assert decision(s).kind == :tap_cost
    assert {:tap, wall} in options(s)

    deck = ["Pinnacle Kill-Ship", "Wall of Omens", "Colossal Dreadmaw" | @deck]

    config =
      Rules.init(me,
        deck: deck,
        opponent_deck: @deck,
        learn: true,
        play_horizon: :their_turn,
        student_weight: 0.3,
        consider_model: likes_power(true)
      )

    view = Doppelgang.view(s, me)
    assert {:tap, ^wall} = elem(Rules.choose(view, decision(s), %{config | learn: false}), 0)
    # (The imagined rest of the turn is the same: the rules station again with whoever is left.)
    assert {:tap, ^big} = elem(Rules.choose(view, decision(s), config), 0)

    # Before its first lesson of the kind, what it would say is no reason to leave the rules' choice.
    new = %{config | consider_model: likes_power(false)}
    assert {:tap, ^wall} = elem(Rules.choose(view, decision(s), new), 0)
  end
end
