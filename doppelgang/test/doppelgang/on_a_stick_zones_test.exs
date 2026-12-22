defmodule Doppelgang.OnAStickZonesTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, State}

  defp hand_size(s, p), do: length(State.hand(s, p))

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp bury(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  describe "Greasewrench Goblin: discard up to two cards, then draw that many" do
    defp exhaust(s, first) do
      {goblin, s} = put(s, first, "Greasewrench Goblin")
      s = s |> lands(first, "Mountain", 3) |> main(first)
      {goblin, s |> act!({:activate, goblin, 0}) |> pay() |> resolve()}
    end

    test "discarding two draws two" do
      {s, first, _} = start()
      {a, s} = give(s, first, "Lightning Bolt")
      {b, s} = give(s, first, "Shock")
      {_goblin, s} = exhaust(s, first)
      assert %{kind: :discard, options: options} = decision(s)
      assert :done in options
      size = hand_size(s, first)
      s = s |> act!({:discard, a}) |> act!({:discard, b})
      assert hand_size(s, first) == size
      assert "Lightning Bolt" in graveyard(s, first) and "Shock" in graveyard(s, first)
    end

    test "discarding one draws one; none draws none" do
      {s, first, _} = start()
      {a, s} = give(s, first, "Lightning Bolt")
      {_b, s} = give(s, first, "Shock")
      {goblin, s} = exhaust(s, first)
      size = hand_size(s, first)
      s = s |> act!({:discard, a}) |> act!(:done)
      assert hand_size(s, first) == size
      assert State.permanent(s, goblin).counters == %{p1p1: 1}

      {s, first, _} = start()
      {_a, s} = give(s, first, "Lightning Bolt")
      {_goblin, s} = exhaust(s, first)
      size = hand_size(s, first)
      s = act!(s, :done)
      assert hand_size(s, first) == size
    end
  end

  test "\"up to two cards\" is the Object grammar's count, not a new term" do
    {:ok, card, _} =
      Doppelgang.Oracle.parse("""
      Test {R}
      Sorcery
      Discard up to two cards, then draw that many cards.
      """)

    assert card.spell.effects == [{:discard, {0, 2}, :you}, {:draw, {:amount, :x}, :you}]
  end

  describe "put a card from among the milled cards" do
    test "Vastlands Scavenger's Bind to Life must put a creature card onto the battlefield" do
      {s, first, _} = start(List.duplicate(List.duplicate("Grizzly Bears", 60), 2))
      {scavenger, s} = put(s, first, "Vastlands Scavenger", prepared: true)
      s = s |> lands(first, "Forest", 5) |> main(first)
      s = s |> act!({:cast_with, scavenger, :prepared}) |> pay() |> resolve()
      assert %{kind: :graveyard_take, options: options} = decision(s)
      refute {:take, []} in options
      assert Enum.all?(options, &match?({:take, [_]}, &1))
      bears = length(for o <- s.battlefield, o.card.name == "Grizzly Bears", do: o)
      s = act!(s, hd(options))
      assert length(for o <- s.battlefield, o.card.name == "Grizzly Bears", do: o) == bears + 1
      assert length(graveyard(s, first)) == 6
    end

    test "Bramble Familiar's Fetch Quest: a creature, enchantment, or land card" do
      deck = List.duplicate("Lightning Bolt", 10) ++ List.duplicate("Plains", 50)
      {s, first, _} = start([deck, deck])
      {familiar, s} = give(s, first, "Bramble Familiar")
      s = s |> lands(first, "Forest", 7) |> main(first)
      s = s |> act!({:cast_with, familiar, :adventure}) |> pay() |> resolve()
      assert %{kind: :graveyard_take, context: %{cards: cards}} = decision(s)
      # Of the seven milled, the Plains, not the Lightning Bolts.
      assert cards != [] and Enum.all?(cards, &(&1.card.name == "Plains"))
      lands = length(for o <- s.battlefield, o.card.name == "Plains", do: o)
      s = act!(s, {:take, [hd(cards).id]})
      assert length(for o <- s.battlefield, o.card.name == "Plains", do: o) == lands + 1
    end

    test "\"up to one ... milled this way\" is a count of {0, 1}" do
      {:ok, card, _} =
        Doppelgang.Oracle.parse("""
        Test {G}
        Sorcery
        Mill five cards. Put up to one enchantment card milled this way into your hand.
        """)

      assert card.spell.effects == [
               {:mill, 5, :you},
               {:put_from_among, [:enchantment], {0, 1}, :hand}
             ]
    end
  end

  describe "triggered abilities that work from the graveyard (113.6k)" do
    test "Squee may return to its owner's hand at the beginning of their upkeep" do
      {s, first, _} = start()
      {_squee, s} = bury(s, first, "Squee, Goblin Nabob")
      s = pass_until(s, &(&1.turn == 3 and &1.pending != nil))
      assert %{kind: :may, player: ^first} = decision(s)
      s = act!(s, :yes)
      assert "Squee, Goblin Nabob" in Enum.map(State.hand(s, first), & &1.card.name)
      refute "Squee, Goblin Nabob" in graveyard(s, first)
    end

    test "Squee may stay" do
      {s, first, _} = start()
      {_squee, s} = bury(s, first, "Squee, Goblin Nabob")
      s = s |> pass_until(&(&1.turn == 3 and &1.pending != nil)) |> act!(:no)
      assert "Squee, Goblin Nabob" in graveyard(s, first)
    end

    test "Bloodghast returns to the battlefield when a land enters under its owner's control" do
      {s, first, _} = start()
      {_ghast, s} = bury(s, first, "Bloodghast")
      {forest, s} = give(s, first, "Forest")
      s = s |> pass_until(at(1, :main1)) |> act!({:play_land, forest})
      s = pass_until(s, &(&1.pending != nil))
      assert %{kind: :may, player: ^first} = decision(s)
      s = act!(s, :yes)
      assert Enum.any?(s.battlefield, &(&1.card.name == "Bloodghast"))
      assert graveyard(s, first) == []
    end

    test "on the battlefield, Bloodghast's landfall ability doesn't trigger" do
      {s, first, _} = start()
      {_ghast, s} = put(s, first, "Bloodghast")
      {forest, s} = give(s, first, "Forest")
      s = s |> pass_until(at(1, :main1)) |> act!({:play_land, forest})
      assert s.stack == [] and s.pending == nil
    end

    test "an opponent's land doesn't return it" do
      {s, first, second} = start()
      {_ghast, s} = bury(s, second, "Bloodghast")
      {forest, s} = give(s, first, "Forest")
      s = s |> pass_until(at(1, :main1)) |> act!({:play_land, forest})
      assert s.stack == [] and s.pending == nil
    end
  end

  test "Seedship Broodtender returns a creature or Spacecraft card (a subtype) to the battlefield" do
    {s, first, _} = start()
    {tender, s} = put(s, first, "Seedship Broodtender")
    {bears, s} = bury(s, first, "Grizzly Bears")
    {_plains, s} = bury(s, first, "Plains")
    s = s |> lands(first, "Swamp", 3) |> lands(first, "Forest", 2) |> main(first)
    s = act!(s, {:activate, tender, 0})
    assert options(s) == [{:target, {:card, bears}}]
    s = s |> act!({:target, {:card, bears}}) |> pay() |> resolve()
    assert Enum.any?(s.battlefield, &(&1.card.name == "Grizzly Bears"))
    assert "Seedship Broodtender" in graveyard(s, first)

    {:ok, object} =
      Doppelgang.Oracle.Object.read("target creature or Spacecraft card from your graveyard")

    assert Doppelgang.Oracle.Object.requirement(object) ==
             {:ok, {:card_in_your_graveyard, [:creature, {:subtype, :spacecraft}]}}
  end

  describe "Six" do
    test "during your turn, nonland permanent cards in your graveyard have retrace" do
      {s, first, _} = start()
      {_six, s} = put(s, first, "Six")
      {bears, s} = bury(s, first, "Grizzly Bears")
      {bolt, s} = bury(s, first, "Lightning Bolt")
      {plains, s} = bury(s, first, "Plains")
      {forest, s} = give(s, first, "Forest")
      s = s |> lands(first, "Forest", 2) |> main(first)
      assert {:cast_with, bears, :retrace} in options(s)
      refute {:cast_with, bolt, :retrace} in options(s)
      refute {:cast_with, plains, :retrace} in options(s)
      s = s |> act!({:cast_with, bears, :retrace}) |> act!({:discard, forest}) |> pay()
      s = resolve(s)
      assert Enum.any?(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      assert "Forest" in graveyard(s, first)
    end

    test "not during an opponent's turn" do
      {s, first, second} = start()
      {_six, s} = put(s, first, "Six")
      {bears, s} = bury(s, first, "Grizzly Bears")
      {_forest, s} = give(s, first, "Forest")

      s =
        s
        |> lands(first, "Forest", 2)
        |> pass_until(&(&1.active == second and &1.priority == first))

      refute {:cast_with, bears, :retrace} in options(s)
    end
  end

  defp empty_graveyards(s),
    do: Enum.reduce(s.order, s, &State.update_player(&2, &1, fn p -> %{p | graveyard: []} end))

  describe "Soul of Windgrace" do
    test "attacking, may put a land card from any graveyard onto the battlefield tapped" do
      {s, first, second} = start()
      {soul, s} = put(s, first, "Soul of Windgrace")
      s = empty_graveyards(to_attacks(s))
      {forest, s} = bury(s, second, "Forest")
      {_bolt, s} = bury(s, first, "Lightning Bolt")
      s = s |> act!({:attack, soul}) |> act!(:done) |> resolve()
      assert %{kind: :may} = decision(s)
      s = act!(s, :yes)
      assert %{kind: :graveyard_take, options: [{:take, [^forest]}]} = decision(s)
      s = act!(s, {:take, [forest]})
      land = State.permanent(s, forest) || Enum.find(s.battlefield, &(&1.card.name == "Forest"))
      assert land.controller == first and land.owner == second and land.tapped
      assert graveyard(s, second) == []
    end

    test "with no land card in a graveyard, nothing to choose" do
      {s, first, _} = start()
      {soul, s} = put(s, first, "Soul of Windgrace")
      s = s |> to_attacks() |> empty_graveyards()
      s = s |> act!({:attack, soul}) |> act!(:done) |> resolve()
      refute match?(%{kind: :may}, decision(s))
    end

    test "discarding a land card is a cost" do
      {s, first, _} = start()
      {soul, s} = put(s, first, "Soul of Windgrace")
      {forest, s} = give(s, first, "Forest")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> lands(first, "Forest", 1) |> main(first)
      s = act!(s, {:activate, soul, 0})
      assert %{options: options} = decision(s)
      assert {:discard, forest} in options
      refute {:discard, bolt} in options
    end
  end

  defp on_top(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | library: [object | &1.library]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  describe "Wickerfolk Thresher" do
    defp thresher_attacks(top) do
      {s, first, _} = start()
      {thresher, s} = put(s, first, "Wickerfolk Thresher")
      s = empty_graveyards(to_attacks(s))

      s =
        Enum.reduce(["Lightning Bolt", "Grizzly Bears", "Forest", "Mind Stone"], s, fn name, s ->
          s |> bury(first, name) |> elem(1)
        end)

      {card, s} = on_top(s, first, top)
      {s |> act!({:attack, thresher}) |> act!(:done) |> resolve(), first, card}
    end

    test "a land on top may go onto the battlefield" do
      {s, _first, forest} = thresher_attacks("Forest")
      assert %{kind: :may} = decision(s)
      s = s |> act!(:yes) |> act!({:take, [forest]})

      assert on_battlefield?(s, forest) or
               Enum.count(s.battlefield, &(&1.card.name == "Forest")) == 1
    end

    test "a land not put onto the battlefield goes into the hand" do
      {s, first, forest} = thresher_attacks("Forest")
      size = hand_size(s, first)
      s = act!(s, :no)
      assert hand_size(s, first) == size + 1
      assert Enum.any?(State.hand(s, first), &(&1.card.name == "Forest"))
      refute Enum.any?(State.player(s, first).library, &(&1.id == forest))
    end

    test "a nonland card goes into the hand" do
      {s, first, _} = thresher_attacks("Grizzly Bears")
      refute match?(%{kind: :may}, decision(s))
      assert Enum.any?(State.hand(s, first), &(&1.card.name == "Grizzly Bears"))
    end
  end

  describe "exiled cards that may be played" do
    # Discards a Forest for Soul of Windgrace's "{G}, Discard a land card: You gain 3 life."
    defp discard_forest(s, first) do
      {soul, s} = put(s, first, "Soul of Windgrace")
      {forest, s} = give(s, first, "Forest")
      s = s |> lands(first, "Forest", 1) |> main(first)
      s = s |> act!({:activate, soul, 0}) |> act!({:discard, forest}) |> pay()
      {forest, s}
    end

    defp exiled(s, p, name), do: Enum.find(State.player(s, p).exile, &(&1.card.name == name))

    test "Containment Construct: may exile the discarded card, then play it this turn" do
      {s, first, _} = start()
      {_construct, s} = put(s, first, "Containment Construct")
      {_forest, s} = discard_forest(s, first)
      s = resolve(s)
      assert %{kind: :may} = decision(s)
      s = act!(s, :yes)
      card = exiled(s, first, "Forest")
      assert card.may_cast == {:may_play, s.turn}
      s = s |> resolve() |> State.update_player(first, &%{&1 | lands_played: 0})
      assert {:play_exiled_land, card.id} in options(s)
      refute {:cast_with, card.id, :may_play} in options(s)
    end

    test "Inti: discarding exiles the top card, playable until your next end step" do
      {s, first, _} = start()
      {_inti, s} = put(s, first, "Inti, Seneschal of the Sun")
      {_bears, s} = on_top(s, first, "Grizzly Bears")
      {_forest, s} = discard_forest(s, first)
      s = resolve(s)
      card = exiled(s, first, "Grizzly Bears")
      assert card.may_cast == {:may_play, {:end_step, s.turn}}
      refute State.open?(%{s | step: :end}, elem(card.may_cast, 1))
    end

    test "Tersa Lightshatter: attacking with seven cards in the graveyard exiles one at random" do
      {s, first, _} = start()
      {tersa, s} = put(s, first, "Tersa Lightshatter")
      s = empty_graveyards(to_attacks(s))
      s = Enum.reduce(1..7, s, fn _, s -> s |> bury(first, "Grizzly Bears") |> elem(1) end)
      s = s |> act!({:attack, tersa}) |> act!(:done) |> resolve()
      assert length(graveyard(s, first)) == 6
      assert exiled(s, first, "Grizzly Bears").may_cast == {:may_play, s.turn}
    end
  end

  describe "Grave Researcher" do
    test "becomes prepared in the upkeep with three creature cards in the graveyard" do
      {s, first, _} = start()
      {researcher, s} = put(s, first, "Grave Researcher")
      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1)) |> empty_graveyards()

      s =
        Enum.reduce(1..3, s, fn _, s -> s |> bury(first, "Grizzly Bears") |> elem(1) end)

      s = pass_until(s, &(&1.turn == 3 and &1.pending != nil))
      assert %{kind: :surveil} = decision(s)
      s = act!(s, hd(options(s)))
      s = pass_until(s, &(&1.turn == 3 and &1.step == :main1))
      assert State.permanent(s, researcher).prepared
    end

    test "not prepared with fewer" do
      {s, first, _} = start()
      {researcher, s} = put(s, first, "Grave Researcher")
      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1)) |> empty_graveyards()
      s = pass_until(s, &(&1.turn == 3 and &1.pending != nil))
      s = act!(s, hd(options(s)))
      s = pass_until(s, &(&1.turn == 3 and &1.step == :main1))
      refute State.permanent(s, researcher).prepared
    end

    test "Reanimate: put a creature card from a graveyard onto the battlefield, lose life" do
      {s, first, second} = start()
      {researcher, s} = put(s, first, "Grave Researcher", prepared: true)
      {bears, s} = bury(s, second, "Grizzly Bears")
      s = s |> lands(first, "Swamp", 1) |> main(first)
      s = s |> act!({:cast_with, researcher, :prepared}) |> act!({:target, {:card, bears}})
      s = s |> pay() |> resolve()
      bears = Enum.find(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      assert bears.controller == first
      assert life(s, first) == 18
    end
  end

  describe "Salt Vampire" do
    defp vampire_enters(opponent_card) do
      {s, first, second} = start()
      {bears, s} = give(s, second, opponent_card)
      {vampire, s} = give(s, first, "Salt Vampire")
      s = s |> lands(first, "Swamp", 2) |> main(first) |> cast(vampire) |> resolve()
      %{kind: :target, options: [target]} = decision(s)
      {s |> act!(target) |> resolve(), second, bears}
    end

    test "may exile a nonland card from the opponent's hand; they draw a card" do
      {s, second, bears} = vampire_enters("Grizzly Bears")
      assert %{kind: :may} = decision(s)
      s = act!(s, :yes)
      assert %{kind: :choose_from_hand, options: [{:choose, ^bears}]} = decision(s)
      size = length(State.hand(s, second))
      s = act!(s, {:choose, bears})
      assert Enum.any?(State.player(s, second).exile, &(&1.card.name == "Grizzly Bears"))
      assert length(State.hand(s, second)) == size
    end

    test "with no nonland card, nothing to choose and no draw" do
      {s, second, _} = vampire_enters("Plains")
      refute match?(%{kind: :may}, decision(s))
      assert State.player(s, second).exile == []
    end
  end

  describe "Courser of Kruphix" do
    test "a land on top of the library may be played, revealed; landfall gains 1 life" do
      {s, first, _} = start()
      {_courser, s} = put(s, first, "Courser of Kruphix")
      {forest, s} = on_top(s, first, "Forest")
      s = s |> pass_until(at(1, :main1))
      assert [%{id: ^forest}] = Doppelgang.view(s, first).library_top
      assert {:play_library_land, forest} in options(s)
      life = life(s, first)
      s = s |> act!({:play_library_land, forest}) |> resolve()
      assert on_battlefield?(s, forest) or Enum.any?(s.battlefield, &(&1.card.name == "Forest"))
      assert life(s, first) == life + 1
    end

    test "a nonland card on top can't be played" do
      {s, first, _} = start()
      {_courser, s} = put(s, first, "Courser of Kruphix")
      {bears, s} = on_top(s, first, "Grizzly Bears")
      s = s |> pass_until(at(1, :main1))
      refute {:play_library_land, bears} in options(s)
    end
  end

  describe "Chainer, Nightmare Adept" do
    test "discard a card: cast one creature spell from the graveyard this turn, with haste" do
      {s, first, _} = start()
      {chainer, s} = put(s, first, "Chainer, Nightmare Adept")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> lands(first, "Forest", 4) |> main(first)
      {bears, s} = bury(s, first, "Grizzly Bears")
      {_bears2, s} = bury(s, first, "Grizzly Bears")
      refute {:cast_with, bears, :permitted} in options(s)
      s = s |> act!({:activate, chainer, 0}) |> act!({:discard, bolt}) |> resolve()
      assert {:cast_with, bears, :permitted} in options(s)
      s = s |> act!({:cast_with, bears, :permitted}) |> pay() |> resolve()
      s = resolve(s)
      entered = Enum.find(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      assert entered != nil
      assert :haste in Doppelgang.Characteristics.keywords(s, entered)
      # One spell for each activation.
      refute Enum.any?(options(s), &match?({:cast_with, _, :permitted}, &1))
    end

    test "a creature cast from the hand doesn't gain haste" do
      {s, first, _} = start()
      {_chainer, s} = put(s, first, "Chainer, Nightmare Adept")
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> lands(first, "Forest", 2) |> main(first) |> cast(bears) |> resolve() |> resolve()
      entered = Enum.find(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      refute :haste in Doppelgang.Characteristics.keywords(s, entered)
    end
  end

  describe "cards put into and leaving graveyards" do
    # Orders the triggered abilities waiting and resolves them.
    defp settle(s) do
      case decision(s) do
        %{kind: :order_triggers, options: [order | _]} ->
          s |> act!(order) |> resolve() |> settle()

        _ ->
          if s.stack == [], do: s, else: s |> resolve() |> settle()
      end
    end

    defp konrad_mills(top) do
      {s, first, second} = start()
      {konrad, s} = put(s, first, "Syr Konrad, the Grim")
      {moonshadow, s} = put(s, first, "Moonshadow", counters: %{m1m1: 6})
      {_, s} = on_top(s, first, top)
      {_, s} = on_top(s, second, "Grizzly Bears")
      s = s |> lands(first, "Swamp", 2) |> main(first)
      s = s |> act!({:activate, konrad, 0}) |> pay() |> resolve() |> settle()
      {s, first, second, moonshadow}
    end

    test "Syr Konrad: each creature card milled deals 1 damage to each opponent" do
      {s, _first, second, _} = konrad_mills("Grizzly Bears")
      assert life(s, second) == 18
    end

    test "Moonshadow: a permanent card put into your graveyard removes a -1/-1 counter" do
      {s, _first, second, moonshadow} = konrad_mills("Plains")
      assert State.permanent(s, moonshadow).counters == %{m1m1: 5}
      # The opponent's Bears: Syr Konrad, not Moonshadow.
      assert life(s, second) == 19
    end

    test "Syr Konrad: a creature card leaving your graveyard" do
      {s, first, second} = start()
      {_konrad, s} = put(s, first, "Syr Konrad, the Grim")
      {bears, s} = bury(s, first, "Grizzly Bears")
      {_, s} = State.move(s, first, :graveyard, bears, :exile)
      s = s |> main(first) |> settle()
      assert life(s, second) == 19
    end
  end

  describe "Cataclysmic Gearhulk" do
    test "each player keeps one nonland permanent of each type and sacrifices the rest" do
      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {a, s} = put(s, second, "Grizzly Bears")
      {b, s} = put(s, second, "Grizzly Bears")
      {gearhulk, s} = give(s, first, "Cataclysmic Gearhulk")
      s = s |> lands(first, "Plains", 5) |> main(first) |> cast(gearhulk) |> resolve()
      s = resolve(s)
      # First: an artifact (the Gearhulk, the only one), then a creature (the Bears, or the
      # Gearhulk for both).
      assert %{kind: :keep, player: ^first, options: [{:keep, hulk}]} = decision(s)
      s = act!(s, {:keep, hulk})
      assert %{kind: :keep, options: options} = decision(s)
      assert Enum.sort(options) == Enum.sort([{:keep, bears}, {:keep, hulk}])
      s = act!(s, {:keep, bears})
      assert %{kind: :keep, player: ^second, options: options} = decision(s)
      assert Enum.sort(options) == Enum.sort([{:keep, a}, {:keep, b}])
      s = act!(s, {:keep, a})
      assert on_battlefield?(s, a) and on_battlefield?(s, bears) and on_battlefield?(s, hulk)
      refute on_battlefield?(s, b)
      assert Enum.count(s.battlefield, &(&1.card.name == "Plains")) == 5
    end
  end
end
