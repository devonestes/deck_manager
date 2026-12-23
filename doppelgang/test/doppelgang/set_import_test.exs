defmodule Doppelgang.SetImportTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{CardSet, SetImport}

  defp card(uuid, name, number, more \\ %{}) do
    Map.merge(
      %{
        "uuid" => uuid,
        "name" => name,
        "number" => number,
        "layout" => "normal",
        "types" => ["Creature"],
        "colorIdentity" => ["R"],
        "identifiers" => %{"scryfallId" => "id-" <> uuid}
      },
      more
    )
  end

  defp data do
    set = %{
      "code" => "TST",
      "cards" => [
        card("a1", "Akki", "1"),
        card("a2", "Akki", "300"),
        card("p1", "Plains", "283", %{"types" => ["Land"], "colorIdentity" => ["W"]}),
        card("p2", "Plains", "293", %{"types" => ["Land"], "colorIdentity" => ["W"]}),
        card("p3", "Plains", "294", %{"types" => ["Land"], "colorIdentity" => ["W"]}),
        card("f1", "Fable // Reflection", "141", %{"layout" => "transform"})
      ],
      "tokens" => [
        %{
          "name" => "Spirit",
          "colors" => ["G"],
          "power" => "*",
          "toughness" => "*",
          "types" => ["Creature"],
          "identifiers" => %{"scryfallId" => "id-t"}
        },
        %{"name" => "Kaito Emblem", "types" => ["Emblem"], "identifiers" => %{}}
      ],
      "booster" => %{
        "draft" => %{
          "boosters" => [%{"weight" => 1, "contents" => %{"common" => 1, "foil" => 1}}],
          "sheets" => %{
            "common" => %{
              "foil" => false,
              "balanceColors" => true,
              "cards" => %{"a1" => 3, "a2" => 1, "p1" => 1, "p2" => 2, "p3" => 2, "f1" => 4}
            },
            "foil" => %{"foil" => true, "cards" => %{"a2" => 99, "p1" => 99}}
          }
        }
      }
    }

    %{set: set, sets: [set]}
  end

  test "a balanced sheet's cards carry their colour identity, a land none; faces go by the front" do
    text = SetImport.booster_file(data(), "draft")
    assert text =~ "sheet|common|plain|true\ncard|Akki|4|R\ncard|Fable|4|R\ncard|Plains|5|\n"
    assert text =~ "sheet|foil|foil|false\ncard|Akki|99\ncard|Plains|99\n"

    parsed = CardSet.parse(text)
    assert parsed.balanced == %{"common" => %{"Akki" => "R", "Fable" => "R", "Plains" => ""}}
    assert parsed.sheets["common"] == [{"Akki", 4}, {"Fable", 4}, {"Plains", 5}]
  end

  test "a card is pictured by the printing most often opened, the lowest number among equals" do
    assert SetImport.printings(data(), "draft") == %{
             "Akki" => %{id: "id-a1", back: nil},
             "Plains" => %{id: "id-p2", back: nil},
             "Fable" => %{id: "id-f1", back: "Reflection"}
           }
  end

  test "the set's token cards, without its emblems" do
    assert [{{"id-t", "front"}, %{"name" => "Spirit", "power" => "*"}}] =
             SetImport.token_cards(data())
  end

  test "the text of a card the engine doesn't have, a planeswalker's with its loyalty" do
    data =
      update_in(data().set["cards"], fn cards ->
        for c <- cards do
          if c["name"] == "Akki",
            do: Map.merge(c, %{"type" => "Planeswalker", "loyalty" => "4", "manaCost" => "{R}"}),
            else: Map.put(c, "type", "Creature")
        end
      end)

    data = %{set: data.set, sets: [data.set]}

    assert SetImport.text_file(data, "draft", &(&1 != "Akki")) ==
             "Akki {R}\nPlaneswalker 4\n"
  end
end
