defmodule Doppelgang.MilledShareTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, Oracle, State}

  @draw "Test Draw {U}\nSorcery\nDraw a card."

  defp card(text) do
    {:ok, card, _} = Oracle.parse(text)
    struct!(Card, card)
  end

  defp on_top(s, p, names) do
    {objects, s} =
      Enum.map_reduce(names, s, fn name, s ->
        {%Object{id: s.next_id, card: Card.get(name), owner: p, controller: p},
         %{s | next_id: s.next_id + 1}}
      end)

    State.update_player(s, p, &%{&1 | library: objects ++ &1.library})
  end

  # The draw's trigger: its controller targets the opponent, then it resolves.
  defp resolve_trigger(s), do: s |> act!(hd(options(s))) |> resolve()

  # `top` on the opponent's library, then the first player draws with the enchantment out.
  defp draw_with_tutelage(top) do
    {s, first, second} = start()
    s = on_top(s, second, top)
    {_, s} = put(s, first, "Island")
    {_, s} = put(s, first, "Sphinx's Tutelage")
    object = %Object{id: s.next_id, card: card(@draw), owner: first, controller: first}
    s = State.update_player(s, first, &%{&1 | hand: [object | &1.hand]})
    s = %{s | next_id: s.next_id + 1}
    s = pass_until(s, at(1, :main1))
    s = cast(s, object.id) |> resolve()
    {s, second}
  end

  test "two nonland cards sharing a colour repeat the process until a pair doesn't" do
    top = ["Lightning Bolt", "Lightning Bolt", "Mountain", "Island", "Swamp", "Swamp"]
    {s, second} = draw_with_tutelage(top)
    s = resolve_trigger(s)
    assert graveyard(s, second) == Enum.reverse(Enum.take(top, 4))
  end

  test "a pair of lands doesn't repeat it" do
    {s, second} = draw_with_tutelage(["Mountain", "Mountain", "Lightning Bolt", "Lightning Bolt"])
    s = resolve_trigger(s)
    assert graveyard(s, second) == ["Mountain", "Mountain"]
  end

  test "an empty library ends it" do
    {s, first, second} = start()
    s = State.update_player(s, second, &%{&1 | library: []})
    {_, s} = put(s, first, "Island")
    {_, s} = put(s, first, "Sphinx's Tutelage")
    object = %Object{id: s.next_id, card: card(@draw), owner: first, controller: first}
    s = State.update_player(s, first, &%{&1 | hand: [object | &1.hand]})
    s = %{s | next_id: s.next_id + 1}
    s = pass_until(s, at(1, :main1))
    s = cast(s, object.id) |> resolve()
    s = resolve_trigger(s)
    assert graveyard(s, second) == []
  end
end
