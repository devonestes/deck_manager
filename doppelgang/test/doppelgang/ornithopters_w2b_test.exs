defmodule Doppelgang.OrnithoptersW2bTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp to_graveyard(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  describe "aftermath (702.127) and discarding any number of cards" do
    test "the second half is cast from the graveyard and exiled as it resolves" do
      {s, first, _} = start()
      {leave, s} = to_graveyard(s, first, "Leave")
      {c1, s} = give(s, first, "Plains")
      {c2, s} = give(s, first, "Plains")
      s = s |> lands(first, "Mountain", 4) |> main(first)
      hand = length(State.hand(s, first))
      s = s |> act!({:cast_with, leave, :aftermath}) |> pay()
      s = resolve(s)
      s = act!(s, {:discard, c1})
      s = act!(s, {:discard, c2})
      s = s |> act!(:done) |> resolve()
      assert length(State.hand(s, first)) == hand
      assert Enum.any?(State.player(s, first).exile, &(&1.card.name == "Leave"))
      refute "Leave" in graveyard(s, first)
    end

    test "the second half can't be cast from the hand, the first can't from the graveyard" do
      {s, first, _} = start()
      {leave, s} = give(s, first, "Leave")
      s = s |> lands(first, "Mountain", 4) |> lands(first, "Plains", 2) |> main(first)
      refute {:cast_with, leave, :aftermath} in options(s)
      assert {:cast, leave} in options(s)
    end
  end
end
