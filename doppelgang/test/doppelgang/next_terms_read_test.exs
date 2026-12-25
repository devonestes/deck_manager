defmodule Doppelgang.NextTermsReadTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Archetypes, Card, Synergy, Traits}

  defp link(a, b, kind) do
    Synergy.link_names() |> Enum.zip(Synergy.links(a, b)) |> Map.new() |> Map.fetch!(kind)
  end

  test "half of each player's creatures sacrificed feeds what watches creatures die" do
    assert link("Zodiark, Umbral God", "Blood Artist", :trigger_leaves) > 0
  end

  test "each of a kind of permanent dealing its power in damage to a target is removal" do
    roles = for face <- Archetypes.features(Card.get("Bartz and Boko")).faces, do: face.roles
    assert Enum.any?(roles, &(Map.get(&1, :removal, 0.0) > 0))
  end

  test "the cards with terms of their own have traits, a profile and features" do
    for name <- [
          "Necrodominance",
          "Cryptic Coat",
          "Gix, Yawgmoth Praetor",
          "Nibelheim Aflame",
          "Vial Smasher the Fierce",
          "The Ozolith",
          "Mabel, Bitter Recluse",
          "Embereth Veteran",
          "Virulent Silencer"
        ] do
      card = Card.get(name)
      assert %{removal: _} = Traits.of(card)
      assert Synergy.Profile.build(card)
      assert Archetypes.features(card)
    end
  end
end
