defmodule Doppelgang.ScryTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Determinize, State, View}

  # Each library starts Island, Swamp, Mountain, Forest, then Plains.
  @deck List.duplicate("Plains", 7) ++
          ~w(Island Swamp Mountain Forest) ++ List.duplicate("Plains", 29)

  defp ready(card) do
    {s, first, second} = start([@deck, @deck])
    s = s |> lands(first, "Island", 3) |> lands(first, "Plains", 3)
    {id, s} = give(s, first, card)
    {pass_until(s, at(1, :main1)), first, second, id}
  end

  defp library(s, p), do: for(o <- State.player(s, p).library, do: o.card.name)

  defp top_ids(s, p, n),
    do: s |> State.player(p) |> Map.fetch!(:library) |> Enum.take(n) |> Enum.map(& &1.id)

  test "scry 2: every arrangement of top and bottom is an option (701.22a)" do
    {s, first, _, preordain} = ready("Preordain")
    s = s |> cast(preordain) |> act!(:pass) |> act!(:pass)
    decision = decision(s)
    assert decision.kind == :scry and decision.player == first
    assert Enum.map(decision.context.cards, & &1.card.name) == ~w(Island Swamp)
    # Both on top (2 orders), one on top (2 ways), both on the bottom (2 orders).
    assert length(decision.options) == 6
  end

  test "scry: cards put on the bottom go under the rest; Preordain then draws" do
    {s, first, _, preordain} = ready("Preordain")
    s = s |> cast(preordain) |> act!(:pass) |> act!(:pass)
    [island, swamp] = top_ids(s, first, 2)
    s = act!(s, {:scry, [], [swamp, island]})
    assert "Mountain" in for(o <- State.hand(s, first), do: o.card.name)
    assert Enum.take(library(s, first), 1) == ["Forest"]
    assert Enum.take(library(s, first), -2) == ~w(Swamp Island)
  end

  test "scry 3 offers all 24 arrangements; kept cards stay known to their owner only" do
    {s, first, second, oath} = ready("Imperial Oath")
    s = s |> cast(oath) |> act!(:pass) |> act!(:pass)
    assert length(options(s)) == 24
    [island, swamp, mountain] = top_ids(s, first, 3)
    s = act!(s, {:scry, [mountain, island], [swamp]})
    assert Enum.take(library(s, first), 3) == ~w(Mountain Island Forest)
    assert Enum.map(View.for_player(s, first).library_top, & &1.card.name) == ~w(Mountain Island)
    assert View.for_player(s, second).library_top == []
    assert length(for o <- s.battlefield, o.card.name == "Samurai with vigilance", do: o) == 3
  end

  test "surveil: cards go to the graveyard, in public, or back on top (701.25a)" do
    {s, first, _, consider} = ready("Consider")
    s = s |> cast(consider) |> act!(:pass) |> act!(:pass)
    assert decision(s).kind == :surveil and length(options(s)) == 2
    [island] = top_ids(s, first, 1)
    s = act!(s, {:surveil, [], [island]})
    assert "Island" in graveyard(s, first)
    assert {:surveil, first, 0, ["Island"]} in s.events
    # Then Consider draws the Swamp.
    assert "Swamp" in for(o <- State.hand(s, first), do: o.card.name)
  end

  test "a known top card is forgotten once drawn, and kept when the state is sampled" do
    {s, first, _, preordain} = ready("Preordain")
    s = s |> cast(preordain) |> act!(:pass) |> act!(:pass)
    [island, swamp] = top_ids(s, first, 2)
    s = act!(s, {:scry, [swamp, island], []})
    # Preordain drew the Swamp; the Island is still known on top.
    assert State.player(s, first).known_top == 1

    view = View.for_player(s, first)

    # Its decklist has the lands and Preordain the scenario put into play too.
    played = ~w(Island Island Island Plains Plains Plains Preordain)
    decks = Map.new(s.order, &{&1, if(&1 == first, do: @deck ++ played, else: @deck)})

    {sampled, _} =
      Determinize.sample(
        view,
        decks,
        :rand.seed_s(:exsss, 1)
      )

    assert hd(State.player(sampled, first).library).card.name == "Island"
    assert State.player(sampled, first).known_top == 1
  end

  test "with fewer cards in the library, the player looks at all of them (701.22b)" do
    {s, first, _, oath} = ready("Imperial Oath")
    s = State.update_player(s, first, fn p -> %{p | library: Enum.take(p.library, 1)} end)
    s = s |> cast(oath) |> act!(:pass) |> act!(:pass)
    assert decision(s).kind == :scry and length(decision(s).context.cards) == 1
  end
end
