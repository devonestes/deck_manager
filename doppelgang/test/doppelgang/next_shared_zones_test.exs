defmodule Doppelgang.NextSharedZonesTest do
  # Playing and casting from where cards usually can't be (601.3): the top of the library, the
  # graveyard, exile; and what makes abilities trigger again (603.2d).
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  describe "from the top of your library" do
    test "Augur of Autumn: lands always, creature spells with three different powers" do
      {s, a, _} = table()
      s = rich(s, a)
      {_, s} = put_all(s, a, ["Augur of Autumn", "Sazh's Chocobo"])
      {bears, s} = on_top(s, a, "Grizzly Bears")
      refute {:cast_with, bears, :library_top} in options(s)
      {_, s} = put(s, a, "Colossal Dreadmaw")
      assert {:cast_with, bears, :library_top} in options(s)
      {forest, s} = on_top(s, a, "Forest")
      assert {:play_library_land, forest} in options(s)
    end

    test "Traveling Chocobo: Bird spells from the top; a land entering triggers twice" do
      {s, a, _} = table()
      s = rich(s, a)
      {_, s} = put_all(s, a, ["Traveling Chocobo", "Koth of the Homestead"])
      {bears, s} = on_top(s, a, "Grizzly Bears")
      refute {:cast_with, bears, :library_top} in options(s)
      {bird, s} = on_top(s, a, "Sazh's Chocobo")
      assert {:cast_with, bird, :library_top} in options(s)
      {forest, s} = on_top(s, a, "Forest")
      life = life(s, a)
      s = s |> act!({:play_library_land, forest}) |> finish()
      assert life(s, a) == life + 2
    end
  end

  describe "from your graveyard" do
    test "Hades, Sorcerer of Eld: any card in your turn, lands too" do
      {s, a, b} = table()
      s = rich(s, a)
      {_, s} = put(s, a, "Hades, Sorcerer of Eld")
      {bears, s} = in_graveyard(s, a, "Grizzly Bears")
      {forest, s} = in_graveyard(s, a, "Forest")
      {theirs, s} = in_graveyard(s, b, "Grizzly Bears")
      assert Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == forest))
      refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == theirs))
      s = s |> act!({:cast_with, bears, :permitted}) |> pay() |> resolve()
      assert [_] = mine(s, a, "Grizzly Bears")
    end

    test "Noctis, Prince of Lucis: an artifact spell for 3 more life, with a finality counter" do
      {s, a, _} = table()
      s = rich(s, a)
      {_, s} = put(s, a, "Noctis, Prince of Lucis")
      {ring, s} = in_graveyard(s, a, "Sol Ring")
      {bears, s} = in_graveyard(s, a, "Grizzly Bears")
      refute {:cast_with, bears, :permitted} in options(s)
      s = s |> act!({:cast_with, ring, :permitted}) |> pay() |> resolve()
      assert life(s, a) == 17
      [ring] = for o <- s.battlefield, o.card.name == "Sol Ring", do: o
      assert ring.counters == %{finality: 1}
    end
  end

  test "Noctis, Prince of Lucis: in the opponent's turn too, when the spell could be cast then" do
    {s, a, b} = table()
    s = rich(s, a)
    {_, s} = put(s, a, "Noctis, Prince of Lucis")
    {ring, s} = in_graveyard(s, a, "Sol Ring")
    {bike, s} = in_graveyard(s, a, "High-Speed Hoverbike")
    s = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.priority == a))
    assert s.active == b
    refute {:cast_with, ring, :permitted} in options(s)
    s = s |> act!({:cast_with, bike, :permitted}) |> pay() |> finish()
    assert life(s, a) == 17
    assert [%{counters: %{finality: 1}}] = mine(s, a, "High-Speed Hoverbike")
  end

  test "Emet-Selch, Unsundered: loots as it enters and attacks; transforms with fourteen cards" do
    {s, a, _} = table()
    s = rich(s, a)
    {emet, s} = give(s, a, "Emet-Selch, Unsundered")
    cards = length(hand(s, a))
    s = s |> cast(emet) |> finish()
    assert length(hand(s, a)) == cards - 1 and length(graveyard(s, a)) == 1
    [emet] = mine(s, a, "Emet-Selch, Unsundered")
    s = s |> to_attacks() |> attack([emet.id]) |> finish()
    assert length(graveyard(s, a)) == 2
    s = Enum.reduce(1..12, s, fn _, s -> s |> in_graveyard(a, "Grizzly Bears") |> elem(1) end)
    s = pass_until(s, &(&1.turn == 5 and &1.pending != nil))
    assert decision(s).kind == :may
    s = s |> act!(:yes) |> finish()
    assert [_] = mine(s, a, "Hades, Sorcerer of Eld")
  end

  describe "without paying its mana cost (118.9a)" do
    test "Omnipresence: spells with mana value up to the number of creatures you control" do
      {s, a, _} = table()
      {_, s} = put_all(s, a, ["Omnipresence", "Grizzly Bears", "Grizzly Bears"])
      {bears, s} = give(s, a, "Grizzly Bears")
      {maw, s} = give(s, a, "Colossal Dreadmaw")
      assert {:cast_with, bears, :free} in options(s)
      refute {:cast_with, maw, :free} in options(s)
      s = s |> act!({:cast_with, bears, :free}) |> pay() |> resolve()
      assert length(mine(s, a, "Grizzly Bears")) == 3
    end

    test "Buster Sword: a spell from hand no dearer than the combat damage dealt" do
      {s, a, _} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, a, "Buster Sword", attached_to: bears)
      # 5 damage: the Dreadmaw (6) is too dear, the Bears (2) aren't.
      s = to_attacks(s)
      {maw, s} = give(s, a, "Colossal Dreadmaw")
      {more, s} = give(s, a, "Grizzly Bears")
      s = attack(s, [bears])
      s = pass_until(s, &(&1.pending != nil or &1.step == :end_of_combat))
      assert %{kind: :cast_among, options: options} = decision(s)
      assert {:choose, more} in options and {:choose, maw} not in options
      s = s |> act!({:choose, more}) |> finish()
      assert length(mine(s, a, "Grizzly Bears")) == 2
    end

    test "Treasure Keeper: reveals until a cheap nonland card, cast free; the rest to the bottom" do
      {s, a, b} = table()
      s = rich(s, b)
      {keeper, s} = put(s, a, "Treasure Keeper")
      {_, s} = on_top(s, a, "Grizzly Bears")
      {_, s} = on_top(s, a, "Colossal Dreadmaw")
      {_, s} = on_top(s, a, "Forest")
      {blade, s} = give(s, b, "Doom Blade")
      s = s |> act!(:pass) |> cast(blade, [{:permanent, keeper}])
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :cast_among))
      assert [{:choose, _} = choose] = options(s) -- [:done]
      s = s |> act!(choose) |> finish()
      assert [_] = mine(s, a, "Grizzly Bears")
      library = for o <- Doppelgang.State.player(s, a).library, do: o.card.name
      assert Enum.sort(Enum.take(library, -2)) == ["Colossal Dreadmaw", "Forest"]
    end
  end

  describe "conditions and where it entered from" do
    test "Surrak, the Hunt Caller: haste for a creature while yours have total power 8" do
      {s, a, _} = table()
      {surrak, s} = put(s, a, "Surrak, the Hunt Caller")
      targeting? = &(&1.pending != nil and decision(&1).kind == :target)
      alone = pass_until(s, &(targeting?.(&1) or &1.step == :declare_attackers))
      refute targeting?.(alone)
      {_, s} = put(s, a, "Colossal Dreadmaw")
      s = pass_until(s, &(targeting?.(&1) or &1.step == :declare_attackers))
      assert %{kind: :target} = decision(s)
      s = s |> act!({:target, {:permanent, surrak}}) |> finish()
      assert has?(s, surrak, :haste)
    end

    test "Triarch Praetorian: two cards and 2 life when it enters from a graveyard, not from hand" do
      {s, a, _} = table()
      s = rich(s, a)
      {card, s} = give(s, a, "Triarch Praetorian")
      cast = s |> cast(card) |> finish()
      assert life(cast, a) == 20
      {dead, s} = in_graveyard(s, a, "Triarch Praetorian")
      cards = length(hand(s, a))
      unearth = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == dead))
      s = s |> act!(unearth) |> pay() |> finish()
      assert life(s, a) == 18 and length(hand(s, a)) == cards + 2
    end
  end

  test "Shadowfax, Lord of Horses: a creature card with lesser power, tapped and attacking" do
    {s, a, b} = table()
    {horse, s} = put(s, a, "Shadowfax, Lord of Horses")
    s = to_attacks(s)
    {bears, s} = give(s, a, "Grizzly Bears")
    {maw, s} = give(s, a, "Colossal Dreadmaw")
    s = s |> act!({:attack, horse}) |> act!(:done)
    s = pass_until(s, &(&1.pending != nil and decision(&1).kind not in [:attack, :block]))
    s = if decision(s).kind == :may, do: act!(s, :yes), else: s
    assert {:put, bears} in options(s) and {:put, maw} not in options(s)
    s = s |> act!({:put, bears}) |> finish_combat()
    assert [%{tapped: true}] = mine(s, a, "Grizzly Bears")
    assert life(s, b) == 14
  end
end
