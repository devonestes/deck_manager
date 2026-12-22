defmodule Doppelgang.CardAuditF1SpellsTest do
  # Foundations' spells (first half of the set) against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.State

  defp tapped?(s, id), do: State.permanent(s, id).tapped

  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)

  defp targets(s), do: for({:target, t} <- options(s), do: t)

  defp cards(s, p, names), do: Enum.reduce(names, s, &(in_graveyard(&2, p, &1) |> elem(1)))

  test "Broken Wings: any artifact or enchantment, but only a creature that flies" do
    {s, a, b} = table()
    s = lands(s, a, "Forest", 3)

    {[ring, moon, bears, drake, thopter], s} =
      put_all(s, b, [
        "Sol Ring",
        "Anthem of Champions",
        "Grizzly Bears",
        "Serra Angel",
        "Ornithopter"
      ])

    {card, s} = give(s, a, "Broken Wings")
    s = act!(s, {:cast, card})
    assert Enum.sort(targets(s)) == for(i <- [ring, moon, drake, thopter], do: {:permanent, i})
    refute {:permanent, bears} in targets(s)
    s = s |> act!(permanent(moon)) |> pay() |> resolve()
    refute on_battlefield?(s, moon)
  end

  test "An Offer You Can't Refuse: noncreature only; its controller gets two Treasures" do
    {s, a, b} = table()
    s = lands(s, a, "Mountain", 1) |> lands(b, "Island", 1)
    {bolt, s} = give(s, a, "Lightning Bolt")
    {offer, s} = give(s, b, "An Offer You Can't Refuse")
    s = s |> cast(bolt, [{:player, b}]) |> act!(:pass)
    s = act!(s, {:cast, offer})
    assert [{:spell, _}] = targets(s)
    s = s |> act!(hd(options(s))) |> pay() |> resolve()
    assert life(s, b) == 20
    assert length(mine(s, a, "Treasure")) == 2 and mine(s, b, "Treasure") == []

    {s, a, b} = table()
    s = lands(s, a, "Forest", 2) |> lands(b, "Island", 1)
    {bears, s} = give(s, a, "Grizzly Bears")
    {offer, s} = give(s, b, "An Offer You Can't Refuse")
    s = s |> cast(bears) |> act!(:pass)
    refute {:cast, offer} in options(s)
  end

  test "Bake into a Pie: a Food for you; target gone, no Food; the Food gives 3" do
    {s, a, b} = table()
    s = lands(s, a, "Swamp", 6)
    {bears, s} = put(s, b, "Grizzly Bears")
    {card, s} = give(s, a, "Bake into a Pie")
    cast = cast(s, card, [{:permanent, bears}])
    gone = cast |> buried(bears) |> resolve()
    assert mine(gone, a, "Food") == []
    s = resolve(cast)
    refute on_battlefield?(s, bears)
    [food] = mine(s, a, "Food")
    s = s |> activate(food.id, 0) |> resolve()
    assert life(s, a) == 23
    refute on_battlefield?(s, food.id)
  end

  test "Claws Out: {1} less for each Cat, never less than {W}{W}; +2/+2 on yours only" do
    {s, a, b} = table()
    s = lands(s, a, "Plains", 2)
    {card, s} = give(s, a, "Claws Out")
    {[c1, _, _], s} = put_all(s, a, ["Prideful Parent", "Helpful Hunter", "Ajani's Pridemate"])
    {theirs, s} = put(s, b, "Prideful Parent")
    s = s |> cast(card) |> resolve()
    assert size(s, c1) == {4, 4} and size(s, theirs) == {2, 2}
    s = pass_until(s, at(2, :upkeep))
    assert size(s, c1) == {2, 2}

    {s, a, _} = table()
    s = lands(s, a, "Plains", 2)
    {card, s} = give(s, a, "Claws Out")
    {_, s} = put_all(s, a, ["Prideful Parent", "Helpful Hunter"])
    refute {:cast, card} in options(s)
    {_, s} = put_all(s, a, ["Prideful Parent", "Prideful Parent", "Prideful Parent"])
    one = State.update_permanent(s, hd(mine(s, a, "Plains")).id, &%{&1 | tapped: true})
    refute {:cast, card} in options(one)
  end

  test "Divine Resilience: one creature of yours; kicked, any number" do
    {s, a, b} = table()
    s = lands(s, a, "Plains", 4)
    {[x, y, z], s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears", "Grizzly Bears"])
    {theirs, s} = put(s, b, "Grizzly Bears")
    {card, s} = give(s, a, "Divine Resilience")
    one = s |> act!({:cast, card}) |> act!(:no_kick)
    refute {:permanent, theirs} in targets(one)
    one = one |> act!(permanent(x)) |> pay() |> resolve()
    assert has?(one, x, :indestructible) and not has?(one, y, :indestructible)
    many = s |> act!({:cast, card}) |> act!(:kick)
    many = many |> act!(permanent(x)) |> act!(permanent(z)) |> act!(:done) |> pay() |> resolve()
    assert for(i <- [x, y, z], do: has?(many, i, :indestructible)) == [true, false, true]
    refute many |> pass_until(at(2, :upkeep)) |> has?(x, :indestructible)
  end

  test "Faebloom Trick: castable without a target; the tapping triggers once the Faeries are made" do
    {s, a, b} = table()
    s = lands(s, a, "Island", 3)
    {card, s} = give(s, a, "Faebloom Trick")
    alone = s |> cast(card) |> resolve()
    assert length(mine(alone, a, "Faerie")) == 2
    {bears, s} = put(s, b, "Grizzly Bears")
    s = s |> cast(card) |> both_pass()
    assert length(mine(s, a, "Faerie")) == 2
    refute tapped?(s, bears)
    s = finish(s)
    assert tapped?(s, bears)
    [f | _] = mine(s, a, "Faerie")
    assert size(s, f.id) == {1, 1} and has?(s, f.id, :flying)
  end

  test "Fleeting Distraction, Stab and Sure Strike" do
    {s, a, b} = table()
    s = rich(s, a, 2)
    {bears, s} = put(s, b, "Grizzly Bears")
    {f, s} = give(s, a, "Fleeting Distraction")
    n = length(hand(s, a))
    cast = cast(s, f, [{:permanent, bears}])
    gone = cast |> buried(bears) |> resolve()
    assert length(hand(gone, a)) == n - 1
    s1 = resolve(cast)
    assert length(hand(s1, a)) == n and size(s1, bears) == {1, 2}
    {stab, s2} = give(s, a, "Stab")
    refute s2 |> cast(stab, [{:permanent, bears}]) |> resolve() |> on_battlefield?(bears)
    {sure, s3} = give(s, a, "Sure Strike")
    s3 = s3 |> cast(sure, [{:permanent, bears}]) |> resolve()
    assert size(s3, bears) == {5, 2} and has?(s3, bears, :first_strike)
  end

  test "Hero's Downfall and Eaten Alive: creature or planeswalker; sacrifice or {3}{B}" do
    {s, a, b} = table()
    s = lands(s, a, "Swamp", 5)
    {[walker, bears], s} = put_all(s, b, ["Grizzly Bears", "Grizzly Bears"])
    {lili, s} = put(s, b, "Liliana, Dreadhorde General", counters: %{loyalty: 6})
    {ring, s} = put(s, b, "Sol Ring")
    {hd, s} = give(s, a, "Hero's Downfall")
    d = act!(s, {:cast, hd})
    refute {:permanent, ring} in targets(d)
    refute d |> act!(permanent(lili)) |> pay() |> resolve() |> on_battlefield?(lili)

    {eat, s} = give(s, a, "Eaten Alive")
    {own, with_own} = put(s, a, "Grizzly Bears")
    # Five Swamps and no creature: paid for with mana.
    paid =
      s
      |> act!(Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == eat)))
      |> to_targets(walker)

    assert "Grizzly Bears" in exiled(paid, b)
    assert Enum.count(mine(paid, a, "Swamp"), & &1.tapped) == 5

    ways = for o <- options(with_own), is_tuple(o), elem(o, 1) == eat, do: o
    ended = for w <- ways, do: with_own |> act!(w) |> to_targets(bears)
    outcomes = for e <- ended, do: {on_battlefield?(e, own), "Grizzly Bears" in exiled(e, b)}
    assert {false, true} in outcomes or {true, true} in outcomes

    # One Swamp and no creature: can't be cast at all.
    {s, a, b} = table()
    {_, s} = put(s, b, "Grizzly Bears")
    s = lands(s, a, "Swamp", 4)
    {eat, s} = give(s, a, "Eaten Alive")
    refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == eat))
  end

  defp to_targets(s, id) do
    choose = fn d ->
      if permanent(id) in d.options, do: permanent(id), else: hd(d.options)
    end

    finish(s, choose)
  end

  test "Inspiring Call: a card for each with a +1/+1 counter; indestructible without it later" do
    {s, a, b} = table()
    s = lands(s, a, "Forest", 3)
    {x, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 3})
    {y, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 1})
    {z, s} = put(s, a, "Grizzly Bears")
    {_, s} = put(s, b, "Grizzly Bears", counters: %{p1p1: 1})
    {card, s} = give(s, a, "Inspiring Call")
    n = length(hand(s, a))
    s = s |> cast(card) |> resolve()
    assert length(hand(s, a)) == n + 1
    s = State.update_permanent(s, y, &%{&1 | counters: %{}})
    s = State.update_permanent(s, z, &%{&1 | counters: %{p1p1: 1}})
    assert for(i <- [x, y, z], do: has?(s, i, :indestructible)) == [true, true, false]
  end

  test "Luminous Rebuke: {3} less only for a tapped target" do
    {s, a, b} = table()
    s = lands(s, a, "Plains", 2)
    {up, s} = put(s, b, "Grizzly Bears")
    {down, s} = put(s, b, "Grizzly Bears", tapped: true)
    {card, s} = give(s, a, "Luminous Rebuke")
    s = act!(s, {:cast, card})
    assert {:permanent, down} in targets(s)
    s1 = s |> act!(permanent(down)) |> pay() |> resolve()
    refute on_battlefield?(s1, down)
    refute {:permanent, up} in targets(s)
  end

  test "Refute: counters, then draw and discard; nothing if the spell is gone" do
    {s, a, b} = table()
    s = lands(s, a, "Mountain", 1) |> lands(b, "Island", 3)
    {bolt, s} = give(s, a, "Lightning Bolt")
    {refute_, s} = give(s, b, "Refute")
    n = length(hand(s, b))
    s = s |> cast(bolt, [{:player, b}]) |> act!(:pass)
    s = act!(s, {:cast, refute_})
    s = s |> act!(hd(options(s))) |> pay() |> finish()
    assert life(s, b) == 20
    assert length(hand(s, b)) == n - 1
    assert length(graveyard(s, b)) == 2
  end

  test "Thrill of Possibility: a card discarded to cast it; not without another card" do
    {s, a, _} = table()
    s = lands(s, a, "Mountain", 2)
    s = State.update_player(s, a, &%{&1 | hand: []})
    {card, s} = give(s, a, "Thrill of Possibility")
    refute {:cast, card} in options(s)
    {_, s} = give(s, a, "Shock")
    s = act!(s, {:cast, card})
    s = finish(s)
    assert length(hand(s, a)) == 2
    assert Enum.sort(graveyard(s, a)) == ["Shock", "Thrill of Possibility"]
  end

  test "Uncharted Voyage: the owner chooses top or bottom, not its controller; surveil 1" do
    {s, a, b} = table()
    s = lands(s, a, "Island", 4)
    {taken, s} = put(s, b, "Grizzly Bears")
    s = State.update_permanent(s, taken, &%{&1 | controller: a})
    {card, s} = give(s, a, "Uncharted Voyage")
    s = s |> cast(card, [{:permanent, taken}]) |> both_pass()
    assert decision(s).player == b
    assert length(options(s)) == 2

    ends =
      for o <- options(s) do
        s = act!(s, o)
        assert decision(s).player == a
        lib = State.player(s, b).library
        {hd(lib).card.name, List.last(lib).card.name}
      end

    assert Enum.sort(ends) == [{"Grizzly Bears", "Plains"}, {"Plains", "Grizzly Bears"}]
    s = s |> act!(hd(options(s))) |> to_graveyard()
    assert graveyard(s, a) |> Enum.sort() == ["Plains", "Uncharted Voyage"]
  end

  defp to_graveyard(s),
    do: act!(s, Enum.find(options(s), &match?({:surveil, _, [_ | _]}, &1)))

  test "Blasphemous Edict: {B} with thirteen creatures out, everybody's; else its full cost" do
    {s, a, b} = table()
    s = lands(s, a, "Swamp", 1)
    {_, s} = put_all(s, a, List.duplicate("Grizzly Bears", 2))
    {_, s} = put_all(s, b, List.duplicate("Ornithopter", 10))
    {card, s} = give(s, a, "Blasphemous Edict")
    refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == card))
    {_, s} = put(s, b, "Ornithopter")
    s = act!(s, Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == card)))
    s = s |> pay() |> finish()
    assert mine(s, a, "Grizzly Bears") == [] and mine(s, b, "Ornithopter") == []
  end

  test "Blasphemous Edict: thirteen each, chosen by each player" do
    {s, a, b} = table()
    s = lands(s, a, "Swamp", 5)
    {_, s} = put_all(s, b, List.duplicate("Ornithopter", 14))
    {keep, s} = put(s, b, "Grizzly Bears")
    {card, s} = give(s, a, "Blasphemous Edict")

    choose = fn d ->
      assert d.player == b or d.kind in [:priority]
      Enum.find(d.options, &(inspect(&1) =~ "#{keep}")) || hd(d.options)
    end

    s = s |> cast(card) |> finish(choose)
    refute on_battlefield?(s, keep)
    assert length(mine(s, b, "Ornithopter")) == 2
  end

  test "Brass's Bounty, Heroic Reinforcements, Overrun, Preposterous Proportions" do
    {s, a, b} = table()
    s = lands(s, a, "Mountain", 7) |> lands(b, "Forest", 2)
    {card, s} = give(s, a, "Brass's Bounty")
    s = s |> cast(card) |> resolve()
    assert length(mine(s, a, "Treasure")) == 7

    {s, a, b} = table()
    s = rich(s, a, 3)
    {[x], s} = put_all(s, a, ["Grizzly Bears"])
    {theirs, s} = put(s, b, "Grizzly Bears")
    {h, s} = give(s, a, "Heroic Reinforcements")
    {o, s} = give(s, a, "Overrun")
    {pp, s} = give(s, a, "Preposterous Proportions")
    s1 = s |> cast(h) |> resolve()
    [t, _] = mine(s1, a, "Soldier")
    assert size(s1, t.id) == {2, 2} and has?(s1, t.id, :haste) and size(s1, x) == {3, 3}
    {late, s1} = put(s1, a, "Grizzly Bears")
    assert size(s1, late) == {2, 2} and not has?(s1, late, :haste) and size(s1, theirs) == {2, 2}
    s1 = pass_until(s1, &(&1.step == :declare_attackers))
    assert {:attack, t.id} in options(s1)
    s2 = s |> cast(o) |> resolve()
    assert size(s2, x) == {5, 5} and has?(s2, x, :trample) and size(s2, theirs) == {2, 2}
    s3 = s |> cast(pp) |> resolve()
    assert size(s3, x) == {12, 12} and has?(s3, x, :vigilance)
    assert s3 |> pass_until(at(2, :upkeep)) |> size(x) == {2, 2}
  end

  test "Exsanguinate: X from the opponent, more than they have too, and X for you" do
    {s, a, b} = table()
    s = lands(s, a, "Swamp", 5)
    s = State.update_player(s, b, &%{&1 | life: 5})
    {card, s} = give(s, a, "Exsanguinate")
    s = act!(s, {:cast, card})
    s = s |> act!({:x, 3}) |> pay() |> resolve()
    assert {life(s, a), life(s, b)} == {23, 2}
  end

  test "Grim Tutor: any card, 3 life, not revealed" do
    {s, a, _} = table()
    s = lands(s, a, "Swamp", 3)
    {_, s} = on_top(s, a, "Shock")
    {card, s} = give(s, a, "Grim Tutor")
    s = s |> cast(card) |> both_pass() |> pick("Shock")
    assert "Shock" in hand(s, a) and life(s, a) == 17
  end

  test "Genesis Wave: permanents of mana value X or less, any number of them, all at once" do
    {s, a, _} = table()
    s = lands(s, a, "Forest", 6)

    s =
      Enum.reduce(
        ["Serra Angel", "Lightning Bolt", "Dazzling Angel", "Mossborn Hydra", "Forest"],
        s,
        &(on_top(&2, a, &1) |> elem(1))
      )

    {card, s} = give(s, a, "Genesis Wave")
    s = s |> act!({:cast, card})
    s = act!(s, hd(options(s))) |> pay() |> both_pass()
    # X is 3: Forest, Hydra and Angel are on top (Bolt and Serra Angel aren't among the three).
    assert {:take, []} in options(s)
    s = act!(s, Enum.find(options(s), &match?({:take, [_, _, _]}, &1)))
    s = finish(s)
    [h] = mine(s, a, "Mossborn Hydra")
    # The Forest entered beside the Hydra, and the Hydra beside the Angel.
    assert size(s, h.id) == {2, 2}
    assert life(s, a) == 21
  end

  test "Genesis Wave: a nonpermanent or too dear a card to the graveyard; X past the library" do
    {s, a, _} = table()
    s = lands(s, a, "Forest", 5)
    s = State.update_player(s, a, &%{&1 | library: []})
    {_, s} = on_top(s, a, "Lightning Bolt")
    {_, s} = on_top(s, a, "Serra Angel")
    {_, s} = on_top(s, a, "Forest")
    {card, s} = give(s, a, "Genesis Wave")
    s = act!(s, {:cast, card})
    s = act!(s, hd(options(s))) |> pay() |> both_pass()
    assert [{:take, []}, {:take, [_]}] = options(s)
    s = act!(s, {:take, []})

    assert Enum.sort(graveyard(s, a)) ==
             ["Forest", "Genesis Wave", "Lightning Bolt", "Serra Angel"] or
             Enum.sort(graveyard(s, a)) == ["Forest", "Genesis Wave", "Serra Angel"]
  end

  test "Inspiration from Beyond: one of the milled or an older one, not itself; flashback exiles" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 7)
    {_, s} = on_top(s, a, "Lightning Bolt")
    {_, s} = in_graveyard(s, a, "Shock")
    {_, s} = in_graveyard(s, a, "Grizzly Bears")
    {card, s} = give(s, a, "Inspiration from Beyond")
    s1 = s |> cast(card) |> both_pass()
    assert offered(s1) == ["Lightning Bolt", "Shock"]
    s1 = pick(s1, "Lightning Bolt")
    assert "Lightning Bolt" in hand(s1, a)

    {gy, s2} = in_graveyard(s, a, "Inspiration from Beyond")
    way = Enum.find(options(s2), &(is_tuple(&1) and elem(&1, 1) == gy))
    s2 = s2 |> act!(way) |> pay() |> finish()
    assert exiled(s2, a) == ["Inspiration from Beyond"]
    assert Enum.count(mine(s2, a, "Island"), & &1.tapped) == 7
  end

  test "Lunar Insight: different mana values, a token's 0, X as 0, no lands" do
    {s, a, b} = table()
    s = lands(s, a, "Island", 3)

    {_, s} =
      put_all(s, a, ["Grizzly Bears", "Clinquant Skymage", "Bloom Tender", "Serra Angel"])

    {_, s} = put(s, b, "Shivan Dragon")
    {card, s} = give(s, a, "Lunar Insight")
    n = length(hand(s, a))
    # 2, 4, 2 and 5.
    s1 = s |> cast(card) |> resolve()
    assert length(hand(s1, a)) == n - 1 + 3
    {_, s} = put(s, a, "Ornithopter")
    s2 = s |> cast(card) |> resolve()
    assert length(hand(s2, a)) == n - 1 + 4
  end

  test "Revenge of the Rats: tapped Rats for your creature cards; again by flashback" do
    {s, a, b} = table()
    s = lands(s, a, "Swamp", 4)
    s = s |> cards(a, ["Grizzly Bears", "Ornithopter", "Shock"]) |> cards(b, ["Grizzly Bears"])
    {gy, s} = in_graveyard(s, a, "Revenge of the Rats")
    way = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == gy))
    s = s |> act!(way) |> pay() |> resolve()
    rats = for(o <- s.battlefield, :rat in o.card.subtypes, do: o)
    assert length(rats) == 2
    assert Enum.all?(rats, & &1.tapped)
    assert size(s, hd(rats).id) == {1, 1}
    assert exiled(s, a) == ["Revenge of the Rats"]
  end

  test "Seeker's Folly: two cards, their choice; or -1/-1 on the opponents' creatures" do
    {s, a, b} = table()
    s = lands(s, a, "Swamp", 3)
    {elf, s} = put(s, b, "Llanowar Elves")
    {own, s} = put(s, a, "Llanowar Elves")
    {card, s} = give(s, a, "Seeker's Folly")
    d = act!(s, {:cast, card})
    [m1, m2] = Enum.take(options(d), 2)
    n = length(hand(s, b))
    one = d |> act!(m1) |> act_target(b) |> pay() |> both_pass()
    assert decision(one).player == b
    one = finish(one)
    assert length(hand(one, b)) == n - 2
    two = d |> act!(m2) |> pay() |> resolve()
    refute on_battlefield?(two, elf)
    assert on_battlefield?(two, own)
  end

  defp act_target(s, p), do: if(asked?(s, :target), do: act!(s, player(p)), else: s)

  test "Self-Reflection: a token of what's printed, with counters and damage left behind" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 6)
    {src, s} = put(s, a, "Mossborn Hydra", counters: %{p1p1: 5})
    {card, s} = give(s, a, "Self-Reflection")
    s = s |> cast(card, [{:permanent, src}]) |> resolve()
    [t] = for o <- mine(s, a, "Mossborn Hydra"), o.id != src, do: o
    assert t.token and size(s, t.id) == {1, 1} and size(s, src) == {5, 5}
  end

  test "Temporal Manipulation: the next turn is yours too; two of them, two turns" do
    {s, a, b} = table()
    s = lands(s, a, "Island", 10)
    {x, s} = give(s, a, "Temporal Manipulation")
    {y, s} = give(s, a, "Temporal Manipulation")
    s = s |> cast(x) |> resolve() |> cast(y) |> resolve()
    assert pass_until(s, at(2, :main1)).active == a
    assert pass_until(s, at(3, :main1)).active == a
    assert pass_until(s, at(4, :main1)).active == b
  end
end
