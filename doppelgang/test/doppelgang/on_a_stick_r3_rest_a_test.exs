defmodule Doppelgang.OnAStickR3RestATest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp hand_size(s, p), do: length(State.hand(s, p))
  defp named(s, name), do: for(o <- s.battlefield, o.card.name == name, do: o)

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  describe "Ivora, Insatiable Heir" do
    test "a Blood token as it enters and whenever it deals combat damage to a player" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 2)
      {ivora, s} = give(s, first, "Ivora, Insatiable Heir")
      s = main(s, first)
      s = s |> cast(ivora) |> resolve() |> resolve()
      assert [%{controller: ^first}] = named(s, "Blood")
      [%{id: ivora}] = named(s, "Ivora, Insatiable Heir")

      s = s |> to_attacks() |> attack([ivora]) |> finish_combat() |> resolve()
      assert life(s, second) == 19
      assert length(named(s, "Blood")) == 2
    end
  end

  describe "Emeritus of Abundance" do
    test "becomes prepared as it attacks with eight or more lands, so Regrowth can be cast" do
      {s, first, _second} = start()
      s = lands(s, first, "Forest", 8)
      {emeritus, s} = put(s, first, "Emeritus of Abundance")
      refute State.permanent(s, emeritus).prepared
      s = s |> to_attacks() |> attack([emeritus]) |> resolve()
      assert State.permanent(s, emeritus).prepared
    end

    test "not with seven" do
      {s, first, _second} = start()
      s = lands(s, first, "Forest", 7)
      {emeritus, s} = put(s, first, "Emeritus of Abundance")
      s = s |> to_attacks() |> attack([emeritus]) |> resolve()
      refute State.permanent(s, emeritus).prepared
    end
  end

  test "Edge Rover: each player creates a Lander token as it dies" do
    {s, first, second} = start()
    s = lands(s, first, "Mountain", 1)
    {rover, s} = put(s, first, "Edge Rover")
    {bolt, s} = give(s, first, "Lightning Bolt")
    s = main(s, first)
    s = s |> cast(bolt, [{:permanent, rover}]) |> resolve() |> resolve()
    landers = named(s, "Lander")
    assert Enum.sort(Enum.map(landers, & &1.controller)) == Enum.sort([first, second])
  end

  describe "Kutzil, Malamet Exemplar" do
    test "draws when a creature with power greater than its base power deals combat damage" do
      {s, first, _second} = start()
      {_kutzil, s} = put(s, first, "Kutzil, Malamet Exemplar")
      {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
      s = to_attacks(s)
      before = hand_size(s, first)
      s = s |> attack([bears]) |> finish_combat() |> resolve()
      assert hand_size(s, first) == before + 1
    end

    test "not for one at its base power" do
      {s, first, _second} = start()
      {_kutzil, s} = put(s, first, "Kutzil, Malamet Exemplar")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = to_attacks(s)
      before = hand_size(s, first)
      s = s |> attack([bears]) |> finish_combat() |> resolve()
      assert hand_size(s, first) == before
    end
  end
end
