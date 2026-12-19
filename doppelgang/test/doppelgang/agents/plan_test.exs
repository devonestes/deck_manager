defmodule Doppelgang.Agents.PlanTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.{Plan, Rules}
  alias Doppelgang.State

  defp act!(s, action) do
    {:ok, s} = Doppelgang.act(s, action)
    s
  end

  defp name(s, p, id), do: Enum.find(State.hand(s, p), &(&1.id == id)).card.name

  # The first player's opening hand is `hand`; `on_battlefield` goes straight to the
  # battlefield (setup only), and the game is at the first main phase.
  defp game(hand, on_battlefield \\ []) do
    rest = List.duplicate("Island", 60)

    s =
      Doppelgang.new([Enum.take(on_battlefield ++ hand, 7) ++ rest, List.duplicate("Island", 60)],
        seed: 1,
        shuffle: false
      )

    s = act!(s, if(Doppelgang.decision(s).player == 0, do: :play, else: :draw))
    s = s |> act!(:keep) |> act!(:keep) |> pass_until_main()

    Enum.reduce(on_battlefield, s, fn n, s ->
      c = Enum.find(State.hand(s, 0), &(&1.card.name == n))
      {_, s} = State.move(s, 0, :hand, c.id, :battlefield)
      s
    end)
  end

  defp pass_until_main(%State{step: :main1} = s), do: s
  defp pass_until_main(s), do: s |> act!(:pass) |> pass_until_main()

  # What the plan-driven agent does in this main phase until it passes: lands and spells.
  defp turn(s, opts \\ []) do
    p = hd(s.order)
    config = Rules.init(p, [plan: true, plan_casts: true] ++ opts)
    loop(s, p, config, [])
  end

  defp loop(s, p, config, acc) do
    d = Doppelgang.decision(s)
    {action, config} = Rules.choose(Doppelgang.view(s, d.player), d, config)

    case action do
      :pass when d.kind == :priority and s.stack == [] ->
        Enum.reverse(acc)

      {kind, id} when kind in [:play_land, :cast] ->
        loop(act!(s, action), p, config, [name(s, p, id) | acc])

      _ ->
        loop(act!(s, action), p, config, acc)
    end
  end

  test "land and 1-drop, then land and 2-drop, then land and 3-drop" do
    hand = [
      "Plains",
      "Mountain",
      "Mountain",
      "Savannah Lions",
      "Thriving Grubs",
      "Boggart Brute",
      "Island"
    ]

    t1 = turn(game(hand))
    assert Enum.sort(t1) == ["Plains", "Savannah Lions"]

    t2 =
      turn(
        game(
          [
            "Mountain",
            "Mountain",
            "Thriving Grubs",
            "Boggart Brute",
            "Island",
            "Island",
            "Island"
          ],
          ["Plains", "Savannah Lions"]
        )
      )

    assert Enum.sort(t2) == ["Mountain", "Thriving Grubs"]

    t3 =
      turn(
        game(["Mountain", "Boggart Brute", "Island", "Island", "Island", "Island", "Island"], [
          "Plains",
          "Mountain",
          "Savannah Lions",
          "Thriving Grubs"
        ])
      )

    assert "Boggart Brute" in t3 and length(t3) == 2
  end

  test "a tapped land goes down on the turn that costs nothing" do
    hand = [
      "Tranquil Cove",
      "Plains",
      "Plains",
      "Seeker of the Way",
      "Attended Knight",
      "Island",
      "Island"
    ]

    assert turn(game(hand)) == ["Tranquil Cove"]
  end

  test "the land that lets this turn's spell be cast" do
    hand = ["Plains", "Mountain", "Thriving Grubs", "Island", "Island", "Island", "Island"]
    t = turn(game(hand, ["Plains"]))
    assert Enum.sort(t) == ["Mountain", "Thriving Grubs"]
  end

  test "two 2-drops over a 4-drop when that leaves the better curve" do
    hand = [
      "Plains",
      "Rhox Veteran",
      "Seeker of the Way",
      "Syndic of Tithes",
      "Island",
      "Island",
      "Island"
    ]

    t = turn(game(hand, ["Plains", "Plains", "Plains"]))
    assert Enum.sort(t) == ["Plains", "Seeker of the Way", "Syndic of Tithes"]
  end

  test "an instant is held up when the plan spends the mana on the opponent's turn" do
    view = fn hand, bf ->
      s = game(hand, bf)
      Doppelgang.view(s, hd(s.order))
    end

    v =
      view.(["Forest", "Grizzly Bears", "Giant Growth", "Island", "Island", "Island", "Island"], [
        "Forest",
        "Forest"
      ])

    plan = Plan.plan(v, 3, true)
    held = plan.hold_ids |> Enum.map(fn id -> Enum.find(v.hand, &(&1.id == id)).card.name end)
    assert held == ["Giant Growth"]
    assert length(plan.cast_by_turn |> hd()) == 2
  end

  test "the plan-driven mulligan keeps a curve and sends back a hand with nothing to cast" do
    keep = [
      "Plains",
      "Mountain",
      "Plains",
      "Savannah Lions",
      "Thriving Grubs",
      "Boggart Brute",
      "Island"
    ]

    s = game(keep)
    v = Doppelgang.view(s, hd(s.order))
    assert Plan.keep?(%{v | battlefield: []}, Rules.init(0, plan_mulligan: true))

    bad = [
      "Plains",
      "Plains",
      "Serra Angel",
      "Rhox Veteran",
      "Palace Sentinels",
      "Flametongue Kavu",
      "Beetleback Chief"
    ]

    s = game(bad)
    v = Doppelgang.view(s, hd(s.order))
    refute Plan.keep?(%{v | battlefield: []}, Rules.init(0, plan_mulligan: true))
  end

  test "planning is fast" do
    hand = [
      "Plains",
      "Mountain",
      "Plains",
      "Savannah Lions",
      "Thriving Grubs",
      "Boggart Brute",
      "Syndic of Tithes"
    ]

    s = game(hand)
    v = Doppelgang.view(s, hd(s.order))
    Plan.plan(v, 3, true)
    {us, _} = :timer.tc(fn -> for _ <- 1..20, do: Plan.plan(v, 3, true) end)
    assert us / 20 < 20_000
  end
end
