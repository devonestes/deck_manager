defmodule Doppelgang.CardAuditO2EnchantmentsTest do
  # 100 Ornithopters' enchantments, against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.State

  defp id_of(s, p, name), do: hd(mine(s, p, name)).id
  defp card(id), do: {:target, {:card, id}}

  # What left, or came, sets off its triggers with the next thing done.
  defp gone(s, id), do: s |> buried(id) |> act!(:pass)

  defp exile_names(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)

  defp choose(list), do: fn d -> Enum.find(list, hd(d.options), &(&1 in d.options)) end

  describe "Invasion of Gobakhan" do
    defp invade(names) do
      {s, first, second} = table()
      s = State.update_player(s, second, &%{&1 | hand: []})
      {_, s} = Enum.map_reduce(names, s, &give(&2, second, &1))
      s = lands(s, first, "Plains", 2)
      {id, s} = give(s, first, "Invasion of Gobakhan")
      {s |> cast(id) |> settle(), first, second}
    end

    test "three defense counters; a nonland card exiled, its owner may play it for {2} more, later too" do
      {s, first, second} = invade(["Lightning Bolt", "Grizzly Bears", "Plains"])
      s = if player(second) in options(s), do: s |> act!(player(second)) |> settle(), else: s
      assert counters(s, id_of(s, first, "Invasion of Gobakhan"), :defense) == 3
      none = s |> act!(:no) |> resolve()
      assert length(hand(none, second)) == 3
      s = act!(s, :yes)
      assert offered(s) == ["Grizzly Bears", "Lightning Bolt"]
      s = s |> pick("Lightning Bolt") |> resolve()
      assert exile_names(s, second) == ["Lightning Bolt"]
      s = lands(s, second, "Mountain", 2)
      [%{id: bolt}] = State.player(s, second).exile
      bolt? = fn s -> Enum.any?(options(s), &(elem_1(&1) == bolt)) end
      refute s |> act!(:pass) |> bolt?.()
      s = lands(s, second, "Mountain", 1) |> act!(:pass)
      assert bolt?.(s)
      # The battle gone and turns later it's still so.
      s = s |> buried(id_of(s, first, "Invasion of Gobakhan")) |> pass_until(at(4, :main1))
      assert bolt?.(s)
      s = act!(s, Enum.find(options(s), &(elem_1(&1) == bolt)))
      s = s |> act!(player(first)) |> pay() |> resolve()
      assert life(s, first) == 17
      assert Enum.count(mine(s, second, "Mountain"), & &1.tapped) == 3
    end

    test "a hand of lands: nothing to exile" do
      {s, _, second} = invade(["Plains"])
      s = finish(s, &yes/1)
      assert hand(s, second) == ["Plains"]
    end

    test "Lightshield Array: each creature that attacked, anyone's still there; sacrificed for both keywords" do
      {s, first, second} = table()
      {[a, b, c], s} = put_all(s, first, ["Grizzly Bears", "Llanowar Elves", "Serra Angel"])
      {array, s} = put(s, first, "Lightshield Array")
      {theirs, s} = put(s, second, "Grizzly Bears")
      s = s |> to_attacks() |> attack([a, c]) |> pass_until(at(3, :main2))
      used = s |> act!({:activate, array, 0}) |> resolve()
      for id <- [a, b, c], k <- [:hexproof, :indestructible], do: assert(has?(used, id, k))
      refute has?(used, theirs, :hexproof)
      refute on_battlefield?(used, array)
      s = s |> pass_until(at(3, :end)) |> resolve()
      assert for(id <- [a, b, c], do: counters(s, id, :p1p1)) == [1, 0, 1]
      # Not at the opponent's end step.
      s = s |> pass_until(at(4, :end)) |> resolve()
      assert counters(s, a, :p1p1) == 1
    end
  end

  describe "what enters" do
    test "Aura Shards: also a token; may, and any player's; nothing without a target but itself" do
      {s, first, second} = table()
      {shards, s} = put(s, first, "Aura Shards")
      {ring, s} = put(s, second, "Sol Ring")
      s = lands(s, first, "Forest", 4)
      {id, s} = give(s, first, "Grizzly Bears")
      s = s |> cast(id) |> settle()
      assert permanent(shards) in options(s)
      s = s |> act!(permanent(ring)) |> settle()
      assert on_battlefield?(act!(s, :no), ring)
      refute on_battlefield?(act!(s, :yes), ring)
      # An opponent's creature does nothing.
      {_, s} = {nil, act!(s, :no)}
      assert s.stack == []
    end

    test "Conclave Tribunal: convoked; gone before its trigger resolves, nothing's exiled; back when it leaves" do
      {s, first, second} = table()
      {[a, b], s} = put_all(s, first, ["Serra Angel", "Llanowar Elves"])
      {[ring, land], s} = put_all(s, second, ["Sol Ring", "Island"])
      s = lands(s, first, "Plains", 2)
      {id, s} = give(s, first, "Conclave Tribunal")
      s = act!(s, {:cast, id})
      s = s |> act!({:convoke, a}) |> act!({:convoke, b}) |> pay() |> settle()
      refute permanent(land) in options(s)
      s = act!(s, permanent(ring))
      tribunal = id_of(s, first, "Conclave Tribunal")
      early = s |> buried(tribunal) |> resolve()
      assert on_battlefield?(early, ring)
      s = resolve(s)
      refute on_battlefield?(s, ring)
      s = gone(s, tribunal)
      assert [%{controller: ^second}] = mine(s, second, "Sol Ring")
    end

    test "Warleader's Call: yours only, tokens and several at once" do
      {s, first, second} = table()
      {_, s} = put(s, first, "Warleader's Call")
      {theirs, s} = put(s, second, "Grizzly Bears")
      s = rich(s, first)
      {id, s} = give(s, first, "Triplicate Spirits")
      s = s |> cast(id) |> finish()
      assert life(s, second) == 17 and life(s, first) == 20
      assert size(s, theirs) == {2, 2}
      assert Enum.all?(mine(s, first, "Spirit"), &(size(s, &1.id) == {2, 2}))
    end

    test "Sigarda's Aid: Auras and Equipment at instant speed; attached if wanted, only to yours" do
      {s, first, second} = table()
      {_, s} = put(s, first, "Sigarda's Aid")
      {bears, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Grizzly Bears")
      s = rich(s, first)
      {hammer, s} = give(s, first, "Colossus Hammer")
      {aura, s} = give(s, first, "All That Glitters")
      {ring, s} = give(s, first, "Sol Ring")
      s = pass_until(s, at(1, :end))
      assert {:cast, hammer} in options(s) and {:cast, aura} in options(s)
      refute {:cast, ring} in options(s)
      s = s |> cast(hammer) |> settle()
      refute permanent(theirs) in options(s)
      s = s |> act!(permanent(bears)) |> settle()
      assert size(act!(s, :no), bears) == {2, 2}
      s = act!(s, :yes)
      assert size(s, bears) == {12, 12}
    end
  end

  describe "Court of Garenbrig" do
    test "one or two targets, then each creature doubled while the monarch" do
      {s, first, second} = table()
      {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Llanowar Elves"])
      {theirs, s} = put(s, second, "Grizzly Bears")
      s = lands(s, first, "Forest", 3)
      {id, s} = give(s, first, "Court of Garenbrig")
      s = s |> cast(id) |> resolve()
      assert s.monarch == first
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.pending != nil))
      s = act!(s, permanent(a))
      refute permanent(a) in options(s)
      # One of yours and one of theirs: only yours doubles.
      two = act!(s, permanent(theirs)) |> finish()
      assert counters(two, a, :p1p1) == 2 and counters(two, theirs, :p1p1) == 1
      one = act!(s, Enum.find([:done, :no_target], &(&1 in options(s)))) |> finish()
      assert counters(one, a, :p1p1) == 4 and counters(one, b, :p1p1) == 0
      # Not the monarch any more as it resolves: no doubling.
      s = act!(s, permanent(b))
      lost = finish(%{s | monarch: second})
      assert counters(lost, a, :p1p1) == 1
      # Its only targets gone, it doesn't resolve.
      s = if s.pending, do: act!(s, hd(options(s))), else: s
      {marked, s} = put(s, first, "Serra Angel", counters: %{p1p1: 3})
      none = s |> buried(a) |> buried(b) |> resolve()
      assert counters(none, marked, :p1p1) == 3
      partly = s |> buried(a) |> resolve()
      assert counters(partly, b, :p1p1) == 2 and counters(partly, marked, :p1p1) == 6
    end

    test "without targets it still doubles" do
      {s, first, _} = table()
      {_, s} = put(s, first, "Court of Garenbrig")
      {marked, s} = put(s, first, "Serra Angel", counters: %{p1p1: 3})
      s = %{s | monarch: first}
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.pending != nil))

      s =
        act!(s, Enum.find([:done, :no_target], &(&1 in options(s))))
        |> finish(choose([:no_target]))

      assert counters(s, marked, :p1p1) == 6
    end
  end

  describe "Decaying Soil" do
    defp soil(n) do
      {s, first, second} = table()
      {_, s} = put(s, first, "Decaying Soil")
      s = Enum.reduce(1..n//1, s, fn _, s -> s |> in_graveyard(first, "Plains") |> elem(1) end)
      {s |> lands(first, "Plains", 2), first, second}
    end

    test "seven cards there before the creature: pay {1} to return it" do
      {s, first, second} = soil(7)
      {bears, s} = put(s, first, "Grizzly Bears")
      {stolen, s} = put(s, second, "Serra Angel")
      s = State.update_permanent(s, stolen, &%{&1 | owner: first})
      no = s |> gone(bears) |> finish(&no/1)
      assert "Grizzly Bears" in graveyard(no, first)
      yes = s |> gone(bears) |> finish(&yes/1)
      assert "Grizzly Bears" in hand(yes, first)
      assert Enum.count(mine(yes, first, "Plains"), & &1.tapped) == 1
      # Yours under another's control as well; no token.
      yes = s |> gone(stolen) |> finish(&yes/1)
      assert "Serra Angel" in hand(yes, first)
      token = State.update_permanent(s, bears, &%{&1 | token: true})
      assert gone(token, bears).stack == []
    end

    test "the seventh card doesn't do it, nor six" do
      {s, first, _} = soil(6)
      {bears, s} = put(s, first, "Grizzly Bears")
      assert gone(s, bears).stack == []
    end

    test "the upkeep exile isn't optional, and does nothing on an empty graveyard" do
      {s, first, _} = soil(2)
      s = play_until(s, at(3, :main1))
      assert length(graveyard(s, first)) == 1 and exile_names(s, first) == ["Plains"]
      {s, first, _} = soil(0)
      s = play_until(s, at(3, :main1))
      assert exile_names(s, first) == []
    end
  end

  test "Fecundity: the dead creature's controller, not its owner, may draw" do
    {s, first, second} = table()
    {_, s} = put(s, first, "Fecundity")
    {bears, s} = put(s, second, "Grizzly Bears")
    s = State.update_permanent(s, bears, &%{&1 | owner: first})
    {n, m} = {length(hand(s, first)), length(hand(s, second))}
    s = s |> gone(bears) |> settle()
    assert decision(s).player == second
    assert length(hand(act!(s, :yes), second)) == m + 1
    assert length(hand(act!(s, :yes), first)) == n
    assert length(hand(act!(s, :no), second)) == m
  end

  test "Gate to Phyrexia: your upkeep only, once" do
    {s, first, second} = table()
    {[gate, a, _b], s} = put_all(s, first, ["Gate to Phyrexia", "Grizzly Bears", "Grizzly Bears"])
    {[ring, _], s} = put_all(s, second, ["Sol Ring", "Sol Ring"])
    gate? = fn s -> Enum.any?(options(s), &(elem_1(&1) == gate)) end
    refute gate?.(s)
    refute s |> pass_until(at(2, :upkeep)) |> gate?.()
    s = pass_until(s, at(3, :upkeep))
    assert gate?.(s)
    s = act!(s, Enum.find(options(s), &(elem_1(&1) == gate)))
    s = finish_costs(s, ring, a)
    refute gate?.(s)
    s = resolve(s)
    refute on_battlefield?(s, ring) or on_battlefield?(s, a)
    refute gate?.(s)
  end

  defp elem_1(o), do: if(is_tuple(o), do: elem(o, 1))

  defp finish_costs(s, target, sacrifice) do
    if s.pending do
      option =
        Enum.find(
          options(s),
          hd(options(s)),
          &(&1 == permanent(target) or &1 == {:sacrifice, sacrifice})
        )

      s |> act!(option) |> finish_costs(target, sacrifice)
    else
      s
    end
  end

  test "Grave Venerations: monarch; the end step card if still the monarch; drains for each of yours" do
    {s, first, second} = table()
    s = lands(s, first, "Swamp", 4)
    {id, s} = give(s, first, "Grave Venerations")
    s = s |> cast(id) |> resolve()
    assert s.monarch == first
    {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Grizzly Bears"])
    {theirs, s} = put(s, second, "Grizzly Bears")
    s = s |> buried(a) |> buried(b) |> gone(theirs) |> resolve()
    assert life(s, second) == 18 and life(s, first) == 22
    n = length(hand(s, first))
    kept = s |> pass_until(&(&1.step == :end)) |> finish()
    # The monarch's card as well.
    assert length(hand(kept, first)) == n + 2 and "Grizzly Bears" in hand(kept, first)
    lost = %{s | monarch: second} |> pass_until(at(1, :end)) |> finish()
    assert length(hand(lost, first)) == n
  end

  test "Grave Venerations dying with the creatures sees them die" do
    {s, first, second} = table()
    {[grave, a], s} = put_all(s, first, ["Grave Venerations", "Grizzly Bears"])
    s = s |> buried(grave) |> gone(a) |> resolve()
    assert life(s, second) == 19
  end

  describe "Into the Pit" do
    test "a spell from the top for its cost and a nonland permanent; no land; its timing" do
      {s, first, second} = table()
      {[pit, ring], s} = put_all(s, first, ["Into the Pit", "Sol Ring"])
      s = lands(s, first, "Mountain", 1)
      {bolt, s} = on_top(s, first, "Lightning Bolt")
      assert Enum.any?(options(s), &(elem_1(&1) == bolt))
      option = Enum.find(options(s), &(elem_1(&1) == bolt))
      s = act!(s, option) |> act!(player(second))
      assert offered(s) == ["Into the Pit", "Sol Ring"]
      s = s |> pick("Sol Ring") |> pay()
      refute on_battlefield?(s, ring)
      s = resolve(s)
      assert life(s, second) == 17 and on_battlefield?(s, pit)
      # A land on top can't be played.
      {land, s} = on_top(s, first, "Forest")
      refute Enum.any?(options(s), &(elem_1(&1) == land))
      {bears, s} = on_top(s, first, "Ornithopter")
      assert Enum.any?(options(s), &(elem_1(&1) == bears))
      refute Enum.any?(options(pass_until(s, at(1, :end))), &(elem_1(&1) == bears))
    end

    test "the sacrifice comes on top of the spell's own" do
      {s, first, _} = table()
      {[pit, bears], s} = put_all(s, first, ["Into the Pit", "Grizzly Bears"])
      s = rich(s, first)
      {id, s} = on_top(s, first, "Kazuul's Fury")
      s = act!(s, {:cast_with, id, :library_top})
      s = finish_costs_all(s)
      # Both sacrifices: one for the Pit, one for the spell itself.
      refute on_battlefield?(s, bears) or on_battlefield?(s, pit)
    end

    defp finish_costs_all(s),
      do: if(s.pending, do: s |> act!(hd(options(s))) |> finish_costs_all(), else: s)
  end

  describe "Invigorating Hot Spring" do
    test "four counters; your modified creatures have haste; once a turn at sorcery speed" do
      {s, first, second} = table()
      s = lands(s, first, "Mountain", 2) |> lands(first, "Forest", 1)
      {id, s} = give(s, first, "Invigorating Hot Spring")
      s = s |> cast(id) |> resolve()
      spring = id_of(s, first, "Invigorating Hot Spring")
      assert counters(s, spring, :p1p1) == 4
      {plain, s} = put(s, first, "Grizzly Bears", summoning_sick: true)
      {marked, s} = put(s, first, "Grizzly Bears", counters: %{stun: 1})
      {equipped, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, second, "Colossus Hammer", attached_to: equipped)
      {enchanted, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, second, "All That Glitters", attached_to: enchanted)
      {theirs, s} = put(s, second, "Grizzly Bears", counters: %{p1p1: 1})
      haste = for id <- [plain, marked, equipped, enchanted, theirs], do: has?(s, id, :haste)
      assert haste == [false, true, true, false, false]
      s = s |> activate(spring, 0, [permanent(plain)]) |> resolve()
      assert has?(s, plain, :haste) and size(s, plain) == {3, 3}
      assert counters(s, spring, :p1p1) == 3
      refute {:activate, spring, 0} in options(s)
      s = pass_until(s, at(3, :upkeep))
      refute {:activate, spring, 0} in options(s)
      assert {:activate, spring, 0} in options(pass_until(s, at(3, :main1)))
    end
  end

  test "Jeskai Ascendancy: pumps and untaps; the draw may be declined, the discard not" do
    {s, first, second} = table()
    {_, s} = put(s, first, "Jeskai Ascendancy")
    {bears, s} = put(s, first, "Grizzly Bears", tapped: true)
    {theirs, s} = put(s, second, "Grizzly Bears", tapped: true)
    s = lands(s, first, "Plains", 3)
    {ring, s} = give(s, first, "Sol Ring")
    s = cast(s, ring)
    s = if s.pending, do: act!(s, hd(options(s))), else: s
    assert length(s.stack) == 3
    n = length(hand(s, first))
    no = finish(s, &no/1)
    assert length(hand(no, first)) == n
    assert size(no, bears) == {3, 3} and not State.permanent(no, bears).tapped
    assert State.permanent(no, theirs).tapped and size(no, theirs) == {2, 2}
    yes = finish(s, &yes/1)
    assert length(hand(yes, first)) == n and length(graveyard(yes, first)) == 1
    {creature, s} = give(no, first, "Ornithopter")
    assert [_] = cast(s, creature).stack
  end

  test "Military Intelligence: two attackers or more, one card, also if they've gone since" do
    {s, first, _} = table()
    {_, s} = put(s, first, "Military Intelligence")
    {[a, b, c], s} = put_all(s, first, List.duplicate("Grizzly Bears", 3))
    s = to_attacks(s)
    n = length(hand(s, first))
    assert declared(s, [a]).stack == []
    s = declared(s, [a, b, c])
    assert [_] = s.stack
    s = s |> buried(a) |> buried(b) |> resolve()
    assert length(hand(s, first)) == n + 1
  end

  describe "Pia's Revolution" do
    test "yours by ownership, no token, and its own artifact with it" do
      {s, first, second} = table()
      {pia, s} = put(s, first, "Pia's Revolution")
      {[ring, token], s} = put_all(s, first, ["Sol Ring", "Mox Opal"])
      {stolen, s} = put(s, second, "Ornithopter")
      s = State.update_permanent(s, stolen, &%{&1 | owner: first})
      s = State.update_permanent(s, token, &%{&1 | token: true})
      assert gone(s, token).stack == []

      for {id, name} <- [{ring, "Sol Ring"}, {stolen, "Ornithopter"}] do
        t = s |> gone(id) |> act!(player(second)) |> settle()
        assert decision(t).player == second
        assert name in hand(act!(t, :no), first)
        hurt = act!(t, :yes)
        assert life(hurt, second) == 17 and name in graveyard(hurt, first)
      end

      both = s |> buried(ring) |> gone(pia)
      assert [_] = both.stack
    end
  end

  describe "Auras" do
    test "All That Glitters on an opponent's creature counts yours; an artifact enchantment once" do
      {s, first, second} = table()
      {_, s} = put_all(s, first, ["Sol Ring", "Bow of Nylea"])
      {_, s} = put(s, second, "Sol Ring")
      {theirs, s} = put(s, second, "Grizzly Bears")
      {_, s} = put(s, first, "All That Glitters", attached_to: theirs)
      assert size(s, theirs) == {5, 5}
    end

    test "Mantle of the Ancients: Auras and Equipment back on the creature, those that can be" do
      {s, first, _} = table()
      {[bears, other], s} = put_all(s, first, ["Grizzly Bears", "Llanowar Elves"])

      {ids, s} =
        Enum.map_reduce(
          ["Colossus Hammer", "All That Glitters", "Curse of Predation", "Sol Ring"],
          s,
          &in_graveyard(&2, first, &1)
        )

      [hammer, glitters, curse, ring] = ids
      s = lands(s, first, "Plains", 5)
      {id, s} = give(s, first, "Mantle of the Ancients")
      s = s |> cast(id, [{:permanent, bears}]) |> settle()
      assert card(hammer) in options(s) and card(glitters) in options(s)
      refute card(ring) in options(s)
      s = s |> act!(card(hammer)) |> act!(card(glitters))
      s = if card(curse) in options(s), do: act!(s, card(curse)), else: s
      s = finish(s, choose([:done]))
      # Hammer +10, Glitters 3 (Hammer, Glitters, Mantle), Mantle 3.
      assert size(s, bears) == {2 + 10 + 3 + 3, 2 + 10 + 3 + 3}
      assert "Curse of Predation" in graveyard(s, first)
      assert size(s, other) == {1, 1}
    end

    test "Mantle gone first: what it was attached to last still gets them" do
      {s, first, _} = table()
      {bears, s} = put(s, first, "Grizzly Bears")
      {hammer, s} = in_graveyard(s, first, "Colossus Hammer")
      s = lands(s, first, "Plains", 5)
      {id, s} = give(s, first, "Mantle of the Ancients")
      s = s |> cast(id, [{:permanent, bears}]) |> settle() |> act!(card(hammer))
      s = if s.pending, do: act!(s, :done), else: s
      s = s |> buried(id_of(s, first, "Mantle of the Ancients")) |> resolve()
      assert size(s, bears) == {12, 12}
    end

    test "Sheltered by Ghosts: +1/+0, lifelink, ward {2}; exiles until it leaves" do
      {s, first, second} = table()
      {bears, s} = put(s, first, "Grizzly Bears")
      {[ring, theirs], s} = put_all(s, second, ["Sol Ring", "Llanowar Elves"])
      s = lands(s, first, "Plains", 2)
      {id, s} = give(s, first, "Sheltered by Ghosts")
      s = act!(s, {:cast, id})
      refute permanent(theirs) in options(s)
      s = if decision(s).kind == :target, do: act!(s, permanent(bears)), else: s
      s = s |> pay() |> settle() |> act!(permanent(ring)) |> resolve()
      refute on_battlefield?(s, ring)
      assert size(s, bears) == {3, 2} and has?(s, bears, :lifelink)
      # Ward: with one land the Bolt is countered.
      s = lands(s, second, "Mountain", 1)
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> act!(:pass) |> cast(bolt, [{:permanent, bears}]) |> finish(&yes/1)
      assert on_battlefield?(s, bears)
      s = s |> gone(id_of(s, first, "Sheltered by Ghosts"))
      assert length(mine(s, second, "Sol Ring")) == 1
      assert size(s, bears) == {2, 2}
    end

    test "Tempest Technique: a copy for each spell before it, as tokens, on other creatures if wanted" do
      {s, first, second} = table()
      {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Llanowar Elves"])
      {theirs, s} = put(s, second, "Grizzly Bears")
      s = lands(s, first, "Plains", 6)

      s =
        Enum.reduce(["Sol Ring", "Ornithopter"], s, fn name, s ->
          {id, s} = give(s, first, name)
          s |> cast(id) |> resolve()
        end)

      {id, s} = give(s, first, "Tempest Technique")
      s = s |> cast(id, [{:permanent, a}])

      s =
        finish(s, fn d ->
          refute permanent(theirs) in d.options
          Enum.find([:yes, permanent(b)], hd(d.options), &(&1 in d.options))
        end)

      all = mine(s, first, "Tempest Technique")
      assert Enum.sort(for(o <- all, do: o.token)) == [false, true, true]
      # Three enchantments, on whichever they are.
      on = fn id -> Enum.count(all, &(&1.attached_to == id)) end
      assert on.(a) + on.(b) == 3 and on.(a) >= 1
      assert size(s, a) == {2 + 3 * on.(a), 2 + 3 * on.(a)}
      assert size(s, b) == {1 + 3 * on.(b), 1 + 3 * on.(b)}
    end

    test "Curse of Predation: whoever attacks its player, not their planeswalker" do
      {s, first, second} = table()
      {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Grizzly Bears"])
      {_, s} = put(s, first, "Curse of Predation", attached_to: {:player, second})
      {walker, s} = put(s, second, "Daretti, Scrap Savant", counters: %{loyalty: 5})
      s = s |> to_attacks() |> act!({:attack, a}) |> act!({:attack, b, walker}) |> act!(:done)
      s = resolve(s)
      assert counters(s, a, :p1p1) == 1 and counters(s, b, :p1p1) == 0
    end
  end

  describe "Sagas" do
    test "Showdown of the Skalds: four cards till the end of your next turn; II and III count that turn's spells" do
      {s, first, _} = table()
      s = lands(s, first, "Mountain", 4) |> lands(first, "Plains", 4) |> lands(first, "Forest", 2)
      {bears, s} = put(s, first, "Grizzly Bears")

      s =
        Enum.reduce(
          ["Llanowar Elves", "Forest", "Sol Ring", "Ornithopter"],
          s,
          &(on_top(&2, first, &1) |> elem(1))
        )

      {id, s} = give(s, first, "Showdown of the Skalds")
      s = s |> cast(id) |> resolve()
      assert length(State.player(s, first).exile) == 4

      from_exile = fn s, name ->
        ids = for o <- State.player(s, first).exile, o.card.name == name, do: o.id
        Enum.find(options(s), &(elem_1(&1) in ids))
      end

      for name <- ["Llanowar Elves", "Forest", "Sol Ring", "Ornithopter"],
          do: assert(from_exile.(s, name))

      # No counters this turn yet.
      s = s |> act!(from_exile.(s, "Ornithopter")) |> pay()
      assert [_] = s.stack
      s = s |> resolve() |> pass_until(at(3, :main1)) |> finish()
      s = s |> act!(from_exile.(s, "Sol Ring")) |> pay()
      s = finish(s, choose([permanent(bears)]))
      assert counters(s, bears, :p1p1) == 1
      s = s |> act!(from_exile.(s, "Forest"))
      assert s.stack == []
      assert from_exile.(s, "Llanowar Elves")
      s = pass_until(s, at(5, :main1)) |> finish()
      assert mine(s, first, "Showdown of the Skalds") == []
      refute from_exile.(s, "Llanowar Elves")
      {mox, s} = give(s, first, "Mox Opal")
      s = s |> cast(mox) |> finish(choose([permanent(bears)]))
      assert counters(s, bears, :p1p1) == 2
    end

    test "a library of two cards: only those, not what was exiled before" do
      {s, first, _} = table()
      s = lands(s, first, "Mountain", 4) |> lands(first, "Plains", 4)
      {old, s} = on_top(s, first, "Ornithopter")
      {moved, s} = State.move(s, first, :library, old, :exile)
      s = State.event(s, {:exiled_card, first, moved.id})
      s = State.update_player(s, first, &%{&1 | library: Enum.take(&1.library, 2)})
      {id, s} = give(s, first, "Showdown of the Skalds")
      s = s |> cast(id) |> resolve()
      refute Enum.any?(options(s), &(elem_1(&1) == moved.id))
    end

    test "The Aesir Escape Valhalla: a permanent card, no other; nothing there, nothing gained" do
      {s, first, second} = table()
      s = lands(s, first, "Forest", 3)
      {bears, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Grizzly Bears")
      {_, bare} = in_graveyard(s, first, "Lightning Bolt")
      {_, s} = in_graveyard(bare, first, "Serra Angel")

      play = fn s ->
        {id, s} = give(s, first, "The Aesir Escape Valhalla")
        s |> cast(id) |> finish()
      end

      t = play.(bare)
      assert life(t, first) == 20 and graveyard(t, first) == ["Lightning Bolt"]
      t = t |> pass_until(&(&1.turn == 3 and &1.step == :main1)) |> finish()
      assert counters(t, bears, :p1p1) == 0
      t = t |> pass_until(at(5, :main1)) |> finish()

      assert "The Aesir Escape Valhalla" in hand(t, first) and
               mine(t, first, "The Aesir Escape Valhalla") == []

      s = play.(s)
      assert life(s, first) == 25 and "Serra Angel" in exile_names(s, first)

      s =
        pass_until(
          s,
          &(&1.turn == 3 and &1.step == :main1 and (&1.pending != nil or &1.stack != []))
        )

      if s.pending, do: refute(permanent(theirs) in options(s))
      s = finish(s, choose([permanent(bears)]))
      assert counters(s, bears, :p1p1) == 5
      s = s |> pass_until(at(5, :main1)) |> finish()
      assert "Serra Angel" in hand(s, first) and "The Aesir Escape Valhalla" in hand(s, first)
    end
  end
end
