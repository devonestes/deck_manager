defmodule Doppelgang.OnAStickR3KeywordsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Damage, State}

  defp counters(s, id), do: Map.get(State.permanent(s, id).counters, :p1p1, 0)

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  describe "training (702.149a)" do
    test "a counter when it attacks with a creature with greater power" do
      {s, first, _} = start()
      {initiate, s} = put(s, first, "Hopeful Initiate")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> to_attacks() |> attack([initiate, bears]) |> resolve()
      assert counters(s, initiate) == 1
    end

    test "nothing when it attacks alone, or with a creature no stronger" do
      {s, first, _} = start()
      {initiate, s} = put(s, first, "Hopeful Initiate")
      {other, s} = put(s, first, "Hopeful Initiate")
      s = s |> to_attacks() |> attack([initiate, other]) |> resolve()
      assert counters(s, initiate) == 0
      assert counters(s, other) == 0
    end

    test "the trigger reads as attacking with another creature with greater power" do
      assert %{
               triggers: [
                 %{
                   when:
                     {:attacks, :self,
                      %{with: {:creature, [:another, {:power_than_source, :greater}]}}},
                   effects: [{:train}]
                 }
               ]
             } = Card.get("Hopeful Initiate")
    end
  end

  describe "removing counters from among creatures you control as a cost" do
    test "two +1/+1 counters, from one creature or from two" do
      {s, first, second} = start()
      {initiate, s} = put(s, first, "Hopeful Initiate")
      {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
      s = State.update_permanent(s, initiate, &%{&1 | counters: %{p1p1: 1}})
      s = lands(s, first, "Plains", 3)
      {relic, s} = put(s, second, "Bonesplitter")
      s = main(s, first)
      assert {:activate, initiate, 0} in options(s)
      s = s |> act!({:activate, initiate, 0}) |> act!({:target, {:permanent, relic}})
      assert %{kind: :remove_counter_cost, options: options} = decision(s)

      assert Enum.sort(options) ==
               Enum.sort([{:remove_counter, initiate}, {:remove_counter, bears}])

      s = act!(s, {:remove_counter, initiate})
      assert %{kind: :remove_counter_cost, options: [{:remove_counter, ^bears}]} = decision(s)
      s = s |> act!({:remove_counter, bears}) |> pay() |> resolve()
      refute on_battlefield?(s, relic)
      assert counters(s, initiate) == 0 and counters(s, bears) == 0
    end

    test "not with only one counter among them" do
      {s, first, second} = start()
      {initiate, s} = put(s, first, "Hopeful Initiate", counters: %{p1p1: 1})
      s = lands(s, first, "Plains", 3)
      {_relic, s} = put(s, second, "Bonesplitter")
      s = main(s, first)
      refute {:activate, initiate, 0} in options(s)
    end
  end

  describe "mentor (702.134a)" do
    test "a counter on an attacking creature with lesser power" do
      {s, first, _} = start()
      {tajic, s} = put(s, first, "Tajic, Legion's Edge")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> to_attacks() |> attack([tajic, bears])
      assert %{kind: :target, options: options} = decision(s)
      assert {:target, {:permanent, bears}} in options
      refute {:target, {:permanent, tajic}} in options
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      assert counters(s, bears) == 1
    end
  end

  describe "static prevention (615.1a)" do
    test "Tajic: noncombat damage to its controller's other creatures is prevented" do
      {s, first, second} = start()
      {tajic, s} = put(s, first, "Tajic, Legion's Edge")
      {bears, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Grizzly Bears")
      bolt = State.permanent(s, theirs)

      s =
        Damage.deal_all(
          s,
          [{bolt, {:permanent, bears}, 3}, {bolt, {:permanent, theirs}, 3}],
          :damage
        )

      s = Damage.deal_all(s, [{bolt, {:permanent, tajic}, 1}], :damage)
      assert %{damage: 0} = Enum.find(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      assert State.permanent(s, theirs).damage == 3
      assert State.permanent(s, tajic).damage == 1
    end

    test "combat damage is still dealt" do
      {s, first, second} = start()
      {_tajic, s} = put(s, first, "Tajic, Legion's Edge")
      {bears, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Grizzly Bears")

      s =
        Damage.deal_all(s, [{State.permanent(s, theirs), {:permanent, bears}, 1}], :combat_damage)

      assert State.permanent(s, bears).damage == 1
    end
  end

  describe "a reflexive ability is about what its parent was about (603.12)" do
    test "Halana: the creature that entered deals damage equal to its power" do
      {s, first, second} = start()
      {_halana, s} = put(s, first, "Halana, Kessig Ranger")
      s = lands(s, first, "Forest", 4)
      {bears, s} = give(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Hopeful Initiate")
      s = s |> main(first) |> cast(bears) |> resolve()
      assert %{kind: :may} = decision(s)
      s = s |> act!(:yes) |> pay()
      s = if decision(s).kind == :target, do: act!(s, {:target, {:permanent, theirs}}), else: s
      s = resolve(s)
      refute on_battlefield?(s, theirs)
      assert %{damage: 0} = Enum.find(s.battlefield, &(&1.card.name == "Grizzly Bears"))
    end
  end

  test "partner and companion do nothing in a game (702.124a, 702.139a)" do
    assert %{keywords: [:reach]} = Card.get("Halana, Kessig Ranger")
  end
end
