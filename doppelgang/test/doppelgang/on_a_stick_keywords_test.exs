defmodule Doppelgang.OnAStickKeywordsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp named(s, name), do: Enum.find(s.battlefield, &(&1.card.name == name))

  describe "pitch evoke (702.74a): Evoke—Exile a white card from your hand" do
    test "Solitude cast for free by exiling another white card, then sacrificed" do
      {s, first, second} = start()
      {solitude, s} = give(s, first, "Solitude")
      {other, s} = give(s, first, "Solitude")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = main(s, first)
      assert {:cast_with, solitude, :evoke} in options(s)
      s = act!(s, {:cast_with, solitude, :evoke})
      # The card being cast can't pay for itself.
      assert %{kind: :exile_cost, options: [{:exile, ^other}]} = decision(s)
      s = act!(s, {:exile, other})
      assert [%{card: %{name: "Solitude"}}] = State.player(s, first).exile
      s = resolve(s)
      s = settle(s, bears)
      refute on_battlefield?(s, bears)
      refute named(s, "Solitude")
      assert life(s, second) == 22
    end

    test "no other card of the colour, no evoke" do
      {s, first, _} = start()
      {solitude, s} = give(s, first, "Solitude")
      {_bears, s} = give(s, first, "Grizzly Bears")
      s = main(s, first)
      refute {:cast_with, solitude, :evoke} in options(s)
    end
  end

  describe "mana of a colour spent to cast it (601.2h)" do
    test "Catharsis: only the abilities whose colour was spent trigger" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 6)
      {catharsis, s} = give(s, first, "Catharsis")
      s = s |> main(first) |> cast(catharsis) |> resolve()
      assert named(s, "Catharsis").spent == %{W: 6}
      s = resolve(s)
      assert length(Enum.filter(s.battlefield, &(&1.card.name == "Kithkin"))) == 2
      assert s.stack == []
    end

    test "the condition reads as a count of one colour" do
      assert %{triggers: [%{condition: {:mana_spent_of, :R, 2}}, _]} = Card.get("Vibrance")
    end
  end

  # Orders triggers, chooses `target` for any target asked and resolves, until the stack
  # is empty.
  defp settle(s, target) do
    case decision(s) do
      _ when s.stack == [] and s.pending == nil ->
        s

      %{kind: :order_triggers, options: [first | _]} ->
        settle(act!(s, first), target)

      %{options: options} ->
        choice = Enum.find(options, &match?({:target, {_, ^target}}, &1))
        if choice, do: settle(act!(s, choice), target), else: settle(resolve(s), target)
    end
  end
end
