defmodule Doppelgang.OnAStickMeldMutateTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, State}

  @gisela "Gisela, the Broken Blade"
  @bruna "Bruna, the Fading Light"
  @brisela "Brisela, Voice of Nightmares"

  defp rules_choice(s) do
    decision = decision(s)
    view = Doppelgang.view(s, decision.player)

    {action, _} =
      Doppelgang.Agents.Rules.choose(
        view,
        decision,
        Doppelgang.Agents.Rules.init(decision.player, [])
      )

    assert action in decision.options
    action
  end

  defp names(s), do: for(o <- s.battlefield, do: o.card.name)

  # To the first player's end step, with its triggered abilities resolved.
  defp end_step(s), do: s |> pass_until(at(1, :end)) |> resolve()

  describe "meld (701.42, 712.4)" do
    test "Gisela and Bruna meld into Brisela at the end step" do
      {s, first, _} = start()
      {_, s} = put(s, first, @gisela)
      {_, s} = put(s, first, @bruna)
      s = end_step(s)

      assert [brisela] = for(o <- s.battlefield, o.card.name == @brisela, do: o)
      refute @gisela in names(s) or @bruna in names(s)
      assert Enum.map(brisela.merged, & &1.card.name) == [@gisela, @bruna]
      assert Characteristics.power_toughness(s, brisela) == {9, 10}
      # 202.3c: the total of its fronts' mana values.
      assert Card.mana_value(brisela.card) == 11
      assert State.player(s, first).exile == []
    end

    test "both cards go to the graveyard when it dies (712.4c)" do
      {s, first, _} = start()
      {_, s} = put(s, first, @gisela)
      {_, s} = put(s, first, @bruna)
      s = end_step(s)
      brisela = Enum.find(s.battlefield, &(&1.card.name == @brisela))
      {_, s} = State.leave_battlefield(s, brisela, :graveyard)
      assert Enum.sort(graveyard(s, first)) == [@bruna, @gisela]
      assert Enum.all?(State.player(s, first).graveyard, &(&1.merged == nil))
    end

    test "it returns to its owner's hand as two cards" do
      {s, first, _} = start()
      {_, s} = put(s, first, @gisela)
      {_, s} = put(s, first, @bruna)
      s = end_step(s)
      brisela = Enum.find(s.battlefield, &(&1.card.name == @brisela))
      {_, s} = State.leave_battlefield(s, brisela, :hand)
      hand = for o <- State.hand(s, first), do: o.card.name
      assert @gisela in hand and @bruna in hand
    end

    test "nothing melds without Bruna, or with an opponent's Bruna" do
      {s, first, second} = start()
      {_, s} = put(s, first, @gisela)
      s = end_step(s)
      assert @gisela in names(s)

      {s, _, _} = start()
      {_, s} = put(s, first, @gisela)
      {_, s} = put(s, second, @bruna)
      s = end_step(s)
      assert @gisela in names(s) and @bruna in names(s)
      refute @brisela in names(s)
    end

    test "Brisela's opponents can't cast spells with mana value 3 or less" do
      {s, first, second} = start([List.duplicate("Mountain", 60), List.duplicate("Plains", 60)])
      {_, s} = put(s, second, @gisela)
      {_, s} = put(s, second, @bruna)
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> lands(first, "Mountain", 4) |> pass_until(at(1, :main1))
      assert {:cast, bolt} in options(s)

      gisela = Enum.find(s.battlefield, &(&1.card.name == @gisela))
      bruna = Enum.find(s.battlefield, &(&1.card.name == @bruna))
      {g, s} = State.leave_battlefield(s, gisela, :exile)
      {b, s} = State.leave_battlefield(s, bruna, :exile)
      {_, s} = State.meld(s, second, [g.id, b.id], Card.get(@brisela), second)
      refute {:cast, bolt} in options(s)
    end
  end

  describe "mutate (702.140, 721)" do
    @octopus "Sea-Dasher Octopus"

    # The first player in its first main phase with Islands, a Grizzly Bears it has
    # controlled since the turn began, and the Octopus in hand.
    defp mutate_setup(extra \\ "Grizzly Bears") do
      {s, first, second} = start([List.duplicate("Island", 60), List.duplicate("Plains", 60)])
      {bears, s} = put(s, first, extra)
      {octopus, s} = give(s, first, @octopus)
      s = s |> lands(first, "Island", 3) |> pass_until(at(1, :main1))
      {s, first, second, bears, octopus}
    end

    defp mutate(s, octopus, target) do
      s = s |> act!({:cast_with, octopus, :mutate}) |> act!({:target, {:permanent, target}})
      s |> pay() |> resolve()
    end

    test "over: the Octopus's characteristics, the Bears' abilities, the same object" do
      {s, _first, _, bears, octopus} = mutate_setup()
      s = mutate(s, octopus, bears)
      assert %{kind: :mutate, options: [:over, :under]} = decision(s)
      s = act!(s, :over)
      merged = State.permanent(s, bears)
      assert merged.card.name == @octopus
      assert Characteristics.power_toughness(s, merged) == {2, 2}
      assert Enum.map(merged.merged, & &1.card.name) == [@octopus, "Grizzly Bears"]
      refute merged.summoning_sick
      assert {:mutates, bears} in s.events
      assert length(s.battlefield) == 4
    end

    test "under: the Bears' characteristics with the Octopus's abilities" do
      {s, _, _, bears, octopus} = mutate_setup()
      s = s |> mutate(octopus, bears) |> act!(:under)
      merged = State.permanent(s, bears)
      assert merged.card.name == "Grizzly Bears"
      assert :flash in merged.card.keywords
      assert [%{when: {:deals_damage, :self, _}}] = merged.card.triggers
    end

    test "the abilities from under it trigger, and it attacks the turn it mutates" do
      {s, first, _, bears, octopus} = mutate_setup()
      s = s |> mutate(octopus, bears) |> act!(:under)
      hand = length(State.hand(s, first))
      s = s |> pass_until(at(1, :declare_attackers)) |> attack([bears]) |> finish_combat()
      s = resolve(s)
      assert length(State.hand(s, first)) == hand + 1
    end

    test "the rules agent mutates onto a creature that can attack, keeping the bigger on top" do
      {s, first, _, bears, octopus} = mutate_setup("Gnarlback Rhino")
      s = State.update_player(s, first, &%{&1 | lands_played: 1})
      assert rules_choice(s) == {:cast_with, octopus, :mutate}
      s = act!(s, {:cast_with, octopus, :mutate})
      assert rules_choice(s) == {:target, {:permanent, bears}}
      s = s |> act!({:target, {:permanent, bears}}) |> pay() |> resolve()
      # The Rhino (4/4) stays on top of the 2/2 Octopus.
      assert rules_choice(s) == :under
    end

    test "all its cards go to the graveyard when it dies" do
      {s, first, _, bears, octopus} = mutate_setup()
      s = s |> mutate(octopus, bears) |> act!(:over)
      {_, s} = State.leave_battlefield(s, State.permanent(s, bears), :graveyard)
      assert Enum.sort(graveyard(s, first)) == ["Grizzly Bears", @octopus]
    end

    test "with its target gone it enters as a creature of its own (702.140b)" do
      {s, first, _, bears, octopus} = mutate_setup()
      s = s |> act!({:cast_with, octopus, :mutate}) |> act!({:target, {:permanent, bears}})
      s = pay(s)
      {_, s} = State.leave_battlefield(s, State.permanent(s, bears), :graveyard)
      s = resolve(s)
      assert [octo] = for(o <- s.battlefield, o.card.name == @octopus, do: o)
      assert octo.merged == nil and octo.card.mutating == false
      assert graveyard(s, first) == ["Grizzly Bears"]
    end

    test "it can't target a Human" do
      {s, _, _, _, octopus} = mutate_setup("Accorder Paladin")
      refute {:cast_with, octopus, :mutate} in options(s)
    end
  end
end
