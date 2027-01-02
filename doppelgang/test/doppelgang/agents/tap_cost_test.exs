defmodule Doppelgang.Agents.TapCostTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.{Rules, Student}

  @deck Enum.flat_map(1..20, fn _ -> ["Forest", "Grizzly Bears"] end)

  # A value model that finds every position alike, and a network for choices that likes power; `leads?` whom to tap.
  defp likes_power(leads?) do
    nets = Student.widen(%{})
    net = Doppelgang.Net.unpack(nets.choice)
    row = for name <- Student.names(), do: if(name == "power", do: 1.0, else: 0.0)
    net = Doppelgang.Net.pack(%{net | w1: [row | tl(net.w1)], w2: [5.0 | tl(net.w2)]})
    net = if leads?, do: Map.put(net, :leads, %{tap_cost: %{weight: 0.3, gap: nil}}), else: net
    %{columns: [0], mean: [0.0], sd: [1.0], weights: [0.0, 0.0], student: %{nets | choice: net}}
  end

  test "all who can be tapped are looked into, and the rules' proposal has the margin it has in every other choice" do
    {s, me, _} = start([@deck, @deck])
    s = pass_until(s, at(3, :main1))
    {ship, s} = put(s, me, "Pinnacle Kill-Ship", counters: %{charge: 3})
    {_, s} = put(s, me, "Wall of Omens", summoning_sick: true)
    {_, s} = put(s, me, "Colossal Dreadmaw", summoning_sick: true)
    {_, s} = put(s, me, "Rumbling Baloth")
    [station] = for {:activate, ^ship, _} = o <- options(s), do: o
    s = act!(s, station)

    config =
      Rules.init(me,
        deck: [
          "Pinnacle Kill-Ship",
          "Wall of Omens",
          "Colossal Dreadmaw",
          "Rumbling Baloth" | @deck
        ],
        opponent_deck: @deck,
        learn: true,
        consider_model: likes_power(false)
      )

    values =
      Doppelgang.Agents.Consider.score(
        Doppelgang.view(s, me),
        config,
        Enum.map(options(s), &[&1]),
        :their_turn
      )

    assert length(values) == 3
    for {_, v} <- values, do: assert(is_number(v))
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

    # Before it has shown to know the kind, what it says is no reason to leave the rules' choice.
    new = %{config | consider_model: likes_power(false)}
    assert {:tap, ^wall} = elem(Rules.choose(view, decision(s), new), 0)
  end
end
