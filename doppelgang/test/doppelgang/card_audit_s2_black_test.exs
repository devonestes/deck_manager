defmodule Doppelgang.CardAuditS2BlackTest do
  # Black and black gold creatures of On a Stick, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp no_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp attacking(s, a, b), do: s |> to_attacks() |> no_hand(a) |> no_hand(b)
  defp tapped?(s, id), do: State.permanent(s, id).tapped
  defp library(s, p), do: for(o <- State.player(s, p).library, do: o.card.name)

  defp until_asked(s),
    do: if(s.pending || s.stack == [], do: s, else: s |> act!(:pass) |> until_asked())

  defp prefer(words), do: fn d -> Enum.find(words, hd(d.options), &(&1 in d.options)) end

  defp graveyards(s, p, names),
    do: Enum.reduce(names, s, &elem(in_graveyard(&2, p, &1), 1))

  defp kill(s, ids),
    do:
      s
      |> State.without([])
      |> then(fn s -> Enum.reduce(ids, s, &State.destroy(&2, State.permanent(&2, &1))) end)

  # What `fun` does to the state is seen by triggers once somebody gets priority.
  defp seen(s), do: act!(s, :pass)

  # To `p`'s priority in the main phase with the triggers on the stack resolved.
  defp unblocked(s) do
    cond do
      s.step in [:end_of_combat, :main2] -> s
      s.pending && decision(s).kind in [:block, :attack] -> s |> act!(:done) |> unblocked()
      s.pending -> s
      true -> s |> act!(:pass) |> unblocked()
    end
  end

  describe "Accursed Marauder" do
    test "each sacrifices a nontoken creature of their choice; alone it goes itself" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Accursed Marauder")
      {bears, s} = put(s, b, "Grizzly Bears")
      {token, s} = put(s, b, "Grizzly Bears", token: true)
      {wurm, s} = put(s, b, "Wurmcoil Engine")
      s = s |> lands(a, "Swamp", 2) |> cast(card) |> until_asked()
      # In turn order, each knowing what was chosen before.
      s = s |> act!(hd(options(s))) |> until_asked()
      assert %{player: ^b} = decision(s)
      assert length(options(s)) == 2
      s = s |> act!(Enum.find(options(s), &(elem(&1, 1) == bears))) |> finish()
      refute on_battlefield?(s, bears)
      assert on_battlefield?(s, wurm) and on_battlefield?(s, token)
      assert graveyard(s, a) == ["Accursed Marauder"]
    end
  end

  describe "Big Game Hunter" do
    test "power 4 or more only; shrunk in response it lives" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Big Game Hunter")
      {_, s} = put(s, b, "Grizzly Bears")
      {wurm, s} = put(s, b, "Wurmcoil Engine")
      s = s |> lands(a, "Swamp", 3) |> cast(card) |> until_asked()
      s = if s.pending, do: act!(s, hd(options(s))), else: s

      small =
        State.add_effect(s, wurm, %{power: -3, toughness: 0, until: :end_of_turn}) |> resolve()

      assert on_battlefield?(small, wurm)
      s = resolve(s)
      refute on_battlefield?(s, wurm)
    end
  end

  describe "Blood Artist" do
    test "its own death and each other's at the same time" do
      {s, a, b} = table()
      {artist, s} = put(s, a, "Blood Artist")
      {bears, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Grizzly Bears")

      s =
        s |> kill([artist, bears, theirs]) |> seen() |> finish(prefer([{:target, {:player, b}}]))

      assert life(s, b) == 17 and life(s, a) == 23
    end

    test "any player may be the target" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Blood Artist")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> kill([bears]) |> seen()
      assert Enum.sort(targets(s)) == [{:player, 0}, {:player, 1}]
      s = s |> act!({:target, {:player, a}}) |> resolve()
      assert life(s, a) == 20
    end
  end

  describe "Boggart Trawler" do
    test "exiles a graveyard; the land costs 3 life or is tapped" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Boggart Trawler")
      s = s |> graveyards(b, ["Forest", "Grizzly Bears"]) |> graveyards(a, ["Forest"])
      cast = s |> lands(a, "Swamp", 3) |> cast(card) |> until_asked()
      cast = cast |> act!({:target, {:player, b}}) |> resolve()
      assert length(exiled(cast, b)) == 2 and graveyard(cast, a) == ["Forest"]
      s = act!(s, {:play_land_back, card})
      assert length(options(s)) == 2

      results =
        for o <- options(s) do
          t = act!(s, o)
          {life(t, a), tapped?(t, the(t, a, "Boggart Bog"))}
        end

      assert Enum.sort(results) == [{17, false}, {20, true}]
    end
  end

  describe "Grave Researcher" do
    test "surveil 1, then prepared with three creature cards; Reanimate costs its mana value" do
      {s, a, b} = table()
      {researcher, s} = put(s, a, "Grave Researcher")
      s = s |> graveyards(a, ["Grizzly Bears", "Grizzly Bears"]) |> lands(a, "Swamp", 1)
      s = graveyards(s, b, ["Wurmcoil Engine"])
      s = pass_until(s, at(3, :upkeep))
      {_, s} = on_top(s, a, "Courser of Kruphix")
      s = until_asked(s)
      assert decision(s).kind == :surveil or length(options(s)) == 2
      done = for o <- options(s), do: s |> act!(o) |> finish() |> pass_until(at(3, :main1))

      assert Enum.sort(for(t <- done, do: {:cast_with, researcher, :prepared} in options(t))) ==
               [false, true]

      s = Enum.find(done, &({:cast_with, researcher, :prepared} in options(&1)))
      s = act!(s, {:cast_with, researcher, :prepared})
      wurm = Enum.find(State.player(s, b).graveyard, &(&1.card.name == "Wurmcoil Engine")).id
      assert length(targets(s)) == 4
      s = s |> act!({:target, {:card, wurm}}) |> pay() |> resolve()
      assert [_] = mine(s, a, "Wurmcoil Engine")
      assert life(s, a) == 14
      refute {:cast_with, researcher, :prepared} in options(s)
      assert "Reanimate" not in graveyard(s, a)
    end
  end

  describe "Murderous Rider" do
    test "Swift End, then the creature; dead it goes under its owner's library" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Murderous Rider")
      {walker, s} = put(s, b, "Vraska, Golgari Queen", counters: %{loyalty: 4})
      s = s |> lands(a, "Swamp", 6) |> act!({:cast_with, card, :adventure})
      s = s |> act!(perm(walker)) |> pay() |> resolve()
      refute on_battlefield?(s, walker)
      assert life(s, a) == 18
      [%{id: id}] = State.player(s, a).exile
      s = s |> act!({:cast_with, id, :on_adventure}) |> pay() |> resolve()
      rider = the(s, a, "Murderous Rider")
      assert has?(s, rider, :lifelink)
      s = s |> kill([rider]) |> seen()
      assert graveyard(s, a) == ["Murderous Rider"]
      s = resolve(s)
      assert graveyard(s, a) == [] and List.last(library(s, a)) == "Murderous Rider"
    end

    test "Swift End with its target gone: no life lost, the graveyard, no creature later" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Murderous Rider")
      {bears, s} = put(s, b, "Grizzly Bears")
      {bolt, s} = give(s, b, "Lightning Bolt")
      s = s |> lands(a, "Swamp", 6) |> lands(b, "Mountain", 1)
      s = s |> act!({:cast_with, card, :adventure}) |> act!(perm(bears)) |> pay()
      s = s |> act!(:pass) |> cast(bolt, [{:permanent, bears}]) |> resolve()
      assert graveyard(s, a) == ["Murderous Rider"] and exiled(s, a) == []
      assert life(s, a) == 20
    end
  end

  describe "Nighthowler" do
    test "both graveyards count; bestowed both get it; its bearer dead it stays" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Nighthowler")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = graveyards(s, a, ["Grizzly Bears", "Forest"]) |> graveyards(b, ["Wurmcoil Engine"])
      s = lands(s, a, "Swamp", 4)
      alone = s |> cast(card) |> resolve()
      assert size(alone, the(alone, a, "Nighthowler")) == {2, 2}
      s = s |> act!({:cast_with, card, :bestow}) |> act!(perm(bears)) |> pay() |> resolve()
      howler = the(s, a, "Nighthowler")
      assert size(s, bears) == {4, 4}
      refute Characteristics.creature?(s, State.permanent(s, howler))
      s = s |> kill([bears]) |> seen()
      assert size(s, howler) == {3, 3}
    end

    test "with an empty graveyard it dies, and then is there itself" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Nighthowler")
      s = s |> lands(a, "Swamp", 3) |> cast(card) |> resolve()
      assert graveyard(s, a) == ["Nighthowler"]
    end
  end

  test "Salt Vampire: a nonland card or none; that player then draws" do
    {s, a, b} = table()
    {card, s} = give(s, a, "Salt Vampire")
    s = no_hand(s, b)
    {bolt, s} = give(s, b, "Lightning Bolt")
    {land, s} = give(s, b, "Mountain")
    s = s |> lands(a, "Swamp", 2) |> cast(card) |> until_asked()
    s = if targets(s) != [], do: s |> act!({:target, {:player, b}}) |> until_asked(), else: s
    no = finish(s, prefer([:no, :decline, :done]))
    assert Enum.sort(hand(no, b)) == ["Lightning Bolt", "Mountain"] and exiled(no, b) == []
    yes = finish(s, prefer([:yes, {:choose, bolt}]))
    assert exiled(yes, b) == ["Lightning Bolt"] and length(hand(yes, b)) == 2
    asked = if :yes in options(s), do: act!(s, :yes), else: s
    refute {:choose, land} in options(asked)
  end

  describe "Shriekmaw" do
    test "evoked: destroys and is sacrificed; fear" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Shriekmaw")
      {bears, s} = put(s, b, "Grizzly Bears")
      {thopter, s} = put(s, b, "Ornithopter of Paradise")
      {rider, s} = put(s, b, "Murderous Rider")
      s = s |> lands(a, "Swamp", 5)
      evoked = s |> act!({:cast_with, card, :evoke}) |> pay() |> finish()
      assert graveyard(evoked, a) == ["Shriekmaw"]
      refute on_battlefield?(evoked, bears)
      s = s |> cast(card) |> until_asked()
      if s.pending, do: assert(targets(s) == [{:permanent, bears}])
      s = finish(s)
      maw = the(s, a, "Shriekmaw")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers)) |> attack([maw])
      assert Enum.sort(for {:block, x, _} <- options(s), do: x) == Enum.sort([thopter, rider])
      assert bears
    end
  end

  describe "Syr Konrad, the Grim" do
    test "creatures dying, milled, discarded and leaving your graveyard" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Syr Konrad, the Grim")
      {bears, s} = put(s, b, "Grizzly Bears")
      {_, s} = on_top(s, b, "Grizzly Bears")
      {_, s} = on_top(s, a, "Lightning Bolt")
      s = lands(s, a, "Swamp", 5)
      died = s |> kill([bears]) |> seen() |> resolve()
      assert life(died, b) == 19
      s = s |> activate(the(s, a, "Syr Konrad, the Grim"), 0) |> finish()
      assert life(s, b) == 19 and graveyard(s, a) == ["Lightning Bolt"]
      # Out of your graveyard, not another's: Nesting... a creature card exiled for scavenge.
      {krushok, s} = in_graveyard(s, a, "Bannerhide Krushok")
      s = s |> lands(a, "Forest", 7) |> act!({:activate_in_graveyard, krushok, 0})
      s = s |> act!(hd(options(s))) |> pay() |> finish()
      assert life(s, b) == 18
      {trawler, s} = give(s, a, "Boggart Trawler")
      s = s |> lands(a, "Swamp", 3) |> cast(trawler) |> until_asked()
      s = s |> act!({:target, {:player, b}}) |> finish()
      assert life(s, b) == 18
    end

    test "dying with others he sees them, not himself; a token too" do
      {s, a, b} = table()
      {konrad, s} = put(s, a, "Syr Konrad, the Grim")
      {bears, s} = put(s, a, "Grizzly Bears")
      {token, s} = put(s, b, "Grizzly Bears", token: true)
      s = s |> kill([konrad, bears, token]) |> seen() |> finish()
      assert life(s, b) == 18
    end
  end

  test "Umbral Collar Zealot: another creature or artifact, at instant speed" do
    {s, a, _} = table()
    {zealot, s} = put(s, a, "Umbral Collar Zealot")
    refute {:activate, zealot, 0} in options(s)
    {bears, s} = put(s, a, "Grizzly Bears")
    {ring, s} = put(s, a, "Sol Ring")
    s = act!(s, {:activate, zealot, 0})
    assert Enum.sort(for {:sacrifice, id} <- options(s), do: id) == Enum.sort([bears, ring])
    s = s |> act!({:sacrifice, ring}) |> until_asked()
    assert on_battlefield?(s, bears) and length(options(s)) == 2
  end

  describe "Hogaak, Arisen Necropolis" do
    test "convoke and delve only, from the graveyard" do
      {s, a, _} = table()
      {hogaak, s} = in_graveyard(s, a, "Hogaak, Arisen Necropolis")
      s = s |> lands(a, "Swamp", 9) |> graveyards(a, List.duplicate("Forest", 5))
      way = fn s -> Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == hogaak)) end
      assert way.(s) == nil
      # Colours only from creatures: one white creature won't do for {B/G}.
      {_, s2} = put(s, a, "Blood Artist")
      {_, white} = put(s2, a, "Doomed Traveler")
      assert way.(white) == nil
      {_, s} = put(s2, a, "Grizzly Bears", summoning_sick: true)
      s = act!(s, way.(s))

      s =
        Enum.reduce(1..12, s, fn _, s ->
          if s.pending, do: act!(s, hd(options(s))), else: s
        end)

      s = resolve(s)
      hogaak = the(s, a, "Hogaak, Arisen Necropolis")
      assert has?(s, hogaak, :trample) and length(exiled(s, a)) == 5
      refute Enum.any?(mine(s, a, "Swamp"), & &1.tapped)
    end
  end

  describe "Seedship Broodtender" do
    test "mills three; sacrificed for a creature card there already" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Seedship Broodtender")
      {wurm, s} = in_graveyard(s, a, "Wurmcoil Engine")
      s = s |> lands(a, "Swamp", 4) |> lands(a, "Forest", 4) |> cast(card) |> resolve()
      assert length(graveyard(s, a)) == 4
      tender = the(s, a, "Seedship Broodtender")
      s = act!(s, {:activate, tender, 0})
      assert targets(s) == [{:card, wurm}]
      s = s |> act!({:target, {:card, wurm}}) |> pay() |> resolve()
      assert [_] = mine(s, a, "Wurmcoil Engine")
      assert "Seedship Broodtender" in graveyard(s, a)
    end
  end

  describe "Thalia and The Gitrog Monster" do
    test "opponents' creatures and nonbasics enter tapped; two lands a turn" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Thalia and The Gitrog Monster")
      {one, s} = give(s, a, "Forest")
      {two, s} = give(s, a, "Forest")
      {three, s} = give(s, a, "Forest")
      s = s |> act!({:play_land, one}) |> act!({:play_land, two})
      refute {:play_land, three} in options(s)
      s = pass_until(s, at(2, :main1)) |> no_hand(b)

      for {name, tapped} <- [{"Forest", false}, {"Wooded Foothills", true}, {"Dryad Arbor", true}] do
        {land, s} = give(s, b, name)
        s = act!(s, {:play_land, land})
        assert tapped?(s, the(s, b, name)) == tapped
      end

      {bears, s} = give(s, b, "Grizzly Bears")
      {ring, s} = give(s, b, "Sol Ring")
      s = s |> lands(b, "Forest", 3) |> cast(bears) |> resolve() |> cast(ring) |> resolve()
      assert tapped?(s, the(s, b, "Grizzly Bears")) and not tapped?(s, the(s, b, "Sol Ring"))
    end

    test "attacking: a creature or land must be sacrificed, then a card" do
      {s, a, b} = table()
      {thalia, s} = put(s, a, "Thalia and The Gitrog Monster")
      {_, s} = put(s, a, "Sol Ring")
      {land, s} = put(s, a, "Forest")
      s = attacking(s, a, b) |> act!({:attack, thalia}) |> act!(:done) |> until_asked()
      assert Enum.sort(for o <- options(s), do: elem(o, 1)) == Enum.sort([thalia, land])
      s = s |> act!(Enum.find(options(s), &(elem(&1, 1) == land))) |> resolve()
      assert length(hand(s, a)) == 1 and graveyard(s, a) == ["Forest"]
    end
  end

  describe "Olivia, Mobilized for War" do
    test "discard: a counter, haste this turn, a Vampire for good" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Olivia, Mobilized for War")
      s = no_hand(s, a)
      {bears, s} = give(s, a, "Grizzly Bears")
      {_, s} = give(s, a, "Forest")
      s = s |> lands(a, "Forest", 2) |> cast(bears) |> until_asked()
      no = s |> act!(:no) |> resolve()
      assert hand(no, a) == ["Forest"]
      s = finish(s, prefer([:yes]))
      id = the(s, a, "Grizzly Bears")
      assert size(s, id) == {3, 3} and has?(s, id, :haste) and hand(s, a) == []
      assert Enum.sort(Characteristics.subtypes(s, State.permanent(s, id))) == [:bear, :vampire]
      s = pass_until(s, at(2, :main1))
      refute has?(s, id, :haste)
      assert :vampire in Characteristics.subtypes(s, State.permanent(s, id))
    end

    test "no card, nothing asked" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Olivia, Mobilized for War")
      s = no_hand(s, a)
      {bears, s} = give(s, a, "Grizzly Bears")
      s = s |> lands(a, "Forest", 2) |> cast(bears) |> resolve()
      assert s.stack == [] and size(s, the(s, a, "Grizzly Bears")) == {2, 2}
    end
  end

  describe "Zurgo Stormrender" do
    test "the Warrior: a card if it died attacking, a life if sacrificed after" do
      {s, a, b} = table()
      {zurgo, s} = put(s, a, "Zurgo Stormrender")
      {wurm, s} = put(s, b, "Wurmcoil Engine")

      s =
        attacking(s, a, b) |> act!({:attack, zurgo}) |> act!(:done) |> act!(:pass) |> act!(:pass)

      s = finish(s)
      assert [warrior] = tokens(s, a)
      assert warrior.tapped and warrior.id in s.attackers and size(s, warrior.id) == {1, 1}
      assert Characteristics.colours(s, warrior) == [:R]
      s = pass_until(s, &(&1.pending != nil))
      blocked = s |> block([{wurm, warrior.id}]) |> unblocked()
      blocked = finish(blocked)
      # Zurgo's 3, the Wurm's 6 with lifelink.
      assert length(hand(blocked, a)) == 1 and life(blocked, b) == 23
      free = s |> act!(:done) |> pass_until(at(3, :end))
      assert life(free, b) == 16
      free = pass_until(free, at(4, :upkeep))
      assert tokens(free, a) == [] and life(free, b) == 15 and hand(free, a) == []
    end

    test "leaving with it, he still sees the token" do
      {s, a, b} = table()
      {zurgo, s} = put(s, a, "Zurgo Stormrender")
      {token, s} = put(s, a, "Grizzly Bears", token: true)
      {theirs, s} = put(s, b, "Grizzly Bears", token: true)
      s = s |> kill([zurgo, token, theirs]) |> seen() |> finish()
      assert life(s, b) == 19
    end
  end

  describe "Thief of Sanity" do
    test "one of three, face down to the opponent, cast later for any mana" do
      {s, a, b} = table()
      {thief, s} = put(s, a, "Thief of Sanity")
      s = attacking(s, a, b)
      {_, s} = on_top(s, b, "Lightning Bolt")
      {_, s} = on_top(s, b, "Wurmcoil Engine")
      {_, s} = on_top(s, b, "Forest")

      s =
        s
        |> act!({:attack, thief})
        |> act!(:done)
        |> pass_until(&(&1.pending != nil and &1.step == :combat_damage))

      assert decision(s).player == a and length(options(s)) == 3

      bolt =
        Enum.find(options(s), fn {:take, [id]} ->
          Enum.any?(
            State.player(s, b).library,
            &(&1.id == id and &1.card.name == "Lightning Bolt")
          )
        end)

      land =
        Enum.find(options(s), fn {:take, [id]} ->
          Enum.any?(State.player(s, b).library, &(&1.id == id and &1.card.name == "Forest"))
        end)

      s0 = s
      s = s |> act!(bolt) |> resolve()
      assert "Forest" in graveyard(s, b) and "Wurmcoil Engine" in graveyard(s, b)
      [%{id: id} = card] = State.player(s, b).exile
      assert card.card.name == "Lightning Bolt"
      [theirs] = Doppelgang.view(s, b).players[b].exile
      refute theirs.card.name == "Lightning Bolt"
      # The Thief gone, several turns later, off an Island.
      s = State.without(s, [thief]) |> lands(a, "Island", 1) |> pass_until(at(5, :main1))
      way = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == id))
      s = s |> act!(way) |> act!({:target, {:player, b}}) |> pay() |> resolve()
      assert life(s, b) == 15 and "Lightning Bolt" in graveyard(s, b)
      # A land can't be cast.
      s = s0 |> act!(land) |> resolve() |> pass_until(at(3, :main2))
      [%{id: id}] = State.player(s, b).exile
      refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == id))
    end
  end

  test "Elas il-Kor: life for each other creature of yours, a drain for each one lost" do
    {s, a, b} = table()
    {elas, s} = put(s, a, "Elas il-Kor, Sadistic Pilgrim")
    {bears, s} = give(s, a, "Grizzly Bears")
    s = s |> lands(a, "Forest", 2) |> cast(bears) |> resolve()
    assert life(s, a) == 21 and has?(s, elas, :deathtouch)
    {theirs, s} = put(s, b, "Grizzly Bears")
    s = s |> kill([elas, the(s, a, "Grizzly Bears"), theirs]) |> seen() |> resolve()
    assert life(s, b) == 19
  end

  describe "Zahur, Glory's Past" do
    test "speed goes up once on each of your turns an opponent loses life" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Zahur, Glory's Past")
      s = s |> lands(a, "Plains", 1) |> lands(a, "Swamp", 1) |> lands(a, "Mountain", 2)
      s = s |> cast(card) |> resolve()
      assert State.player(s, a).speed == 1
      {bolt, s} = give(s, a, "Lightning Bolt")
      {bolt2, s} = give(s, a, "Lightning Bolt")
      s = lands(s, a, "Mountain", 3)
      s = s |> cast(bolt, [{:player, b}]) |> resolve() |> cast(bolt2, [{:player, b}]) |> resolve()
      assert State.player(s, a).speed == 2
    end

    test "sacrifice once a turn; at max speed nontoken deaths, his own too, make tapped Zombies" do
      {s, a, b} = table()
      {zahur, s} = put(s, a, "Zahur, Glory's Past")
      {bears, s} = put(s, a, "Grizzly Bears")
      {token, s} = put(s, a, "Grizzly Bears", token: true)
      slow = s |> kill([bears]) |> seen() |> resolve()
      assert Enum.map(tokens(slow, a), & &1.id) == [token]
      s = State.update_player(s, a, &%{&1 | speed: 4})
      s = act!(s, {:activate, zahur, 0})
      s = s |> act!({:sacrifice, bears}) |> finish()
      refute {:activate, zahur, 0} in options(s)
      assert [zombie] = tokens(s, a) |> Enum.reject(&(&1.id == token))
      assert zombie.tapped and size(s, zombie.id) == {2, 2}
      assert Characteristics.colours(s, zombie) == [:B]
      s = s |> kill([zahur, token]) |> seen() |> finish()
      assert length(tokens(s, a)) == 2
      assert b
    end
  end
end
