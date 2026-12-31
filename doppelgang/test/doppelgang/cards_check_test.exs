defmodule Doppelgang.CardsCheckTest do
  # Faults found when the cards of every set were played together.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  describe "an Aura on an opponent's creature asks from the Aura's own controller (109.5)" do
    test "\"spells or abilities your opponents control\" (Canopy Cover)" do
      {s, a, b} = table()
      {bears, s} = put(s, b, "Grizzly Bears")
      {own, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, a, "Canopy Cover", attached_to: bears)
      {_, s} = put(s, a, "Canopy Cover", attached_to: own)
      s = s |> rich(a) |> rich(b)
      {mine, s} = give(s, a, "Lightning Bolt")
      {theirs, s} = give(s, b, "Lightning Bolt")

      cast = act!(s, {:cast, mine})
      assert {:target, {:permanent, bears}} in options(cast)
      assert {:target, {:permanent, own}} in options(cast)

      cast = s |> act!(:pass) |> act!({:cast, theirs})
      refute {:target, {:permanent, bears}} in options(cast)
      refute {:target, {:permanent, own}} in options(cast)
    end

    test "\"as long as you control\" and \"for each ... you control\"" do
      {s, a, b} = table()
      {bears, s} = put(s, b, "Grizzly Bears")
      {_, s} = put(s, a, "Abzan Runemark", attached_to: bears)
      {_, s} = put(s, a, "Bravado", attached_to: bears)
      {_, s} = put(s, b, "Goblin Piker")
      refute has?(s, bears, :vigilance)
      assert size(s, bears) == {4, 4}
      {_, s} = put(s, a, "Grizzly Bears")
      assert has?(s, bears, :vigilance)
      assert size(s, bears) == {5, 5}
    end

    test "\"can't attack you\", \"can't block creatures you control\" (Spectral Grasp)" do
      {s, a, b} = start()
      {bears, s} = put(s, b, "Grizzly Bears")
      {_, s} = put(s, a, "Spectral Grasp", attached_to: bears)
      {attacker, s} = put(s, a, "Goblin Piker")
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
      assert life(s, a) == 20
      s = act!(s, {:attack, attacker}) |> act!(:done)
      s = pass_until(s, &(&1.turn == 3 and &1.step in [:declare_blockers, :end_step, :end]))
      refute Enum.any?(options(s), &match?({:block, ^bears, _}, &1))
    end
  end

  describe "\"enchanted artifact\", \"enchanted land\" is what the Aura is attached to, not all that are enchanted" do
    test "Stasis Cocoon, Ensoul Artifact" do
      {s, a, _} = table()
      {one, s} = put(s, a, "Mind Stone")
      {other, s} = put(s, a, "Mind Stone")
      {_, s} = put(s, a, "Ensoul Artifact", attached_to: one)
      {_, s} = put(s, a, "Relic Ward", attached_to: other)
      assert size(s, one) == {5, 5}
      assert Characteristics.creature?(s, State.permanent(s, one))
      refute Characteristics.creature?(s, State.permanent(s, other))
      refute has?(s, one, :shroud)
      assert has?(s, other, :shroud)
    end

    test "Pooling Venom destroys its own land only" do
      {s, a, b} = table()
      s = rich(s, a)
      {one, s} = put(s, b, "Forest")
      {other, s} = put(s, b, "Forest")
      {venom, s} = put(s, a, "Pooling Venom", attached_to: one)
      {_, s} = put(s, a, "Pooling Venom", attached_to: other)
      s = s |> activate(venom, 0) |> resolve()
      refute on_battlefield?(s, one)
      assert on_battlefield?(s, other)
    end
  end

  # 702.51a
  test "a creature of two colours convokes for the one symbol nothing else can pay" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Fallaji Wayfarer", tapped: true)
    s = lands(s, a, "Mountain", 2)
    {heir, s} = put(s, a, "Radha, Heir to Keld")
    {radha, s} = give(s, a, "Radha, Heart of Keld")
    s = act!(s, {:cast, radha})
    assert {:convoke, heir} in options(s)
    s = act!(s, {:convoke, heir})
    assert State.permanent(s, heir).tapped
    {:casting, _, _, [], cost} = s.pending
    refute :G in cost
  end
end
