defmodule Doppelgang.SetsCheckTest do
  @moduledoc """
  What reading every card of Thunder Junction, Karlov Manor, Ixalan and Eldraine turned up.
  """
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Card, Characteristics, State}

  defp targets(s), do: for({:target, {:permanent, id}} <- options(s), do: id)

  describe "another target (115.3)" do
    test "after a target is another than that one" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"], 6)
      {giant, s} = put(s, them, "Hill Giant")

      for name <- ["Steal Strength", "Contest of Claws", "Betrayal at the Vault"] do
        {dragon, s} = put(s, them, "Shivan Dragon")
        {id, s} = give(s, me, name)
        s = s |> act!({:cast, id}) |> act!(at_permanent(bear))
        assert Enum.sort(targets(s)) == Enum.sort([giant, dragon]), name
      end
    end

    test "up to one other: none is left if there's only the first" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"], 6)
      {id, s} = give(s, me, "Fleeting Reflection")
      s = s |> act!({:cast, id}) |> act!(at_permanent(bear))
      assert targets(s) == []
    end

    test "the source of the ability may be one of the two" do
      {s, me, them, [dinosaur]} = ready(["Belligerent Yearling"], 6)
      {giant, s} = put(s, them, "Hill Giant")

      s =
        play(
          s,
          me,
          "Itzquinth, Firstborn of Gishath",
          [at_permanent(dinosaur)] ++ [at_permanent(giant)]
        )

      assert graveyard(s, them) == ["Hill Giant"]

      %{triggers: [%{effects: [{:may, :you, _, [reflexive: %{targets: targets}], _}]}]} =
        Card.get("Itzquinth, Firstborn of Gishath")

      assert [_, {:related, :different, 0, :creature}] = targets
    end

    test "in another mode it's another than the source" do
      %{targets: targets} = hd(Card.get("Appa, Loyal Sky Bison").triggers)
      assert {:permanent, [:another | _]} = List.last(targets)
    end

    test "after a target of another kind it's another than the source" do
      assert [%{targets: [_, {:up_to, {:creature, [:another | _]}}]}] =
               Card.get("Amy Rose").triggers
    end
  end

  test "one, two, or three target creatures are different ones (601.2c)" do
    {s, me, _, [bear, giant]} = ready(["Grizzly Bears", "Hill Giant"], 6)
    s = s |> play_to_targets(me, "Glint Weaver") |> act!(at_permanent(bear))
    refute bear in targets(s)
    s = act!(s, at_permanent(giant))
    refute bear in targets(s) or giant in targets(s)
    assert :no_target in options(s)
  end

  test "a mode chosen this turn isn't chosen again (700.2)" do
    pirates = ["Breeches, Eager Pillager", "Goblin Tomb Raider", "Plundering Pirate"]
    {s, me, _, ids} = ready(pirates, 0)
    s = s |> pass_until(at(s.turn, :declare_attackers)) |> attack(ids)
    s = s |> onward(&(&1.step == :main2), [{:modes, [0]}])
    assert length(tokens(s, me, :treasure)) == 1

    for name <- ["Monument to Endurance", "Teval's Judgment", "Gala Greeters"],
        do: assert(Enum.any?(Card.get(name).triggers, &(&1[:modes_once] == :turn)), name)
  end

  test "flash as long as a condition holds is for the card being cast (601.3e)" do
    {s, me, _, _} = ready([], 6)
    {wurm, s} = give(s, me, "Colossal Rattlewurm")
    s = pass_until(s, &(&1.step == :end and &1.priority == me))
    refute {:cast, wurm} in options(s)
    {_, s} = put(s, me, "Conduit Pylons")
    assert {:cast, wurm} in options(s)
  end

  test "flash for a sorcery once a crime was committed" do
    {s, me, them, _} = ready([], 6)
    {_, s} = put(s, them, "Hill Giant")
    {ride, s} = give(s, me, "Take for a Ride")
    s = play(s, me, "Lightning Bolt", [at_player(them)])
    s = pass_until(s, &(&1.step == :end and &1.priority == me))
    assert {:cast, ride} in options(s)
  end

  test "crew only once each turn (602.5b)" do
    {s, me, _, [train | _]} = ready(["Luxurious Locomotive", "Grizzly Bears", "Grizzly Bears"], 0)
    crew? = fn s -> Enum.any?(options(s), &match?({:activate, ^train, _}, &1)) end
    assert crew?.(s)
    s = s |> activate(train, 0) |> choosing()
    refute crew?.(s)
    assert s |> next_turn(me) |> crew?.()
  end

  test "another size instead, and still an artifact creature (614.1a)" do
    {s, me, _, [glass]} = ready(["Magnifying Glass"], 6)
    {id, s} = give(s, me, "Shivan Dragon")
    s = s |> State.move(me, :hand, id, :graveyard) |> elem(1)
    s = play(s, me, "Behind the Mask", [{:additional, 0}, at_permanent(glass)])
    assert exiled(s, me) == ["Shivan Dragon"]
    assert size(s, glass) == {1, 1}
    assert :creature in Characteristics.types(s, State.permanent(s, glass))
  end

  describe "others, of a spell" do
    test "are other than its target" do
      for {name, theirs, others} <- [
            {"Sigil Blessing", {8, 8}, {3, 3}},
            {"Exhilarating Elocution", {7, 7}, {3, 3}},
            {"Phalanx Tactics", {7, 6}, {3, 3}},
            {"Homing Lightning", {5, 5}, {2, 2}}
          ] do
        {s, me, _, [dragon, bear]} = ready(["Shivan Dragon", "Grizzly Bears"], 6)
        s = play(s, me, name, [at_permanent(dragon)])
        assert {name, size(s, dragon), size(s, bear)} == {name, theirs, others}
      end
    end

    test "are other than the tokens it created" do
      for {name, type} <- [{"Martial Coup", :soldier}, {"White Sun's Twilight", :mite}] do
        {s, me, _, [bear]} = ready(["Grizzly Bears"], 6)
        s = play(s, me, name, [{:x, 5}])
        assert length(tokens(s, me, type)) == 5
        refute on_battlefield?(s, bear)
      end
    end

    test "are other than the kind it has just spoken of" do
      {s, me, _, [zombie, bear]} = ready(["Zombie Goliath", "Grizzly Bears"], 6)
      s = play(s, me, "In Oketra's Name")
      assert size(s, zombie) == {6, 4} and size(s, bear) == {3, 3}
    end

    test "another creature that died is another than the target" do
      for {first, drawn} <- [{[], 0}, {["Hill Giant"], 1}] do
        {s, me, _, [bear | more]} = ready(["Grizzly Bears" | first], 6)
        s = Enum.reduce(more, s, &play(&2, me, "Murder", [at_permanent(&1)]))
        s = play(s, me, "Chain Assassination", [at_permanent(bear)])
        assert length(hand(s, me)) == drawn
      end
    end

    test "other cards in a graveyard are other than the one sacrificed for them" do
      {s, me, _, [warchief]} = ready(["Goblin Warchief"], 6)
      {id, s} = give(s, me, "Hamlet Vanguard")
      s = s |> State.move(me, :hand, id, :graveyard) |> elem(1)
      s = play(s, me, "The Promise of Kahless", [{:sacrifice, warchief}])
      assert mine_now(s, me, "Hamlet Vanguard") != nil
      assert "Goblin Warchief" in graveyard(s, me)
    end
  end

  test "any number of targets beside others may be none (601.2c)" do
    {s, me, them, [giant]} = ready(["Hill Giant"], 6)
    {bear, s} = put(s, them, "Grizzly Bears")
    s = play(s, me, "Graceful Takedown", [at_permanent(bear), at_permanent(giant)])
    assert graveyard(s, them) == ["Grizzly Bears"]
  end

  test "a kicked spell deals the damage itself, to another target" do
    {s, me, them, _} = ready([], 6)
    s = play(s, me, "Aggressive Sabotage", [:kick, {:additional, 0}, at_player(them)])
    assert life(s, them) == 17

    for name <- ["Aggressive Sabotage", "Jilt", "Magma Burst"],
        do: refute(inspect(Card.get(name).spell) =~ "dealt_by", name)

    assert [_, {:related, :different, 0, _}] = Card.get("Magma Burst").spell.kicked_targets
  end

  defp play_to_targets(s, me, name) do
    {id, s} = give(s, me, name)
    s |> act!({:cast, id}) |> asked(:target)
  end
end
