defmodule Doppelgang.VersionsTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, CardModel, Cube, DeckNets, DeckSet, Versions}

  @moduletag :tmp_dir
  # The index of the deck types is worked out again.
  @moduletag :slow

  # Another environment's networks stand in for the Peasant Cube's, which has none.
  setup %{tmp_dir: priv} do
    for stage <- ["draft_models", "build_models", "play_models"] do
      from = Path.join([:code.priv_dir(:doppelgang), stage, "neo_champion"])
      to = Path.join([priv, stage, "peasant_champion"])
      File.mkdir_p!(Path.join(to, "decks"))

      for f <- Path.wildcard(Path.join(from, "*.etf")),
          do: File.cp!(f, Path.join(to, Path.basename(f)))

      File.cp!(Path.join(from, "decks/index.etf"), Path.join(to, "decks/index.etf"))

      # (The card values are all this is about; the others are only slow to read.)
      for id <- ["wg_pair", "ug_pair"], file <- ["params.etf", "meta.etf", "card_value.etf"] do
        File.mkdir_p!(Path.join([to, "decks", id]))
        File.cp!(Path.join([from, "decks", id, file]), Path.join([to, "decks", id, file]))
      end
    end

    :ok
  end

  test "a version without networks starts from the other one's, with its own cards", %{
    tmp_dir: priv
  } do
    base = DeckNets.dir(Path.join([priv, "build_models", "peasant_champion"]))
    DeckSet.replace_cards(:peasant, Path.join([priv, "build_models", "peasant_champion"]))
    entry = DeckNets.entry(base, "wg_pair")
    both = "Thraben Inspector"
    other = Enum.find(Cube.cards(:peasant), &(&1.name == both))
    assert Card.colours(other) == [:W]

    learned = %{entry.card_value | offsets: Map.put(entry.card_value.offsets, both, 1.5)}
    DeckNets.put_entry(base, "wg_pair", %{params: entry.params, value: nil, card_value: learned})

    assert Versions.start(:peasant_december, priv: priv) == {:ok, :peasant}

    for stage <- ["draft_models", "build_models", "play_models"] do
      dir = Path.join([priv, stage, "peasant_december_champion"])
      assert DeckSet.ids(dir) == ["ug_pair", "wg_pair"]
      new = DeckNets.entry(DeckNets.dir(dir), "wg_pair").card_value
      assert new.place == {:peasant_december, [:G, :W]}

      castable =
        for c <- Cube.cards(:peasant_december),
            not Cube.land?(c),
            Card.colours(c) -- [:W, :G] == [],
            do: c.name

      assert castable -- Map.keys(new.offsets) == []
      if stage == "build_models", do: assert(new.offsets[both] == 1.5)
    end

    # It has its own from then on.
    assert Versions.start(:peasant_december, priv: priv) == :none
    assert Versions.start(:peasant, priv: priv) == :none
    assert Versions.start(:vintage, priv: priv) == :none
    assert Versions.start(:neo, priv: priv) == :none
    assert CardModel.saved("peasant_december")

    work = Path.join(priv, "work")
    assert Versions.start_training(:peasant_december, work, priv: priv) == [:draft, :build, :play]
    assert DeckSet.ids(Path.join([work, "play", "champion"])) == ["ug_pair", "wg_pair"]
    assert Versions.start_training(:peasant_december, work, priv: priv) == []
  end
end
