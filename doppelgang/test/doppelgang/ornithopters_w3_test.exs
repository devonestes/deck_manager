defmodule Doppelgang.OrnithoptersW3Test do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp pt(s, id), do: Characteristics.power_toughness(s, State.permanent(s, id))

  describe "pumps counted per event this turn" do
    test "Fists of Flame gives +1/+0 for each card drawn this turn, the card it draws included" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 2)
      {bears, s} = put(s, first, "Grizzly Bears")
      {fists, s} = give(s, first, "Fists of Flame")
      s = s |> main(first) |> cast(fists, [{:permanent, bears}]) |> resolve()
      assert pt(s, bears) == {3, 2}
      assert [:trample] -- Characteristics.keywords(s, State.permanent(s, bears)) == []
    end

    test "Pyretic Charge gives +1/+0 for each card it discarded, not those discarded earlier" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 5)
      {bears, s} = put(s, first, "Grizzly Bears")
      {charge, s} = give(s, first, "Pyretic Charge")
      s = main(s, first)
      {earlier, s} = give(s, first, "Plains")
      {_, s} = State.discard(s, first, earlier)
      held = length(State.player(s, first).hand) - 1
      s = s |> cast(charge) |> resolve()
      assert pt(s, bears) == {2 + held, 2}
    end
  end

  describe "an Aura that counts permanents of either of two types" do
    test "All That Glitters counts itself and the artifacts you control, not creatures" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "All That Glitters", attached_to: bears)
      assert pt(s, bears) == {3, 3}
      {_, s} = put(s, first, "Mind Stone")
      assert pt(s, bears) == {4, 4}
    end

    test "Strength of the Harvest counts creatures and enchantments" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Strength of the Harvest", attached_to: bears)
      assert pt(s, bears) == {4, 4}
    end
  end

  describe "a pump that depends on what its target is" do
    test "Blacksmith's Skill also gives +2/+2 to an artifact creature" do
      {first, s} = setup_state()
      {myr, s} = put(s, first, "Darksteel Myr")
      {skill, s} = give(s, first, "Blacksmith's Skill")
      s = s |> main(first) |> cast(skill, [{:permanent, myr}]) |> resolve()
      assert pt(s, myr) == {2, 3}
      assert :hexproof in Characteristics.keywords(s, State.permanent(s, myr))
    end

    test "Blacksmith's Skill gives a creature that isn't an artifact no more than hexproof" do
      {first, s} = setup_state()
      {bears, s} = put(s, first, "Grizzly Bears")
      {skill, s} = give(s, first, "Blacksmith's Skill")
      s = s |> main(first) |> cast(skill, [{:permanent, bears}]) |> resolve()
      assert pt(s, bears) == {2, 2}
    end
  end

  defp setup_state do
    {s, first, _} = start()
    {first, lands(s, first, "Plains", 1)}
  end

  describe "a pump that also grants a triggered ability" do
    test "Dreadmaw's Ire gives +2/+2, trample and a trigger that destroys an artifact" do
      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {stone, s} = put(s, second, "Mind Stone")
      s = lands(s, first, "Mountain", 1)
      s = s |> to_attacks() |> act!({:attack, bears}) |> act!(:done)
      {ire, s} = give(s, first, "Dreadmaw's Ire")
      s = s |> cast(ire, [{:permanent, bears}]) |> resolve()
      assert pt(s, bears) == {4, 4}
      assert :trample in Characteristics.keywords(s, State.permanent(s, bears))
      s = s |> pass_until(&(&1.pending != nil or &1.step == :end_of_combat))
      s = s |> act!({:target, {:permanent, stone}}) |> resolve() |> finish_combat()
      refute on_battlefield?(s, stone)
    end
  end

  describe "doubling power and granting a keyword" do
    test "Legion Leadership doubles the target's power and gives it first strike" do
      {first, s} = setup_state()
      s = lands(s, first, "Plains", 1)
      {myr, s} = put(s, first, "Baleful Strix")
      {leadership, s} = give(s, first, "Legion Leadership")
      s = s |> main(first) |> cast(leadership, [{:permanent, myr}]) |> resolve()
      assert pt(s, myr) == {2, 1}
      assert :first_strike in Characteristics.keywords(s, State.permanent(s, myr))
    end
  end

  describe "base power and toughness for the turn" do
    test "Biomass Mutation sets every creature you control to X/X, not the opponent's" do
      {s, first, second} = start()
      s = lands(s, first, "Forest", 5)
      {bears, s} = put(s, first, "Grizzly Bears")
      {strix, s} = put(s, first, "Baleful Strix")
      {theirs, s} = put(s, second, "Grizzly Bears")
      {mutation, s} = give(s, first, "Biomass Mutation")
      s = s |> main(first) |> act!({:cast, mutation}) |> act!({:x, 3}) |> pay() |> resolve()
      assert pt(s, bears) == {3, 3}
      assert pt(s, strix) == {3, 3}
      assert pt(s, theirs) == {2, 2}
    end
  end

  describe "switching power and toughness" do
    test "Twisted Image switches them after pumps and draws a card" do
      {s, first, _} = start()
      s = lands(s, first, "Island", 1)
      {bears, s} = put(s, first, "Grizzly Bears")
      s = State.add_effect(s, bears, %{power: 3, toughness: 0})
      {image, s} = give(s, first, "Twisted Image")
      s = main(s, first)
      held = length(State.player(s, first).hand)
      s = s |> cast(image, [{:permanent, bears}]) |> resolve()
      assert pt(s, bears) == {2, 5}
      assert length(State.player(s, first).hand) == held
    end
  end

  describe "ward granted to a creature" do
    test "Sheltered by Ghosts gives +1/+0, lifelink and ward {2} to the creature it enchants" do
      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Sheltered by Ghosts", attached_to: bears)
      assert pt(s, bears) == {3, 2}
      assert :lifelink in Characteristics.keywords(s, State.permanent(s, bears))

      s = lands(s, second, "Plains", 1)
      {skill, s} = give(s, second, "Blacksmith's Skill")
      s = s |> main(first) |> act!(:pass) |> cast(skill, [{:permanent, bears}])
      assert [%{ability: %{effects: [{:ward, [2], _}]}}, _spell] = s.stack
    end
  end

  describe "the difference between power and toughness of the creature that entered" do
    test "Jaws of Defeat drains for how far apart they are" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 3)
      {_, s} = put(s, first, "Jaws of Defeat")
      {myr, s} = give(s, first, "Darksteel Myr")
      s = s |> main(first) |> cast(myr) |> resolve()
      s = s |> act!({:target, {:player, second}}) |> resolve()
      assert life(s, second) == 19
    end
  end

  describe "the controller of the creature that died" do
    test "Fecundity lets that creature's controller draw, whoever controls Fecundity" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 3)
      {_, s} = put(s, first, "Fecundity")
      {theirs, s} = put(s, second, "Grizzly Bears")
      {murder, s} = give(s, first, "Murder")
      s = main(s, first)
      held = {length(State.player(s, first).hand) - 1, length(State.player(s, second).hand)}
      s = s |> cast(murder, [{:permanent, theirs}]) |> resolve()
      assert %{kind: :may, player: ^second} = decision(s)
      s = s |> act!(:yes) |> resolve()

      assert {length(State.player(s, first).hand), length(State.player(s, second).hand)} ==
               {elem(held, 0), elem(held, 1) + 1}
    end
  end

  describe "returning a creature as an additional cost" do
    test "Familiar's Ruse returns a creature as it's cast and counters the spell" do
      {s, first, _} = start()
      s = lands(s, first, "Island", 2)
      {skill, s} = give(s, first, "Blacksmith's Skill")
      {ruse, s} = give(s, first, "Familiar's Ruse")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Plains", 1)
      s = s |> main(first) |> cast(skill, [{:permanent, bears}])
      [%{id: skill_spell}] = s.stack
      s = s |> act!({:cast, ruse}) |> act!({:target, {:spell, skill_spell}})
      assert %{options: [{:return, ^bears}]} = decision(s)
      s = s |> act!({:return, bears}) |> pay() |> resolve()
      refute on_battlefield?(s, bears)
      assert s.stack == []
      assert "Blacksmith's Skill" in graveyard(s, first)
      assert Enum.any?(State.hand(s, first), &(&1.card.name == "Grizzly Bears"))
    end
  end

  describe "the power of the creature sacrificed to cast a spell" do
    test "Kazuul's Fury deals damage equal to it" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 3)
      {_, s} = put(s, first, "Grizzly Bears")
      {fury, s} = give(s, first, "Kazuul's Fury")
      s = s |> main(first) |> act!({:cast, fury}) |> act!({:target, {:player, second}})
      s = s |> act!({:sacrifice, hd(for {:sacrifice, id} <- options(s), do: id)})
      s = s |> pay() |> resolve()
      assert life(s, second) == 18
    end
  end
end
