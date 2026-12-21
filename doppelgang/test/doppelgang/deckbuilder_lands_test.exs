defmodule Doppelgang.DeckbuilderLandsTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, Deckbuilder}

  defp lands(names), do: Enum.map(names, &Card.get/1)
  defp names(cards), do: Enum.map(cards, & &1.name)

  @pool ["Deserted Beach", "Breeding Pool", "Scattered Groves", "Misty Rainforest"]

  test "an on-colour dual always replaces a basic" do
    chosen = Deckbuilder.choose_lands(lands(@pool), [:W, :U], 17)
    assert "Deserted Beach" in names(chosen)
  end

  test "a tapped land of one deck colour does not replace a basic; a shock land of one does not either" do
    chosen = names(Deckbuilder.choose_lands(lands(@pool), [:W, :U], 17))
    refute "Scattered Groves" in chosen
    refute "Breeding Pool" in chosen
  end

  test "a fetch finds the colours of the typed duals in the deck as well as basics" do
    only_fetch = lands(["Misty Rainforest"])
    assert Deckbuilder.land_colours(hd(only_fetch), [:W, :U], []) == [:U]

    with_duals = lands(["Misty Rainforest", "Hallowed Fountain"])
    assert Deckbuilder.land_colours(hd(with_duals), [:W, :U], tl(with_duals)) == [:W, :U]

    chosen = names(Deckbuilder.choose_lands(lands(@pool ++ ["Hallowed Fountain"]), [:W, :U], 17))
    assert "Misty Rainforest" in chosen
  end

  test "a fetch that finds none of the deck's colours stays out" do
    refute "Misty Rainforest" in names(
             Deckbuilder.choose_lands(lands(["Misty Rainforest"]), [:W, :B], 17)
           )
  end

  test "the land count is kept and a basic stays for every colour" do
    all = lands(@pool ++ ["Hallowed Fountain", "Meticulous Archive", "Flooded Strand"])
    assert length(Deckbuilder.choose_lands(all, [:W, :U], 4)) <= 2
  end

  test "the On a Stick pool's deck plays its on-colour duals and fetches" do
    %{pool: pool, values: values} =
      "test/fixtures/oas_pool.etf" |> File.read!() |> :erlang.binary_to_term()

    deck = Deckbuilder.build(Enum.map(pool, &Card.get/1), values)
    land_names = names(deck.lands)
    assert "Deserted Beach" in land_names
    assert "Misty Rainforest" in land_names
    assert Deckbuilder.size(deck) == 40
  end
end
