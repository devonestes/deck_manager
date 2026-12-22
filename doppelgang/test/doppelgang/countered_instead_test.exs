defmodule Doppelgang.CounteredInsteadTest do
  # "If that spell is countered this way, exile it (put it into its owner's hand, on top of its
  # owner's library) instead of putting it into its owner's graveyard" (701.6a, 614.1a).
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, State}

  # The first player casts Grizzly Bears with `extra` Forests left; the second answers with
  # `counter`, and both pass until it resolves or asks for something.
  defp countered(counter, extra \\ 0) do
    {s, first, second} = start()
    s = s |> lands(first, "Forest", 2 + extra) |> lands(second, "Tundra", 2)
    {bears, s} = give(s, first, "Grizzly Bears")
    {id, s} = give(s, second, counter)
    s = s |> pass_until(at(1, :main1)) |> cast(bears) |> act!(:pass)
    [spell] = s.stack
    s = cast(s, id, [{:spell, spell.id}])
    {s |> act!(:pass) |> act!(:pass), first, second}
  end

  defp names(cards), do: Enum.map(cards, & &1.card.name)

  test "a spell countered because its controller can't pay is exiled" do
    {s, first, _} = countered("No More Lies", 2)
    assert s.pending == nil and s.stack == []
    assert names(State.player(s, first).exile) == ["Grizzly Bears"]
    assert graveyard(s, first) == []
  end

  test "its controller may pay, or decline and have it exiled" do
    {s, first, _} = countered("No More Lies", 3)
    assert %{kind: :pay_unless, player: ^first} = decision(s)
    declined = act!(s, :decline)
    assert names(State.player(declined, first).exile) == ["Grizzly Bears"]

    paid =
      Enum.reduce(1..3, s, fn _, s ->
        act!(s, hd(for {:activate, _, _} = o <- options(s), do: o))
      end)

    paid = Enum.reduce(1..3, paid, fn _, s -> act!(s, {:pay, :G}) end)
    assert names(paid.stack) == ["Grizzly Bears"]
  end

  test "into its owner's hand, or on top of their library, where they know it is" do
    {s, first, second} = countered("Remand")
    assert "Grizzly Bears" in names(State.player(s, first).hand)
    assert graveyard(s, first) == []
    assert length(State.player(s, second).hand) == 8

    {s, first, _} = countered("Memory Lapse")
    assert [%{card: %{name: "Grizzly Bears"}} | _] = State.player(s, first).library
    assert State.player(s, first).known_top == 1
    assert graveyard(s, first) == []
  end

  # 702.34a: exiled instead of put anywhere else as it would leave the stack.
  test "a spell cast with flashback is exiled, not returned to hand" do
    {s, first, second} = start()
    s = s |> lands(first, "Island", 3) |> lands(second, "Island", 2)
    {remand, s} = give(s, second, "Remand")

    card = %Object{id: s.next_id, card: Card.get("Think Twice"), owner: first, controller: first}

    s = State.update_player(%{s | next_id: s.next_id + 1}, first, &%{&1 | graveyard: [card]})
    s = s |> pass_until(at(1, :main1))
    s = s |> act!({:flashback, card.id}) |> pay() |> act!(:pass)
    [spell] = s.stack
    s = s |> cast(remand, [{:spell, spell.id}]) |> act!(:pass) |> act!(:pass)
    assert names(State.player(s, first).exile) == ["Think Twice"]
    refute "Think Twice" in names(State.player(s, first).hand)
  end
end
