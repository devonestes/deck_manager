defmodule Doppelgang.Agents.EarlyTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.{Early, Rules}

  @deck List.duplicate("Mountain", 17) ++
          List.duplicate("Lightning Bolt", 8) ++ List.duplicate("Grizzly Bears", 15)

  # The starting player's second turn at `step`, with two Mountains, a Lightning Bolt in hand and Grizzly Bears with a
  # +1/+1 counter across the table.
  defp table(step) do
    {s, a, b} = start([@deck, @deck])
    s = s |> lands(a, "Mountain", 2) |> lands(b, "Mountain", 2) |> pass_until(at(3, step))
    {giant, s} = put(s, b, "Grizzly Bears", counters: %{p1p1: 1})
    {bolt, s} = give(s, a, "Lightning Bolt")
    {s, a, b, bolt, giant}
  end

  @mine ["Lightning Bolt" | @deck]
  @theirs ["Grizzly Bears" | @deck]

  defp choice(s, p, opts) do
    agent = Rules.init(p, [deck: @mine, opponent_deck: @theirs] ++ opts)
    {choice, _} = Rules.choose(Doppelgang.view(s, p), Doppelgang.decision(s), agent)
    choice
  end

  test "the rules burn a creature in their own upkeep; with the lookahead the burn waits for the main phase" do
    {s, a, _b, bolt, _giant} = table(:upkeep)
    assert Doppelgang.decision(s).player == a

    assert choice(s, a, consider: false) == {:cast, bolt}
    assert choice(s, a, learn: true, wait_for_window: false) == {:cast, bolt}
    assert choice(s, a, learn: true, wait_for_window: true) == :pass
  end

  test "it waits only outside the moments plays are weighed in, and only what can be cast at any time" do
    {s, a, _b, bolt, _giant} = table(:upkeep)

    config =
      Rules.init(a, deck: @mine, opponent_deck: @theirs, learn: true, wait_for_window: true)

    view = Doppelgang.view(s, a)

    assert Early.waits?(view, {:cast, bolt}, config)
    refute Early.waits?(view, :pass, config)
    refute Early.waits?(view, {:cast, bolt}, %{config | wait_for_window: false})
    refute Early.waits?(view, {:cast, bolt}, %{config | opponent_deck: nil})

    {s, a, _b, bolt, _giant} = table(:main1)
    refute Early.waits?(Doppelgang.view(s, a), {:cast, bolt}, config)
  end

  test "a card that could wait costs early_cost, and nothing in the last moment before the lands untap" do
    {s, a, _b, bolt, _giant} = table(:main1)
    {giant, s} = give(s, a, "Grizzly Bears")
    config = Rules.init(a, deck: @deck, opponent_deck: @deck, learn: true, early_cost: 0.04)
    view = Doppelgang.view(s, a)

    assert Early.cost(view, {:cast, bolt}, config) == 0.04
    assert Early.cost(view, {:cast, giant}, config) == 0.0
    assert Early.cost(view, :pass, config) == 0.0
    assert Doppelgang.Agents.Ready.cost(view, {:cast, bolt}, config) == 0.04

    {s, a, b, bolt, _giant} = table(:upkeep)
    assert Early.cost(Doppelgang.view(s, a), {:cast, bolt}, config) == 0.04
    theirs = %{Doppelgang.view(s, a) | active: b, step: :end}
    assert Early.cost(theirs, {:cast, bolt}, config) == 0.0
  end

  test "at the end of the opponent's turn an ability that costs only mana is credited the margin, with free_plays" do
    {s, a, b} = start([@deck, @deck])
    s = lands(s, a, "Mountain", 2)
    {dragon, s} = put(s, a, "Shivan Dragon")
    s = pass_until(s, &(&1.turn == 2 and &1.step == :end and &1.priority == a))
    view = Doppelgang.view(s, a)
    pump = {:activate, dragon, 0}
    assert pump in Doppelgang.decision(s).options
    assert view.active == b

    config = Rules.init(a, deck: @mine, opponent_deck: @theirs, learn: true, free_plays: true)
    [land | _] = for o <- view.battlefield, o.card.name == "Mountain", do: o.id

    assert Early.free?(view, pump)
    refute Early.free?(view, {:activate, land, 0})
    assert Early.cost(view, pump, config) == -config.consider_margin
    assert Early.cost(view, pump, %{config | free_plays: false}) == 0.0
    assert Early.cost(view, :pass, config) == 0.0

    # In its own turn the mana has other uses.
    own = Doppelgang.view(pass_until(s, at(3, :main1)), a)
    assert Early.cost(own, pump, config) == 0.0
  end

  test "spending an answer costs more the likelier a clearly better creature is still to come" do
    {s, a, _b, bolt, _giant} = table(:main1)
    view = Doppelgang.view(s, a)
    dragons = List.duplicate("Shivan Dragon", 10) ++ @theirs
    opts = [deck: @mine, opponent_deck: dragons, learn: true, spend_cost: 0.08, early_cost: 0.0]
    config = Rules.init(a, opts)

    assert Early.better_to_come(view, 4.0, @theirs) == 0.0
    chance = Early.better_to_come(view, 4.0, dragons)
    assert chance > 0.5 and chance < 1.0

    # One answer in hand: the whole of it.
    assert_in_delta Early.cost(view, {:cast, bolt}, config), 0.08 * chance, 1.0e-6
    assert Early.cost(view, {:cast, bolt}, %{config | opponent_deck: @theirs}) == 0.0
    assert Early.cost(view, {:cast, bolt}, %{config | spend_cost: 0.0}) == 0.0
    assert Early.cost(view, :pass, config) == 0.0

    # With a second answer in hand each of them costs half.
    {_, s} = give(s, a, "Lightning Bolt")
    assert_in_delta Early.cost(Doppelgang.view(s, a), {:cast, bolt}, config), 0.04 * chance, 0.01
  end
end
