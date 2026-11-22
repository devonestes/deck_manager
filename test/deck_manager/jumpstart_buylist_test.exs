defmodule DeckManager.Jumpstart.BuylistTest do
  use ExUnit.Case, async: true

  alias DeckManager.Jumpstart.Buylist

  defp pack(name, color, owned \\ "") do
    %{
      "set" => "J22",
      "name" => name,
      "theme" => name,
      "color" => color,
      "pick" => "y",
      "owned" => owned,
      "price" => 1.0
    }
  end

  @needs %{
    "Owned W" => %{"Shared" => 1, "Pacifism" => 1},
    "Cheap W" => %{"Shared" => 1},
    "Pricey W" => %{"Serra Angel" => 1, "Baneslayer" => 1},
    "Even W" => %{"Glorious Anthem" => 1, "Raise the Alarm" => 1},
    "U 1" => %{"Opt" => 1},
    "U 2" => %{"Opt" => 1, "Divination" => 1}
  }

  defp plan(rows, pool, per_color) do
    Buylist.plan(per_color,
      rows: rows,
      pool: pool,
      prices: %{"Baneslayer" => 5.0, "Serra Angel" => 0.5, "Glorious Anthem" => 0.2},
      need: &Map.fetch!(@needs, &1["name"])
    )
  end

  test "owned packs claim cards first, then the packs needing the fewest buys" do
    rows = [
      pack("Owned W", "W", "y"),
      pack("Cheap W", "W"),
      pack("Pricey W", "W"),
      pack("Even W", "W")
    ]

    # One Shared: the owned pack takes it, so Cheap W has to buy one.
    result = plan(rows, %{"Shared" => 1, "Pacifism" => 1}, 2)

    assert Enum.map(result.packs, & &1.row["name"]) == ["Owned W", "Cheap W"]
    assert result.buy == %{"Shared" => 1}
  end

  test "ties on card count go to the cheaper buy" do
    rows = [pack("Pricey W", "W"), pack("Even W", "W")]
    assert %{packs: [%{row: %{"name" => "Even W"}}]} = plan(rows, %{}, 1)
  end

  test "packs compete for the same copies" do
    rows = [pack("U 1", "U"), pack("U 2", "U")]
    result = plan(rows, %{"Opt" => 1}, 2)

    assert result.buy == %{"Opt" => 1, "Divination" => 1}
  end

  test "an owned pack missing a card to a deck puts it on the list" do
    result = plan([pack("Owned W", "W", "y")], %{"Shared" => 1}, 1)
    assert [%{owned?: true, buy: %{"Pacifism" => 1}}] = result.packs
  end

  test "step/3 lists only what the bigger plan adds" do
    rows = [pack("Cheap W", "W"), pack("Even W", "W"), pack("U 1", "U"), pack("U 2", "U")]

    result =
      Buylist.step(1, 2,
        rows: rows,
        pool: %{"Shared" => 1, "Opt" => 1},
        prices: %{"Glorious Anthem" => 0.2},
        need: &Map.fetch!(@needs, &1["name"])
      )

    assert result.packs |> Enum.map(& &1.row["name"]) |> Enum.sort() == ["Even W", "U 2"]

    assert result.buy == %{
             "Glorious Anthem" => 1,
             "Raise the Alarm" => 1,
             "Opt" => 1,
             "Divination" => 1
           }
  end
end
