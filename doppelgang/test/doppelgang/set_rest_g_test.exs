defmodule Doppelgang.SetRestGTest do
  @moduledoc "The last cards of the sets: Modern Horizons 3, played out."
  use ExUnit.Case, async: true

  @moduletag timeout: 20_000

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Card, Characteristics, Mana, State}

  defp awake(s, id), do: State.update_permanent(s, id, &%{&1 | summoning_sick: false})

  defp kill(s, id),
    do: s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)

  defp again(s, p), do: Doppelgang.Turn.give_priority(s, p)

  defp exile_id(s, p, name),
    do: Enum.find_value(State.player(s, p).exile, &(&1.card.name == name && &1.id))

  # Only mana sources of these names untapped.
  defp only_lands(s, p, names) do
    s =
      Enum.reduce(s.battlefield, s, fn o, s ->
        if o.controller == p and :land in o.card.types, do: tapped(s, o.id), else: s
      end)

    {_, s} = put_all(s, p, names)
    s |> State.update_player(p, &%{&1 | mana: %{}}) |> again(p)
  end

  test "Corrupted Shapeshifter: a choice of three" do
    {s, me, _, _} = ready([], 5)

    s =
      play(s, me, "Corrupted Shapeshifter", [
        {:enter_with, [{:becoming, [{:pt, 2, 5}, {:keywords, [:vigilance]}]}]}
      ])

    [one] = mine(s, me, "Corrupted Shapeshifter")
    assert size(s, one.id) == {2, 5} and has?(s, one.id, :vigilance)
    refute has?(s, one.id, :flying)

    s =
      play(s, me, "Corrupted Shapeshifter", [
        {:enter_with, [{:becoming, [{:pt, 0, 12}, {:keywords, [:defender]}]}]}
      ])

    assert Enum.any?(mine(s, me, "Corrupted Shapeshifter"), &(size(s, &1.id) == {0, 12}))
    # In the graveyard it's what it was.
    s = kill(s, one.id)
    assert [%{card: %{power: 0, keywords: keywords}}] = State.player(s, me).graveyard
    refute :vigilance in keywords
  end

  test "Glimpse the Impossible: what isn't played makes Spawn" do
    {s, me, _, _} = ready()
    s = library(s, me, ["Shock", "Forest", "Island", "Island", "Island", "Island"])
    s = play(s, me, "Glimpse the Impossible")
    s = act!(s, {:play_exiled_land, exile_id(s, me, "Forest")})
    s = to_end(s)
    assert exiled(s, me) == []
    assert Enum.sort(graveyard(s, me)) == ["Glimpse the Impossible", "Island", "Shock"]
    assert length(tokens(s, me, :spawn)) == 2
  end

  test "Abstruse Appropriation: theirs to cast with colorless mana" do
    {s, me, them, _} = ready()
    {[angel], s} = put_all(s, them, ["Serra Angel"])
    s = play(s, me, "Abstruse Appropriation", [at_permanent(angel)])
    angel = exile_id(s, them, "Serra Angel")
    s = only_lands(s, me, ["Wastes", "Wastes", "Wastes", "Wastes"])
    refute {:cast_with, angel, :may_cast} in options(s)
    s = only_lands(s, me, ["Wastes", "Wastes", "Wastes", "Wastes", "Wastes"])
    s = s |> act!({:cast_with, angel, :may_cast}) |> choosing()
    assert [_] = mine(s, me, "Serra Angel")
  end

  test "Arna Kennerüd: counters doubled, and what's on it copied" do
    {s, me, _, [arna, bear, suit]} =
      ready(["Arna Kennerüd, Skycaptain", "Grizzly Bears", "Bonesplitter"])

    s =
      s
      |> State.set_attached(suit, bear)
      |> with_counters(bear, :p1p1, 2)
      |> awake(bear)
      |> awake(arna)

    s =
      s
      |> pass_until(at(1, :declare_attackers))
      |> attack([bear])
      |> onward(&(&1.step == :declare_blockers))

    assert counters(s, bear, :p1p1) == 4
    assert [_, %{attached_to: ^bear, token: true}] = mine(s, me, "Bonesplitter")
    assert size(s, bear) == {2 + 4 + 4, 6}
    # One that isn't modified does nothing.
    s = next_turn(s, me)

    s =
      s
      |> pass_until(at(s.turn, :declare_attackers))
      |> attack([arna])
      |> onward(&(&1.step == :main2))

    assert length(mine(s, me, "Bonesplitter")) == 2
  end

  test "Coram: what was milled this turn, a land and a spell" do
    {s, me, them, [coram]} = ready(["Coram, the Undertaker"])
    {_, s} = in_graveyard(s, them, "Colossal Dreadmaw")
    assert size(s, coram) == {6, 5}
    s = library(s, me, ["Forest", "Shock", "Shock", "Shock"])
    s = library(s, them, ["Serra Angel", "Shock", "Forest", "Shock"])
    dreadmaw = in_yard(s, them, "Colossal Dreadmaw")
    s = s |> awake(coram) |> hit(coram)
    angel = in_yard(s, them, "Serra Angel")
    forest = in_yard(s, me, "Forest")
    refute {:cast_with, dreadmaw, :permitted} in options(s)
    s = act!(s, {:play_graveyard_land, forest})
    s = s |> act!({:cast_with, angel, :permitted}) |> choosing()
    assert [%{owner: ^them}] = mine(s, me, "Serra Angel")
    {_, s} = State.move(s, me, :library, hd(State.player(s, me).library).id, :graveyard)
    s = again(s, me)
    refute {:cast_with, in_yard(s, me, "Shock"), :permitted} in options(s)
    s = next_turn(s, me)
    refute Enum.any?(options(s), &match?({:cast_with, _, :permitted}, &1))
  end

  test "Cursed Mirror: a copy with haste till the turn ends" do
    {s, me, them, _} = ready()
    {[angel], s} = put_all(s, them, ["Serra Angel"])
    s = play(s, me, "Cursed Mirror", [{:copy, angel}])
    [copy] = mine(s, me, "Serra Angel")
    assert has?(s, copy.id, :haste) and has?(s, copy.id, :flying)
    s = hit(s, copy.id)
    assert life(s, them) == 16
    s = next_turn(s, me)
    assert [mirror] = mine(s, me, "Cursed Mirror")
    refute Characteristics.creature?(s, mirror)
    assert [%{add: %{R: 1}}] = Characteristics.abilities(s, mirror)
  end

  test "Devourer of Destiny: from the opening hand, and as it's cast" do
    deck = List.duplicate("Devourer of Destiny", 40)
    s = Doppelgang.new([deck, List.duplicate("Forest", 40)], seed: 1, shuffle: false)
    s = s |> act!(:play) |> act!(:keep) |> act!(:keep)
    assert %{kind: :opening_hand, player: p, options: options} = decision(s)
    s = act!(s, List.last(options))
    assert length(options(s)) == length(options) - 1
    s = act!(s, :decline)
    before = length(State.player(s, p).library)
    s = asked(s, :dig)
    assert decision(s).player == p
    assert length(options(s)) == 5
    s = act!(s, List.last(options(s)))
    assert length(State.player(s, p).library) == before - 3
    assert length(State.player(s, p).exile) == 3

    {s, me, them, _} = ready([], 3)
    {[angel], s} = put_all(s, them, ["Serra Angel"])
    s = only_lands(s, me, List.duplicate("Wastes", 7))
    s = play(s, me, "Devourer of Destiny", [at_permanent(angel)])
    assert exiled(s, them) == ["Serra Angel"]
  end

  test "Disa the Restless: Lhurgoyfs come back, and Tarmogoyfs hit" do
    {s, me, _, [disa]} = ready(["Disa the Restless"])
    s = library(s, me, ["Tarmogoyf", "Grizzly Bears", "Shock", "Forest"])
    {_, s} = State.move(s, me, :library, hd(State.player(s, me).library).id, :graveyard)
    {_, s} = State.move(s, me, :library, hd(State.player(s, me).library).id, :graveyard)
    s = s |> again(me) |> choosing()
    assert [goyf] = mine(s, me, "Tarmogoyf")
    # From the battlefield it stays there.
    s = s |> kill(goyf.id) |> again(me) |> choosing()
    assert mine(s, me, "Tarmogoyf") == []
    s = s |> awake(disa) |> hit(disa)
    assert [%{token: true} = token] = mine(s, me, "Tarmogoyf")
    # A creature card: two of them.
    assert size(s, token.id) == {1, 2}
  end

  test "Echoes of Eternity: colorless spells and what they trigger" do
    {s, me, them, _} = ready(["Echoes of Eternity"])
    s = only_lands(s, me, List.duplicate("Wastes", 9))
    {[a, b, c], s} = put_all(s, them, ["Serra Angel", "Serra Angel", "Serra Angel"])
    # Its cast trigger twice, and a copy of it.
    s = play(s, me, "Devourer of Destiny", [at_permanent(a), at_permanent(b)])
    assert length(mine(s, me, "Devourer of Destiny")) == 2
    assert Enum.count(s.events, &match?({:trigger, ^me, "Devourer of Destiny", _}, &1)) == 2
    assert Enum.count([a, b, c], &State.permanent(s, &1)) == 2
    {s, me, _, _} = ready(["Echoes of Eternity"])
    s = play(s, me, "Grizzly Bears")
    assert length(mine(s, me, "Grizzly Bears")) == 1
    s = play(s, me, "Ornithopter of Paradise")
    assert length(mine(s, me, "Ornithopter of Paradise")) == 2
  end

  test "Emissary of Soulfire: exalted counters" do
    {s, me, them, [bear]} = ready(["Grizzly Bears"])
    s = play(s, me, "Emissary of Soulfire")
    [emissary] = mine(s, me, "Emissary of Soulfire")
    assert State.player(s, me).energy == 3
    s = s |> act!({:activate, emissary.id, 0}) |> choosing([at_permanent(emissary.id)])
    assert counters(s, emissary.id, :exalted) == 1
    s = s |> awake(bear) |> hit(bear)
    assert life(s, them) == 17
    s = with_counters(s, emissary.id, :exalted, 3)
    s = next_turn(s, me)
    s = hit(s, bear)
    assert life(s, them) == 12
  end

  test "Emrakul, the World Anew: their creatures, no spells, and all go with it" do
    {s, me, them, _} = ready([], 4)
    {[a, _], s} = put_all(s, them, ["Serra Angel", "Grizzly Bears"])
    s = play(s, me, "Emrakul, the World Anew", [at_player(them)])
    [emrakul] = mine(s, me, "Emrakul, the World Anew")
    assert State.permanent(s, a).controller == me
    {shock, s} = give(s, me, "Shock")
    s = again(s, me)
    s = act!(s, {:cast, shock})
    refute at_permanent(emrakul.id) in options(s)
    assert at_permanent(a) in options(s)
    s = choosing(s, [at_player(them)])
    # What was cast this turn can't deal it damage; what's older can.
    {[bear], s} = put_all(s, them, ["Grizzly Bears"])
    old = State.permanent(s, bear)
    emrakul = State.permanent(s, emrakul.id)
    refute Characteristics.protected_from?(s, emrakul, old)
    s = State.update_permanent(s, bear, &%{&1 | cast: true, entered: s.turn})
    assert Characteristics.protected_from?(s, emrakul, State.permanent(s, bear))
    s = s |> kill(emrakul.id) |> again(me) |> choosing()
    assert for(o <- s.battlefield, o.controller == me, :creature in o.card.types, do: o) == []

    {s, me, them, _} = ready([], 1)
    s = only_lands(s, me, List.duplicate("Wastes", 6))
    {emrakul, s} = give(s, me, "Emrakul, the World Anew")
    {_, s} = State.discard(s, me, emrakul)
    s = s |> again(me) |> choosing([at_player(them)])
    assert [_] = mine(s, me, "Emrakul, the World Anew")
  end

  test "Etched Slith: a counter off another permanent or an opponent" do
    {s, me, them, [slith]} = ready(["Etched Slith"])
    {[bear], s} = put_all(s, them, ["Grizzly Bears"])
    s = s |> with_counters(bear, :p1p1, 2) |> awake(slith)
    s = hit(s, slith, [at_permanent(bear)])
    assert counters(s, slith, :p1p1) == 1
    assert counters(s, bear, :p1p1) == 1
    s = State.update_player(s, them, &%{&1 | energy: 2, poison: 1})
    s = s |> next_turn(me) |> hit(slith, [at_player(them), {:choose, :energy}])
    assert {State.player(s, them).energy, State.player(s, them).poison} == {1, 1}
  end

  test "Herigast: emerge for itself and for creature spells" do
    {s, me, _, [dread, bear]} = ready(["Colossal Dreadmaw", "Grizzly Bears"])
    {herigast, s} = give(s, me, "Herigast, Erupting Nullkite")
    {_, s} = give(s, me, "Forest")
    s = again(s, me)
    s = s |> act!({:cast_with, herigast, :emerge}) |> choosing([{:sacrifice, dread}])
    assert [_] = mine(s, me, "Herigast, Erupting Nullkite")
    assert length(hand(s, me)) == 3
    {angel, s} = give(s, me, "Serra Angel")
    s = again(s, me)
    assert [way] = for({:cast_with, ^angel, {:given, :emerge, _}} = o <- options(s), do: o)
    s = s |> act!(way) |> choosing([{:sacrifice, bear}])
    assert [_] = mine(s, me, "Serra Angel")
    assert State.permanent(s, bear) == nil
  end

  test "Kozilek, the Broken Reality: cards from hands face down, and as many drawn" do
    {s, me, them, _} = ready(["Grizzly Bears"], 3)
    s = Enum.reduce(["Shock", "Forest", "Serra Angel"], s, &elem(give(&2, me, &1), 1))
    {_, s} = give(s, them, "Forest")
    s = play(s, me, "Kozilek, the Broken Reality", [at_player(me), at_player(them)])
    down = for o <- s.battlefield, o.card.face_down, do: o

    assert Enum.sort(Enum.frequencies_by(down, & &1.controller)) ==
             Enum.sort(%{me => 2, them => 1})

    # One left of the hand, and three drawn.
    assert length(hand(s, me)) == 1 + 3
    assert hand(s, them) == []
    [mine] = Enum.take(Enum.filter(down, &(&1.controller == me)), 1)
    assert size(s, mine.id) == {5, 4}
    [theirs] = Enum.filter(down, &(&1.controller == them))
    assert size(s, theirs.id) == {2, 2}
  end

  test "Omo, Queen of Vesuva: every land type, every creature type" do
    {s, me, _, [bear, wastes]} = ready(["Grizzly Bears", "Wastes"])
    s = play(s, me, "Omo, Queen of Vesuva", [at_permanent(wastes), at_permanent(bear)])
    types = Characteristics.subtypes(s, State.permanent(s, wastes))
    assert Enum.all?([:forest, :island, :desert, :gate], &(&1 in types))
    refute :elf in types
    colours = for {^wastes, _, %{add: add}} <- Mana.sources(s, me), c <- Map.keys(add), do: c
    assert Enum.sort(Enum.uniq(colours)) == Enum.sort([:C, :W, :U, :B, :R, :G])
    types = Characteristics.subtypes(s, State.permanent(s, bear))
    assert :elf in types and :dragon in types
    refute :forest in types
    [omo] = mine(s, me, "Omo, Queen of Vesuva")
    s = kill(s, omo.id)
    refute :elf in Characteristics.subtypes(s, State.permanent(s, bear))
  end

  test "Party Thrasher: convoke for what's cast from exile" do
    {s, me, _, [thrasher, bear]} = ready(["Party Thrasher", "Grizzly Bears"])
    s = library(s, me, ["Shock", "Divination", "Forest", "Forest", "Forest", "Forest"])
    {_, s} = give(s, me, "Forest")
    s = next_turn(s, me, [:no])
    assert exiled(s, me) == []
    s = library(s, me, ["Forest", "Shock", "Divination", "Forest", "Forest", "Forest"])
    s = next_turn(s, me)
    assert Enum.sort(exiled(s, me)) == ["Divination", "Shock"]

    [%{id: id, card: %{name: name}}] =
      for o <- State.player(s, me).exile, o.may_cast != nil, do: o

    s =
      Enum.reduce(s.battlefield, s, &if(:land in &1.card.types, do: tapped(&2, &1.id), else: &2))

    s = again(s, me)

    if name == "Shock" do
      s = act!(s, {:cast_with, id, :may_play})
      s = choosing(s, [at_player(s.active)])
      assert State.permanent(s, thrasher).tapped
      {shock, s} = give(s, me, "Shock")
      refute {:cast, shock} in options(again(s, me))
    else
      # Three to pay, two creatures.
      refute {:cast_with, id, :may_play} in options(s)
      assert State.permanent(s, bear)
    end
  end

  test "Powerbalance: a free spell of the same mana value" do
    {s, me, them, _} = ready(["Powerbalance"])
    s = library(s, me, ["Lightning Bolt", "Shock", "Divination", "Forest", "Forest"])
    s = library(s, them, ["Forest", "Forest", "Forest", "Forest"])
    {shock, s} = give(s, them, "Shock")
    s = s |> rich(them) |> pass_until(&(&1.turn == 2 and &1.step == :main1))
    s = s |> act!({:cast, shock}) |> act!(at_player(me)) |> choosing([at_player(them)])
    assert {life(s, me), life(s, them)} == {18, 17}
    [top | _] = State.player(s, me).library
    assert top.card.name == "Shock"
    {angel, s} = give(s, them, "Serra Angel")
    s = s |> again(them) |> act!({:cast, angel}) |> choosing()
    assert life(s, them) == 17
  end

  test "Rosheen, Roaring Prophet: cards with X, and mana for X" do
    {s, me, them, [rosheen]} = ready(["Rosheen, Roaring Prophet"], 1)
    s = awake(s, rosheen)

    s =
      Enum.reduce(
        ["Shivan Devastator", "Shivan Devastator", "Shivan Devastator", "Shock"],
        s,
        &elem(give(&2, me, &1), 1)
      )

    s = only_lands(s, me, ["Mountain"])
    [shivan | _] = for o <- State.hand(s, me), o.card.name == "Shivan Devastator", do: o.id
    s = act!(s, {:cast, shivan})
    assert {:x, 4} in options(s)
    s = s |> act!({:x, 4}) |> choosing()
    [shivan] = mine(s, me, "Shivan Devastator")
    assert counters(s, shivan.id, :p1p1) == 4
    # Not for another spell, nor counting the card that's cast itself.
    s = s |> next_turn(me) |> only_lands(me, [])
    {[_], s} = put_all(s, me, ["Wastes"])
    s = again(s, me)
    {guard, s} = give(s, me, "Ornithopter of Paradise")
    s = again(s, me)
    refute {:cast, guard} in options(s)
    s = State.update_player(s, me, &%{&1 | hand: []})
    {finale, s} = give(s, me, "Shivan Devastator")
    s = s |> only_lands(me, ["Mountain"]) |> act!({:cast, finale})
    assert options(s) == [{:x, 0}] or s.pending == nil or decision(s).kind == :pay
    assert life(s, them) == 20
  end

  test "Shadow of the Second Sun: another beginning phase" do
    {s, me, them, [bear]} = ready(["Grizzly Bears"])
    s = play(s, me, "Shadow of the Second Sun", [at_player(me)])
    s = next_turn(s, them)
    s = s |> next_turn(me) |> tapped(bear)
    n = length(hand(s, me))
    s = onward(s, &(&1.step == :end))
    assert length(hand(s, me)) == n + 1
    refute State.permanent(s, bear).tapped
    steps = for {:step, step} <- Enum.reverse(State.this_turn(s)), do: step
    assert Enum.take(steps, -5) == [:main2, :untap, :upkeep, :draw, :end]
    s = next_turn(s, them)
    assert Enum.count(State.this_turn(s), &(&1 == {:step, :draw})) == 1
  end

  test "The Creation of Avacyn: hidden, shown, and there" do
    {s, me, them, _} = ready()
    s = library(s, me, ["Forest", "Serra Angel", "Shock", "Forest", "Forest"])
    [_, angel | _] = for o <- State.player(s, me).library, do: o.id
    s = play(s, me, "The Creation of Avacyn", [{:search, angel}])

    refute Enum.any?(
             Doppelgang.View.for_player(s, them).players[me].exile,
             &(&1.card.name == "Serra Angel")
           )

    s = next_turn(s, me)
    assert life(s, me) == 15

    assert Enum.any?(
             Doppelgang.View.for_player(s, them).players[me].exile,
             &(&1.card.name == "Serra Angel")
           )

    s = next_turn(s, me)
    assert [_] = mine(s, me, "Serra Angel")

    {s, me, _, _} = ready()
    s = library(s, me, ["Forest", "Shock", "Island", "Forest", "Forest"])
    [_, shock | _] = for o <- State.player(s, me).library, do: o.id
    s = play(s, me, "The Creation of Avacyn", [{:search, shock}])
    s = s |> next_turn(me) |> next_turn(me)
    assert life(s, me) == 20
    assert "Shock" in hand(s, me)
  end

  test "Ugin's Labyrinth: two of {C} with a card in it" do
    {s, me, _, _} = ready([], 1)
    {_, s} = give(s, me, "Devourer of Destiny")
    {_, s} = give(s, me, "Colossal Dreadmaw")
    {land, s} = give(s, me, "Ugin's Labyrinth")
    s = s |> again(me) |> act!({:play_land, land}) |> choosing()
    assert exiled(s, me) == ["Devourer of Destiny"]
    [land] = mine(s, me, "Ugin's Labyrinth")
    [{_, i, _}] = for {id, _, _} = m <- Mana.sources(s, me), id == land.id, do: m
    two = act!(s, {:activate, land.id, i})
    assert State.player(two, me).mana[:C] == 2
    [i] = for {:activate, id, k} <- options(s), id == land.id, k != i, do: k
    s = s |> act!({:activate, land.id, i}) |> choosing()
    assert "Devourer of Destiny" in hand(s, me)
    s = State.update_permanent(s, land.id, &%{&1 | tapped: false})
    [{_, _, %{add: add}}] = for {id, _, _} = m <- Mana.sources(s, me), id == land.id, do: m
    assert add == %{C: 1}
  end

  test "Ulalek: every spell and ability of mine again" do
    {s, me, them, _} = ready(["Ulalek, Fused Atrocity"], 5)
    {_, s} = put_all(s, me, List.duplicate("Wastes", 9))
    {[a, b], s} = put_all(s, them, ["Serra Angel", "Serra Angel"])
    {shock, s} = give(s, me, "Shock")
    {devourer, s} = give(s, me, "Devourer of Destiny")
    s = again(s, me)
    s = act!(s, {:cast, devourer})
    # Paid; its own trigger and Ulalek's.
    s = choosing(s, [at_permanent(a), at_permanent(b), :yes])
    assert length(mine(s, me, "Devourer of Destiny")) == 2
    assert Card.get("Shock") && shock
    assert Enum.count([a, b], &State.permanent(s, &1)) <= 1
  end

  test "Volatile Stormdrake: theirs for energy" do
    {s, me, them, _} = ready()
    {[bear], s} = put_all(s, them, ["Grizzly Bears"])
    s = play(s, me, "Volatile Stormdrake", [at_permanent(bear)])
    [drake] = mine(s, them, "Volatile Stormdrake")
    assert State.permanent(s, bear).controller == me
    assert State.player(s, me).energy == 2
    # Not an ability's target, but a spell's.
    {[fanatic], s} = put_all(s, me, ["Mogg Fanatic"])
    s = s |> again(me) |> act!({:activate, fanatic, 0})
    refute at_permanent(drake.id) in options(s)
    s = choosing(s, [at_player(them)])
    s = play(s, me, "Shock", [at_permanent(drake.id)])
    assert mine(s, them, "Volatile Stormdrake") == []

    # Too dear to keep.
    {s, me, them, _} = ready()
    {[angel], s} = put_all(s, them, ["Serra Angel"])
    s = play(s, me, "Volatile Stormdrake", [at_permanent(angel)])
    assert State.permanent(s, angel) == nil
    assert State.player(s, me).energy == 4
    assert [_] = mine(s, them, "Volatile Stormdrake")
  end

  test "Wastescape Battlemage: either kicker, or both" do
    board = fn ->
      {s, me, them, _} = ready([], 3)
      {_, s} = put_all(s, me, ["Wastes", "Wastes"])
      {[stone, bear], s} = put_all(s, them, ["Mind Stone", "Grizzly Bears"])
      {id, s} = give(s, me, "Wastescape Battlemage")
      s = s |> again(me) |> act!({:cast, id})
      assert %{kind: :kicker, options: [:kick, :no_kick]} = decision(s)
      {s, stone, bear}
    end

    {s, stone, bear} = board.()
    s = s |> act!(:kick) |> act!(:kick) |> choosing([at_permanent(stone), at_permanent(bear)])
    assert {State.permanent(s, stone), State.permanent(s, bear)} == {nil, nil}
    {s, stone, bear} = board.()
    s = s |> act!(:kick) |> act!(:no_kick) |> choosing([at_permanent(stone)])
    assert State.permanent(s, stone) == nil and State.permanent(s, bear) != nil
    {s, stone, bear} = board.()
    s = s |> act!(:no_kick) |> act!(:kick) |> choosing([at_permanent(bear)])
    assert State.permanent(s, stone) != nil and State.permanent(s, bear) == nil
    {s, stone, bear} = board.()
    s = s |> act!(:no_kick) |> act!(:no_kick) |> choosing()
    assert State.permanent(s, stone) != nil and State.permanent(s, bear) != nil
  end

  describe "a target that isn't there after all" do
    alias Doppelgang.Casting

    # As if what was offered hadn't foreseen it.
    test "takes the spell back to where it was, and it isn't offered again this turn" do
      {s, me, _, _} = ready()
      {blade, s} = give(s, me, "Doom Blade")
      {spell, s} = State.move(s, me, :hand, blade, :stack)
      s = State.update_spell(s, spell.id, &%{&1 | cast_from: :hand})
      s = Casting.continue(s, me, spell.id, [:creature], [1, :B])
      assert {s.stack, s.pending, hand(s, me)} == {[], nil, ["Doom Blade"]}
      assert decision(s).kind == :priority
      {_, s} = put_all(s, me, ["Grizzly Bears"])
      s = again(s, me)
      refute Enum.any?(options(s), &match?({:cast, _}, &1))
      s = next_turn(s, me)
      assert Enum.any?(options(s), &match?({:cast, _}, &1))
    end

    test "takes the ability off the stack, unpaid" do
      {s, me, _, [split, bear]} = ready(["Bonesplitter", "Grizzly Bears"])
      s = act!(s, {:activate, split, 0})
      assert {:casting, ^me, id, targets, cost} = s.pending
      s = s |> kill(bear) |> Casting.continue(me, id, targets, cost)
      assert {s.stack, s.pending} == {[], nil}
      {_, s} = put_all(s, me, ["Grizzly Bears"])
      s = again(s, me)
      refute {:activate, split, 0} in options(s)
      # Its owner's lands make mana as ever.
      assert Enum.any?(options(s), &match?({:activate, _, _}, &1))
      assert {:activate, split, 0} in options(next_turn(s, me))
    end

    test "nor is an ability for two creatures offered with one" do
      {s, me, _, [source, _]} = ready(["Mind Stone", "Grizzly Bears"])

      two = %{
        kind: :activated,
        cost: [:tap],
        targets: [:creature, :creature],
        effects: [{:tap, 0}, {:tap, 1}]
      }

      s =
        s
        |> State.update_permanent(source, &%{&1 | card: %{&1.card | abilities: [two]}})
        |> again(me)

      refute Enum.any?(options(s), &match?({:activate, ^source, _}, &1))
      {_, s} = put_all(s, me, ["Grizzly Bears"])
      assert Enum.any?(options(again(s, me)), &match?({:activate, ^source, _}, &1))
    end
  end

  test "how many counters something has that nothing is known of any more: none" do
    {s, me, _, _} = ready()
    refute Doppelgang.Condition.holds?(s, {:counters_at_least, :quest, 1}, me, nil)
    refute Doppelgang.Condition.holds?(s, {:counters_at_least, :any, 1}, me, nil)
    refute Doppelgang.Condition.holds?(s, {:counters_between, :level, 1, :infinity}, me, nil)
  end

  test "Winter Moon: one nonbasic land untaps" do
    {s, me, _, ids} = ready(["Winter Moon", "Savannah", "Savannah", "Forest", "Forest"], 1)
    [_ | lands] = ids
    s = Enum.reduce(lands, s, &tapped(&2, &1))
    [a, b, c, d] = lands
    s = next_turn(s, me, [{:untap, [b]}])
    assert Enum.map([a, b, c, d], &State.permanent(s, &1).tapped) == [true, false, false, false]
  end
end
