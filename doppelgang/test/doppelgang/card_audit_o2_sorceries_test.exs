defmodule Doppelgang.CardAuditO2SorceriesTest do
  # 100 Ornithopters' sorceries, lands and planeswalker, against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.State

  defp card(id), do: {:target, {:card, id}}
  defp gone(s, id), do: s |> buried(id) |> act!(:pass)
  defp cards(s, p), do: length(hand(s, p))
  defp id_of(s, p, name), do: hd(mine(s, p, name)).id
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp choose(list), do: fn d -> Enum.find(list, hd(d.options), &(&1 in d.options)) end

  defp in_hand(name, n \\ 3) do
    {s, first, second} = table()
    s = s |> rich(first, n) |> rich(second, n)
    s = Enum.reduce(s.order, s, &State.update_player(&2, &1, fn p -> %{p | hand: []} end))
    {id, s} = give(s, first, name)
    {s, first, second, id}
  end

  # Takes the wanted choices as they come, until nothing is asked.
  defp go_on(s, wanted) do
    cond do
      s.pending == nil ->
        s

      option = Enum.find(wanted, &(&1 in options(s))) ->
        s |> act!(option) |> go_on(List.delete(wanted, option))

      decision(s).kind == :pay ->
        s |> pay() |> go_on(wanted)

      option = Enum.find([:done, :no_target], &(&1 in options(s))) ->
        s |> act!(option) |> go_on(wanted)

      true ->
        s |> act!(hd(options(s))) |> go_on(wanted)
    end
  end

  defp grave(s, p, name), do: Enum.find(State.player(s, p).graveyard, &(&1.card.name == name)).id

  test "Angelfire Ignition: two counters and five keywords, also from the graveyard, a sorcery there" do
    {s, first, _, id} = in_hand("Angelfire Ignition", 4)
    {bears, s} = put(s, first, "Grizzly Bears", summoning_sick: true)
    s = s |> cast(id, [{:permanent, bears}]) |> resolve()
    assert size(s, bears) == {4, 4}

    for k <- [:vigilance, :trample, :lifelink, :indestructible, :haste],
        do: assert(has?(s, bears, k))

    again = grave(s, first, "Angelfire Ignition")
    refute {:flashback, again} in options(pass_until(s, at(1, :end)))
    s = act!(s, {:flashback, again}) |> go_on([permanent(bears)])
    s = s |> buried(bears) |> resolve()
    assert graveyard(s, first) == ["Grizzly Bears"] and exiled(s, first) == ["Angelfire Ignition"]
  end

  describe "Cathartic Parting" do
    test "their artifact into its owner's library, and up to four of your cards" do
      {s, first, second, id} = in_hand("Cathartic Parting")
      {ring, s} = put(s, second, "Sol Ring")
      {own, s} = put(s, first, "Sol Ring")
      {stolen, s} = put(s, second, "Mox Opal")
      s = State.update_permanent(s, stolen, &%{&1 | owner: first})
      {ids, s} = Enum.map_reduce(["Jump", "Negate"], s, &in_graveyard(&2, first, &1))
      s = act!(s, {:cast, id})
      refute permanent(own) in options(s)
      [n, m] = for p <- [first, second], do: length(State.player(s, p).library)
      t = s |> go_on([permanent(ring) | Enum.map(ids, &card/1)]) |> finish(&yes/1)
      assert length(State.player(t, second).library) == m + 1
      assert length(State.player(t, first).library) == n + 2
      assert graveyard(t, first) == ["Cathartic Parting"]
      t = s |> go_on([permanent(stolen)]) |> finish(&no/1)
      assert length(State.player(t, first).library) == n + 1
    end

    test "no cards chosen: the library may be shuffled still" do
      {s, first, second, id} = in_hand("Cathartic Parting")
      {ring, s} = put(s, second, "Sol Ring")

      s =
        Enum.reduce(
          ["Sol Ring", "Forest", "Island", "Swamp", "Jump"],
          s,
          &(on_top(&2, first, &1) |> elem(1))
        )

      names = fn s -> for o <- State.player(s, first).library, do: o.card.name end
      s = s |> act!({:cast, id}) |> go_on([permanent(ring)]) |> settle()
      assert decision(s).options == [:yes, :no]
      assert names.(act!(s, :no)) == names.(s)
      assert names.(act!(s, :yes)) != names.(s)
    end
  end

  test "Echoing Return: every card of that name; the target gone, none" do
    {s, first, second, id} = in_hand("Echoing Return")

    {[a, _, _], s} =
      Enum.map_reduce(
        ["Grizzly Bears", "Grizzly Bears", "Serra Angel"],
        s,
        &in_graveyard(&2, first, &1)
      )

    {_, s} = in_graveyard(s, second, "Grizzly Bears")
    s = cast(s, id, [{:card, a}])
    t = resolve(s)
    assert Enum.sort(hand(t, first)) == ["Grizzly Bears", "Grizzly Bears"]
    assert "Grizzly Bears" in graveyard(t, second)
    {_, s} = State.move(s, first, :graveyard, a, :exile)
    assert s |> resolve() |> hand(first) == []
  end

  test "Forever Young: in the order chosen, the top one drawn; no targets a card; all gone nothing" do
    {s, first, _, id} = in_hand("Forever Young")

    {[a, b, bolt], s} =
      Enum.map_reduce(["Grizzly Bears", "Serra Angel", "Jump"], s, &in_graveyard(&2, first, &1))

    none = s |> act!({:cast, id}) |> go_on([]) |> finish()
    assert hand(none, first) == ["Plains"]
    s = act!(s, {:cast, id})
    refute card(bolt) in options(s)

    for {order, top, next} <- [
          {[a, b], "Serra Angel", "Grizzly Bears"},
          {[b, a], "Grizzly Bears", "Serra Angel"}
        ] do
      t =
        Enum.reduce(order, s, &act!(&2, card(&1))) |> go_on([]) |> finish(&List.first(&1.options))

      assert Enum.sort([hd(hand(t, first)), hd(State.player(t, first).library).card.name]) ==
               Enum.sort([top, next])
    end

    s = s |> act!(card(a)) |> go_on([])
    {_, s} = State.move(s, first, :graveyard, a, :exile)
    assert s |> resolve() |> hand(first) == []
  end

  test "Glimpse of Nature: creature spells, before they resolve, this turn; twice with two" do
    {s, first, second, id} = in_hand("Glimpse of Nature")
    s = s |> cast(id) |> resolve()
    {thopter, s} = give(s, first, "Ornithopter")
    s = s |> cast(thopter) |> both_pass()
    assert hand(s, first) == ["Plains"] and mine(s, first, "Ornithopter") == []
    s = resolve(s)
    {ring, s} = give(s, first, "Sol Ring")
    assert [_] = cast(s, ring).stack
    {theirs, s} = give(s, second, "Ornithopter")
    s = s |> pass_until(at(2, :main1)) |> cast(theirs)
    assert [_] = s.stack
  end

  test "Humiliate: any nonland of theirs, then a counter on any creature of yours, or none" do
    {s, first, second, id} = in_hand("Humiliate")
    {_, s} = Enum.map_reduce(["Plains", "Sol Ring", "Jump"], s, &give(&2, second, &1))
    s = s |> cast(id, [{:player, second}]) |> settle()
    assert decision(s).player == first and offered(s) == ["Jump", "Sol Ring"]
    t = s |> pick("Sol Ring") |> finish()
    assert graveyard(t, second) == ["Sol Ring"]
    {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Llanowar Elves"])
    {theirs, s} = put(s, second, "Grizzly Bears")
    s = pick(s, "Jump")
    assert about?(s, a) and about?(s, b) and not about?(s, theirs)
    s = s |> pick("Llanowar Elves") |> finish()
    assert counters(s, b, :p1p1) == 1
  end

  test "Impolite Entrance: trample, haste and a card; nothing if the creature has gone" do
    {s, first, _, id} = in_hand("Impolite Entrance")
    {bears, s} = put(s, first, "Grizzly Bears", summoning_sick: true)
    s = cast(s, id, [{:permanent, bears}])
    assert s |> buried(bears) |> resolve() |> cards(first) == 0
    s = resolve(s)
    assert has?(s, bears, :trample) and has?(s, bears, :haste) and cards(s, first) == 1
    s = pass_until(s, &(&1.step == :declare_attackers))
    assert {:attack, bears} in options(s)
  end

  describe "Mind's Desire" do
    test "a copy for each spell before it, whoever cast it; free, X is 0, lands too, until the turn ends" do
      {s, first, second, id} = in_hand("Mind's Desire")
      s = State.update_player(s, first, &%{&1 | library: []})
      s = Enum.reduce(["Serra Angel", "Forest", "Island"], s, &(on_top(&2, first, &1) |> elem(1)))
      {ring, s} = give(s, first, "Sol Ring")
      s = s |> cast(ring) |> resolve()
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> act!(:pass) |> cast(bolt, [{:player, first}])
      s = resolve(s)
      s = if s.priority == first, do: s, else: act!(s, :pass)
      s = s |> cast(id) |> finish()
      assert Enum.sort(exiled(s, first)) == ["Forest", "Island", "Serra Angel"]

      about = fn s, name ->
        ids = for o <- State.player(s, first).exile, o.card.name == name, do: o.id
        Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) in ids))
      end

      angel = about.(s, "Serra Angel")
      tapped = Enum.count(s.battlefield, & &1.tapped)
      t = s |> act!(angel) |> go_on([]) |> resolve()
      assert length(mine(t, first, "Serra Angel")) == 1
      assert Enum.count(t.battlefield, & &1.tapped) == tapped
      t = act!(t, about.(t, "Forest"))
      # One land a turn.
      refute about.(t, "Island")
      refute s |> pass_until(at(2, :upkeep)) |> about.("Serra Angel")
    end
  end

  test "Open the Armory: an Aura or Equipment, not another artifact" do
    {s, first, _, id} = in_hand("Open the Armory")

    s =
      Enum.reduce(
        ["Sol Ring", "Colossus Hammer", "Curse of Predation", "Aura Shards"],
        s,
        &(on_top(&2, first, &1) |> elem(1))
      )

    s = s |> cast(id) |> settle()
    assert offered(s) == ["Colossus Hammer", "Curse of Predation"]
    assert s |> pick("Curse of Predation") |> hand(first) == ["Curse of Predation"]
  end

  test "Practiced Offense: a player's creatures, a creature, and the keyword chosen as it resolves" do
    {s, first, second, id} = in_hand("Practiced Offense", 5)
    {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Llanowar Elves"])
    {theirs, s} = put(s, second, "Grizzly Bears")
    s = s |> act!({:cast, id}) |> go_on([player(second), permanent(a)]) |> settle()
    assert Enum.sort(options(s)) == [choose: :double_strike, choose: :lifelink]
    s = act!(s, {:choose, :double_strike})
    assert has?(s, a, :double_strike) and not has?(s, a, :lifelink)
    assert for(id <- [a, b, theirs], do: counters(s, id, :p1p1)) == [0, 0, 1]
    tapped = Enum.count(s.battlefield, & &1.tapped)

    s =
      s
      |> act!({:flashback, grave(s, first, "Practiced Offense")})
      |> go_on([player(first), permanent(a)])

    assert Enum.count(s.battlefield, & &1.tapped) == tapped + 2
    # Its creature gone, the player's still get theirs.
    s = s |> buried(a) |> finish()
    assert counters(s, b, :p1p1) == 1 and exiled(s, first) == ["Practiced Offense"]
  end

  test "Requisition Raid: only the modes with a target; a mode each; one target gone, the rest happens" do
    {s, first, second, id} = in_hand("Requisition Raid")
    {[ring, shards], s} = put_all(s, second, ["Sol Ring", "Aura Shards"])
    {bears, s} = put(s, first, "Grizzly Bears")
    modes = fn s -> for {:modes, m} <- options(act!(s, {:cast, id})), do: m end
    assert [0, 1, 2] in modes.(s)
    assert Enum.sort(modes.(buried(s, ring))) == [[1], [1, 2], [2]]
    tapped = Enum.count(s.battlefield, & &1.tapped)

    s =
      s
      |> act!({:cast, id})
      |> go_on([{:modes, [0, 1, 2]}, permanent(ring), permanent(shards), player(first)])

    assert Enum.count(s.battlefield, & &1.tapped) == tapped + 4
    s = s |> buried(ring) |> resolve()
    refute on_battlefield?(s, shards)
    assert counters(s, bears, :p1p1) == 1
  end

  test "Rite of Oblivion: sacrifice a nonland permanent, with flashback too" do
    {s, first, second, id} = in_hand("Rite of Oblivion", 4)
    {[ring, angel], s} = put_all(s, second, ["Sol Ring", "Serra Angel"])
    refute {:cast, id} in options(s)
    {[a, b], s} = put_all(s, first, ["Ornithopter", "Sol Ring"])
    s = s |> act!({:cast, id})
    refute Enum.any?(mine(s, second, "Plains"), &(permanent(&1.id) in options(s)))
    s = s |> go_on([permanent(angel), {:sacrifice, a}])
    refute on_battlefield?(s, a)
    s = resolve(s)
    assert exiled(s, second) == ["Serra Angel"]

    t =
      s
      |> act!({:flashback, grave(s, first, "Rite of Oblivion")})
      |> go_on([permanent(ring), {:sacrifice, b}])

    refute on_battlefield?(t, b)
    t = resolve(t)
    assert "Rite of Oblivion" in exiled(t, first) and not on_battlefield?(t, ring)
    refute {:flashback, grave(s, first, "Rite of Oblivion")} in options(buried(s, b))
  end

  test "Shattering Spree: copies on other artifacts, also with the first one countered; none on none" do
    {s, first, second, id} = in_hand("Shattering Spree")
    {[a, b, c], s} = put_all(s, second, List.duplicate("Sol Ring", 3))
    s = s |> act!({:cast, id}) |> act!({:replicate, 2}) |> act!(permanent(a)) |> pay()
    assert length(s.stack) == 2
    # The spell itself countered.
    [_, %{id: spell}] = s.stack
    {negate, s} = give(s, second, "Negate")
    s = s |> act!(:pass) |> cast(negate, [{:spell, spell}]) |> both_pass()
    assert "Shattering Spree" in graveyard(s, first)

    s =
      finish(s, fn d ->
        wanted = [:yes | for(id <- [b, c], on_battlefield?(s, id), do: permanent(id))]
        Enum.find(Enum.shuffle(wanted), hd(d.options), &(&1 in d.options))
      end)

    left = Enum.count([a, b, c], &on_battlefield?(s, &1))
    assert left in 1..2 and first != second
  end

  test "Tezzeret's Gambit: 2 life for {U}; any permanents and players, each kind of counter" do
    {s, first, second, _} = in_hand("Negate", 0)
    s = lands(s, first, "Plains", 3)
    {id, s} = give(s, first, "Tezzeret's Gambit")
    {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1, shield: 1})
    {theirs, s} = put(s, second, "Grizzly Bears", counters: %{p1p1: 1})
    s = State.update_player(s, second, &%{&1 | poison: 1})
    s = s |> act!({:cast, id}) |> go_on([])
    assert life(s, first) == 18
    s = settle(s)
    assert decision(s).kind == :proliferate
    assert cards(s, first) == 3
    s = Enum.find(options(s), &(is_tuple(&1) and inspect(&1) =~ "#{bears}")) |> then(&act!(s, &1))
    s = Enum.find(options(s), &(is_tuple(&1) and inspect(&1) =~ "player")) |> then(&act!(s, &1))
    s = act!(s, :done)
    assert counters(s, bears, :p1p1) == 2 and counters(s, bears, :shield) == 2
    assert counters(s, theirs, :p1p1) == 1 and State.player(s, second).poison == 2
    # Not with 1 life.
    {id, s} = give(s, first, "Tezzeret's Gambit")
    s = lands(s, first, "Plains", 3) |> State.update_player(first, &%{&1 | life: 1})
    refute {:cast, id} in options(s)
  end

  # Mana from these lands only.
  defp pay_with(s, names) do
    if asked?(s, :pay) do
      ids = for o <- s.battlefield, o.card.name in names, do: o.id
      option = Enum.find(options(s), &(match?({:pay, _}, &1) or elem(&1, 1) in ids))
      s |> act!(option) |> pay_with(names)
    else
      s
    end
  end

  describe "the lands" do
    test "Drannith Ruins: a non-Human that entered this turn, anyone's" do
      {s, first, second} = table()
      {ruins, s} = put(s, first, "Drannith Ruins")
      s = rich(s, first)
      {old, s} = put(s, first, "Serra Angel")
      refute {:activate, ruins, 1} in options(s)
      {bears, s} = give(s, first, "Grizzly Bears")
      {human, s} = give(s, first, "Elite Vanguard")
      s = s |> cast(bears) |> resolve() |> cast(human) |> resolve() |> rich(first)

      s = State.update_permanent(s, ruins, &%{&1 | tapped: false})
      s = s |> act!({:activate, ruins, 1})
      [bears, human] = for n <- ["Grizzly Bears", "Elite Vanguard"], do: id_of(s, first, n)
      refute s.pending && (permanent(human) in options(s) or permanent(old) in options(s))
      s = s |> go_on([permanent(bears)]) |> resolve()
      assert counters(s, bears, :p1p1) == 2 and second != first
      s = pass_until(s, at(2, :upkeep))
      s = State.update_permanent(s, ruins, &%{&1 | tapped: false})
      refute {:activate, ruins, 1} in options(s)
    end

    test "Gavony Township and Kessig Wolf Run" do
      {s, first, second} = table()

      {[town, run, a, b], s} =
        put_all(s, first, [
          "Gavony Township",
          "Kessig Wolf Run",
          "Grizzly Bears",
          "Llanowar Elves"
        ])

      {theirs, s} = put(s, second, "Grizzly Bears")
      s = rich(s, first)
      s = lands(s, first, "Forest", 1) |> lands(first, "Plains", 1)
      s = act!(s, {:activate, town, 1})
      s = s |> pay_with(~w(Plains Island Swamp Forest)) |> resolve()
      assert for(id <- [a, b, theirs], do: counters(s, id, :p1p1)) == [1, 1, 0]
      s = act!(s, {:activate, run, 1})
      # Seventeen lands, four of them spent, {R}{G} besides X, and the Elves.
      assert {:x, 12} in options(s)
      refute {:x, 13} in options(s)
      s = s |> go_on([{:x, 5}, permanent(a)]) |> resolve()
      assert size(s, a) == {8, 3} and has?(s, a, :trample)
      assert State.permanent(s, run).tapped
    end

    test "Kessig Wolf Run can't pay for its own X" do
      {s, first, _} = table()
      {[run, a], s} = put_all(s, first, ["Kessig Wolf Run", "Grizzly Bears"])
      s = lands(s, first, "Mountain", 1) |> lands(first, "Forest", 2)
      s = act!(s, {:activate, run, 1})
      assert options(s) == [x: 1, x: 0]
      s = s |> go_on([{:x, 1}, permanent(a)]) |> resolve()
      assert size(s, a) == {3, 2}
    end

    test "Silent Clearing: 1 life for the mana, not with none; a card for itself" do
      {s, first, _} = table()
      {land, s} = put(s, first, "Silent Clearing")
      t = act!(s, {:activate, land, 1})
      assert life(t, first) == 19 and State.player(t, first).mana[:B] == 1
      s = lands(s, first, "Plains", 1)
      n = cards(s, first)
      s = s |> activate(land, 2) |> resolve()
      assert cards(s, first) == n + 1 and "Silent Clearing" in graveyard(s, first)
      assert life(s, first) == 20
    end

    test "Phyrexian Tower: {B}{B} for a creature; Volrath's Stronghold: a creature card on top" do
      {s, first, second} = table()

      {[tower, hold, bears], s} =
        put_all(s, first, ["Phyrexian Tower", "Volrath's Stronghold", "Grizzly Bears"])

      s = lands(s, first, "Swamp", 2)
      {_, s} = in_graveyard(s, first, "Sol Ring")
      refute {:activate, hold, 1} in options(s)
      tap = Enum.find(options(s), &match?({:activate, ^tower, 1, _}, &1))
      s = s |> act!(tap) |> go_on([])
      assert State.player(s, first).mana[:B] == 2 and not on_battlefield?(s, bears)
      assert s.stack == [] and second != first
      s = s |> act!({:activate, hold, 1}) |> go_on([]) |> resolve()
      assert hd(State.player(s, first).library).card.name == "Grizzly Bears"
    end
  end

  describe "Daretti, Scrap Savant" do
    defp daretti(loyalty) do
      {s, first, second} = table()
      s = Enum.reduce(s.order, s, &State.update_player(&2, &1, fn p -> %{p | hand: []} end))
      {id, s} = put(s, first, "Daretti, Scrap Savant", counters: %{loyalty: loyalty})
      {s, first, second, id}
    end

    test "+2: none, one or two cards, as many drawn" do
      {s, first, _, id} = daretti(3)
      {_, s} = Enum.map_reduce(["Jump", "Sol Ring", "Negate"], s, &give(&2, first, &1))
      s = s |> act!({:activate, id, 0}) |> settle()
      assert counters(s, id, :loyalty) == 5
      stop = Enum.find([:done, :no, :none], &(&1 in options(s)))
      assert stop, inspect(options(s))
      none = act!(s, stop)
      assert cards(none, first) == 3 and "Plains" not in hand(none, first)
      one = pick(s, "Jump")

      one =
        if one.pending,
          do: act!(one, Enum.find([:done, :no, :none], &(&1 in options(one)))),
          else: one

      assert Enum.sort(hand(one, first)) == ["Negate", "Plains", "Sol Ring"]
      two = s |> pick("Jump") |> pick("Sol Ring") |> finish()
      assert Enum.sort(hand(two, first)) == ["Negate", "Plains", "Plains"]
    end

    test "-2: an artifact must go; without one nothing comes back" do
      {s, first, _, id} = daretti(3)
      {golem, s} = in_graveyard(s, first, "Sol Ring")
      {thopter, s} = put(s, first, "Ornithopter")
      s = s |> act!({:activate, id, 1}) |> go_on([card(golem)])
      none = s |> gone(thopter) |> finish()
      assert mine(none, first, "Sol Ring") == []
      s = finish(s, &no/1)
      assert length(mine(s, first, "Sol Ring")) == 1 and "Ornithopter" in graveyard(s, first)
      assert counters(s, id, :loyalty) == 1
    end

    test "-10: each artifact back at the next end step, if it's still there; no token" do
      {s, first, second, id} = daretti(10)
      s = s |> act!({:activate, id, 2}) |> resolve()
      refute on_battlefield?(s, id)
      {[ring, thopter, token], s} = put_all(s, first, ["Sol Ring", "Ornithopter", "Mox Opal"])
      {stolen, s} = put(s, second, "Meteor Golem")
      s = State.update_permanent(s, stolen, &%{&1 | owner: first})
      s = State.update_permanent(s, token, &%{&1 | token: true})
      s = Enum.reduce([ring, thopter, token, stolen], s, &buried(&2, &1)) |> act!(:pass)
      s = resolve(s)
      {moved, s} = State.move(s, first, :graveyard, grave(s, first, "Ornithopter"), :hand)
      {_, s} = State.move(s, first, :hand, moved.id, :graveyard)
      s = s |> play_until(&(&1.step == :end)) |> finish(choose([]))
      assert length(mine(s, first, "Sol Ring")) == 1
      assert length(mine(s, first, "Meteor Golem")) == 1
      assert mine(s, first, "Mox Opal") == []
      assert mine(s, first, "Ornithopter") == [] and "Ornithopter" in graveyard(s, first)
    end
  end
end
