defmodule Doppelgang.NextSharedReplacementsTest do
  # Replacement and prevention effects (614, 615): damage of a kind of source made more,
  # damage turned into milling, milling doubled, tokens with or instead of the tokens made.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  defp library(s, p), do: length(State.player(s, p).library)

  # A Lightning Bolt of `a`'s at a player or permanent, resolved.
  defp bolt(s, a, target) do
    s = lands(s, a, "Mountain", 1)
    {bolt, s} = give(s, a, "Lightning Bolt")
    s |> cast(bolt, [target]) |> resolve()
  end

  describe "damage a source would deal, made more (614.1a)" do
    test "Torbran: red sources you control, to an opponent or their permanents, plus 2" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Torbran, Thane of Red Fell")
      {mine, s} = put(s, a, "Colossal Dreadmaw")
      {theirs, s} = put(s, b, "Colossal Dreadmaw")
      assert s |> bolt(a, {:player, b}) |> life(b) == 15
      assert State.permanent(bolt(s, a, {:permanent, theirs}), theirs).damage == 5
      assert State.permanent(bolt(s, a, {:permanent, mine}), mine).damage == 3
      # The opponent's red source isn't yours, and a green creature isn't red.
      s = pass_until(s, at(2, :main1))
      assert s |> bolt(b, {:player, a}) |> life(a) == 17
      s = s |> to_attacks() |> attack([mine]) |> block([]) |> finish_combat()
      assert life(s, b) == 14
    end

    test "Tomik: noncombat damage only, plus 1" do
      {s, a, b} = table()
      {tomik, s} = put(s, a, "Tomik, Izzet Sparkmage")
      s = bolt(s, a, {:player, b})
      assert life(s, b) == 16
      s = s |> to_attacks() |> attack([tomik]) |> finish_combat()
      assert life(s, b) == 15
    end

    test "Obosh: sources with an odd mana value deal double" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Obosh, the Preypiercer")
      {bears, s} = put(s, a, "Grizzly Bears")
      {vanguard, s} = put(s, a, "Elite Vanguard")
      s = bolt(s, a, {:player, b})
      assert life(s, b) == 14
      s = s |> to_attacks() |> attack([bears, vanguard]) |> finish_combat()
      # The Bears' mana value is 2; the Vanguard's 1.
      assert life(s, b) == 14 - 2 - 4
    end

    test "Trance Kuja: a Wizard you control deals double" do
      {s, a, b} = table()
      {kuja, s} = put(s, a, "Trance Kuja, Fate Defied")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> to_attacks() |> attack([kuja, bears]) |> finish_combat()
      assert life(s, b) == 20 - 8 - 2
    end
  end

  describe "damage prevented" do
    test "The Mindskinner: your sources' damage to an opponent is milling instead" do
      {s, a, b} = table()
      {skinner, s} = put(s, a, "The Mindskinner")
      {theirs, s} = put(s, b, "Colossal Dreadmaw")
      before = library(s, b)
      s = bolt(s, a, {:player, b})
      assert life(s, b) == 20 and library(s, b) == before - 3
      assert State.permanent(bolt(s, a, {:permanent, theirs}), theirs).damage == 3
      before = library(s, b)
      s = s |> to_attacks() |> attack([skinner]) |> finish_combat()
      # Ten cards, less the one drawn in the turn between.
      assert life(s, b) == 20 and library(s, b) == before - 1 - 10
    end

    test "Undergrowth Champion: prevented for a +1/+1 counter, while it has one" do
      {s, a, _} = table()
      {champion, s} = put(s, a, "Undergrowth Champion", counters: %{p1p1: 1})
      s = bolt(s, a, {:permanent, champion})
      assert counters(s, champion, :p1p1) == 0 and State.permanent(s, champion).damage == 0
      s = bolt(s, a, {:permanent, champion})
      refute on_battlefield?(s, champion)
    end

    test "Summon: Alexander: all damage to creatures you control this turn" do
      {s, a, b} = table()
      s = lands(s, a, "Plains", 7)
      {fragments, s} = put(s, a, "Crystal Fragments")
      {bears, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Grizzly Bears")
      s = s |> activate(fragments, 0) |> finish()
      assert [alexander] = mine(s, a, "Summon: Alexander")
      assert alexander.counters[:lore] == 1
      s = bolt(s, a, {:permanent, bears})
      assert on_battlefield?(s, bears)
      refute s |> bolt(a, {:permanent, theirs}) |> on_battlefield?(theirs)
      # The next turn it isn't any more.
      s = pass_until(s, at(2, :main1))
      refute s |> bolt(b, {:permanent, bears}) |> on_battlefield?(bears)
    end
  end

  describe "more of what would happen" do
    test "Bruvac: an opponent mills twice as many" do
      {s, a, b} = table()
      s = lands(s, a, "Swamp", 1)
      {_, s} = put(s, b, "Bruvac the Grandiloquent")
      {m, s} = give(s, a, "Dark Matter Manipulator")
      before = library(s, a)
      s = s |> cast(m) |> finish()
      assert library(s, a) == before - 6

      # Its controller's own milling isn't.
      {s, a, _} = table()
      s = lands(s, a, "Swamp", 1)
      {_, s} = put(s, a, "Bruvac the Grandiloquent")
      {m, s} = give(s, a, "Dark Matter Manipulator")
      before = library(s, a)
      s = s |> cast(m) |> finish()
      assert library(s, a) == before - 3
    end

    test "Quina: the tokens you'd create, plus a Frog" do
      {s, a, b} = table()
      s = s |> lands(a, "Plains", 4) |> lands(b, "Plains", 4)
      {_, s} = put(s, a, "Quina, Qu Gourmet")
      {dion, s} = give(s, a, "Dion, Bahamut's Dominant")
      s = s |> cast(dion) |> finish()
      assert [_] = Enum.filter(s.battlefield, &(&1.token and :knight in &1.card.subtypes))
      assert [frog] = Enum.filter(s.battlefield, &(&1.token and :frog in &1.card.subtypes))
      assert {frog.card.power, frog.card.toughness, frog.card.colours} == {1, 1, [:G]}
    end

    test "Draconic Visitor: artifact tokens you'd create are 5/5 flying Dragons instead" do
      {s, a, _} = table()
      s = s |> lands(a, "Island", 3) |> lands(a, "Plains", 4)
      {_, s} = put(s, a, "Draconic Visitor")
      {_, s} = put(s, a, "Chrome Host Seedshark")
      {div, s} = give(s, a, "Divination")
      {dion, s} = give(s, a, "Dion, Bahamut's Dominant")
      s = s |> cast(div) |> finish()
      assert mine(s, a, "Incubator") == []
      assert [dragon] = Enum.filter(s.battlefield, &(&1.token and :dragon in &1.card.subtypes))
      assert {dragon.card.power, dragon.card.toughness} == {5, 5}
      assert :flying in dragon.card.keywords
      # A creature token that's no artifact is what it was.
      s = s |> cast(dion) |> finish()
      assert [_] = Enum.filter(s.battlefield, &(&1.token and :knight in &1.card.subtypes))
    end
  end
end
