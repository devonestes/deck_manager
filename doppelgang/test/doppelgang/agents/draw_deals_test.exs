defmodule Doppelgang.Agents.DrawDealsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.{Consider, Rules}
  alias Doppelgang.State

  @deck Enum.flat_map(1..20, fn _ -> ["Think Twice", "Grizzly Bears"] end)
  @mine ["Think Twice", "Island", "Island" | @deck]

  # A value model that reads one input only.
  defp only(name, weight) do
    i = Enum.find_index(Doppelgang.Value.names(), &(&1 == name))
    %{columns: [i], mean: [0.0], sd: [1.0], weights: [0.0, weight]}
  end

  defp config(me, opts),
    do: Rules.init(me, [deck: @mine, opponent_deck: @deck, learn: true] ++ opts)

  defp sigmoid(x), do: 1 / (1 + :math.exp(-x))

  test "a course that draws a card is judged over the cards it could have drawn, not the one the guess dealt" do
    {s, me, _} = start([@deck, @deck])

    s =
      pass_until(
        s,
        &(&1.turn == 3 and &1.step == :main2 and &1.stack == [] and decision(&1).player == me)
      )

    s = lands(s, me, "Island", 2)
    {spell, s} = give(s, me, "Think Twice")
    view = Doppelgang.view(s, me)
    bears = Enum.count(State.player(s, me).hand, &(&1.card.name == "Grizzly Bears"))

    # The network likes creatures in hand: the card drawn is a creature or the spell again, about as often.
    model = only("my creatures in hand", 0.2)
    {low, high} = {sigmoid(0.2 * bears), sigmoid(0.2 * (bears + 1))}

    score = fn opts ->
      Consider.score(view, config(me, [consider_model: model] ++ opts), [[{:cast, spell}]])
    end

    # On the one card the guess put on top, the course is worth all or nothing of what a creature adds.
    [{_, one}] = score.(draw_deals: 1)
    assert_in_delta min(abs(one - low), abs(one - high)), 0.0, 1.0e-6

    # Over other deals of the unseen cards it is worth what lies between.
    [{_, many}] = score.(draw_deals: 8)
    assert many > low + 0.01 and many < high - 0.01

    # The same deals for every course: asked again, the same value.
    assert [{_, ^many}] = score.(draw_deals: 8)
  end

  test "a course that draws nothing is judged as it was" do
    {s, me, _} = start([@deck, @deck])

    s =
      pass_until(
        s,
        &(&1.turn == 3 and &1.step == :main2 and &1.stack == [] and decision(&1).player == me)
      )

    view = Doppelgang.view(s, me)
    model = only("my creatures in hand", 1.0)

    score = fn opts ->
      Consider.score(view, config(me, [consider_model: model, deck: @deck] ++ opts), [[:pass]])
    end

    assert score.(draw_deals: 1) == score.(draw_deals: 8)
  end
end
