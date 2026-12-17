defmodule Doppelgang.OnAStickR3RestBMoreTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp counters(s, id), do: State.permanent(s, id).counters

  # "Up to" targets left unchosen.
  defp no_more_targets(s),
    do: if(decision(s).kind == :target, do: s |> act!(:no_target) |> no_more_targets(), else: s)

  defp graveyard!(s, p, names) do
    cards =
      for {name, i} <- Enum.with_index(names),
          do: %Doppelgang.Object{
            id: 900 + i,
            card: Doppelgang.Card.get(name),
            owner: p,
            controller: p
          }

    State.update_player(s, p, &%{&1 | graveyard: cards})
  end

  describe "distributing counters among targets (601.2d, 603.3d)" do
    test "Verdurous Gearhulk divides four counters among the creatures chosen" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 5)
      {a, s} = put(s, first, "Grizzly Bears")
      {b, s} = put(s, first, "Llanowar Elves")
      {gearhulk, s} = give(s, first, "Verdurous Gearhulk")
      s = s |> main(first) |> cast(gearhulk) |> resolve()
      s = s |> act!({:target, {:permanent, a}}) |> act!({:target, {:permanent, b}})
      s = no_more_targets(s)
      assert decision(s).kind == :divide
      assert options(s) == [{:divide, 1}, {:divide, 2}, {:divide, 3}]
      s = s |> act!({:divide, 3}) |> resolve()
      assert counters(s, a) == %{p1p1: 3}
      assert counters(s, b) == %{p1p1: 1}
    end

    test "with one target it gets them all" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 5)
      {a, s} = put(s, first, "Grizzly Bears")
      {gearhulk, s} = give(s, first, "Verdurous Gearhulk")
      s = s |> main(first) |> cast(gearhulk) |> resolve()
      s = s |> act!({:target, {:permanent, a}}) |> no_more_targets() |> resolve()
      assert counters(s, a) == %{p1p1: 4}
    end

    test "Omnivorous Flytrap doubles the counters with six card types in the graveyard" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 3)
      {a, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
      {flytrap, s} = give(s, first, "Omnivorous Flytrap")

      s =
        graveyard!(s, first, [
          "Forest",
          "Mind Stone",
          "Llanowar Elves",
          "Lightning Bolt",
          "Divination",
          "Phyrexian Arena"
        ])

      s = s |> main(first) |> cast(flytrap) |> resolve()
      s = s |> act!({:target, {:permanent, a}}) |> no_more_targets() |> resolve()
      assert counters(s, a) == %{p1p1: 6}
    end
  end

  describe "if a creature is destroyed this way (701.8)" do
    test "Noxious Gearhulk gains life equal to the destroyed creature's toughness" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 6)
      {bears, s} = put(s, second, "Grizzly Bears")
      {gearhulk, s} = give(s, first, "Noxious Gearhulk")
      s = s |> main(first) |> cast(gearhulk) |> resolve()
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      assert %{kind: :may} = decision(s)
      s = act!(s, :yes)
      refute on_battlefield?(s, bears)
      assert life(s, first) == 22
    end

    test "no life for a creature that wasn't destroyed" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 6)
      {bears, s} = put(s, second, "Darksteel Myr")
      {gearhulk, s} = give(s, first, "Noxious Gearhulk")
      s = s |> main(first) |> cast(gearhulk) |> resolve()
      s = s |> act!({:target, {:permanent, bears}}) |> resolve() |> act!(:yes)
      assert on_battlefield?(s, bears)
      assert life(s, first) == 20
    end
  end

  describe "putting counters (122.6)" do
    defp hand_size(s, p), do: length(State.player(s, p).hand)

    test "Mikey & Leo draws once when you put counters on creatures you control" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 5)
      {_mikey, s} = put(s, first, "Mikey & Leo, Chaos & Order")
      {a, s} = put(s, first, "Grizzly Bears")
      {gearhulk, s} = give(s, first, "Verdurous Gearhulk")
      s = main(s, first)
      before = hand_size(s, first)
      s = s |> cast(gearhulk) |> resolve()
      s = s |> act!({:target, {:permanent, a}}) |> no_more_targets() |> resolve()
      s = resolve(s)
      assert hand_size(s, first) == before - 1 + 1
    end

    test "a creature entering with counters has them put on it by its controller" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 2)
      {_mikey, s} = put(s, first, "Mikey & Leo, Chaos & Order")
      {_renata, s} = put(s, first, "Renata, Called to the Hunt")
      {bears, s} = give(s, first, "Grizzly Bears")
      s = main(s, first)
      before = hand_size(s, first)
      s = s |> cast(bears) |> resolve() |> resolve()
      assert hand_size(s, first) == before
    end
  end
end
