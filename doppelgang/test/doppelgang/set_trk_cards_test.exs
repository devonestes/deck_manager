defmodule Doppelgang.SetTrkCardsTest do
  @moduledoc "Star Trek: rules single cards brought, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp ready(names \\ [], n \\ 3) do
    {s, me, them} = table()
    s = rich(s, me, n)
    {ids, s} = put_all(s, me, names)
    {s, me, them, ids}
  end

  defp play(s, me, name, choices \\ []) do
    {id, s} = give(s, me, name)
    s |> cast_choosing(id, choices) |> finish()
  end

  defp at_permanent(id), do: {:target, {:permanent, id}}
  defp life_at(s, p, n), do: State.update_player(s, p, &%{&1 | life: n})
  defp yes(s), do: finish(s, fn d -> if(:yes in d.options, do: :yes, else: hd(d.options)) end)

  test "one target gets both parts of a mode" do
    {s, me, _, [bear]} = ready(["Moopsy"])
    {id, s} = give(s, me, "Lore, Positronic Provocateur")
    s = cast(s, id) |> resolve() |> act!({:modes, [0]}) |> act!(at_permanent(bear)) |> finish()
    assert size(s, bear) == {2, 1}
    assert has?(s, bear, :unblockable)
  end

  test "charge counters go on the Spacecraft, not the spell; its controller draws, not the opponent" do
    {s, me, them, [ship]} = ready(["Romulan Bird-of-Prey"])
    s = play(s, me, "Open Communications")
    assert counters(s, ship, :charge) == 2
    {n, m} = {length(hand(s, me)), length(hand(s, them))}
    {id, s} = give(s, me, "V'Ger, the Intruder")
    s = s |> cast(id) |> resolve() |> act!({:modes, [0]}) |> finish()
    assert length(hand(s, me)) == n + 1
    assert length(hand(s, them)) == m
  end

  test "the creature that entered gets the counter, not the enchantment" do
    {s, me, _, [mission]} = ready(["Support Mission"])
    s = play(s, me, "Moopsy")
    [moopsy] = mine(s, me, "Moopsy")
    assert counters(s, moopsy.id, :p1p1) == 1
    assert counters(s, mission, :p1p1) == 0 and counters(s, mission, :quest) == 1
  end

  test "Kirk chooses one, or any number with no cards in hand" do
    {s, me, _, []} = ready()
    {id, s} = give(s, me, "Captain James T. Kirk")
    s = s |> cast(id) |> resolve()
    assert Enum.all?(options(s), &match?({:modes, [_]}, &1))
    {s, me, _, [_]} = ready(["Captain James T. Kirk"])
    s = State.update_player(s, me, &%{&1 | hand: []})
    [kirk] = mine(s, me, "Captain James T. Kirk")
    s = pass_until(s, at(1, :declare_attackers)) |> attack([kirk.id])
    assert {:modes, [0, 1, 2]} in options(s)
  end

  test "abilities trigger again for life gained and for creatures dying" do
    {s, me, them, [crusher]} = ready(["Dr. Beverly Crusher"])
    s = play(s, me, "Bajor" |> then(fn _ -> "Emergency Medical Hologram" end), [])
    assert counters(s, crusher, :p1p1) >= 2
    {_, s} = put(s, me, "Drivnod, Carnage Dominus")
    {gowron, s} = put(s, me, "Gowron, Eager for Battle")
    {bear, s} = put(s, them, "Moopsy")
    {_, s} = {nil, rich(s, me)}
    s = play(s, me, "He's Dead, Jim", [at_permanent(bear)])
    assert counters(s, gowron, :p1p1) == 2
  end

  test "counters put are doubled, and one more for the turn" do
    {s, me, _, [bear, _]} = ready(["Moopsy", "Dr. Joseph M'Benga"])
    {id, s} = give(s, me, "Pure Energy")

    s =
      s |> act!({:cast, id}) |> act!(at_permanent(bear)) |> act!(:no_target) |> pay() |> finish()

    assert counters(s, bear, :p1p1) == 4
    {ship, s} = put(s, me, "Oberth-Class Starship")
    {_, s} = put(s, me, "Lt. Cmdr. Geordi La Forge")
    {core, s} = put(s, me, "Warp Core")
    s = s |> rich(me) |> activate(core, 0, [at_permanent(ship)]) |> finish()
    assert counters(s, ship, :charge) == 4
  end

  test "Dr. McCoy: counters go instead of the creature" do
    {s, me, _, [bear, _]} = ready(["Moopsy", "Dr. McCoy, Surly Surgeon"])
    s = State.update_permanent(s, bear, &%{&1 | counters: %{p1p1: 2}, damage: 1})
    s = play(s, me, "He's Dead, Jim", [at_permanent(bear)])
    assert on_battlefield?(s, bear)
    assert counters(s, bear, :p1p1) == 0 and State.permanent(s, bear).damage == 0
    s = play(s, me, "He's Dead, Jim", [at_permanent(bear)])
    refute on_battlefield?(s, bear)
  end

  test "Holo-Engineer makes any tokens Illusions; Mr. Spock draws two" do
    {s, me, _, [_, _]} = ready(["Holo-Engineer", "Mr. Spock, Science Officer"])
    n = length(hand(s, me))
    s = play(s, me, "Make It So", [{:modes, [1]}])
    assert length(for o <- s.battlefield, :illusion in o.card.subtypes, do: o) == 1
    assert length(hand(s, me)) == n + 4
  end

  test "Georgiou's controller lives with no life" do
    {s, me, them, [georgiou]} = ready(["Georgiou, Terran Emperor"])
    s = life_at(s, me, 2) |> pass_until(at(1, :end)) |> finish()
    assert s.result == nil and life(s, me) == -1
    assert length(mine(s, me, "Officer")) == 10
    s = State.update_permanent(s, georgiou, &%{&1 | damage: 6}) |> act!(:pass)
    assert s.result.winner == them
  end

  test "Khan is cast from exile" do
    {s, me, _, []} = ready()
    {id, s} = in_graveyard(s, me, "Khan, Vengeful Heart")
    refute Enum.any?(options(s), &match?({:cast_with, ^id, _}, &1))
    {o, s} = State.move(s, me, :graveyard, id, :exile)
    s = cast_with(s, o.id, :from_exile) |> finish(&List.last(&1.options))
    assert [_] = mine(s, me, "Khan, Vengeful Heart")
  end

  test "finality counters on what's cast from the graveyard" do
    {s, me, _, [_]} = ready(["Overflow Submatrix"])
    {id, s} = in_graveyard(s, me, "Storied Veteran")
    s = cast_with(s, id, :from_graveyard) |> finish()
    [veteran] = mine(s, me, "Storied Veteran")
    assert counters(s, veteran.id, :finality) == 1
    {a, s} = in_graveyard(s, me, "Assault Drone")
    {b, s} = in_graveyard(s, me, "Assault Drone")
    {c, s} = in_graveyard(s, me, "Moopsy")
    refute {:cast_with, c, :permitted} in options(s)
    s = cast_with(s, a, :permitted) |> finish()
    [drone] = mine(s, me, "Assault Drone")
    assert counters(s, drone.id, :finality) == 1
    refute {:cast_with, b, :permitted} in options(s)
  end

  test "Zefram Cochrane casts one artifact a turn from the library" do
    {s, me, _, [_]} = ready(["Zefram Cochrane, Warp Pioneer"])
    {b, s} = on_top(s, me, "Tricorder")
    {a, s} = on_top(s, me, "Tricorder")
    s = cast_with(s, a, :library_top) |> finish()
    refute {:cast_with, b, :library_top} in options(s)
  end

  test "Pet Sehlat attacks only with another" do
    {s, _me, _, [sehlat, bear]} = ready(["Pet Sehlat", "Moopsy"])
    s = pass_until(s, at(1, :declare_attackers))
    refute {:attack, sehlat} in options(s)
    s = act!(s, {:attack, bear})
    assert {:attack, sehlat} in options(s)
  end

  test "Species 8472: no artifact blocks it or, an opponent's, targets it" do
    {s, me, them, [species]} = ready(["Species 8472"])
    {drone, s} = put(s, them, "Assault Drone")
    refute Doppelgang.Combat.can_block?(s, State.permanent(s, drone), State.permanent(s, species))
    {_, s} = give(s, me, "Moopsy")
    requirement = {:creature, []}
    ids = fn p -> Doppelgang.Target.candidates(s, requirement, p, {:source, drone}, nil) end
    refute {:permanent, species} in ids.(them)
    assert {:permanent, species} in ids.(me)
  end

  test "Decree of Pain, Common Goal, Hull Breach" do
    {s, me, them, [a, b]} = ready(["Mugato", "Moopsy"])
    {big, s} = put(s, them, "Horta")
    s = play(s, me, "Common Goal", [at_permanent(a), at_permanent(b), at_permanent(big)])
    refute on_battlefield?(s, big)
    {_, s} = put(s, them, "Moopsy")
    n = length(hand(s, me))
    s = play(rich(s, me), me, "Decree of Pain")
    assert length(hand(s, me)) == n + 3
    {x, s} = put(s, them, "Tricorder")
    {y, s} = put(s, them, "Warp Speed")
    s = play(rich(s, me), me, "Hull Breach", [{:modes, [2]}, at_permanent(x), at_permanent(y)])
    refute on_battlefield?(s, x) or on_battlefield?(s, y)
  end

  test "Combadge is copied as it's cast, and two of them get a creature through" do
    {s, me, _, [a, b]} = ready(["Moopsy", "Mugato"])
    s = play(s, me, "Combadge")
    [x, y] = mine(s, me, "Combadge")
    s = activate(rich(s, me), x.id, 0, [at_permanent(a)]) |> finish()
    s = activate(s, y.id, 0, [at_permanent(b)]) |> finish()
    s = pass_until(s, at(1, :declare_attackers)) |> attack([a]) |> finish()
    assert has?(s, a, :unblockable)
  end

  test "De-evolve: its creature types are replaced" do
    {s, me, them, []} = ready()
    {id, s} = put(s, them, "Mugato")
    s = play(s, me, "De-evolve", [at_permanent(id)])
    assert Characteristics.subtypes(s, State.permanent(s, id)) == [:salamander]
    assert size(s, id) == {2, 6} and has?(s, id, :cant_block)
  end

  test "I'm a Doctor, Not a . . . and Khaaan" do
    {s, me, _, [id]} = ready(["Mugato"])
    s = play(s, me, "I'm a Doctor, Not a . . .", [at_permanent(id)])
    assert Characteristics.subtypes(s, State.permanent(s, id)) == [:doctor]
    assert size(s, id) == {8, 8}
    {k, s} = give(s, me, "Khaaaaaaaaaaaannn!")
    s = s |> act!({:cast, k}) |> act!({:x, 4}) |> act!(at_permanent(id)) |> pay() |> finish()
    refute on_battlefield?(s, id)
  end

  test "Flare of Fortitude: the life total stays" do
    {s, me, _, [bear]} = ready(["Moopsy"])
    s = play(s, me, "Flare of Fortitude")
    s = Doppelgang.Events.apply(s, {:lose_life, me, 5})
    assert life(s, me) == 20 and has?(s, bear, :indestructible)
  end

  test "Live Long and Prosper" do
    {s, me, _, []} = ready()
    {_, s} = give(s, me, "Moopsy")
    n = length(hand(s, me))
    s = play(s, me, "Live Long and Prosper")
    assert life(s, me) == 40 and length(hand(s, me)) == 2 * n
  end

  test "Gul Dukat: what they lost, again" do
    {s, me, them, [_]} = ready(["Gul Dukat, Colonial Prefect"])
    s = Doppelgang.Events.apply(s, {:lose_life, them, 3})
    s = pass_until(s, at(1, :end)) |> finish()
    assert life(s, them) == 14 and life(s, me) == 23
  end

  test "two lands revealed, and sacrificed at the next end step" do
    {s, me, _, []} =
      ready(["Will Riker, First in the Field"]) |> then(fn {s, m, t, _} -> {s, m, t, []} end)

    n = Enum.count(s.battlefield, &(:land in &1.card.types))
    {_, s} = on_top(s, me, "Moopsy")
    s = pass_until(s, at(1, :beginning_of_combat)) |> finish()
    assert Enum.count(s.battlefield, &(:land in &1.card.types)) == n + 2
    s = pass_until(s, at(1, :end)) |> finish()
    assert Enum.count(s.battlefield, &(:land in &1.card.types)) == n
  end

  test "Deep Space 9 and Branching Timeline put permanents from the library" do
    {s, me, _, [_]} = ready(["Deep Space 9"], 2)
    {_, s} = on_top(s, me, "Moopsy")
    {_, s} = on_top(s, me, "Command Decision")
    s = play(s, me, "Branching Timeline")
    assert [%{tapped: true}] = mine(s, me, "Moopsy")
    {_, s} = on_top(s, me, "Mugato")
    s = pass_until(s, at(3, :upkeep)) |> finish()
    assert [_] = mine(s, me, "Mugato")
  end

  test "Dathon: another counter of a kind, and Sagas hurt" do
    {s, me, them, [_, saga]} = ready(["Dathon, His Heart Open", "Support Mission"])
    s = State.update_permanent(s, saga, &%{&1 | counters: %{quest: 2}})
    [dathon] = mine(s, me, "Dathon, His Heart Open")
    s = activate(s, dathon.id, 0, [at_permanent(saga)]) |> finish()
    assert counters(s, saga, :quest) == 3
    s = play(s, me, "Year of Hell")
    assert life(s, them) == 16
  end

  test "Beckett Mariner's third promotion" do
    {s, _me, them, [beckett]} = ready(["Beckett Mariner, Impetuous Ensign"])
    s = State.update_permanent(s, beckett, &%{&1 | counters: %{promotion: 2}})
    s = pass_until(s, at(1, :declare_attackers)) |> attack([beckett]) |> finish()
    assert counters(s, beckett, :promotion) == 0
    assert life(s, them) <= 18
  end

  test "Prosper: a card played from exile makes a Treasure" do
    {s, me, _, [_]} = ready(["Prosper, Tome-Bound"])
    s = pass_until(s, at(1, :end)) |> finish()
    s = pass_until(s, at(3, :main1))
    [card] = State.player(s, me).exile
    s = act!(s, {:play_exiled_land, card.id}) |> finish()
    assert [_] = mine(s, me, "Treasure")
  end

  test "Mogis: no creature till devotion is seven; they sacrifice or take 2" do
    {s, _me, them, [mogis]} = ready(["Mogis, God of Slaughter"])
    refute Characteristics.creature?(s, State.permanent(s, mogis))
    s = pass_until(s, at(2, :upkeep)) |> finish()
    assert life(s, them) == 18
  end

  test "Sisay finds a legendary permanent cheaper than her power" do
    {s, me, _, [sisay, _]} = ready(["Sisay, Weatherlight Captain", "Moopsy"])
    {_, s} = put(s, me, "Riku of Many Paths")
    assert size(s, sisay) == {5, 5}
    {_, s} = on_top(s, me, "Stella Lee, Wild Card")
    {_, s} = on_top(s, me, "Horta")
    {_, s} = on_top(s, me, "Gul Dukat, Colonial Prefect")
    s = activate(s, sisay, 0) |> resolve()
    assert length(for {:search, _} = o <- options(s), do: o) == 1
    s = finish(s)
    assert [_] = mine(s, me, "Stella Lee, Wild Card")
  end

  test "Captain Picard's seven officers bring a manned Spacecraft" do
    {s, me, _, [picard | _]} =
      ready(["Captain Jean-Luc Picard" | List.duplicate("Tactical Officer", 7)])

    {_, s} = on_top(s, me, "U.S.S. Cerritos, Following Up")
    s = act!(s, {:activate, picard, 0}) |> finish()
    [ship] = mine(s, me, "U.S.S. Cerritos, Following Up")
    assert counters(s, ship.id, :charge) == 7
  end

  test "The Inner Light: cards for its damage; Sylvia pays with a card" do
    {s, me, _, [bear, light]} = ready(["Mugato", "The Inner Light"])
    s = State.update_permanent(s, light, &%{&1 | counters: %{lore: 1}})
    {_, s} = in_graveyard(s, me, "Command Decision")
    {_, s} = put(s, me, "Sylvia Tilly, Joy of Discovery")
    s = pass_until(s, at(1, :beginning_of_combat)) |> yes()
    assert Enum.any?(State.player(s, me).exile, &(&1.card.name == "Command Decision"))
    s = pass_until(s, at(3, :draw)) |> pass_until(fn s -> s.pending != nil end)
    s = act!(s, at_permanent(bear)) |> finish()
    n = length(hand(s, me))
    s = pass_until(s, at(3, :declare_attackers)) |> attack([bear]) |> finish_combat() |> finish()
    assert length(hand(s, me)) >= n + 6
  end

  test "The Wrath of Khan takes the creature at combat" do
    {s, me, them, []} = ready()
    {big, s} = put(s, them, "Mugato", tapped: true)
    s = play(s, me, "The Wrath of Khan", []) |> finish()
    assert State.permanent(s, big).controller == them
    s = pass_until(s, at(1, :beginning_of_combat)) |> finish()
    o = State.permanent(s, big)
    assert o.controller == me and not o.tapped and has?(s, big, :haste)
  end

  test "Dominion Infiltration copies each for a turn" do
    {s, me, them, []} = ready()
    {a, s} = put(s, them, "Mugato")
    {b, s} = put(s, them, "Moopsy")
    {id, s} = give(s, me, "Dominion Infiltration")

    s =
      s
      |> act!({:cast, id})
      |> act!({:x, 2})
      |> act!(at_permanent(a))
      |> act!(at_permanent(b))
      |> pay()
      |> finish()

    copies = for o <- s.battlefield, o.token, do: o
    assert length(copies) == 2

    assert Enum.all?(
             copies,
             &(has?(s, &1.id, :haste) and :goblin in Characteristics.subtypes(s, &1))
           )

    s = pass_until(s, at(1, :end)) |> finish()
    assert Enum.count(s.battlefield, & &1.token) == 0
  end

  test "Gwyndala's heirloom is attached to her, and copies an Equipment" do
    {s, me, _, [badge]} = ready(["Bat'leth"])
    s = play(s, me, "Gwyndala, the Progeny")
    [g] = mine(s, me, "Gwyndala, the Progeny")
    assert size(s, g.id) == {2, 2}
    s = activate(s, g.id, 0, [at_permanent(badge)]) |> finish()
    assert size(s, g.id) == {3, 1}
  end

  test "Brazen Bluff, Daniels, Chekov" do
    {s, me, them, []} = ready()
    {_, s} = on_top(s, them, "Mugato")
    s = play(s, me, "Ensign Pavel Chekov")
    assert length(State.player(s, them).exile) == 5

    assert Enum.count(State.player(s, them).exile, &({:play_exiled_land, &1.id} in options(s))) ==
             1

    {id, s} = in_graveyard(s, me, "Daniels, Temporal Agent")
    s = act!(s, {:activate_in_graveyard, id, 0}) |> pay() |> finish()
    assert List.last(State.player(s, me).library).card.name == "Daniels, Temporal Agent"
    assert life(s, me) == 22
  end

  # What games of random choices stopped on.
  test "The Caretaker casts the card exiled" do
    {s, me, them, [_]} = ready(["The Caretaker"])
    {_, s} = on_top(s, them, "Mugato")
    {_, s} = on_top(s, them, "Forest")
    s = play(s, me, "Command Decision", [{:modes, [1]}])
    s = pass_until(s, at(1, :end)) |> yes()
    assert [_] = mine(s, me, "Mugato")
  end

  test "Gowron: a Klingon sacrificed for it draws a card, another creature doesn't" do
    {s, me, _, [gowron, bear, klingon]} =
      ready(["Gowron, Eager for Battle", "Moopsy", "Tal Shiar Analyst"])

    {k, s} = put(s, me, "Munitions Enthusiast")
    n = length(hand(s, me))
    s = act!(s, {:activate, gowron, 0}) |> act!({:sacrifice, bear}) |> finish()
    assert length(hand(s, me)) == n
    s = act!(s, {:activate, gowron, 0}) |> act!({:sacrifice, k}) |> finish()
    assert length(hand(s, me)) == n + 1
    assert on_battlefield?(s, klingon)
  end

  test "Tasha Yar's copy; the first spell of the game" do
    {s, me, _, []} = ready()
    {id, s} = in_graveyard(s, me, "Tasha Yar, Out of Time")
    s = act!(s, {:activate_in_graveyard, id, 0}) |> pay() |> finish()
    assert [%{token: true}] = mine(s, me, "Tasha Yar, Out of Time")
    s = play(s, me, "First Contact")
    assert life(s, me) == 22
    s = play(s, me, "First Contact")
    assert life(s, me) == 22
  end

  test "Borg Cube assimilates what it exiled, or exiles" do
    {s, me, them, []} = ready()
    {bear, s} = put(s, them, "Mugato")
    {cube, s} = give(s, me, "Borg Cube")
    s = s |> cast(cube) |> resolve()
    s = if s.pending, do: act!(s, at_permanent(bear)), else: s
    s = finish(s)
    [cube] = mine(s, me, "Borg Cube")
    refute on_battlefield?(s, bear)

    s =
      State.update_permanent(s, cube.id, &%{&1 | counters: %{charge: 12}, summoning_sick: false})

    s =
      pass_until(s, at(1, :declare_attackers))
      |> attack([cube.id])
      |> finish(&List.last(&1.options))

    s = finish(s)
    assert [borg] = mine(s, me, "Mugato")
    assert size(s, borg.id) == {7, 7} and has?(s, borg.id, :flying)
  end

  test "Arcum Dagsson's bargain, Worf's contract, Seven's discard" do
    {s, me, them, [arcum, _]} = ready(["Arcum Dagsson", "Seven of Nine, Unassimilated"], 1)
    {drone, s} = put(s, them, "Assault Drone")
    {_, s} = on_top(s, them, "Warp Core")
    s = activate(s, arcum, 0, [at_permanent(drone)]) |> resolve()
    assert decision(s).player == them
    s = finish(act!(s, :yes))
    assert [_] = mine(s, them, "Warp Core")
    {big, s} = put(s, them, "Moopsy", tapped: true)
    s = play(rich(s, me), me, "Worf, Intelligence Contractor", [])
    o = State.permanent(s, big)
    assert o.controller == me and not o.tapped and has?(s, big, :haste)
    assert :warrior in Characteristics.subtypes(s, o)
  end

  test "counters from a Spacecraft that stops being a creature on the way" do
    {s, me, _, [data, ship]} = ready(["Lieutenant Commander Data", "Romulan Bird-of-Prey"])
    s = State.update_permanent(s, ship, &%{&1 | counters: %{charge: 8}})
    n = length(hand(s, me))
    s = act!(s, {:activate, data, 0})
    s = Enum.reduce(1..3, s, fn _, s -> act!(s, {:remove_counter, ship}) end) |> pay() |> finish()
    assert counters(s, ship, :charge) == 5 and length(hand(s, me)) == n + 1
  end

  test "Branching Timeline's rest goes under the library; All Good Things... share a type" do
    {s, me, _, []} = ready()
    {_, s} = on_top(s, me, "Command Decision")
    s = play(s, me, "Branching Timeline")
    assert hd(State.player(s, me).library).card.name != "Command Decision"
    assert Enum.any?(State.player(s, me).library, &(&1.card.name == "Command Decision"))

    {saga, s} = put(s, me, "All Good Things...", counters: %{lore: 1})
    s = pass_until(s, at(3, :draw))
    {bear, s} = give(s, me, "Moopsy")
    choose = &if({:exile, bear} in &1.options, do: {:exile, bear}, else: hd(&1.options))
    s = s |> pass_until(&(&1.pending != nil)) |> finish(choose)
    assert exiled = Enum.find(State.player(s, me).exile, &(&1.card.name == "Moopsy"))
    assert exiled.id in Enum.map(Doppelgang.Target.exiled_with(s, saga), & &1.id)
    s = State.update_permanent(s, saga, &%{&1 | counters: %{lore: 3}})
    n = life(s, me)
    s = pass_until(s, at(5, :main1)) |> finish()
    assert life(s, me) == n + 10
  end
end
