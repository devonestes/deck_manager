defmodule Doppelgang.FdnStaticGrantsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp has?(s, id, keyword), do: Characteristics.has?(s, State.permanent(s, id), keyword)

  describe "a list of granted keywords ending in protection from two colours (702.16a)" do
    test "Akroma's Memorial gives each creature its controller has every keyword" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Akroma's Memorial")
      {bears, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Grizzly Bears")

      for k <- [:flying, :first_strike, :vigilance, :trample, :haste] do
        assert has?(s, bears, k)
        refute has?(s, theirs, k)
      end

      assert has?(s, bears, {:protection, {:colour, :B}})
      assert has?(s, bears, {:protection, {:colour, :R}})
      refute has?(s, bears, {:protection, {:colour, :W}})
    end
  end

  describe "a condition on the permanent's own tapped state" do
    test "Paradise Druid has hexproof only while untapped" do
      {s, first, _} = start()
      {druid, s} = put(s, first, "Paradise Druid")
      assert has?(s, druid, :hexproof)
      s = State.tap(s, druid)
      refute has?(s, druid, :hexproof)
    end
  end

  describe "put on the bottom of its owner's library (401.4)" do
    test "Condemn puts an attacker on the bottom; its controller gains life equal to its toughness" do
      {s, first, second} = start()
      {angel, s} = put(s, first, "Serra Angel")
      {_, s} = put(s, first, "Grizzly Bears")
      s = to_attacks(s)
      {condemn, s} = give(s, second, "Condemn")
      s = lands(s, second, "Plains", 1)
      s = attack(s, [angel])
      s = if decision(s).kind == :block, do: act!(s, :done), else: s
      s = pass_until(s, &(&1.priority == second and &1.step == :declare_blockers))
      before = life(s, first)
      s = s |> cast(condemn, [{:permanent, angel}]) |> resolve()
      refute on_battlefield?(s, angel)
      assert List.last(State.player(s, first).library).card.name == "Serra Angel"
      assert life(s, first) == before + 4
    end
  end
end
