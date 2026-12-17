defmodule Doppelgang.ConditionalLandsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Mana, State}
  alias Doppelgang.Agents.Rules

  defp main(s), do: pass_until(s, at(1, :main1))

  defp named(s, name), do: Enum.find(s.battlefield, &(&1.card.name == name))

  defp play(s, p, name) do
    {land, s} = give(s, p, name)
    s |> main() |> act!({:play_land, land})
  end

  defp rules_choice(s) do
    decision = decision(s)
    view = Doppelgang.view(s, decision.player)
    {action, _} = Rules.choose(view, decision, Rules.init(decision.player, []))
    assert action in decision.options
    action
  end

  describe "enters tapped unless you control a number of other lands (614.1c)" do
    test "a fastland reads as entering tapped with three or more other lands" do
      assert Card.get("Blackcleave Cliffs").enters_tapped == {:unless_other, :at_most, 2, :land}
      assert Card.get("Deathcap Glade").enters_tapped == {:unless_other, :at_least, 2, :land}
    end

    test "a fastland enters untapped with two other lands, tapped with three" do
      {s, first, _} = start()
      s = s |> lands(first, "Swamp", 2) |> play(first, "Blackcleave Cliffs")
      refute named(s, "Blackcleave Cliffs").tapped

      {s, first, _} = start()
      s = s |> lands(first, "Swamp", 3) |> play(first, "Blackcleave Cliffs")
      assert named(s, "Blackcleave Cliffs").tapped
    end

    test "a slowland enters tapped with one other land, untapped with two" do
      {s, first, _} = start()
      s = s |> lands(first, "Swamp", 1) |> play(first, "Deathcap Glade")
      assert named(s, "Deathcap Glade").tapped

      {s, first, _} = start()
      s = s |> lands(first, "Swamp", 2) |> play(first, "Deathcap Glade")
      refute named(s, "Deathcap Glade").tapped
    end

    test "only its controller's lands count" do
      {s, first, second} = start()
      s = s |> lands(second, "Swamp", 3) |> play(first, "Deathcap Glade")
      assert named(s, "Deathcap Glade").tapped
    end

    test "the rule-based agent counts a slowland that would enter untapped as untapped" do
      {s, first, _} = start()
      s = State.update_player(s, first, &%{&1 | hand: []})
      s = lands(s, first, "Swamp", 2)
      {glade, s} = give(s, first, "Deathcap Glade")
      assert State.enters_tapped?(s, first, Card.get("Deathcap Glade")) == false
      {_knight, s} = give(s, first, "Youthful Knight")
      assert rules_choice(main(s)) == {:play_land, glade}
    end
  end

  describe "shocklands: you may pay 2 life, if you don't it enters tapped (614.12)" do
    test "playing one asks its controller; paying keeps it untapped" do
      {s, first, _} = start()
      s = play(s, first, "Hallowed Fountain")
      fountain = named(s, "Hallowed Fountain")

      assert %{kind: :pay_life_or_tap, player: ^first, options: [{:pay_life, 2}, :decline]} =
               decision(s)

      s = act!(s, {:pay_life, 2})
      assert life(s, first) == 18
      refute State.permanent(s, fountain.id).tapped
      assert s.priority == first
    end

    test "declining taps it and costs no life" do
      {s, first, _} = start()
      s = s |> play(first, "Hallowed Fountain") |> act!(:decline)
      assert life(s, first) == 20
      assert named(s, "Hallowed Fountain").tapped
      assert named(s, "Hallowed Fountain").pay_life_or_tap == nil
    end

    test "with less life than the payment it enters tapped without asking (119.4)" do
      {s, first, _} = start()
      s = State.update_player(s, first, &%{&1 | life: 1})
      s = play(s, first, "Hallowed Fountain")
      assert named(s, "Hallowed Fountain").tapped
      assert s.priority == first
    end

    test "one a fetch land finds asks too" do
      deck = List.duplicate("Plains", 7) ++ ["Hallowed Fountain"] ++ List.duplicate("Plains", 52)
      {s, first, _} = start([deck, deck])
      {strand, s} = put(s, first, "Flooded Strand")
      s = s |> main() |> act!({:activate, strand, 0}) |> resolve()
      fountain = Enum.find(decision(s).context.found, &(&1.card.name == "Hallowed Fountain"))
      s = act!(s, {:search, fountain.id})
      assert %{kind: :pay_life_or_tap} = decision(s)
      s = act!(s, :decline)
      assert named(s, "Hallowed Fountain").tapped
    end

    test "the rule-based agent pays when the mana casts a spell this turn, else declines" do
      {s, first, _} = start()
      s = State.update_player(s, first, &%{&1 | hand: []})
      s = lands(s, first, "Plains", 1)
      {_knight, s} = give(s, first, "Youthful Knight")
      assert rules_choice(play(s, first, "Hallowed Fountain")) == {:pay_life, 2}

      {s, first, _} = start()
      s = State.update_player(s, first, &%{&1 | hand: []})
      {_knight, s} = give(s, first, "Youthful Knight")
      assert rules_choice(play(s, first, "Hallowed Fountain")) == :decline
    end
  end

  describe "a mana ability with \"activate only if\" (602.5b)" do
    test "Sunbillow Verge makes {R} only while its controller controls a Mountain or a Plains" do
      {s, first, second} = start()
      {verge, s} = put(s, first, "Sunbillow Verge")
      s = lands(s, second, "Mountain", 1)
      refute Mana.affordable?(s, first, [:R])
      assert Mana.affordable?(s, first, [:W])

      s = lands(s, first, "Plains", 1)
      assert Mana.affordable?(s, first, [:R, :W])
      s = main(s)
      assert {:activate, verge, 1} in options(s)
    end
  end
end
