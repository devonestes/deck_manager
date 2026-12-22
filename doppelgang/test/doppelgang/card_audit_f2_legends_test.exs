defmodule Doppelgang.CardAuditF2LegendsTest do
  # Foundations' legendary creatures, held against their official text.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  import Doppelgang.CardAudit,
    only: [buried: 2, permanent: 1, player: 1, both_pass: 1, play_until: 2]

  alias Doppelgang.{Characteristics, State}

  defp subtypes(s, id), do: Enum.sort(Characteristics.subtypes(s, State.permanent(s, id)))
  defp card(id), do: {:target, {:card, id}}

  defp cast_now(s, p, name, choices \\ []) do
    s = rich(s, p)
    {card, s} = give(s, p, name)
    cast_choosing(s, card, choices)
  end

  defp from_graveyard(s, id),
    do: for(o <- options(s), o != :pass, inspect(o) =~ ~r/\b#{id}\b/, do: o)

  test "Loot: two lands a turn; a creature by your lands, X is 0, or none" do
    {s, first, _} = table()
    {loot, s} = put(s, first, "Loot, Exuberant Explorer")
    s = lands(s, first, "Forest", 6)
    lands = for {:play_land, id} <- options(s), do: id
    [a, b | _] = lands
    s = s |> act!({:play_land, a}) |> act!({:play_land, b})
    refute Enum.any?(options(s), &match?({:play_land, _}, &1))

    names = [
      "Boltwave",
      "Rune-Scarred Demon",
      "Progenitus",
      "Wildwood Scourge",
      "Forest",
      "Healer's Hawk",
      "Grizzly Bears"
    ]

    s = Enum.reduce(Enum.reverse(names), s, fn n, s -> s |> on_top(first, n) |> elem(1) end)
    s = s |> activate(loot, 0) |> resolve()
    # 8 lands: the Demon (7), the Scourge and the Hawk; not Progenitus (10) nor the seventh.
    takes = for {:take, [_]} = o <- options(s), do: o
    assert length(takes) == 3
    assert {:take, []} in options(s)
    s = act!(s, hd(takes))
    assert length(mine(s, first, "Rune-Scarred Demon") ++ mine(s, first, "Healer's Hawk")) == 1
    assert hd(State.player(s, first).library).card.name == "Grizzly Bears"
  end

  test "Kykar: a Spirit, or another creature away until the next end step, to its owner" do
    {s, first, second} = table()
    {kykar, s} = put(s, first, "Kykar, Zephyr Awakener")
    {dog, s} = put(s, first, "Slumbering Cerberus", counters: %{p1p1: 1})
    s = State.update_permanent(s, dog, &%{&1 | owner: second})
    s = cast_now(s, first, "Boltwave")
    spirit = s |> act!({:modes, [1]}) |> both_pass()
    [t] = Enum.filter(spirit.battlefield, & &1.token)
    assert {size(spirit, t.id), has?(spirit, t.id, :flying)} == {{1, 1}, true}
    s = act!(s, {:modes, [0]})

    s =
      if s.pending,
        do:
          (
            refute(permanent(kykar) in options(s))
            act!(s, permanent(dog))
          ),
        else: s

    s = both_pass(s)
    refute on_battlefield?(s, dog)
    assert life(s, second) == 20
    s = s |> both_pass() |> pass_until(&(&1.step == :end)) |> both_pass()
    [d] = mine(s, second, "Slumbering Cerberus")
    assert d.counters == %{}
    # In the end step: back at the next turn's.
    {bears, s} = put(s, first, "Grizzly Bears")
    s2 = s |> cast_now(first, "Think Twice") |> act!({:modes, [0]})
    s2 = if s2.pending, do: act!(s2, permanent(bears)), else: s2
    s2 = finish(s2)
    s3 = pass_until(s2, at(2, :main1))
    assert mine(s3, first, "Grizzly Bears") == []
    assert [_] = s3 |> pass_until(&(&1.step == :end)) |> finish() |> mine(first, "Grizzly Bears")
  end

  test "Ghalta: less by total power, negative power counted, never below {G}{G}" do
    {s, first, second} = table()
    {_, s} = put(s, second, "Quakestrider Ceratops")
    {_, s} = put(s, first, "Slumbering Cerberus")
    {_, s} = put(s, first, "Slumbering Cerberus")
    s = lands(s, first, "Forest", 3)
    {ghalta, s} = give(s, first, "Ghalta, Primal Hunger")
    refute {:cast, ghalta} in options(s)
    s4 = lands(s, first, "Forest", 1)
    assert {:cast, ghalta} in options(s4)
    {minus, neg} = put(s4, first, "Healer's Hawk", counters: %{m1m1: 0})
    neg = State.add_effect(neg, minus, %{power: -3, toughness: 0})
    refute {:cast, ghalta} in options(neg)
    {_, big} = put(s, first, "Quakestrider Ceratops")
    big = cast(big, ghalta) |> resolve()
    assert [_] = mine(big, first, "Ghalta, Primal Hunger")
    assert Enum.count(big.battlefield, & &1.tapped) == 2
  end

  test "Muldrotha: one of each permanent type and a land, each of your turns" do
    {s, first, second} = table()
    {mul, s} = put(s, first, "Muldrotha, the Gravetide")
    s = rich(s, first, 5)
    {bears, s} = in_graveyard(s, first, "Grizzly Bears")
    {hawk, s} = in_graveyard(s, first, "Healer's Hawk")
    {guide, s} = in_graveyard(s, first, "Campus Guide")
    {pick, s} = in_graveyard(s, first, "Goldvein Pick")
    {auth, s} = in_graveyard(s, first, "Authority of the Consuls")
    {ajani, s} = in_graveyard(s, first, "Ajani, Caller of the Pride")
    {bolt, s} = in_graveyard(s, first, "Lightning Bolt")
    {caves, s} = in_graveyard(s, first, "Bloodfell Caves")
    {isl, s} = in_graveyard(s, first, "Island")
    {theirs, s} = in_graveyard(s, second, "Grizzly Bears")
    offered? = &(from_graveyard(&1, &2) != [])
    for id <- [bears, hawk, guide, pick, auth, ajani, caves], do: assert(offered?.(s, id))
    refute offered?.(s, bolt) or offered?.(s, theirs)
    play = fn s, id, n -> s |> act!(Enum.at(from_graveyard(s, id), n)) |> pay() |> finish() end
    s = play.(s, bears, 0)
    assert [_] = mine(s, first, "Grizzly Bears")
    refute offered?.(s, hawk)
    # An artifact creature: as the artifact now, and then no more artifacts.
    assert offered?.(s, guide)
    s1 = play.(s, guide, 0)
    refute offered?.(s1, pick)
    s = play.(s, pick, 0)
    refute offered?.(s, guide)
    s = play.(s, auth, 0)
    s = play.(s, ajani, 0)
    s = play.(s, caves, 0)
    refute offered?.(s, isl)
    # A new Muldrotha has all of it anew.
    {_, again} = s |> buried(mul) |> put(first, "Muldrotha, the Gravetide")
    assert offered?.(again, hawk)
    next = pass_until(s, at(2, :main1)) |> act!(:pass)
    refute offered?.(next, hawk)
    assert offered?.(pass_until(s, at(3, :main1)), hawk)
  end

  test "Kellan: Scout, Detective, Rogue, each only from the one before, for good" do
    {s, first, second} = table()
    {k, s} = put(s, first, "Kellan, Planar Trailblazer")
    s = lands(s, first, "Mountain", 8)
    rogue = s |> activate(k, 1) |> resolve()
    assert {subtypes(rogue, k), size(rogue, k)} == {[:faerie, :human, :scout], {2, 1}}
    s = s |> activate(k, 0) |> resolve()
    assert subtypes(s, k) == [:detective, :faerie, :human]
    s = s |> activate(k, 0) |> resolve()
    assert length(Characteristics.triggers(s, State.permanent(s, k))) == 1
    s = s |> activate(k, 1) |> resolve()
    assert {subtypes(s, k), size(s, k)} == {[:faerie, :human, :rogue], {3, 2}}
    assert has?(s, k, :double_strike)
    s = pass_until(s, at(3, :main1))
    assert size(s, k) == {3, 2}
    {_, s} = on_top(s, first, "Healer's Hawk")
    {_, s} = on_top(s, first, "Forest")
    s = lands(s, first, "Plains", 1)

    s =
      s
      |> pass_until(&(&1.step == :declare_attackers))
      |> attack([k])
      |> play_until(at(3, :main2))

    assert life(s, second) == 14
    exiled = for o <- State.player(s, first).exile, do: {o.card.name, o.id}
    assert length(exiled) == 2
    for {_, id} <- exiled, do: assert(from_graveyard(s, id) != [])
    s = pass_until(s, at(4, :main1)) |> act!(:pass)
    for {_, id} <- exiled, do: assert(from_graveyard(s, id) == [])
    s5 = pass_until(s, at(5, :main1))
    for {_, id} <- exiled, do: assert(from_graveyard(s5, id) == [])
  end

  test "Alesha: a counter as she attacks, then a creature card by her power, checked again" do
    {s, first, _} = start()
    {alesha, s} = put(s, first, "Alesha, Who Laughs at Fate")
    {lagac, s} = in_graveyard(s, first, "Crackling Cyclops")
    {big, s} = in_graveyard(s, first, "Icewind Elemental")
    s = to_attacks(s) |> act!({:attack, alesha}) |> act!(:done)
    s = both_pass(s)
    assert size(s, alesha) == {3, 3}
    s = pass_until(s, &(&1.step == :end))

    s =
      if s.pending,
        do:
          (
            refute(card(big) in options(s))
            act!(s, card(lagac))
          ),
        else: s

    weak = State.update_permanent(s, alesha, &%{&1 | counters: %{}}) |> both_pass()
    assert mine(weak, first, "Crackling Cyclops") == []
    # Gone: her power as she last was.
    gone = s |> buried(alesha) |> both_pass()
    assert [_] = mine(gone, first, "Crackling Cyclops")
    assert [_] = mine(both_pass(s), first, "Crackling Cyclops")
  end

  test "Progenitus: into the library from anywhere; nothing targets or damages it, mass removal does" do
    {s, first, second} = table()
    {pro, s} = put(s, first, "Progenitus")
    s = rich(s, second)
    {bolt, s} = give(s, first, "Lightning Bolt")
    s = rich(s, first)
    refute permanent(pro) in options(act!(s, {:cast, bolt}))
    s1 = s |> cast_now(first, "Slagstorm", [{:modes, [0]}]) |> both_pass()
    assert State.permanent(s1, pro).damage == 0
    n = length(State.player(s, first).library)
    s2 = s |> cast_now(first, "Day of Judgment") |> both_pass()
    refute on_battlefield?(s2, pro)
    refute "Progenitus" in graveyard(s2, first)
    assert length(State.player(s2, first).library) == n + 1
    {s, _, second} = {State.update_player(s, first, &%{&1 | hand: []}), first, second}
    {h, s} = give(s, first, "Progenitus")
    {_, s} = State.discard(s, first, h)
    refute "Progenitus" in graveyard(s, first)
    {_, s} = on_top(s, first, "Progenitus")
    s = s |> cast_now(first, "Billowing Shriekmass") |> both_pass() |> both_pass()
    refute "Progenitus" in graveyard(s, first)
    assert length(graveyard(s, first)) == 2
    assert second
  end

  test "Progenitus can't be blocked" do
    {s, first, second} = start()
    {pro, s} = put(s, first, "Progenitus")
    {_, s} = put(s, second, "Rune-Sealed Wall")
    s = to_attacks(s) |> attack([pro]) |> play_until(at(3, :main2))
    assert life(s, second) == 10
  end

  test "Koma: ward {4}, not countered, four Coils named so" do
    {s, first, second} = start()
    {koma, s} = put(s, first, "Koma, World-Eater")
    s = lands(s, second, "Swamp", 1) |> lands(second, "Mountain", 1)
    s = to_attacks(s) |> attack([koma]) |> play_until(at(3, :main2))
    assert life(s, second) == 12
    coils = Enum.filter(s.battlefield, & &1.token)
    assert length(coils) == 4
    [c | _] = coils
    assert size(s, c.id) == {3, 3}
    assert Characteristics.name(s, c) == "Koma's Coil"
    assert Characteristics.colours(s, c) == [:U]
    s = act!(s, :pass)
    {bolt, s} = give(s, second, "Lightning Bolt")
    s = s |> cast_choosing(bolt, [permanent(koma)]) |> finish()
    assert State.permanent(s, koma).damage == 0
  end

  test "Koma can't be countered" do
    {s, first, second} = table()
    s = rich(s, second)
    {scatter, s} = give(s, second, "Essence Scatter")
    s = s |> cast_now(first, "Koma, World-Eater") |> act!(:pass) |> act!({:cast, scatter})
    s = s |> act!(hd(options(s))) |> pay() |> resolve()
    assert [_] = mine(s, first, "Koma, World-Eater")
  end

  test "Elenda: by life above the start; hexproof from instants only" do
    {s, first, second} = table()
    {e, s} = put(s, first, "Elenda, Saint of Dusk")

    sizes =
      for n <- [20, 21, 29, 30], do: size(State.update_player(s, first, &%{&1 | life: n}), e)

    assert sizes == [{4, 4}, {5, 5}, {5, 5}, {10, 10}]
    assert has?(State.update_player(s, first, &%{&1 | life: 21}), e, :menace)
    refute has?(s, e, :menace)
    s = rich(s, second)
    s = pass_until(s, at(2, :main1))
    {bolt, s} = give(s, second, "Lightning Bolt")
    {blast, s} = give(s, second, "Incinerating Blast")
    refute permanent(e) in options(act!(s, {:cast, bolt}))
    assert player(first) in options(act!(s, {:cast, bolt}))
    assert permanent(e) in options(act!(s, {:cast, blast}))
  end
end
