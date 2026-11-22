defmodule DeckManager.JumpstartTest do
  use ExUnit.Case, async: true

  alias DeckManager.Jumpstart

  defp row(attrs) do
    Map.merge(
      %{
        "set" => "J22",
        "name" => "Dragons 1",
        "theme" => "Dragons",
        "color" => "R",
        "price" => 2.0,
        "owned" => "",
        "pick" => "",
        "notes" => "",
        "tier" => "common"
      },
      attrs
    )
  end

  describe "base_name/1" do
    test "strips both version styles" do
      assert Jumpstart.base_name("Dragons 2") == "Dragons"
      assert Jumpstart.base_name("Adept (1)") == "Adept"
      assert Jumpstart.base_name("Above the Clouds 3") == "Above the Clouds"
    end

    test "leaves names without a version alone" do
      assert Jumpstart.base_name("Agents of S.H.I.E.L.D.") == "Agents of S.H.I.E.L.D."
      assert Jumpstart.base_name("Urza's") == "Urza's"
    end
  end

  describe "color/1" do
    test "is the most-played basic type, snow included" do
      cards = [
        %{name: "Mountain", count: 6},
        %{name: "Snow-Covered Island", count: 1},
        %{name: "Shock", count: 1}
      ]

      assert Jumpstart.color(cards) == "R"
    end

    test "is C with no basics" do
      assert Jumpstart.color([%{name: "Sol Ring", count: 1}]) == "C"
    end
  end

  describe "choose/1" do
    test "prefers a forced pick, then the cheapest owned, then the cheapest" do
      cheap = row(%{"name" => "Dragons 1", "price" => 1.0})
      owned = row(%{"name" => "Dragons 2", "price" => 3.0, "owned" => "y"})
      forced = row(%{"name" => "Dragons 3", "price" => 9.0, "pick" => "y"})

      assert Jumpstart.choose([cheap, owned, forced]) == forced
      assert Jumpstart.choose([cheap, owned]) == owned
      assert Jumpstart.choose([cheap, row(%{"name" => "Dragons 4", "price" => 5.0})]) == cheap
    end

    test "never chooses a ruled-out version" do
      assert Jumpstart.choose([row(%{"pick" => "n", "owned" => "y"})]) == nil
    end
  end

  describe "lands/2" do
    @lands MapSet.new(["Evolving Wilds", "Thriving Heath"])

    defp cards(list), do: Enum.map(list, fn {n, name} -> %{count: n, name: name} end)

    test "7 basics and a Thriving land is standard" do
      assert Jumpstart.lands(cards([{7, "Plains"}, {1, "Thriving Heath"}, {12, "Shock"}]), @lands) ==
               "standard"
    end

    test "describes anything else" do
      assert Jumpstart.lands(
               cards([{6, "Plains"}, {1, "Thriving Heath"}, {1, "Evolving Wilds"}]),
               @lands
             ) == "6 basics, Thriving, Evolving Wilds"

      assert Jumpstart.lands(cards([{8, "Plains"}, {1, "Thriving Heath"}]), @lands) ==
               "8 basics, Thriving"

      assert Jumpstart.lands(cards([{7, "Snow-Covered Island"}, {1, "Thriving Heath"}]), @lands) ==
               "0 basics, Thriving, 7 Snow-Covered Island"
    end
  end

  describe "choose/1 with lands" do
    test "skips non-standard lands unless forced" do
      cheap =
        row(%{
          "name" => "Dragons 1",
          "price" => 1.0,
          "lands" => "6 basics, Thriving, Evolving Wilds",
          "owned" => "y"
        })

      standard = row(%{"name" => "Dragons 2", "price" => 3.0, "lands" => "standard"})

      assert Jumpstart.choose([cheap, standard]) == standard
      assert Jumpstart.choose([cheap]) == nil
      assert Jumpstart.choose([Map.put(cheap, "pick", "y"), standard])["name"] == "Dragons 1"
    end
  end

  describe "themes/1" do
    test "groups by theme and color, cheapest theme first" do
      rows = [
        row(%{"name" => "Dragons 1", "price" => 4.0}),
        row(%{"set" => "JMP", "name" => "Dragons (2)", "price" => 3.0}),
        row(%{"name" => "Cats 1", "theme" => "Cats", "color" => "W", "price" => 1.0}),
        # same name, other color: a different theme
        row(%{"set" => "MSH", "name" => "Dragons", "color" => "B", "price" => 2.0})
      ]

      assert [cats, black, red] = Jumpstart.themes(rows)
      assert cats.pick["name"] == "Cats 1"
      assert black.pick["set"] == "MSH"
      assert red.pick["name"] == "Dragons (2)"
      assert [%{"name" => "Dragons 1"}] = red.others
    end
  end

  describe "box/1 and candidates/1" do
    test "the box holds every picked pack, even two of a theme; candidates skip boxed themes" do
      rows = [
        row(%{"name" => "Dragons 1", "pick" => "y", "price" => 3.0}),
        row(%{"set" => "JMP", "name" => "Dragons (2)", "pick" => "y", "price" => 1.0}),
        row(%{"name" => "Cats 1", "theme" => "Cats", "color" => "W", "pick" => "y"}),
        row(%{"name" => "Elves 1", "theme" => "Elves", "color" => "G"})
      ]

      assert Enum.map(Jumpstart.box(rows), & &1["name"]) == ["Cats 1", "Dragons (2)", "Dragons 1"]
      assert [%{pick: %{"name" => "Elves 1"}}] = Jumpstart.candidates(rows)
    end
  end

  describe "merge/2" do
    test "keeps the columns you edit and refreshes the rest" do
      fresh = [row(%{"price" => 5.0, "theme" => "Dragons", "tier" => "common"})]
      old = [row(%{"price" => 1.0, "owned" => "y", "theme" => "Big Dragons", "tier" => "rare"})]

      assert [merged] = Jumpstart.merge(fresh, old)
      assert merged["price"] == 5.0
      assert merged["owned"] == "y"
      assert merged["theme"] == "Big Dragons"
      assert merged["tier"] == "rare"
      assert merged["versions"] == 1
    end
  end

  describe "write/2 and read/1" do
    @tag :tmp_dir
    test "round-trip and keep themes whose versions are all ruled out", %{tmp_dir: dir} do
      path = Path.join(dir, "packs.csv")

      rows = [
        row(%{"name" => "Dragons 1", "pick" => "n"}),
        row(%{"name" => "Cats 1", "theme" => "Cats", "color" => "W", "price" => 1.5})
      ]

      Jumpstart.write(rows, path)
      read = Jumpstart.read(path)

      assert Enum.map(read, & &1["name"]) == ["Cats 1", "Dragons 1"]
      assert hd(read)["price"] == 1.5
    end
  end

  test "normalize_name/1 ignores how the version is written" do
    assert Jumpstart.normalize_name("Adept 1") == Jumpstart.normalize_name("Adept (1)")
    assert Jumpstart.normalize_name("blink  2") == Jumpstart.normalize_name("Blink 2")
  end

  test "rare_count/1 counts rare and mythic spells, not lands" do
    cards = [
      %{count: 1, name: "Baneslayer Angel", rarity: "mythic", land?: false},
      %{count: 1, name: "Serra Angel", rarity: "rare", land?: false},
      %{count: 1, name: "Pacifism", rarity: "common", land?: false},
      %{count: 1, name: "Some Rare Land", rarity: "rare", land?: true}
    ]

    assert Jumpstart.rare_count(cards) == 2
    assert Jumpstart.default_tier(2) == "rare"
    assert Jumpstart.default_tier(1) == "common"
  end
end
