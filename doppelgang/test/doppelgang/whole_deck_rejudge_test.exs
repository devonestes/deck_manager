defmodule Doppelgang.WholeDeckRejudgeTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{CardModel, DeckModel, DeckNets, DeckSearch, WholeDeck}

  setup_all do
    {spells, _} = DeckSearch.cards(:fdn, [:W, :U])
    names = spells |> Enum.map(& &1.name) |> Enum.sort() |> Enum.take(40)
    base = CardModel.saved(:fdn) || CardModel.load()
    %{names: names, cards: Map.put(base, :offsets, Map.new(["Plains" | names], &{&1, 0.0}))}
  end

  test "a deck judge is fitted again with the card values its type now has", c do
    judge = DeckModel.with_ratings(DeckModel.widen(DeckModel.load()), DeckNets.ratings(c.cards))
    moved = %{c.cards | offsets: Map.put(c.cards.offsets, hd(c.names), 1.0)}

    parts = %{
      draft: %{card_value: moved},
      build: %{card_value: moved, deck_value: judge},
      play: %{card_value: moved}
    }

    :rand.seed(:exsss, {5, 5, 5})
    deck = fn -> Enum.take_random(c.names, 23) ++ List.duplicate("Plains", 17) end

    pods =
      for seed <- 1..12 do
        %{
          seed: seed,
          games:
            for(
              _ <- 1..8,
              do: %{ids: ["a", "b"], decks: [deck.(), deck.()], won: Enum.random([0, 1])}
            )
        }
      end

    {now, note} = WholeDeck.rejudge("a", parts, %{"a" => judge, "b" => judge}, pods, 1)
    assert is_binary(note)
    assert now.build.deck_value.ratings == DeckNets.ratings(moved)
    assert now.build.deck_value.ratings != judge.ratings
    assert now.draft == parts.draft and now.play == parts.play
  end
end
