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

  defp on_top(s, p, names) do
    {cards, s} =
      Enum.map_reduce(names, s, fn name, s ->
        {%Doppelgang.Object{id: s.next_id, card: Card.get(name), owner: p, controller: p},
         %{s | next_id: s.next_id + 1}}
      end)

    State.update_player(s, p, &%{&1 | library: cards ++ &1.library})
  end

  describe "cascade (702.85a)" do
    test "casts the first nonland card with lesser mana value free; the rest go to the bottom" do
      {s, first, _} = start()
      s = lands(s, first, "Taiga", 5)
      {challenger, s} = give(s, first, "Bloodbraid Challenger")
      s = s |> main(first) |> on_top(first, ["Forest", "Bloodbraid Challenger", "Grizzly Bears"])
      s = s |> cast(challenger)
      s = s |> act!(:pass) |> act!(:pass)
      assert %{kind: :may} = decision(s)
      s = s |> act!(:yes) |> resolve()
      names = for o <- s.battlefield, do: o.card.name
      assert "Grizzly Bears" in names and "Bloodbraid Challenger" in names
      library = State.player(s, first).library

      assert Enum.take(library, -2) |> Enum.map(& &1.card.name) |> Enum.sort() ==
               ["Bloodbraid Challenger", "Forest"]

      refute hd(library).card.name in ["Forest", "Grizzly Bears"]
    end

    test "a card not cast goes to the bottom too" do
      {s, first, _} = start()
      s = lands(s, first, "Taiga", 5)
      {challenger, s} = give(s, first, "Bloodbraid Challenger")
      s = s |> main(first) |> on_top(first, ["Grizzly Bears"])
      s = s |> cast(challenger) |> act!(:pass) |> act!(:pass) |> act!(:no) |> resolve()
      assert List.last(State.player(s, first).library).card.name == "Grizzly Bears"
      assert State.player(s, first).exile == []
    end
  end

  describe "plot (702.170a)" do
    test "exiled for its plot cost as a sorcery, cast free on a later turn as a sorcery" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 3)
      {terror, s} = give(s, first, "Stingerback Terror")
      s = main(s, first)
      assert {:plot, terror} in options(s)
      s = s |> act!({:plot, terror}) |> pay()

      assert [%{card: %{name: "Stingerback Terror"}, may_cast: {:plotted, 1}, id: terror}] =
               State.player(s, first).exile

      refute {:cast_with, terror, :plotted} in options(s)
      s = pass_until(s, at(3, :main1))
      # It gets -1/-1 for each card in its controller's hand.
      s = s |> State.update_player(first, &%{&1 | lands_played: 1, hand: []})
      assert {:cast_with, terror, :plotted} in options(s)
      s = s |> act!({:cast_with, terror, :plotted}) |> pay() |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.name == "Stingerback Terror"))
      assert Enum.count(s.battlefield, & &1.tapped) == 0
    end
  end

  describe "level up (702.87a) and striations (711.2a)" do
    test "a level counter as a sorcery; with two it's 2/2 with the striation's ability" do
      {s, first, second} = start()
      {assassin, s} = put(s, first, "Guul Draz Assassin")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = lands(s, first, "Swamp", 5)
      s = main(s, first)
      s = s |> act!({:activate, assassin, 0}) |> pay() |> resolve()
      assert Doppelgang.Characteristics.power(s, State.permanent(s, assassin)) == 1
      refute {:activate, assassin, 1} in options(s)
      s = s |> act!({:activate, assassin, 0}) |> pay() |> resolve()
      me = State.permanent(s, assassin)
      assert me.counters == %{level: 2}
      assert Doppelgang.Characteristics.power(s, me) == 2
      assert {:activate, assassin, 1} in options(s)
      s = s |> act!({:activate, assassin, 1}) |> act!({:target, {:permanent, bears}}) |> pay()
      s = resolve(s)
      refute on_battlefield?(s, bears)
    end
  end

  # (A token is known by its size and colour too where another token has its name.)
  defp named(s, name),
    do: Enum.filter(s.battlefield, &(&1.card.name =~ ~r/^#{name}( \d+\/\d+.*)?$/))

  describe "afterlife (702.135a)" do
    test "a 1/1 flying Spirit when it's put into a graveyard from the battlefield" do
      {s, first, _} = start()
      {spirit, s} = put(s, first, "Indebted Spirit")
      s = s |> main(first)
      s = s |> State.destroy(State.permanent(s, spirit)) |> resolve_triggers()
      assert [%{card: %{power: 1, toughness: 1, keywords: [:flying]}}] = named(s, "Spirit")
    end

    test "bestowed, the creature it enchants has afterlife 1" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Plains", 3)
      {spirit, s} = give(s, first, "Indebted Spirit")
      s = s |> main(first) |> act!({:cast_with, spirit, :bestow})
      s = s |> act!({:target, {:permanent, bears}}) |> pay() |> resolve()
      assert Doppelgang.Characteristics.power(s, State.permanent(s, bears)) == 3
      s = s |> State.destroy(State.permanent(s, bears)) |> resolve_triggers()
      assert [_] = named(s, "Spirit")
      # The Aura becomes a creature again (702.103f).
      assert [_] = named(s, "Indebted Spirit")
    end
  end

  # Lets state-based actions and triggers happen, and resolves what goes on the stack.
  defp resolve_triggers(s), do: s |> Doppelgang.Turn.give_priority(s.active) |> resolve()

  describe "increment" do
    test "a counter when the mana spent is greater than its power or toughness" do
      {s, first, _} = start()
      {colony, s} = put(s, first, "Cuboid Colony")
      s = lands(s, first, "Forest", 3)
      {bears, s} = give(s, first, "Grizzly Bears")
      {ox, s} = give(s, first, "Bulwark Ox")
      s = s |> main(first) |> cast(bears) |> resolve()
      assert counters(s, colony) == 1
      # Now 2/2: two mana isn't more.
      s = s |> State.update_player(first, &%{&1 | lands_played: 0})
      s = lands(s, first, "Plains", 2)
      s = s |> cast(ox) |> resolve()
      assert counters(s, colony) == 1
    end
  end

  describe "speed (702.179)" do
    test "start your engines gives speed 1; it rises once a turn as an opponent loses life" do
      {s, first, second} = start()
      {bot, s} = put(s, first, "Nesting Bot")
      s = main(s, first)
      assert State.player(s, first).speed == 1
      assert State.player(s, second).speed == nil
      s = State.update_player(s, second, &%{&1 | life: &1.life - 1})
      s = State.event(s, {:lose_life, second, 1}) |> State.event({:lose_life, second, 1})
      s = s |> act!(:pass)
      assert State.player(s, first).speed == 2
      s = State.event(s, {:lose_life, second, 1})
      s = s |> act!(:pass)
      assert State.player(s, first).speed == 2
      s = State.update_player(s, first, &%{&1 | speed: 4})
      assert Doppelgang.Characteristics.power(s, State.permanent(s, bot)) == 2
    end

    test "max speed gives Zahur its triggered ability" do
      {s, first, _} = start()
      {_zahur, s} = put(s, first, "Zahur, Glory's Past")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = main(s, first)
      s = s |> State.destroy(State.permanent(s, bears)) |> resolve_triggers()
      assert named(s, "Zombie") == []
      {bears, s} = put(s, first, "Grizzly Bears")
      s = State.update_player(s, first, &%{&1 | speed: 4})
      s = s |> State.destroy(State.permanent(s, bears)) |> resolve_triggers()
      assert [%{tapped: true}] = named(s, "Zombie")
    end
  end

  describe "saddle (702.171)" do
    test "saddled by tapping other creatures with enough power; then its attack trigger" do
      {s, first, _} = start()
      {ox, s} = put(s, first, "Bulwark Ox")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> pass_until(at(3, :main1))
      saddle = {:activate, ox, 1}
      assert saddle in options(s)
      s = s |> act!(saddle) |> act!({:tap, bears}) |> resolve()
      assert State.permanent(s, ox).saddled
      s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([ox])
      s = s |> act!({:target, {:permanent, ox}}) |> resolve()
      assert counters(s, ox) == 1
      s = pass_until(s, at(4, :upkeep))
      refute State.permanent(s, ox).saddled
    end

    test "no trigger when it attacks unsaddled" do
      {s, first, _} = start()
      {ox, s} = put(s, first, "Bulwark Ox")
      s = s |> to_attacks() |> attack([ox])
      assert s.stack == []
    end

    test "Ornery Tumblewagg doubles the +1/+1 counters on its target" do
      {s, first, _} = start()
      {wagg, s} = put(s, first, "Ornery Tumblewagg")
      {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 3})
      # "At the beginning of combat on your turn, put a +1/+1 counter on target creature."
      target? = &(decision(&1).kind == :target)
      s = s |> pass_until(target?) |> act!({:target, {:permanent, bears}}) |> resolve()
      assert counters(s, bears) == 4
      s = pass_until(s, &(&1.turn == 3 and target?.(&1)))
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      s = State.update_permanent(s, wagg, &%{&1 | saddled: true})
      s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([wagg])
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      assert counters(s, bears) == 10
    end
  end

  describe "ward with a cost that isn't mana (702.21a)" do
    test "Scavenger Regent: the spell is countered unless its controller discards a card" do
      {s, first, second} = start()
      {regent, s} = put(s, first, "Scavenger Regent")
      s = s |> main(first) |> act!(:pass)
      s = pass_until(s, at(2, :main1))
      s = lands(s, second, "Mountain", 1)
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> cast(bolt, [{:permanent, regent}]) |> act!(:pass) |> act!(:pass)
      assert %{kind: :may, player: ^second} = decision(s)
      hand = length(State.player(s, second).hand)
      s = s |> act!(:yes)
      s = act!(s, hd(options(s)))
      assert length(State.player(s, second).hand) == hand - 1
      s = resolve(s)
      assert State.permanent(s, regent).damage == 3
    end

    test "declined, the spell is countered" do
      {s, first, second} = start()
      {regent, s} = put(s, first, "Scavenger Regent")
      s = pass_until(s, at(2, :main1))
      s = lands(s, second, "Mountain", 1)
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> cast(bolt, [{:permanent, regent}]) |> act!(:pass) |> act!(:pass) |> act!(:no)
      s = resolve(s)
      assert State.permanent(s, regent).damage == 0
      assert "Lightning Bolt" in graveyard(s, second)
    end
  end

  test "Exude Toxin: each non-Dragon creature gets -X/-X" do
    {s, first, second} = start()
    {regent, s} = put(s, first, "Scavenger Regent")
    {bears, s} = put(s, second, "Grizzly Bears")
    s = lands(s, first, "Swamp", 4)
    {card, s} = give(s, first, "Scavenger Regent")
    s = s |> main(first) |> act!({:cast_with, card, :omen}) |> act!({:x, 2}) |> pay() |> resolve()
    refute on_battlefield?(s, bears)
    assert on_battlefield?(s, regent)
  end

  test "Agonasaur Rex: cycling puts counters on up to one target creature or Vehicle" do
    {s, first, _} = start()
    {freighter, s} = put(s, first, "Renegade Freighter")
    s = lands(s, first, "Forest", 3)
    {rex, s} = give(s, first, "Agonasaur Rex")
    s = s |> main(first) |> act!({:activate_in_hand, rex, 0}) |> pay() |> resolve()
    assert %{kind: :target, options: options} = decision(s)
    assert {:target, {:permanent, freighter}} in options
    s = s |> act!({:target, {:permanent, freighter}}) |> resolve()
    assert counters(s, freighter) == 2
  end

  describe "madness (702.35a)" do
    test "discarded, it's exiled and may be cast for its madness cost" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 1)
      {hunter, s} = give(s, first, "Big Game Hunter")
      {rex, s} = put(s, second, "Agonasaur Rex")
      s = main(s, first)
      {_, s} = State.discard(s, first, hunter)
      assert [%{card: %{name: "Big Game Hunter"}}] = State.player(s, first).exile
      s = resolve_triggers(s)
      assert %{kind: :may, player: ^first} = decision(s)
      s = s |> act!(:yes) |> pay() |> resolve()
      s = if decision(s).kind == :target, do: act!(s, {:target, {:permanent, rex}}), else: s
      s = resolve(s)
      assert [_] = named(s, "Big Game Hunter")
      refute on_battlefield?(s, rex)
    end

    test "not cast, it goes to the graveyard" do
      {s, first, _} = start()
      {ravager, s} = give(s, first, "Anje's Ravager")
      s = main(s, first)
      {_, s} = State.discard(s, first, ravager)
      s = resolve_triggers(s)
      # No mana to pay its madness cost: nothing to choose.
      assert "Anje's Ravager" in graveyard(s, first)
      assert State.player(s, first).exile == []
    end
  end

  test "partner and companion do nothing in a game (702.124a, 702.139a)" do
    assert %{keywords: [:reach]} = Card.get("Halana, Kessig Ranger")
  end

  describe "Golgari Grave-Troll" do
    defp in_graveyard(s, p, name) do
      object = %Doppelgang.Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
      s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
      {object.id, %{s | next_id: s.next_id + 1}}
    end

    test "enters with a +1/+1 counter for each creature card in your graveyard" do
      {s, first, _} = start()
      {_, s} = in_graveyard(s, first, "Grizzly Bears")
      {_, s} = in_graveyard(s, first, "Grizzly Bears")
      {troll, s} = give(s, first, "Golgari Grave-Troll")
      s = lands(s, first, "Forest", 5)
      s = s |> main(first) |> cast(troll) |> resolve()
      [o] = Enum.filter(s.battlefield, &(&1.card.name == "Golgari Grave-Troll"))
      assert counters(s, o.id) == 2
    end

    test "dredge 6 replaces the draw step's draw, if chosen" do
      {s, first, _} = start()
      {troll, s} = in_graveyard(s, first, "Golgari Grave-Troll")
      s = pass_until(s, &(&1.pending != nil and match?(%{kind: :dredge}, decision(&1))))
      assert s.active == first and s.step == :draw
      library = length(State.player(s, first).library)
      hand = length(State.hand(s, first))
      assert %{options: [:draw, {:dredge, ^troll}]} = decision(s)
      s = act!(s, {:dredge, troll})
      assert length(State.player(s, first).library) == library - 6
      assert length(State.hand(s, first)) == hand + 1
      assert Enum.any?(State.hand(s, first), &(&1.card.name == "Golgari Grave-Troll"))
    end

    test "a draw effect asks for each card drawn" do
      {s, first, _} = start()
      {troll, s} = in_graveyard(s, first, "Golgari Grave-Troll")
      {infiltrator, s} = give(s, first, "Sicarian Infiltrator")
      s = lands(s, first, "Island", 3)
      s = s |> main(first) |> cast(infiltrator) |> resolve()
      assert %{kind: :dredge, options: [:draw, {:dredge, ^troll}]} = decision(s)
      library = length(State.player(s, first).library)
      s = s |> act!({:dredge, troll}) |> resolve()
      assert length(State.player(s, first).library) == library - 6
      assert Enum.any?(State.hand(s, first), &(&1.card.name == "Golgari Grave-Troll"))
    end
  end

  describe "a dredge choice partway through an instruction for each player" do
    test "leaves the other players' draws still to come (101.4, 702.52a)" do
      {s, first, second} = start()
      {troll, s} = in_graveyard(s, first, "Golgari Grave-Troll")
      {_, s} = put(s, first, "Scrawling Crawler")
      s = pass_until(s, &(&1.pending != nil and match?(%{kind: :dredge}, decision(&1))))
      assert s.step == :upkeep
      hand = length(State.hand(s, second))
      s = act!(s, {:dredge, troll})
      s = pass_until(s, &(&1.step == :draw or &1.pending != nil))
      assert length(State.hand(s, second)) == hand + 1
      assert Enum.any?(State.hand(s, first), &(&1.card.name == "Golgari Grave-Troll"))
    end
  end

  describe "Nighthowler" do
    test "it and the creature it enchants get +1/+1 for each creature card in all graveyards" do
      {s, first, second} = start()
      {_, s} = in_graveyard(s, first, "Grizzly Bears")
      {_, s} = in_graveyard(s, second, "Grizzly Bears")
      {howler, s} = put(s, first, "Nighthowler")
      assert Doppelgang.Characteristics.power_toughness(s, State.permanent(s, howler)) == {2, 2}

      {bears, s} = put(s, first, "Grizzly Bears")

      {_, s} =
        put(s, first, "Nighthowler",
          card: Card.bestowed(Card.get("Nighthowler")),
          attached_to: bears
        )

      assert Doppelgang.Characteristics.power_toughness(s, State.permanent(s, bears)) == {4, 4}
    end
  end

  describe "Savior of Ollenbock" do
    test "exiles a creature or a creature card as it trains; puts them onto the battlefield as it leaves" do
      {s, first, second} = start()
      {savior, s} = put(s, first, "Savior of Ollenbock")
      {bears, s} = put(s, first, "Grizzly Bears")
      {foe, s} = put(s, second, "Grizzly Bears")
      {card, s} = in_graveyard(s, second, "Grizzly Bears")
      s = s |> to_attacks() |> attack([savior, bears])
      s = resolve(s)
      assert %{kind: :target, options: options} = decision(s)
      assert {:target, {:permanent, foe}} in options and {:target, {:card, card}} in options
      s = s |> act!({:target, {:card, card}}) |> resolve()
      assert Enum.any?(State.player(s, second).exile, &(&1.card.name == "Grizzly Bears"))
      s = State.sacrifice(s, first, State.permanent(s, savior))
      s = s |> Doppelgang.Turn.give_priority(s.active) |> resolve()

      assert Enum.count(s.battlefield, &(&1.card.name == "Grizzly Bears" and &1.owner == second)) ==
               2
    end
  end

  describe "reconfigure (702.151)" do
    test "attached it isn't a creature; unattached, or when the creature leaves, it is again" do
      {s, first, _} = start()
      {blades, s} = put(s, first, "Lizard Blades")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Mountain", 6)
      s = main(s, first)
      refute {:activate, blades, 1} in options(s)
      s = s |> act!({:activate, blades, 0}) |> act!({:target, {:permanent, bears}})
      s = s |> pay() |> resolve()
      o = State.permanent(s, blades)
      assert o.attached_to == bears and not Card.creature?(o.card)
      assert Doppelgang.Characteristics.has?(s, State.permanent(s, bears), :double_strike)

      s = s |> act!({:activate, blades, 1}) |> pay() |> resolve()
      o = State.permanent(s, blades)
      assert o.attached_to == nil and Card.creature?(o.card)

      s = s |> act!({:activate, blades, 0}) |> act!({:target, {:permanent, bears}}) |> pay()
      s = resolve(s)
      s = State.sacrifice(s, first, State.permanent(s, bears))
      s = s |> Doppelgang.Turn.give_priority(s.active)
      o = State.permanent(s, blades)
      assert o.attached_to == nil and Card.creature?(o.card)
    end
  end

  describe "reconfigure Equipment" do
    alias Doppelgang.Characteristics, as: C

    test "Blade of the Oni makes the creature a 5/5 black Demon with menace" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {blade, s} = put(s, first, "Blade of the Oni", attached_to: bears)
      s = State.update_permanent(s, blade, &%{&1 | card: Card.reconfigured(&1.card, true)})
      o = State.permanent(s, bears)
      assert C.power_toughness(s, o) == {5, 5}
      assert C.has?(s, o, :menace) and :B in C.colours(s, o) and :G in C.colours(s, o)
      assert :demon in C.subtypes(s, o) and :bear in C.subtypes(s, o)
    end

    test "Lion Sash exiles a card from a graveyard, with a counter if it was a permanent card" do
      {s, first, second} = start()
      {sash, s} = put(s, first, "Lion Sash")
      {card, s} = in_graveyard(s, second, "Grizzly Bears")
      s = lands(s, first, "Plains", 1)
      s = s |> main(first) |> act!({:activate, sash, 0}) |> act!({:target, {:card, card}})
      s = s |> pay() |> resolve()
      assert counters(s, sash) == 1
    end
  end

  test "Pinnacle Emissary's Drone has flying and can block only creatures with flying" do
    assert %{keywords: [:flying, {:blocks_only, :flying}]} = Card.token("Drone")
  end

  test "Anticausal Vestige: leaving, draw, then may put a cheap enough permanent card onto the battlefield tapped" do
    {s, first, _} = start()
    {vestige, s} = put(s, first, "Anticausal Vestige")
    s = lands(s, first, "Forest", 2)
    {bears, s} = give(s, first, "Grizzly Bears")
    {big, s} = give(s, first, "Anticausal Vestige")
    s = State.sacrifice(s, first, State.permanent(s, vestige))
    s = s |> Doppelgang.Turn.give_priority(s.active) |> resolve()
    s = if decision(s).kind == :may, do: act!(s, :yes), else: s
    assert %{kind: :put_from_hand, options: options} = decision(s)
    assert {:put, bears} in options and {:put, big} not in options
    s = act!(s, {:put, bears})
    assert %{tapped: true} = Enum.find(s.battlefield, &(&1.card.name == "Grizzly Bears"))
  end

  test "Timeline Culler is cast from the graveyard for its warp cost, paying life, and exiled at end step" do
    {s, first, _} = start()

    object = %Doppelgang.Object{
      id: s.next_id,
      card: Card.get("Timeline Culler"),
      owner: first,
      controller: first
    }

    s = State.update_player(s, first, &%{&1 | graveyard: [object | &1.graveyard]})
    s = %{s | next_id: s.next_id + 1}
    s = lands(s, first, "Swamp", 1)
    s = main(s, first)
    life = State.player(s, first).life
    assert {:cast_with, object.id, :warp} in options(s)
    s = s |> act!({:cast_with, object.id, :warp}) |> pay() |> resolve()
    assert State.player(s, first).life == life - 2
    assert Enum.any?(s.battlefield, &(&1.card.name == "Timeline Culler"))
  end

  test "Dokuchi Silencer: may discard a creature card; when you do, destroy that player's creature" do
    {s, first, second} = start()
    {ninja, s} = put(s, first, "Dokuchi Silencer")
    {foe, s} = put(s, second, "Grizzly Bears")
    s = to_attacks(s)
    {card, s} = give(s, first, "Grizzly Bears")
    s = attack(s, [ninja])
    s = pass_until(s, &match?(%{kind: :may}, decision(&1)))
    s = act!(s, :yes)
    assert %{kind: :discard, options: options} = decision(s)

    assert {:discard, card} in options and
             Enum.all?(options, fn {:discard, id} ->
               Card.creature?(Enum.find(State.hand(s, first), &(&1.id == id)).card)
             end)

    s = act!(s, {:discard, card})
    s = pass_until(s, &match?(%{kind: :target}, decision(&1)))
    s = s |> act!({:target, {:permanent, foe}}) |> resolve()
    assert State.permanent(s, foe) == nil
  end

  test "Biting-Palm Ninja: enters with menace; removes the counter to exile a nonland card from that hand" do
    {s, first, second} = start()
    {ninja, s} = give(s, first, "Biting-Palm Ninja")
    s = lands(s, first, "Swamp", 4)
    s = s |> main(first) |> cast(ninja) |> resolve()
    ninja = Enum.find(s.battlefield, &(&1.card.name == "Biting-Palm Ninja")).id
    assert Map.get(State.permanent(s, ninja).counters, :menace, 0) == 1
    assert Doppelgang.Characteristics.has?(s, State.permanent(s, ninja), :menace)
    s = to_attacks(s)
    {card, s} = give(s, second, "Grizzly Bears")
    s = attack(s, [ninja])
    s = pass_until(s, &match?(%{kind: :may}, decision(&1)))
    s = act!(s, :yes)
    s = pass_until(s, &match?(%{kind: :choose_from_hand}, decision(&1)))
    s = act!(s, {:choose, card})
    assert Enum.any?(State.player(s, second).exile, &(&1.card.name == "Grizzly Bears"))
    assert Map.get(State.permanent(s, ninja).counters, :menace, 0) == 0
  end

  test "Lurrus: once each of your turns, cast a permanent spell with mana value 2 or less from your graveyard" do
    {s, first, _} = start()
    {_lurrus, s} = put(s, first, "Lurrus of the Dream-Den")
    s = lands(s, first, "Forest", 6)

    grave = fn s, name ->
      object = %Doppelgang.Object{
        id: s.next_id,
        card: Card.get(name),
        owner: first,
        controller: first
      }

      s = State.update_player(s, first, &%{&1 | graveyard: [object | &1.graveyard]})
      {object.id, %{s | next_id: s.next_id + 1}}
    end

    {bears, s} = grave.(s, "Grizzly Bears")
    {other, s} = grave.(s, "Grizzly Bears")
    {big, s} = grave.(s, "Anticausal Vestige")
    s = main(s, first)
    assert {:cast_with, bears, :permitted} in options(s)
    refute {:cast_with, big, :permitted} in options(s)
    s = s |> act!({:cast_with, bears, :permitted}) |> pay() |> resolve()
    assert Enum.count(s.battlefield, &(&1.card.name == "Grizzly Bears")) == 1
    refute {:cast_with, other, :permitted} in options(s)
  end

  test "Yorion exiles any number of your other nonland permanents and returns them at the next end step" do
    {s, first, _} = start()
    {yorion, s} = give(s, first, "Yorion, Sky Nomad")
    {bears, s} = put(s, first, "Grizzly Bears")
    {other, s} = put(s, first, "Grizzly Bears")
    s = lands(s, first, "Plains", 3)
    s = lands(s, first, "Island", 2)
    s = s |> main(first) |> cast(yorion) |> resolve()
    s = pass_until(s, &match?(%{kind: :choose_each}, decision(&1)))
    assert %{options: options} = decision(s)
    assert {:choose, bears} in options and {:choose, other} in options and :done in options
    refute Enum.any?(options, &match?({:choose, id} when id not in [bears, other], &1))
    s = s |> act!({:choose, bears}) |> act!(:done)
    assert State.permanent(s, bears) == nil and State.permanent(s, other) != nil
    s = pass_until(s, &(&1.step == :cleanup or &1.turn > 1))
    assert Enum.count(s.battlefield, &(&1.card.name == "Grizzly Bears")) == 2
  end
end
