defmodule Doppelgang.DraftInputsTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, CardModel, DraftRouter, PickTiming, Worth}
  alias Doppelgang.CardModel.Context

  defp cards(names), do: Enum.map(names, &Card.get/1)
  defp input(names, row, name), do: Enum.at(row, Enum.find_index(names, &(to_string(&1) == name)))

  test "what a card is worth reads the cards it is among" do
    pool =
      cards([
        "Grizzly Bears",
        "Grizzly Bears",
        "Brazen Scourge",
        "Lightning Bolt",
        "Shock",
        "Mountain"
      ])

    rows = Context.among(pool, [])
    at = fn card, name -> input(Context.names(), rows[card], "among: " <> name) end
    assert Enum.all?(rows, fn {_, row} -> length(row) == length(Context.names()) end)
    assert at.("Grizzly Bears", "copies") > at.("Brazen Scourge", "copies")
    # Two of the four can kill a creature, and there is another burn spell but no other bear.
    assert at.("Brazen Scourge", "answers_share") == 0.5
    assert at.("Lightning Bolt", "same_role_share") > 0
    assert at.("Lightning Bolt", "unique_effect") == 0.0
    # Of a red deck's cards the bears aren't.
    assert input(Context.names(), Context.among(pool, [:R])["Shock"], "among: creatures_share") <
             at.("Shock", "creatures_share")

    # Without a place there is nothing to be among, and the values stay what they were.
    model = CardModel.load(Path.join(:code.priv_dir(:doppelgang), "card_model.etf"))
    placed = model |> CardModel.widen() |> CardModel.placed(:pauper, [:R])

    [a, b] =
      for m <- [model, placed],
          do: m |> CardModel.predict(cards(["Lightning Bolt"])) |> Nx.to_flat_list() |> hd()

    assert_in_delta a, b, 1.0e-5
  end

  test "a pick reads what came from where, what was passed and what the deck needs" do
    values = %{"Lightning Bolt" => 3.0, "Grizzly Bears" => 1.0, "Counterspell" => 2.0}
    names = PickTiming.names()
    # Fourth pick: red was still there in the pack from the left that three had picked from.
    seen = [
      List.duplicate("Grizzly Bears", 15),
      List.duplicate("Grizzly Bears", 14),
      ["Lightning Bolt", "Grizzly Bears"] ++ List.duplicate("Forest", 10)
    ]

    pool = cards(["Grizzly Bears", "Grizzly Bears", "Grizzly Bears"])
    pack = cards(["Lightning Bolt", "Grizzly Bears", "Counterspell"])
    [bolt, bears, _] = PickTiming.rows(pack, pool, values, seen, 15)
    assert length(bolt) == length(names) and Enum.all?(bolt, &is_float/1)
    assert input(names, bolt, "rank_here") == 0.0
    assert input(names, bolt, "open_left") > input(names, bears, "open_left")
    assert input(names, bolt, "open_right") == 0.0
    assert input(names, bolt, "same_role_missing") == 1.0
    assert input(names, bears, "same_cost_held") > input(names, bolt, "same_cost_held")
    assert input(names, bears, "in_colours") == 1.0

    # A network from before reads on, and says the same.
    k = length(names)
    old = %{PickTiming.vary(PickTiming.new(), 1.0, 3) | names: Enum.take(names, 23)}
    w1 = for <<row::binary-size(k * 4) <- old.w1>>, into: <<>>, do: binary_part(row, 0, 23 * 4)
    old = %{old | w1: w1}
    now = PickTiming.current(old)
    others = Enum.drop(bolt, 23)
    [says] = PickTiming.score(now, [bolt])
    assert [^says] = PickTiming.score(now, [Enum.take(bolt, 23) ++ Enum.map(others, &(&1 + 1.0))])
    assert says != 0.0
  end

  test "the router reads what the packs held for each deck by its own card values" do
    worth = &Worth.table/1

    table = %{
      k: 2,
      prior: [0.5, 0.5],
      strength: [0.0, 0.0],
      lift: %{"Lightning Bolt" => [1.0, -1.0]},
      fit: %{"Lightning Bolt" => [0.9, 0.1]},
      types: [
        %{
          colours: [:R],
          worth: worth.(%{"Lightning Bolt" => 4.0, "Shock" => 1.0, "Brazen Scourge" => 1.0}),
          strength: 0.5
        },
        %{
          colours: [:G],
          worth: worth.(%{"Grizzly Bears" => 1.0, "Llanowar Elves" => 1.0}),
          strength: 0.0
        }
      ]
    }

    state =
      table
      |> DraftRouter.new_state()
      |> DraftRouter.see(["Lightning Bolt", "Shock", "Grizzly Bears"])

    {[red, green], global} = DraftRouter.features(state, ["Lightning Bolt"])

    assert length(red) == DraftRouter.type_features() and
             length(global) == DraftRouter.global_features()

    # Playables held, and key cards seen.
    assert Enum.at(red, 10) > Enum.at(green, 10)
    assert Enum.at(red, 14) > Enum.at(green, 14)
    assert Enum.all?(red ++ green ++ global, &is_float/1)
  end
end
