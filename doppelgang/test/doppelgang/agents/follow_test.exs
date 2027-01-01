defmodule Doppelgang.Agents.FollowTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.{Consider, Rules}

  @deck Enum.flat_map(1..20, fn _ -> ["Mountain", "Savannah Lions"] end)

  defp only(name, weight) do
    i = Enum.find_index(Doppelgang.Value.names(), &(&1 == name))
    %{columns: [i], mean: [0.0], sd: [1.0], weights: [0.0, weight]}
  end

  # `me` in turn 3's `step` with a Mountain in play before it, a Mountain and burn in hand; in the main phase the other player has a 2/1.
  defp table(step) do
    {s, me, them} = start([@deck, @deck])
    s = pass_until(s, at(3, step))
    s = lands(s, me, "Mountain", if(step == :main1, do: 0, else: 1))
    {_, s} = if step == :main1, do: put(s, them, "Savannah Lions"), else: {nil, s}
    {shock, s} = give(s, me, "Lightning Strike")
    {bolt, s} = give(s, me, "Lightning Bolt")
    deck = ["Lightning Strike", "Lightning Bolt" | @deck]
    deck = if step == :main1, do: deck, else: ["Mountain" | deck]

    opts = [
      deck: deck,
      opponent_deck: ["Savannah Lions" | @deck],
      learn: true,
      play_horizon: :their_turn
    ]

    config = Rules.init(me, opts ++ [consider_model: only("their creatures", -0.5)])
    {s, me, config, shock, bolt}
  end

  test "after a land drop the plays it opens are there, and after a spell nothing is free" do
    {s, me, config, _, bolt} = table(:main1)
    land = Enum.find(options(s), &match?({:play_land, _}, &1))
    view = Doppelgang.view(s, me)
    refute {:cast, bolt} in options(s)
    assert [{^land, then, options}] = Consider.free(view, config, [land])
    assert {:cast, bolt} in options and {:cast, bolt} in Consider.plays(then, options)

    s = act!(s, land)
    assert Consider.free(Doppelgang.view(s, me), config, [{:cast, bolt}]) == []
  end

  test "a play put off is made at the next moment plays are looked for, once" do
    {s, me, config, _, bolt} = table(:upkeep)
    view = Doppelgang.view(s, me)
    config = %{config | then_play: {:cast, bolt}, consider: false, learn: false}
    assert {:pass, kept} = Rules.choose(view, decision(s), config)
    assert kept.then_play == {:cast, bolt}

    s = pass_until(s, at(3, :main1))

    assert {{:cast, ^bolt}, %{then_play: nil}} =
             Rules.choose(Doppelgang.view(s, me), decision(s), kept)
  end
end
