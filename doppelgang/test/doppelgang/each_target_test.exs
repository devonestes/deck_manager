defmodule Doppelgang.EachTargetTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, State}

  defp to_graveyard(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  defp target_all(s) do
    case decision(s) do
      %{kind: :target, options: options} ->
        case Enum.find(options, &match?({:target, _}, &1)) do
          nil -> s |> act!(:done) |> target_all()
          t -> s |> act!(t) |> target_all()
        end

      _ ->
        s
    end
  end

  test "any number of targets put on top of the library each go there, with the effect's own position" do
    {s, first, _} = start()
    {_, s} = to_graveyard(s, first, "Grizzly Bears")
    {_, s} = to_graveyard(s, first, "Ornithopter")
    {young, s} = give(s, first, "Forever Young")
    s = s |> lands(first, "Swamp", 2) |> pass_until(at(1, :main1))
    s = s |> act!({:cast, young}) |> target_all() |> pay() |> resolve()

    [top | _] = State.player(s, first).library
    drawn = hd(State.hand(s, first))
    assert Enum.sort([top.card.name, drawn.card.name]) == ["Grizzly Bears", "Ornithopter"]
    assert graveyard(s, first) == ["Forever Young"]
  end
end
