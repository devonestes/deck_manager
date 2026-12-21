defmodule Doppelgang.CopiedPermanentSpellTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Determinize, Object, State}

  # 707.10b: a copy of a permanent spell becomes a token as it resolves, so when it leaves the
  # battlefield it ceases to exist instead of becoming a card in a graveyard or hand.
  test "a copy of a permanent spell enters as a token and leaves no card behind" do
    {s, first, _} = start()

    copy = %Object{
      id: s.next_id,
      card: Card.get("Grizzly Bears"),
      owner: first,
      controller: first,
      copy: true
    }

    s = %{s | stack: [copy | s.stack], next_id: s.next_id + 1}
    s = resolve(s)

    assert [%Object{token: true, copy: false, id: id}] =
             Enum.filter(s.battlefield, &(&1.card.name == "Grizzly Bears"))

    {_, s} = State.leave_battlefield(s, State.permanent(s, id), :graveyard, :top)
    s = act!(s, :pass)
    assert graveyard(s, first) == []
  end

  test "the hidden cards of a player with a resolved copy still match the decklist" do
    deck = List.duplicate("Plains", 59) ++ ["Grizzly Bears"]
    {s, first, second} = start([deck, deck])

    copy = %Object{
      id: s.next_id,
      card: Card.get("Grizzly Bears"),
      owner: first,
      controller: first,
      copy: true
    }

    s = %{s | stack: [copy | s.stack], next_id: s.next_id + 1} |> resolve()
    id = Enum.find(s.battlefield, &(&1.card.name == "Grizzly Bears")).id
    {_, s} = State.leave_battlefield(s, State.permanent(s, id), :hand, :top)
    s = act!(s, :pass)

    assert {_, _} =
             Determinize.sample(
               Doppelgang.view(s, second),
               %{first => deck, second => deck},
               :rand.seed_s(:exsss, 1)
             )
  end
end
