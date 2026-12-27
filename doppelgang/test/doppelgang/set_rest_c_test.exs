defmodule Doppelgang.SetRestCTest do
  @moduledoc "The last cards of the sets: Secrets of Strixhaven and shields against a source, played out."
  use ExUnit.Case, async: true

  @moduletag timeout: 20_000

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.State

  defp exile_ids(s, p, name),
    do: for(o <- State.player(s, p).exile, o.card.name == name, do: o.id)

  defp only(s, me, n), do: State.update_player(s, me, &%{&1 | mana: n})

  test "Angel's Grace: 1 life left, and nobody loses or wins" do
    {s, me, them, _} = ready()
    s = play(s, me, "Angel's Grace")
    s = State.update_player(s, me, &%{&1 | life: 2})
    s = play(s, me, "Lightning Strike", [at_player(me)])
    assert life(s, me) == 1
    s = play(s, me, "Shock", [at_player(me)])
    assert life(s, me) == 1
    s = Doppelgang.Events.apply(s, {:lose_life, me, 5}) |> Doppelgang.Turn.give_priority(me)
    assert life(s, me) == -4
    assert s.result == nil
    s = onward(s, &(&1.result != nil))
    assert s.result.winner == them
  end

  test "Bring to Light: as dear as the colours spent" do
    {s, me, _, _} = ready([], 0)
    s = library(s, me, ["Serra Angel", "Grizzly Bears", "Colossal Dreadmaw", "Forest"])
    s = only(s, me, %{G: 1, U: 4})
    {id, s} = give(s, me, "Bring to Light")
    s = act!(s, {:cast, id})
    s = asked(s, :search)
    assert Enum.map(decision(s).context.found, & &1.card.name) == ["Grizzly Bears"]
    s = choosing(s)
    assert [_] = mine(s, me, "Grizzly Bears")
  end

  test "Choreographed Sparks: a creature spell's copy lasts a turn" do
    {s, me, _, _} = ready([], 4)
    {bear, s} = give(s, me, "Grizzly Bears")
    s = s |> act!({:cast, bear}) |> pay()
    {sparks, s} = give(s, me, "Choreographed Sparks")
    {fury, s} = give(s, me, "Dualcaster Mage")
    s = s |> act!({:cast, sparks}) |> pay_with([{:modes, [1]}])
    top = hd(s.stack).id
    # It can't be copied.
    s = s |> act!({:cast, fury}) |> choosing([{:target, {:spell, top}}])
    assert [a, b] = Enum.sort_by(mine(s, me, "Grizzly Bears"), & &1.token)
    assert not a.token and b.token
    assert has?(s, b.id, :haste)
    s = to_end(s)
    assert [%{token: false}] = mine(s, me, "Grizzly Bears")
  end

  test "Crackle with Power: five times X to each of up to X" do
    {s, me, them, _} = ready()
    {[bear], s} = put_all(s, them, ["Serra Angel"])
    s = play(s, me, "Crackle with Power", [{:x, 2}, at_player(them), at_permanent(bear)])
    assert life(s, them) == 10
    refute on_battlefield?(s, bear)
  end

  test "Culling Ritual: a mana of either colour for each" do
    {s, me, them, _} = ready(["Grizzly Bears", "Colossal Dreadmaw"], 1)
    {_, s} = put_all(s, them, ["Bonesplitter", "Darksteel Ingot"] |> Enum.take(1))
    {id, s} = give(s, me, "Culling Ritual")
    s = act!(s, {:cast, id})
    s = asked(s, :choose_quality)
    s = act!(s, {:choose, :B})
    s = act!(s, {:choose, :G})
    assert %{B: 1, G: 1} = State.player(s, me).mana
    assert [_] = mine(s, me, "Colossal Dreadmaw")
  end

  describe "a source of your choice (615.7, 609.7)" do
    test "Deflecting Palm turns the blow back at once" do
      {s, me, them, _} = ready()
      {[bear, other], s} = put_all(s, them, ["Colossal Dreadmaw", "Grizzly Bears"])
      s = next_turn(s, them) |> pass_until(at(2, :declare_attackers)) |> attack([bear, other])
      {palm, s} = give(s, me, "Deflecting Palm")
      s = act!(s, :pass)
      s = act!(s, {:cast, palm})
      s = asked(s, :choose_source)
      assert hd(options(s)) in [{:choose, bear}, {:choose, other}]
      s = choosing(s, [{:choose, bear}])
      s = onward(s, &(&1.step == :main2))
      assert life(s, me) == 18
      assert life(s, them) == 14
    end

    test "New Way Forward: a trigger, with cards" do
      {s, me, them, _} = ready()
      s = s |> rich(them) |> next_turn(them)
      {bolt, s} = give(s, them, "Lightning Strike")
      s = s |> act!({:cast, bolt}) |> pay_with([at_player(me)])
      s = act!(s, :pass)
      {way, s} = give(s, me, "New Way Forward")
      spell = hd(s.stack).id
      n = length(hand(s, me))
      s = s |> act!({:cast, way}) |> choosing([{:choose, spell}])
      assert life(s, me) == 20
      assert life(s, them) == 17
      assert length(hand(s, me)) == n - 1 + 3
    end

    test "Comeuppance: creatures and spells alike" do
      {s, me, them, _} = ready()
      {[bear], s} = put_all(s, them, ["Grizzly Bears"])
      s = s |> rich(them) |> next_turn(them)
      s = act!(s, :pass)
      {comeuppance, s} = give(s, me, "Comeuppance")
      s = if decision(s).player == me, do: s, else: pass_until(s, &(&1.priority == me))
      s = s |> act!({:cast, comeuppance}) |> choosing()
      s = pass_until(s, at(2, :declare_attackers)) |> attack([bear])
      s = onward(s, &(&1.step == :main2))
      assert life(s, me) == 20
      refute on_battlefield?(s, bear)
      s = play(s, them, "Shock", [at_player(me)])
      assert {life(s, me), life(s, them)} == {20, 18}
    end
  end

  test "Dina's Guidance: hand or graveyard" do
    for to <- [:hand, :graveyard] do
      {s, me, _, _} = ready()
      s = library(s, me, ["Serra Angel", "Forest"])
      s = play(s, me, "Dina's Guidance", [{:choose, to}])
      assert Enum.any?(Map.fetch!(State.player(s, me), to), &(&1.card.name == "Serra Angel"))
    end
  end

  test "Improvisation Capstone casts what it exiles, and comes back" do
    {s, me, them, _} = ready()

    s =
      library(s, me, ["Shock", "Forest", "Grizzly Bears", "Shock", "Forest", "Forest", "Forest"])

    s = play(s, me, "Improvisation Capstone", [at_player(them)])
    assert life(s, them) == 16
    assert [_] = mine(s, me, "Grizzly Bears")
    assert "Improvisation Capstone" in exiled(s, me)
  end

  test "Jeska's Will: red for their hand, or three cards" do
    {s, me, them, _} = ready([], 1)
    s = Enum.reduce(1..3, s, fn _, s -> s |> give(them, "Forest") |> elem(1) end)
    {will, s} = give(s, me, "Jeska's Will")
    s = act!(s, {:cast, will})
    assert options(s) == [{:modes, [0]}, {:modes, [1]}]
    s = choosing(s, [{:modes, [0]}, at_player(them)])
    assert %{R: 3} = State.player(s, me).mana
  end

  test "Living End: the dead for the living" do
    {s, me, them, [bear]} = ready(["Grizzly Bears"])
    {[lions], s} = put_all(s, them, ["Savannah Lions"])
    {_, s} = in_graveyard(s, me, "Serra Angel")
    {_, s} = in_graveyard(s, them, "Colossal Dreadmaw")
    {end_, s} = give(s, me, "Living End")
    refute {:cast, end_} in options(s)
    assert {:suspend, end_} in options(s)
    s = s |> act!({:suspend, end_}) |> pay()
    s = Enum.reduce(1..3, s, fn _, s -> next_turn(s, me) end)
    refute on_battlefield?(s, bear) or on_battlefield?(s, lions)
    assert [_] = mine(s, me, "Serra Angel")
    assert [_] = mine(s, them, "Colossal Dreadmaw")
    assert in_yard(s, me, "Grizzly Bears")
  end

  test "Lorehold: the first instant or sorcery drawn for {2}" do
    {s, me, them, _} = ready(["Lorehold, the Historian"], 0)
    s = library(s, me, ["Lightning Strike", "Forest", "Forest"])
    s = s |> lands(me, "Island", 2)
    s = onward(s, &(&1.turn == 3 and &1.step == :main1), [:reveal, at_player(them)])
    assert life(s, them) == 17
    # Their upkeep: a card for a card.
    {_, s} = give(s, me, "Forest")
    n = length(hand(s, me))
    s = onward(s, &(&1.turn == 4 and &1.step == :draw))
    assert length(hand(s, me)) == n
    assert in_yard(s, me, "Forest")
  end

  test "Moseo: what cost no more than the life gained" do
    {s, me, _, [_]} = ready(["Moseo, Vein's New Dean"])
    {_, s} = in_graveyard(s, me, "Serra Angel")
    {_, s} = in_graveyard(s, me, "Grizzly Bears")
    s = Doppelgang.Events.apply(s, {:gain_life, me, 3})
    s = to_end(s)
    assert [_] = mine(s, me, "Grizzly Bears")
    assert mine(s, me, "Serra Angel") == []
  end

  test "Pox Plague: half of everything" do
    {s, me, them, _} = ready([], 1)
    s = s |> lands(me, "Swamp", 5) |> lands(them, "Forest", 3)
    s = Enum.reduce(1..5, s, fn _, s -> s |> give(them, "Forest") |> elem(1) end)
    s = State.update_player(s, them, &%{&1 | life: 7})
    s = play(s, me, "Pox Plague")
    assert {life(s, me), life(s, them)} == {10, 4}
    assert length(hand(s, them)) == 3
    assert length(for(o <- s.battlefield, o.controller == them, do: o)) == 2
    assert length(for(o <- s.battlefield, o.controller == me, do: o)) == 5
  end

  test "Ral Zarek: discards, and turns skipped" do
    {s, me, them, [ral]} = ready(["Ral Zarek, Guest Lecturer"])
    s = with_counters(s, ral, :loyalty, 9)
    {_, s} = give(s, me, "Forest")
    {_, s} = give(s, them, "Forest")
    s1 = s |> act!({:activate, ral, 1}) |> choosing([at_player(them), at_player(me)])
    assert {hand(s1, me), hand(s1, them)} == {[], []}
    s2 = s |> act!({:activate, ral, 1}) |> choosing([at_player(them), :no_target])
    assert {length(hand(s2, me)), hand(s2, them)} == {1, []}

    s = s |> act!({:activate, ral, 3}) |> choosing([at_player(them)])
    heads = Enum.count(s.events, &match?({:coin_flip, _, :won}, &1))
    assert Enum.count(s.events, &match?({:coin_flip, _, _}, &1)) == 5
    s = onward(s, &(&1.active == them and &1.step == :main1))
    # One turn of mine for each turn skipped.
    assert s.turn == 2 + heads
  end

  test "Return the Favor copies an ability, or points a spell elsewhere" do
    {s, me, them, [tim]} = ready(["Prodigal Sorcerer"])
    s = s |> act!({:activate, tim, 0}) |> act!(at_player(them))
    ability = hd(s.stack).id
    {favor, s} = give(s, me, "Return the Favor")

    s =
      s
      |> act!({:cast, favor})
      |> choosing([{:modes, [0]}, {:target, {:spell, ability}}, at_player(them)])

    assert life(s, them) == 18

    {s, me, them, _} = ready()
    s = s |> rich(them) |> next_turn(them)
    {shock, s} = give(s, them, "Shock")
    s = s |> act!({:cast, shock}) |> pay_with([at_player(me)]) |> act!(:pass)
    spell = hd(s.stack).id
    {favor, s} = give(s, me, "Return the Favor")

    s =
      s
      |> act!({:cast, favor})
      |> choosing([{:modes, [1]}, {:target, {:spell, spell}}, at_player(them)])

    assert {life(s, me), life(s, them)} == {20, 18}
  end

  test "Silverquill: a creature for a copy" do
    {s, me, them, [_, bear, wall]} =
      ready(["Silverquill, the Disputant", "Grizzly Bears", "Ornithopter"])

    {shock, s} = give(s, me, "Shock")
    s = act!(s, {:cast, shock})
    assert decision(s).kind == :copy_for
    s = s |> act!(:copy) |> act!(at_player(them))
    assert decision(s).kind == :sacrifice
    refute {:sacrifice, wall} in options(s)
    s = choosing(s, [{:sacrifice, bear}, at_player(them)])
    refute on_battlefield?(s, bear)
    assert life(s, them) == 16
    s = play(s, me, "Shock", [:no_copy, at_player(them)])
    assert life(s, them) == 14
  end

  test "Slumbering Trudge: the more paid, the sooner awake" do
    for {x, stun, tapped?} <- [{0, 3, true}, {2, 1, true}, {4, 0, false}] do
      {s, me, _, _} = ready()
      s = play(s, me, "Slumbering Trudge", [{:x, x}])
      [o] = mine(s, me, "Slumbering Trudge")
      assert {counters(s, o.id, :stun), o.tapped} == {stun, tapped?}
    end
  end

  test "Smallpox: one of everything" do
    {s, me, them, _} = ready(["Grizzly Bears"], 1)
    {_, s} = put_all(s, them, ["Savannah Lions", "Forest"])
    {_, s} = give(s, them, "Forest")
    s = lands(s, me, "Swamp", 1)
    s = play(s, me, "Smallpox")
    assert {life(s, me), life(s, them)} == {19, 19}
    assert hand(s, them) == []
    assert for(o <- s.battlefield, o.controller == them, do: o) == []
    assert mine(s, me, "Grizzly Bears") == []
    assert length(for(o <- s.battlefield, o.controller == me, do: o)) == 5
  end

  test "Suspend Aggression: each owner may play their card" do
    {s, me, them, _} = ready()
    {[bear], s} = put_all(s, them, ["Grizzly Bears"])
    s = s |> lands(them, "Forest", 2) |> library(me, ["Shock", "Forest", "Forest", "Forest"])
    s = play(s, me, "Suspend Aggression", [at_permanent(bear)])
    [shock] = exile_ids(s, me, "Shock")
    [bears] = exile_ids(s, them, "Grizzly Bears")
    assert {:cast_with, shock, :may_play} in options(s)
    s = next_turn(s, them)
    assert {:cast_with, bears, :may_play} in options(s)
    s = next_turn(s, me)
    assert {:cast_with, shock, :may_play} in options(s)
    s = next_turn(s, me)
    refute {:cast_with, shock, :may_play} in options(s)
  end

  test "Veil of Summer: a card, and nothing blue or black" do
    {s, me, them, [bear]} = ready(["Grizzly Bears"])
    s = s |> rich(them) |> next_turn(them)
    s = play(s, them, "Divination")
    s = pass_until(s, &(&1.priority == me))
    n = length(hand(s, me))
    s = play(s, me, "Veil of Summer")
    assert length(hand(s, me)) == n + 1
    s = pass_until(s, &(&1.priority == them and &1.stack == []))
    {capsize, s} = give(s, them, "Capsize")
    refute at_permanent(bear) in after_cast(s, capsize)
    {shock, s} = give(s, them, "Shock")
    assert at_permanent(bear) in options(act!(s, {:cast, shock}))
    assert at_player(me) in options(act!(s, {:cast, shock}))
    {coerce, s} = give(s, them, "Duress")
    refute {:cast, coerce} in options(s)

    # Nor are its caster's spells countered.
    s = pass_until(s, &(&1.priority == me))
    {strike, s} = give(s, me, "Lightning Strike")
    s = s |> act!({:cast, strike}) |> pay_with([at_player(them)]) |> act!(:pass)
    {counter, s} = give(s, them, "Counterspell")
    s = s |> act!({:cast, counter}) |> choosing()
    assert life(s, them) == 17
  end

  test "Zaffai: one of the hand for nothing, each of your turns" do
    {s, me, them, [_]} = ready(["Zaffai and the Tempests"], 0)
    {a, s} = give(s, me, "Lightning Strike")
    {b, s} = give(s, me, "Lightning Strike")
    {bear, s} = give(s, me, "Grizzly Bears")
    free = fn s, id -> for({:cast_with, ^id, _} = o <- options(s), do: o) end
    assert free.(s, bear) == []
    [way] = free.(s, a)
    s = s |> act!(way) |> choosing([at_player(them)])
    assert life(s, them) == 17
    assert free.(s, b) == []
    s = pass_until(s, &(&1.active == them and &1.priority == me))
    assert free.(s, b) == []
    s = next_turn(s, me)
    assert free.(s, b) != []
  end

  test "Codie: no permanents, but a spell for a spell" do
    {s, me, them, [codie]} = ready(["Codie, Vociferous Codex"], 1)
    s = library(s, me, ["Forest", "Grizzly Bears", "Lightning Strike", "Shock", "Forest"])
    s = State.update_permanent(s, codie, &%{&1 | summoning_sick: false})
    {bear, s} = give(s, me, "Grizzly Bears")
    refute {:cast, bear} in options(s)
    {strike, s} = give(s, me, "Lightning Strike")

    s =
      Enum.reduce(1..5, s, fn _, s ->
        act!(s, Enum.find(options(s), &(match?({:activate, _, _}, &1) and elem(&1, 1) != codie)))
      end)

    s = act!(s, Enum.find(options(s), &match?({:activate, ^codie, _}, &1)))
    s = s |> act!({:cast, strike}) |> choosing([at_player(them)])
    [shock] = exile_ids(s, me, "Shock")
    assert length(State.player(s, me).library) == 4
    s = s |> act!({:cast_with, shock, :may_cast}) |> choosing([at_player(them)])
    assert life(s, them) == 15
  end

  test "Library of Leng asks where a card discarded to an effect goes" do
    for {to, there?} <- [{:library_top, true}, {:graveyard, false}] do
      {s, me, _, [_, looter]} = ready(["Library of Leng", "Merfolk Looter"])
      s = State.update_permanent(s, looter, &%{&1 | summoning_sick: false})
      s = library(s, me, ["Shock", "Forest"])
      {bears, s} = give(s, me, "Grizzly Bears")
      s = s |> act!({:activate, looter, 0}) |> choosing([{:discard, bears}, to])
      assert hand(s, me) == ["Shock"]
      assert hd(State.player(s, me).library).card.name == "Grizzly Bears" == there?
      assert is_integer(in_yard(s, me, "Grizzly Bears")) == not there?
      assert Enum.any?(s.events, &match?({:discard, ^me, "Grizzly Bears", _}, &1))
    end
  end

  test "Sylvan Library, a card kept for 4 life and one put back" do
    {s, me, _, [_]} = ready(["Sylvan Library"])
    {old, s} = give(s, me, "Colossal Dreadmaw")
    s = library(s, me, ["Shock", "Forest", "Swamp", "Island"])
    s = asked(s, :keep_drawn)
    ids = for {:put_back, id} <- options(s), do: id
    assert length(ids) == 3 and old not in ids
    [a, b, _] = ids
    s = s |> act!({:pay_for, a}) |> act!({:put_back, b})
    s = onward(s, &(&1.step == :main1))
    assert life(s, me) == 16
    assert length(hand(s, me)) == 3
    assert length(State.player(s, me).library) == 2
  end

  defp after_cast(s, id) do
    s = act!(s, {:cast, id})
    s = if :no_buyback in options(s), do: act!(s, :no_buyback), else: s
    options(s)
  end

  test "a miracle isn't offered for a spell whose only target would be its own trigger" do
    {s, me, them, _} = ready(["Lorehold, the Historian"])
    s = library(s, me, ["Return the Favor", "Forest", "Forest"])
    s = s |> next_turn(them) |> onward(&(&1.turn > s.turn + 1 and &1.step == :main1))
    assert "Return the Favor" in hand(s, me)
    refute Enum.any?(State.this_turn(s), &match?({:cast, _, _, _}, &1))
  end

  test "what's tapped for a spell may still be sacrificed for it" do
    {s, me, _, [silverquill, a, b]} =
      ready(["Silverquill, the Disputant", "Grizzly Bears", "Grizzly Bears"])

    {project, s} = in_graveyard(s, me, "Group Project")
    s = s |> act!({:flashback, project}) |> choosing([:copy, {:sacrifice, a}, {:tap, b}])
    assert length(tokens(s, me, :spirit)) == 2
    assert State.permanent(s, a) == nil
    assert State.permanent(s, silverquill).tapped and State.permanent(s, b).tapped
  end
end
