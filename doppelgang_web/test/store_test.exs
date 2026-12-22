defmodule DoppelgangWeb.StoreTest do
  use ExUnit.Case, async: true

  alias DoppelgangWeb.Store

  test "a game saved before its structs had some of their fields gets them" do
    state = Doppelgang.new(List.duplicate(List.duplicate("Plains", 60), 2), seed: 1)
    old = state |> Map.drop([:speaking, :miracle]) |> put_in([Access.key!(:turn)], 3)
    [card | _] = old.players[0].library
    old = put_in(old.players[0].library, [Map.drop(card, [:seers, :max_mana_value])])

    assert %{game: %Doppelgang.State{turn: 3, speaking: nil, miracle: nil} = now} =
             Store.current(%{game: old})

    assert [%{seers: nil, max_mana_value: nil, id: id}] = now.players[0].library
    assert id == card.id
    assert Doppelgang.view(now, 0).turn == 3
    # What isn't a struct, or is one of another kind, stays as it is.
    assert Store.current([{1, "a"} | :b]) == [{1, "a"} | :b]
    assert Store.current(MapSet.new([1, 2])) == MapSet.new([1, 2])
  end
end
