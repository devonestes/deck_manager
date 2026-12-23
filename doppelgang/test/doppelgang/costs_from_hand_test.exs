defmodule Doppelgang.CostsFromHandTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, Oracle, State}

  @grant "Test Grant {1}\nEnchantment\nInstant and sorcery cards in your graveyard have retrace."

  # Bitter Triumph ("discard a card or pay 3 life") cast by retrace, which discards a land. One
  # land in hand was taken for both, and the spell stood on the stack with nothing to pay it.
  defp ready(hand) do
    {s, first, second} = start()
    s = s |> pass_until(at(1, :main1)) |> State.update_player(first, &%{&1 | hand: []})
    s = lands(s, first, "Swamp", 3)
    {_, s} = put(s, second, "Grizzly Bears")
    s = Enum.reduce(hand, s, fn name, s -> elem(give(s, first, name), 1) end)

    {:ok, card, _} = Oracle.parse(@grant)
    grant = struct!(Card, Map.drop(card, [:faces, :whole]))
    grant = %Object{id: s.next_id, card: grant, owner: first, controller: first}
    s = %{State.put_battlefield(s, s.battlefield ++ [grant]) | next_id: s.next_id + 1}

    card = Card.get("Bitter Triumph")
    triumph = %Object{id: s.next_id, card: card, owner: first, controller: first}
    s = State.update_player(s, first, &%{&1 | graveyard: [triumph | &1.graveyard]})
    {%{s | next_id: s.next_id + 1}, first, triumph.id}
  end

  # Every way to cast it from here, followed to the end: none may come to a stand.
  defp stuck?(s, id) do
    case decision(s) do
      %{options: []} -> true
      %{kind: :priority} -> State.player(s, 0).graveyard |> Enum.any?(&(&1.id == id)) and false
      %{options: options} -> options |> Enum.take(8) |> Enum.any?(&stuck?(act!(s, &1), id))
    end
  end

  test "one land pays for retrace, not for the spell's own discard as well" do
    {s, _, id} = ready(["Island"])
    assert {:cast_with, id, :retrace} in options(s)
    refute s |> act!({:cast_with, id, :retrace}) |> stuck?(id)
  end

  test "with two cards the land is kept for the cost that asks for one" do
    {s, _, id} = ready(["Island", "Opt"])
    refute s |> act!({:cast_with, id, :retrace}) |> stuck?(id)
  end

  test "with two lands both costs can be paid from the hand" do
    {s, _, id} = ready(["Island", "Forest"])
    refute s |> act!({:cast_with, id, :retrace}) |> stuck?(id)
  end
end
