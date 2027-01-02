defmodule Doppelgang.TextCheckTest do
  # Cards whose text was read as something else, found by comparing each card's text with its
  # terms (`scripts/check_text.exs`, `scripts/check_terms.exs`).
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Card, Oracle, State}

  defp read(lines) do
    {:ok, card, tokens} = Oracle.parse(lines)
    {card, tokens}
  end

  defp triggers(name), do: Card.get(name).triggers

  describe "what \"it\" and \"that creature\" are" do
    test "what has become a copy, not what it copies (Irma, Part-Time Mutant)" do
      assert [%{effects: [{:become_copy, 0, _, _, :source}, {:put_counters, :p1p1, 1, :source}]}] =
               triggers("Irma, Part-Time Mutant")
    end

    test "the spell that's copied (Narset's Reversal)" do
      assert [{:copy_spell, {:target, 0}, 1}, {:return_to_hand, 0}] =
               Card.get("Narset's Reversal").spell.effects
    end

    test "the creature counters are put on, one or more of them (Kros, Defense Contractor; Rikku)" do
      effects = for t <- triggers("Kros, Defense Contractor"), e <- t.effects, do: e
      assert {:tap, :subject} in effects
      assert {:until_your_next_turn, {:grant, [:trample], :subject}} in effects

      assert Enum.any?(
               triggers("Rikku, Resourceful Guardian"),
               &match?([{:grant, [{:not_blocked_by, _}], :subject}], &1.effects)
             )
    end

    test "the creature an Aura is on, in its controller's upkeep (Essence Flare)" do
      assert [%{effects: [{:put_counters, {:pt, 0, -1}, 1, :attached}]}] =
               triggers("Essence Flare")
    end

    test "the attacker, for what it attacks (Mage Slayer)" do
      assert [%{effects: [{:dealt_by, :subject}, {:damage, _, {:attacked, :subject}}]}] =
               triggers("Mage Slayer")
    end

    test "the creature that becomes blocked, in a delayed ability (Barreling Attack)" do
      assert {:delayed, %{effects: [{:pump, _, _, :source}]}, 0} =
               List.last(Card.get("Barreling Attack").spell.effects)
    end

    test "the creature attacking alone, in a second sentence (The Last Ronin)" do
      assert [{:delayed, %{effects: effects}, :you}] =
               List.last(triggers("The Last Ronin")).effects

      assert [{:put_counters, :p1p1, 3, :subject}, {:grant, keywords, :subject}] = effects
      assert :trample in keywords
    end
  end

  test "\"target opponent gains control of it\": of the ability's source (Sleeper Agent)" do
    {s, a, b} = table()
    s = rich(s, a)
    {agent, s} = give(s, a, "Sleeper Agent")
    s = s |> act!({:cast, agent}) |> finish()
    assert [%{controller: ^b}] = Enum.filter(s.battlefield, &(&1.card.name == "Sleeper Agent"))
  end

  test "\"this creature's power\" when something else triggers the ability (Marionette Master)" do
    assert Enum.any?(
             triggers("Marionette Master"),
             &match?([{:lose_life, {:amount, :source_power}, 0}], &1.effects)
           )
  end

  describe "\"if it had a counter on it\" is of what died, not of the source" do
    test "Blowfly Infestation" do
      {s, a, b} = table()
      s = rich(s, a)
      {_, s} = put(s, a, "Blowfly Infestation")
      {plain, s} = put(s, b, "Hill Giant", counters: %{m1m1: 1})
      {other, s} = put(s, b, "Hill Giant")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(bolt, [{:permanent, plain}]) |> resolve()
      s = act!(s, {:target, {:permanent, other}})
      assert size(resolve(s), other) == {2, 2}
    end

    test "as part of a condition (Leader's Talent)" do
      assert Enum.any?(
               triggers("Leader's Talent"),
               &match?(%{condition: {:all_of, [_, {:subject_counters_at_least, :any, 1}]}}, &1)
             )
    end
  end

  test "\"any number of target players each mill that many\": the targets do (Memory Vampire)" do
    assert [{:mill, {:amount, :event}, 0}, {:mill, {:amount, :event}, 1} | _] =
             hd(triggers("Memory Vampire")).effects
  end

  test "\"it deals double that damage instead\" is no alternative to what stands before it" do
    [%{effects: effects}] = triggers("Impulsive Maneuvers")

    assert [
             {:flip_coin},
             {:if, {:flip, :won}, [{:shield, %{change: {:times, 2}}}], []},
             {:if, {:flip, :lost}, [{:shield, _}], []}
           ] = effects
  end

  test "a token that leaves smaller ones of its own name (Mitotic Slime)" do
    {card, tokens} = read(Card.get("Mitotic Slime") && mitotic_slime())
    assert [%{effects: [{:create_tokens, 2, name}]}] = card.triggers
    assert %{power: 2, triggers: [%{effects: [{:create_tokens, 2, "Ooze"}]}]} = tokens[name]
    assert %{power: 1} = tokens["Ooze"]
    refute Map.has_key?(tokens["Ooze"], :triggers) and tokens["Ooze"].triggers != []
  end

  test "attacking a planeswalker costs as much (Archangel of Tithes)" do
    assert {:if, {:source_is, :untapped}, {:attack_costs, 1, :walkers}} in Card.get(
             "Archangel of Tithes"
           ).player_has
  end

  describe "115.3: another target than the one before" do
    test "of a spell (Deadshot)" do
      {s, a, b} = table()
      s = rich(s, a)
      {one, s} = put(s, b, "Grizzly Bears")
      {two, s} = put(s, b, "Hill Giant")
      {shot, s} = give(s, a, "Deadshot")
      s = s |> act!({:cast, shot}) |> act!({:target, {:permanent, one}})
      assert {:target, {:permanent, two}} in options(s)
      refute {:target, {:permanent, one}} in options(s)
    end
  end

  test "\"attach an Equipment you control to ~\" as it enters (Yuffie, Materia Hunter)" do
    {s, a, _} = table()
    s = rich(s, a)
    {stone, s} = put(s, a, "Mind Stone")
    {blade, s} = put(s, a, "Ancestral Blade")
    {yuffie, s} = give(s, a, "Yuffie, Materia Hunter")
    s = act!(s, {:cast, yuffie})

    s =
      finish(s, fn %{options: options} ->
        Enum.find(
          [{:target, {:permanent, stone}}, :yes, {:choose, blade}],
          hd(options),
          &(&1 in options)
        )
      end)

    [yuffie] = mine(s, a, "Yuffie, Materia Hunter")
    assert State.permanent(s, blade).attached_to == yuffie.id
  end

  test "205.4e: a legendary sorcery only with a legendary creature or planeswalker" do
    {s, a, _} = table()
    s = rich(s, a)
    {spell, s} = give(s, a, "Karn's Temporal Sundering")
    {_, s} = put(s, a, "Grizzly Bears")
    refute {:cast, spell} in options(s)
    {_, s} = put(s, a, "Radha, Heir to Keld")
    assert {:cast, spell} in options(s)
  end

  test "one or more counters put on a creature: once for each creature, which is \"it\" (Kros)" do
    {s, a, b} = table()
    s = rich(s, a)
    {_, s} = put(s, a, "Kros, Defense Contractor")
    {one, s} = put(s, b, "Hill Giant")
    {two, s} = put(s, b, "Hill Giant")
    {spell, s} = give(s, a, "Incremental Blight")
    {three, s} = put(s, b, "Hill Giant")
    s = s |> cast(spell, for(id <- [one, two, three], do: {:permanent, id})) |> finish()
    assert State.permanent(s, one).tapped
    assert has?(s, one, :trample)
    assert State.permanent(s, two).tapped
  end

  test "counters on one or more creatures: once for all of them (Invisible Woman, Sue Storm)" do
    assert Enum.any?(
             triggers("Invisible Woman, Sue Storm"),
             &match?(%{when: {:counters_put, _, %{batch: :all}}}, &1)
           )
  end

  test "\"you may tap or untap target permanent, then another\" (Hidden Strings)" do
    {s, a, b} = table()
    s = rich(s, a)
    {one, s} = put(s, b, "Hill Giant")
    {two, s} = put(s, b, "Hill Giant")
    {spell, s} = give(s, a, "Hidden Strings")
    s = act!(s, {:cast, spell})

    s =
      finish(s, fn %{options: options} ->
        Enum.find(
          [{:target, {:permanent, one}}, {:target, {:permanent, two}}, :yes, :tap],
          hd(options),
          &(&1 in options)
        )
      end)

    assert State.permanent(s, one).tapped
    assert State.permanent(s, two).tapped
  end

  defp mitotic_slime do
    """
    Mitotic Slime {4}{G}
    Creature — Ooze 4/4
    When this creature dies, create two 2/2 green Ooze creature tokens. They have "When this token dies, create two 1/1 green Ooze creature tokens."
    """
    |> String.trim()
  end
end
