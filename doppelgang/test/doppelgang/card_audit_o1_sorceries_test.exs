defmodule Doppelgang.CardAuditO1SorceriesTest do
  # The 100 Ornithopters cube's sorceries, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.State

  defp exile(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp tap_of(id), do: {:permanent, id}

  # Everyone's library made of these names, from the top.
  defp library(s, p, names) do
    s = State.update_player(s, p, &%{&1 | library: []})
    names |> Enum.reverse() |> Enum.reduce(s, fn n, s -> s |> on_top(p, n) |> elem(1) end)
  end

  defp choose_cast(s, id, choice) do
    s = act!(s, {:cast, id})
    s = if choice in options(s), do: act!(s, choice), else: s
    s
  end

  # Answers what's asked while casting with `help` first, then pays.
  defp pay_with(s, help) do
    case decision(s) do
      %{kind: :pay, options: options} ->
        option =
          Enum.find(options, &(is_tuple(&1) and elem(&1, 0) == help)) ||
            Enum.find(options, &match?({:pay, _}, &1)) || hd(options)

        s |> act!(option) |> pay_with(help)

      _ ->
        s
    end
  end

  test "Bala Ged Recovery: any card of your own graveyard, or a tapped land" do
    {s, a, b} = table()
    {[one, two], s} = Enum.map_reduce([1, 2], s, fn _, s -> give(s, a, "Bala Ged Recovery") end)
    {_, s} = in_graveyard(s, b, "Serra Angel")
    s = lands(s, a, "Forest", 3)
    refute {:cast, one} in options(s)
    {land, s} = in_graveyard(s, a, "Plains")
    s = act!(s, {:cast, one})
    assert options(s) == [{:target, {:card, land}}]
    s = s |> act!({:target, {:card, land}}) |> pay() |> both_pass()
    assert graveyard(s, a) == ["Bala Ged Recovery"]
    s = act!(s, {:play_land_back, two})
    assert [%{tapped: true}] = mine(s, a, "Bala Ged Sanctuary")
  end

  describe "Beseech the Mirror" do
    setup do
      {s, a, b} = table()
      s = s |> library(a, ["Serra Angel", "Grizzly Bears", "Bonecrusher Giant", "Plains"])
      {card, s} = give(s, a, "Beseech the Mirror")
      {:ok, s: lands(s, a, "Swamp", 4), a: a, b: b, card: card}
    end

    defp find(s, name) do
      assert decision(s).kind == :search
      refute :fail_to_find in options(s)
      pick(s, name)
    end

    test "not bargained: the card into the hand, and one must be found", c do
      s = c.s |> choose_cast(c.card, :no_bargain) |> pay() |> both_pass() |> find("Serra Angel")
      assert s.pending == nil
      assert "Serra Angel" in hand(s, c.a) and exile(s, c.a) == []
    end

    test "bargained with an artifact, enchantment or token: cast it for free, or take it", c do
      {bears, s} = put(c.s, c.a, "Grizzly Bears")
      {[stone, tremors], s} = put_all(s, c.a, ["Mind Stone", "Impact Tremors"])
      {soldier, s} = put(s, c.a, "Grizzly Bears", token: true)
      s = s |> act!({:cast, c.card}) |> act!(:bargain)
      assert Enum.sort(for({:sacrifice, id} <- options(s), do: id)) == [stone, tremors, soldier]
      refute {:sacrifice, bears} in options(s)
      s = s |> act!({:sacrifice, stone}) |> pay() |> both_pass() |> find("Bonecrusher Giant")
      assert decision(s).kind == :may
      taken = act!(s, :no)
      assert "Bonecrusher Giant" in hand(taken, c.a)
      s = s |> act!(:yes)
      # Either half may be the spell.
      assert length(options(s)) == 2
      s = s |> act!(hd(options(s))) |> finish()
      assert length(mine(s, c.a, "Bonecrusher Giant")) == 1
      refute "Bonecrusher Giant" in hand(s, c.a)
    end

    test "too expensive, or a land: into the hand, no question", c do
      for name <- ["Serra Angel", "Plains"] do
        {stone, s} = put(c.s, c.a, "Mind Stone")
        s = s |> act!({:cast, c.card}) |> act!(:bargain)
        s = if {:sacrifice, stone} in options(s), do: act!(s, {:sacrifice, stone}), else: s
        s = s |> pay() |> both_pass() |> find(name)
        assert s.pending == nil and name in hand(s, c.a)
      end
    end

    test "that spell's mana value: a half of 4 or less of a card of more", c do
      # Realm-Cloaked Giant is 7, Cast Off is 5.
      {_, s} = put(c.s, c.a, "Mind Stone")
      s = library(s, c.a, ["Realm-Cloaked Giant", "Leave"])
      s = s |> act!({:cast, c.card}) |> act!(:bargain)
      s = if decision(s).kind == :sacrifice, do: act!(s, hd(options(s))), else: s
      s = s |> pay() |> both_pass()
      giant = find(s, "Realm-Cloaked Giant")
      assert giant.pending == nil and "Realm-Cloaked Giant" in hand(giant, c.a)
      # Leave // Chance is 6 as a card; Leave alone is 2.
      {_, s} = put(s, c.a, "Mind Stone")
      s = find(s, "Leave")
      assert decision(s).kind == :may
      s = act!(s, :yes)
      s = play_until(s, &(&1.pending == nil and &1.stack == []), &no/1)
      assert "Leave" in graveyard(s, c.a)
    end
  end

  test "Diabolic Intent: a creature, then any card, which must be taken" do
    {s, a, _} = table()
    {card, s} = give(s, a, "Diabolic Intent")
    s = lands(s, a, "Swamp", 2)
    refute {:cast, card} in options(s)
    {bears, s} = put(s, a, "Grizzly Bears")
    s = library(s, a, ["Serra Angel", "Plains", "Plains"])
    s = act!(s, {:cast, card})
    s = if decision(s).kind == :sacrifice, do: act!(s, hd(options(s))), else: s
    s = pay(s)
    refute on_battlefield?(s, bears)
    s = both_pass(s)
    refute :fail_to_find in options(s)
    s = pick(s, "Serra Angel")
    assert "Serra Angel" in hand(s, a) and length(State.player(s, a).library) == 2
  end

  test "Echoing Ruin and Meltdown destroy the artifacts they say, on both sides" do
    {s, a, b} = table()
    {[mine, thopter], s} = put_all(s, a, ["Mind Stone", "Ornithopter"])
    {[one, two, warhammer], s} = put_all(s, b, ["Mind Stone", "Mind Stone", "Loxodon Warhammer"])
    {bears, s} = put(s, b, "Grizzly Bears")
    {ruin, s} = give(s, a, "Echoing Ruin")
    s = s |> lands(a, "Mountain", 5) |> cast(ruin, [tap_of(one)]) |> both_pass()
    for id <- [mine, one, two], do: refute(on_battlefield?(s, id))
    assert on_battlefield?(s, thopter) and on_battlefield?(s, warhammer)
    {meltdown, s} = give(s, a, "Meltdown")
    s = s |> act!({:cast, meltdown}) |> act!({:x, 2}) |> pay() |> both_pass()
    refute on_battlefield?(s, thopter)
    assert on_battlefield?(s, warhammer) and on_battlefield?(s, bears)
    {ring, s} = put(s, a, "Sol Ring")

    s =
      s
      |> give(a, "Blacksmith's Skill")
      |> then(fn {skill, s} ->
        s |> lands(a, "Plains", 1) |> cast(skill, [tap_of(ring)]) |> both_pass()
      end)

    {meltdown, s} = give(s, a, "Meltdown")
    s = s |> lands(a, "Mountain", 4) |> act!({:cast, meltdown}) |> act!({:x, 3}) |> pay()
    s = both_pass(s)
    refute on_battlefield?(s, warhammer)
    assert on_battlefield?(s, ring)
  end

  describe "Gix's Command" do
    defp gix(modes, theirs) do
      {s, a, b} = table()
      {[bears, angel], s} = put_all(s, a, ["Grizzly Bears", "Serra Angel"])
      {ids, s} = put_all(s, b, theirs)
      {card, s} = give(s, a, "Gix's Command")
      s = s |> lands(a, "Swamp", 5) |> act!({:cast, card}) |> act!({:modes, modes}) |> pay()
      # Nothing is targeted.
      {both_pass(s), a, b, bears, angel, ids}
    end

    test "in order: the counters save a creature, and one just destroyed comes back to hand" do
      {s, _, _, bears, angel, [theirs]} = gix([0, 1], ["Grizzly Bears"])
      # Any creature, chosen now.
      assert length(options(s)) == 4
      s = s |> act!({:choose, bears})
      s = if s.pending, do: act!(s, :done), else: s
      assert size(s, bears) == {4, 4} and has?(s, bears, :lifelink)
      assert on_battlefield?(s, angel)
      refute on_battlefield?(s, theirs)

      {s, a, _, bears, _, _} = gix([1, 2], ["Grizzly Bears"])
      refute on_battlefield?(s, bears)
      s = finish(s, &List.last(&1.options))
      assert "Grizzly Bears" in hand(s, a)
    end

    test "each opponent sacrifices one with the greatest power, their choice among ties" do
      {s, _, b, _, angel, [_, one, two]} =
        gix([2, 3], ["Grizzly Bears", "Serra Angel", "Serra Angel"])

      s = if decision(s).kind == :sacrifice, do: s, else: act!(s, :done)
      assert decision(s).player == b
      assert Enum.sort(options(s)) == Enum.sort([{:sacrifice, one}, {:sacrifice, two}])
      s = act!(s, {:sacrifice, two})
      assert on_battlefield?(s, one) and on_battlefield?(s, angel)
    end

    test "nobody for the counters" do
      {s, _, _, bears, _, [theirs]} = gix([0, 3], ["Grizzly Bears"])
      s = s |> act!(:done) |> act!({:sacrifice, theirs})
      assert size(s, bears) == {2, 2}
      refute on_battlefield?(s, theirs)
    end
  end

  test "Haze of Rage: storm counts both players' spells; bought back, copies aren't; copies add up" do
    {s, a, b} = table()
    {bears, s} = put(s, a, "Grizzly Bears")
    {thopter, s} = give(s, a, "Ornithopter")
    {bolt, s} = give(s, b, "Lightning Bolt")
    {haze, s} = give(s, a, "Haze of Rage")
    s = s |> lands(b, "Mountain", 1) |> lands(a, "Mountain", 4)

    s =
      s
      |> cast(thopter)
      |> both_pass()
      |> act!(:pass)
      |> cast(bolt, [{:player, a}])
      |> both_pass()

    s = if s.priority == a, do: s, else: act!(s, :pass)
    s = s |> choose_cast(haze, :buyback) |> pay()
    s = finish(s)
    assert size(s, bears) == {5, 2}
    assert Enum.count(hand(s, a), &(&1 == "Haze of Rage")) == 1
    assert graveyard(s, a) == []
  end

  describe "Immoral Bargain" do
    test "X creatures for X nonland permanents; X may be 0; a sacrificed one may be a target" do
      {s, a, b} = table()
      {[one, _two], s} = put_all(s, a, ["Grizzly Bears", "Ornithopter"])
      {[theirs, land], s} = put_all(s, b, ["Serra Angel", "Plains"])
      {card, s} = give(s, a, "Immoral Bargain")
      s = s |> lands(a, "Swamp", 2) |> lands(a, "Forest", 1) |> act!({:cast, card})
      assert Enum.sort(options(s)) == [{:x, 0}, {:x, 1}, {:x, 2}]
      zero = s |> act!({:x, 0}) |> pay() |> both_pass()
      assert "Immoral Bargain" in graveyard(zero, a) and on_battlefield?(zero, theirs)
      s = act!(s, {:x, 1})
      refute permanent(land) in options(s)
      s = s |> act!(permanent(theirs)) |> act!({:sacrifice, one}) |> pay()
      refute on_battlefield?(s, one)
      s = both_pass(s)
      refute on_battlefield?(s, theirs)
    end
  end

  test "Minions' Murmurs: cards and life for each creature as it resolves" do
    {s, a, b} = table()
    {_, s} = put_all(s, a, ["Grizzly Bears", "Ornithopter", "Mind Stone"])
    {_, s} = put(s, b, "Grizzly Bears")
    {card, s} = give(s, a, "Minions' Murmurs")
    hand = length(hand(s, a))
    s = s |> lands(a, "Swamp", 4) |> cast(card) |> both_pass()
    assert length(hand(s, a)) == hand + 1 and life(s, a) == 18
  end

  describe "Pitiless Carnage and Pyretic Charge" do
    test "Pitiless Carnage: any number, lands too, all at once; triggers after the cards" do
      {s, a, b} = table()

      {[massacre, bears, thopter], s} =
        put_all(s, a, ["The Meathook Massacre", "Grizzly Bears", "Ornithopter"])

      {theirs, s} = put(s, b, "Grizzly Bears")
      {card, s} = give(s, a, "Pitiless Carnage")
      hand = length(hand(s, a))
      s = s |> lands(a, "Swamp", 4) |> cast(card) |> both_pass()
      refute {:choose, theirs} in options(s)
      [swamp | _] = mine(s, a, "Swamp")

      s =
        for id <- [massacre, bears, thopter, swamp.id],
            reduce: s,
            do: (s -> act!(s, {:choose, id}))

      s = if s.pending, do: act!(s, :done), else: s
      assert length(hand(s, a)) == hand - 1 + 4
      # The Massacre, sacrificed with them, saw both creatures die.
      s = finish(s)
      assert life(s, b) == 18
    end

    test "Pitiless Carnage: none, no cards" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Pitiless Carnage")
      hand = length(hand(s, a))
      s = s |> lands(a, "Swamp", 4) |> cast(card) |> both_pass() |> act!(:done)
      assert length(hand(s, a)) == hand - 1
    end

    test "Pyretic Charge: the bonus for each card discarded, for creatures there then; plotted" do
      {s, a, _} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {card, s} = give(s, a, "Pyretic Charge")
      s = lands(s, a, "Mountain", 4)
      refute {:cast, card} in options(s)
      plot = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == card))
      s = s |> act!(plot) |> pay()
      assert s.stack == [] and exile(s, a) == ["Pyretic Charge"]
      refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 0) in [:cast, :cast_with]))
      s = pass_until(s, at(3, :main1))
      hand = length(hand(s, a))
      option = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 0) == :cast_with))
      s = s |> act!(option) |> pay() |> both_pass()
      assert length(hand(s, a)) == 4
      assert size(s, bears) == {2 + hand, 2}
      {later, s} = put(s, a, "Grizzly Bears")
      assert size(s, later) == {2, 2}
      assert "Pyretic Charge" in graveyard(s, a)
    end

    test "Pyretic Charge with an empty hand draws four, no bonus" do
      {s, a, _} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      s = State.update_player(s, a, &%{&1 | hand: []})
      {card, s} = give(s, a, "Pyretic Charge")
      s = s |> lands(a, "Mountain", 5) |> cast(card) |> both_pass()
      assert length(hand(s, a)) == 4 and size(s, bears) == {2, 2}
    end
  end

  test "Reverse Engineer and Thoughtcast: artifacts pay, never for the blue" do
    {s, a, b} = table()
    {_, s} = put_all(s, a, List.duplicate("Ornithopter", 5))
    {_, s} = put_all(s, b, List.duplicate("Ornithopter", 5))
    {engineer, s} = give(s, a, "Reverse Engineer")
    {cast, s} = give(s, a, "Thoughtcast")
    refute {:cast, engineer} in options(s)
    refute {:cast, cast} in options(s)
    s = lands(s, a, "Island", 1)
    refute {:cast, engineer} in options(s)
    hand = length(hand(s, a))
    s = s |> cast(cast) |> both_pass()
    assert length(hand(s, a)) == hand + 1
    s = s |> lands(a, "Island", 2) |> act!({:cast, engineer}) |> pay_with(:improvise)
    assert Enum.count(mine(s, a, "Ornithopter"), & &1.tapped) == 3
    s = both_pass(s)
    assert length(hand(s, a)) == hand + 3
  end

  describe "Sevinne's Reclamation" do
    test "from the hand: one permanent card of 3 or less, X as 0, no copy" do
      {s, a, _} = table()
      {_, s} = in_graveyard(s, a, "Serra Angel")
      {_, s} = in_graveyard(s, a, "Lightning Bolt")
      {massacre, s} = in_graveyard(s, a, "The Meathook Massacre")
      {land, s} = in_graveyard(s, a, "Tundra")
      {card, s} = give(s, a, "Sevinne's Reclamation")
      s = s |> lands(a, "Plains", 3) |> act!({:cast, card})
      assert Enum.sort(options(s)) == Enum.sort([target_card(massacre), target_card(land)])
      s = s |> act!(target_card(massacre)) |> pay() |> finish()
      assert length(mine(s, a, "The Meathook Massacre")) == 1
      assert mine(s, a, "Tundra") == []
      assert "Sevinne's Reclamation" in graveyard(s, a)
    end

    test "flashed back: exiled, a copy that's no cast, and makes no copy itself" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Paradox Engine")
      {[x, y, _z], s} = Enum.map_reduce(1..3, s, fn _, s -> in_graveyard(s, a, "Ornithopter") end)
      {card, s} = in_graveyard(s, a, "Sevinne's Reclamation")
      s = s |> lands(a, "Plains", 5) |> act!({:flashback, card}) |> act!(target_card(x)) |> pay()
      assert length(s.stack) == 2
      s = s |> both_pass() |> both_pass()
      s = act!(s, :yes)
      s = if decision(s).kind == :target, do: act!(s, target_card(y)), else: s
      s = finish(s)
      assert length(mine(s, a, "Ornithopter")) == 2
      assert exile(s, a) == ["Sevinne's Reclamation"]
      assert length(graveyard(s, a)) == 1
    end

    test "its target gone: no copy, still exiled" do
      {s, a, _} = table()
      {[x, _y], s} = Enum.map_reduce(1..2, s, fn _, s -> in_graveyard(s, a, "Ornithopter") end)
      {card, s} = in_graveyard(s, a, "Sevinne's Reclamation")
      s = s |> lands(a, "Plains", 5) |> act!({:flashback, card}) |> act!(target_card(x)) |> pay()
      s = s |> State.move(a, :graveyard, x, :exile) |> elem(1) |> finish()
      assert mine(s, a, "Ornithopter") == []
      assert "Sevinne's Reclamation" in exile(s, a)
    end
  end

  defp target_card(id), do: {:target, {:card, id}}

  describe "Spirit Water Revival" do
    test "without waterbending two cards, exiled; countered, it's in the graveyard" do
      {s, a, _} = table()
      {_, s} = in_graveyard(s, a, "Serra Angel")
      {card, s} = give(s, a, "Spirit Water Revival")
      hand = length(hand(s, a))
      s = s |> lands(a, "Island", 3) |> act!({:cast, card}) |> act!(:no_waterbend) |> pay()
      s = both_pass(s)
      assert length(hand(s, a)) == hand + 1
      assert exile(s, a) == ["Spirit Water Revival"] and graveyard(s, a) == ["Serra Angel"]
    end

    test "waterbending with creatures and artifacts: seven cards, no maximum hand size" do
      {s, a, _} = table()
      {_, s} = in_graveyard(s, a, "Serra Angel")
      {_, s} = put_all(s, a, ["Mind Stone", "Mind Stone", "Grizzly Bears", "Ornithopter"])
      {card, s} = give(s, a, "Spirit Water Revival")
      # {1}{U}{U} from Islands; the waterbend's {6}: four tapped and two mana.
      s = lands(s, a, "Island", 5)
      hand = length(hand(s, a))
      s = act!(s, {:cast, card})
      option = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 0) == :waterbend))
      s = s |> act!(option) |> pay()
      s = Enum.reduce(1..4, s, fn _, s -> act!(s, hd(options(s))) end) |> pay() |> both_pass()
      assert Enum.count(s.battlefield, & &1.tapped) == 9
      assert length(hand(s, a)) == hand + 6
      assert graveyard(s, a) == [] and exile(s, a) == ["Spirit Water Revival"]
      s = pass_until(s, at(2, :main1))
      assert length(hand(s, a)) == hand + 6
    end

    test "only the {6} may be waterbent, not {1}{U}{U}" do
      {s, a, _} = table()
      {_, s} = put_all(s, a, List.duplicate("Ornithopter", 9))
      {card, s} = give(s, a, "Spirit Water Revival")
      s = lands(s, a, "Island", 2)
      refute {:cast, card} in options(s)
      s = lands(s, a, "Island", 1)
      s = act!(s, {:cast, card})
      assert Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 0) == :waterbend))
    end
  end
end
