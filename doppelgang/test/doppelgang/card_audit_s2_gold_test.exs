defmodule Doppelgang.CardAuditS2GoldTest do
  # White and gold creatures of On a Stick, against their official text and rulings.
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
  defp declare(s, ids), do: ids |> Enum.reduce(s, &act!(&2, {:attack, &1})) |> act!(:done)
  defp with_id(s, id), do: Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == id))

  defp until_asked(s),
    do: if(s.pending || s.stack == [], do: s, else: s |> act!(:pass) |> until_asked())

  defp prefer(words), do: fn d -> Enum.find(words, hd(d.options), &(&1 in d.options)) end

  defp graveyards(s, p, names),
    do: Enum.reduce(names, s, &elem(in_graveyard(&2, p, &1), 1))

  defp kill(s, ids),
    do: ids |> Enum.reduce(s, &State.destroy(&2, State.permanent(&2, &1))) |> act!(:pass)

  # Through blocks (none) until something is asked or combat is over.
  defp connect(s) do
    cond do
      s.step in [:end_of_combat, :main2] -> s
      s.pending && decision(s).kind == :block -> s |> act!(:done) |> connect()
      s.pending -> s
      true -> s |> act!(:pass) |> connect()
    end
  end

  test "Wildfire Wickerfolk: bigger and trampling with delirium" do
    {s, a, _} = table()
    {id, s} = put(s, a, "Wildfire Wickerfolk")
    assert size(s, id) == {3, 2} and has?(s, id, :haste) and not has?(s, id, :trample)
    s = graveyards(s, a, ["Grizzly Bears", "Sol Ring", "Forest", "Lightning Bolt"])
    assert size(s, id) == {4, 3} and has?(s, id, :trample)
  end

  describe "Jetmir, Nexus of Revels" do
    test "three, six and nine creatures, himself among them; yours only" do
      {s, a, b} = table()
      {jetmir, s} = put(s, a, "Jetmir, Nexus of Revels")
      {theirs, s} = put(s, b, "Grizzly Bears")
      {bears, s} = put(s, a, "Grizzly Bears")

      more = fn s, n ->
        Enum.reduce(1..n, s, fn _, s -> s |> put(a, "Grizzly Bears") |> elem(1) end)
      end

      got = fn s ->
        {elem(size(s, bears), 0),
         for(k <- [:vigilance, :trample, :double_strike], do: has?(s, bears, k))}
      end

      assert got.(s) == {2, [false, false, false]}
      assert got.(more.(s, 1)) == {3, [true, false, false]}
      assert got.(more.(s, 4)) == {4, [true, true, false]}
      nine = more.(s, 7)
      assert got.(nine) == {5, [true, true, true]}
      assert size(nine, jetmir) == {8, 4} and size(nine, theirs) == {2, 2}
    end

    test "the ninth dead by first strike: the others don't strike twice" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Jetmir, Nexus of Revels")
      {bears, s} = Enum.map_reduce(1..8, s, fn _, s -> put(s, a, "Grizzly Bears") end)
      {gearhulk, s} = put(s, b, "Combustible Gearhulk")
      [one, two | _] = bears
      s = s |> attacking(a, b) |> attack([one, two]) |> block([{gearhulk, one}])
      s = finish_combat(s, &List.last/1)
      refute on_battlefield?(s, one)
      # Five from the other, once.
      assert life(s, b) == 15
    end
  end

  describe "Dyadrine, Synthesis Amalgam" do
    test "counters for the mana spent, X or not; as a sorcery-speed cast with X = 0 two" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Dyadrine, Synthesis Amalgam")
      s = s |> lands(a, "Forest", 3) |> lands(a, "Plains", 2)

      for {x, n} <- [{0, 2}, {3, 5}] do
        t = s |> cast_choosing(card, [{:x, x}]) |> resolve()
        id = the(t, a, "Dyadrine, Synthesis Amalgam")
        assert size(t, id) == {n, n + 1} and has?(t, id, :trample)
      end
    end

    test "any attack: a counter from each of two creatures for a card and a Robot" do
      {s, a, b} = table()
      {dyadrine, s} = put(s, a, "Dyadrine, Synthesis Amalgam", counters: %{p1p1: 3})
      {bears, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 1})
      {_, s} = put(s, b, "Grizzly Bears", counters: %{p1p1: 1})
      s = attacking(s, a, b)
      yes = s |> declare([bears]) |> finish(prefer([:yes]))
      assert counters(yes, dyadrine, :p1p1) == 2 and counters(yes, bears, :p1p1) == 0
      assert [robot] = tokens(yes, a)
      assert size(yes, robot.id) == {2, 2} and Characteristics.colours(yes, robot) == []
      assert Enum.sort(Characteristics.types(yes, robot)) == [:artifact, :creature]
      assert length(hand(yes, a)) == 1
      # Only one with counters: it can't be done.
      s = State.update_permanent(s, bears, &%{&1 | counters: %{}})
      s = s |> declare([dyadrine, bears]) |> finish(prefer([:yes]))
      assert counters(s, dyadrine, :p1p1) == 3 and tokens(s, a) == [] and hand(s, a) == []
    end
  end

  test "Sovereign Okinec Ahau: each creature's counters double what it has over its base power" do
    {s, a, b} = table()
    {ahau, s} = put(s, a, "Sovereign Okinec Ahau", counters: %{p1p1: 2})
    {bears, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 1})
    {plain, s} = put(s, a, "Grizzly Bears")
    {howler, s} = put(s, a, "Nighthowler")
    {small, s} = put(s, a, "Grizzly Bears", counters: %{m1m1: 1})
    s = s |> graveyards(b, ["Grizzly Bears", "Grizzly Bears"]) |> attacking(a, b)
    s = s |> declare([ahau]) |> resolve()

    assert for(id <- [ahau, bears, plain, howler, small], do: counters(s, id, :p1p1)) == [
             4,
             2,
             0,
             2,
             0
           ]
  end

  test "Sovereign Okinec Ahau: ward {2}" do
    {s, a, b} = table()
    {ahau, s} = put(s, b, "Sovereign Okinec Ahau")
    {blade, s} = give(s, a, "Doom Blade")

    s =
      s |> lands(a, "Swamp", 2) |> cast(blade, [{:permanent, ahau}]) |> finish(prefer([:decline]))

    assert on_battlefield?(s, ahau)
  end

  test "Arabella, Abandoned Doll: X is your creatures with power 2 or less, counted once" do
    {s, a, b} = table()
    {arabella, s} = put(s, a, "Arabella, Abandoned Doll")
    {_, s} = put(s, a, "Grizzly Bears")
    {_, s} = put(s, a, "Wickerfolk Thresher")
    {_, s} = put(s, b, "Grizzly Bears")
    s = attacking(s, a, b) |> declare([arabella]) |> resolve()
    assert life(s, b) == 18 and life(s, a) == 22
  end

  describe "Tajic, Legion's Edge" do
    test "mentor: an attacker with less power, checked again" do
      {s, a, b} = table()
      {tajic, s} = put(s, a, "Tajic, Legion's Edge")
      {bears, s} = put(s, a, "Grizzly Bears")
      {idle, s} = put(s, a, "Grizzly Bears")
      {thresher, s} = put(s, a, "Wickerfolk Thresher")
      s = attacking(s, a, b) |> declare([tajic, bears, thresher]) |> until_asked()

      s =
        if s.pending do
          assert targets(s) == [{:permanent, bears}]
          act!(s, perm(bears))
        else
          s
        end

      grown =
        State.add_effect(s, bears, %{power: 1, toughness: 1, until: :end_of_turn}) |> resolve()

      assert counters(grown, bears, :p1p1) == 0
      s = resolve(s)
      assert counters(s, bears, :p1p1) == 1 and idle
    end

    test "prevents noncombat damage to the others, not to Tajic; first strike" do
      {s, a, b} = table()
      {tajic, s} = put(s, a, "Tajic, Legion's Edge")
      {bears, s} = put(s, a, "Grizzly Bears")
      {b1, s} = give(s, b, "Lightning Bolt")
      {b2, s} = give(s, b, "Lightning Bolt")
      s = s |> lands(b, "Mountain", 2) |> lands(a, "Mountain", 1) |> lands(a, "Plains", 1)
      s = s |> activate(tajic, 0) |> resolve()
      assert has?(s, tajic, :first_strike) and has?(s, tajic, :haste)
      s = s |> act!(:pass) |> cast(b1, [{:permanent, bears}]) |> resolve()
      assert on_battlefield?(s, bears)
      s = s |> act!(:pass) |> cast(b2, [{:permanent, tajic}]) |> resolve()
      refute on_battlefield?(s, tajic)
    end
  end

  describe "Soulherder" do
    test "a creature exiled from the battlefield, anybody's; at your end step one blinked" do
      {s, a, b} = table()
      s = no_hand(s, a)
      {herder, s} = put(s, a, "Soulherder")
      {companion, s} = put(s, a, "Spirited Companion")
      {theirs, s} = put(s, b, "Grizzly Bears")
      s = pass_until(s, at(1, :end))

      s =
        if s.pending do
          assert targets(s) == [{:permanent, companion}]
          act!(s, perm(companion))
        else
          s
        end

      no = finish(s, prefer([:no]))
      assert on_battlefield?(no, companion) and counters(no, herder, :p1p1) == 0
      yes = finish(s, prefer([:yes]))
      refute on_battlefield?(yes, companion)
      assert [_] = mine(yes, a, "Spirited Companion")
      assert counters(yes, herder, :p1p1) == 1 and length(hand(yes, a)) == 1
      assert theirs
    end

    test "a token exiled counts and doesn't come back; an opponent's creature counts" do
      {s, a, b} = table()
      {herder, s} = put(s, a, "Soulherder")
      {token, s} = put(s, a, "Grizzly Bears", token: true)
      {theirs, s} = put(s, b, "Grizzly Bears")
      {kunoichi, s} = give(s, a, "Turncoat Kunoichi")
      s = s |> lands(a, "Plains", 3) |> cast(kunoichi) |> until_asked()
      s = if s.pending, do: act!(s, perm(theirs)), else: s
      s = resolve(s)
      assert counters(s, herder, :p1p1) == 1 and exiled(s, b) == ["Grizzly Bears"]
      s = pass_until(s, at(1, :end)) |> act!(perm(token)) |> finish(prefer([:yes]))
      assert counters(s, herder, :p1p1) == 2 and tokens(s, a) == []
    end
  end

  describe "Aerial Extortionist" do
    test "exiles up to one nonland permanent; its owner may cast it, and that draws a card" do
      {s, a, b} = table()
      s = s |> no_hand(a) |> no_hand(b)
      {card, s} = give(s, a, "Aerial Extortionist")
      {bears, s} = put(s, b, "Grizzly Bears")
      {land, s} = put(s, b, "Forest")
      s = s |> lands(a, "Plains", 5) |> lands(b, "Forest", 1) |> cast(card) |> until_asked()
      assert {:permanent, land} not in targets(s) and :no_target in options(s)
      s = s |> act!(perm(bears)) |> resolve()
      [%{id: id}] = State.player(s, b).exile
      s = pass_until(s, at(2, :main1))
      n = length(hand(s, a))
      s = s |> act!(with_id(s, id)) |> pay() |> resolve()
      assert [_] = mine(s, b, "Grizzly Bears")
      assert length(hand(s, a)) == n + 1
      # From the hand, nothing; your own from elsewhere neither.
      {ring, s} = give(s, b, "Sol Ring")
      s = s |> lands(b, "Forest", 1) |> cast(ring) |> resolve()
      assert length(hand(s, a)) == n + 1
    end

    test "no target chosen: a card exiled before isn't given" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Aerial Extortionist")
      {scoop, s} = give(s, a, "Boggart Trawler")
      s = s |> graveyards(b, ["Grizzly Bears"]) |> lands(a, "Swamp", 3) |> lands(a, "Plains", 5)
      s = s |> put(b, "Sol Ring") |> elem(1) |> lands(b, "Forest", 2)
      s = s |> cast(scoop) |> until_asked() |> act!({:target, {:player, b}}) |> resolve()

      s =
        s |> lands(a, "Plains", 5) |> cast(card) |> until_asked() |> act!(:no_target) |> resolve()

      [%{id: id}] = State.player(s, b).exile
      s = pass_until(s, at(2, :main1))
      assert with_id(s, id) == nil
    end

    test "combat damage too" do
      {s, a, b} = table()
      {bird, s} = put(s, a, "Aerial Extortionist")
      {ring, s} = put(s, b, "Sol Ring")
      s = attacking(s, a, b) |> declare([bird]) |> connect()
      s = s |> act!(perm(ring)) |> resolve()
      assert exiled(s, b) == ["Sol Ring"]
    end
  end

  describe "Bruna, Gisela and Brisela" do
    test "Bruna's cast returns an Angel or Human creature card, before she resolves" do
      {s, a, _} = table()
      {bruna, s} = give(s, a, "Bruna, the Fading Light")
      s = graveyards(s, a, ["Gisela, the Broken Blade", "Doomed Traveler", "Grizzly Bears"])
      s = s |> lands(a, "Plains", 7) |> cast(bruna) |> until_asked()
      assert length(targets(s)) == 2
      gisela = Enum.find(State.player(s, a).graveyard, &(&1.card.name =~ "Gisela")).id
      s = s |> act!({:target, {:card, gisela}}) |> until_asked() |> act!(:yes)
      assert [_] = mine(s, a, "Gisela, the Broken Blade")
      assert mine(s, a, "Bruna, the Fading Light") == []
      s = resolve(s)
      s = pass_until(s, at(2, :upkeep))
      assert [brisela] = mine(s, a, "Brisela, Voice of Nightmares")
      assert size(s, brisela.id) == {9, 10}
      for k <- [:flying, :first_strike, :vigilance, :lifelink], do: assert(has?(s, brisela.id, k))
      # Opponents can't cast spells with mana value 3 or less.
      s = pass_until(s, at(2, :main1))
      b = s.active
      {bears, s} = give(s, b, "Grizzly Bears")
      {kavu, s} = give(s, b, "Flametongue Kavu")
      s = s |> lands(b, "Forest", 2) |> lands(b, "Mountain", 3)
      refute {:cast, bears} in options(s)
      assert {:cast, kavu} in options(s)
      s = kill(s, [brisela.id])
      assert "Bruna, the Fading Light" in graveyard(s, a)
      assert "Gisela, the Broken Blade" in graveyard(s, a)
    end

    test "they don't meld if one is another's" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Bruna, the Fading Light", owner: b)
      {_, s} = put(s, a, "Gisela, the Broken Blade")
      s = pass_until(s, at(2, :upkeep))
      assert mine(s, a, "Brisela, Voice of Nightmares") == []
      assert [_] = mine(s, a, "Gisela, the Broken Blade")
    end
  end

  test "Doomed Traveler and Spirited Companion" do
    {s, a, _} = table()
    s = no_hand(s, a)
    {traveler, s} = put(s, a, "Doomed Traveler")
    s = s |> kill([traveler]) |> resolve()
    assert [spirit] = tokens(s, a)
    assert size(s, spirit.id) == {1, 1} and has?(s, spirit.id, :flying)

    assert Characteristics.colours(s, spirit) == [:W] and
             Characteristics.subtypes(s, spirit) == [:spirit]

    {dog, s} = give(s, a, "Spirited Companion")
    s = s |> lands(a, "Plains", 2) |> cast(dog) |> resolve()
    assert length(hand(s, a)) == 1
  end

  describe "Hildibrand Manderville" do
    test "creature tokens of yours get +1/+1; dead, his Adventure until your next turn ends" do
      {s, a, b} = table()
      {hildi, s} = put(s, a, "Hildibrand Manderville")
      {token, s} = put(s, a, "Grizzly Bears", token: true)
      {theirs, s} = put(s, b, "Grizzly Bears", token: true)
      s = s |> lands(a, "Swamp", 3) |> lands(a, "Plains", 2)
      assert size(s, token) == {3, 3} and size(s, theirs) == {2, 2} and size(s, hildi) == {2, 2}
      s = s |> kill([hildi]) |> resolve()
      [%{id: id}] = State.player(s, a).graveyard
      ways = fn s -> for o <- options(s), is_tuple(o), elem(o, 1) == id, do: o end
      assert [way] = ways.(s)
      # An instant: on the opponent's turn too, until the end of your next one.
      assert ways.(s |> pass_until(at(2, :main1)) |> act!(:pass)) != []
      assert ways.(pass_until(s, at(3, :main1))) != []
      assert ways.(s |> pass_until(at(4, :main1)) |> act!(:pass)) == []
      s = s |> act!(way) |> pay() |> resolve()
      assert length(tokens(s, a)) == 2 and exiled(s, a) == ["Hildibrand Manderville"]
      [%{id: id}] = State.player(s, a).exile
      s = s |> act!({:cast_with, id, :on_adventure}) |> pay() |> resolve()
      assert [_] = mine(s, a, "Hildibrand Manderville")
    end
  end

  test "Lita: each mode once a turn, a fourth creature nothing" do
    {s, a, _} = table()
    {lita, s} = put(s, a, "Lita, Little Orphan Amphibian")
    s = no_hand(s, a)
    s = lands(s, a, "Forest", 8)

    {s, seen} =
      Enum.reduce(1..4, {s, []}, fn _, {s, seen} ->
        {bears, s} = give(s, a, "Grizzly Bears")
        s = s |> cast(bears) |> until_asked()
        modes = if s.pending, do: length(options(s)), else: 0
        {finish(s), seen ++ [modes]}
      end)

    assert Enum.take(seen, 2) == [3, 2]
    assert List.last(seen) == 0
    assert counters(s, lita, :p1p1) == 1
    assert Enum.map(tokens(s, a), & &1.card.name) == ["Food"]
    s = pass_until(s, at(3, :main1))
    {bears, s} = give(s, a, "Grizzly Bears")
    s = s |> cast(bears) |> until_asked()
    assert length(options(s)) == 3
  end

  describe "Mikaeus, the Lunarch" do
    test "X counters; one on himself, or one off for each other creature of yours" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Mikaeus, the Lunarch")
      {bears, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Plains", 3)
      zero = s |> cast_choosing(card, [{:x, 0}]) |> resolve()
      assert graveyard(zero, a) == ["Mikaeus, the Lunarch"]
      s = s |> cast_choosing(card, [{:x, 2}]) |> resolve()
      id = the(s, a, "Mikaeus, the Lunarch")
      assert size(s, id) == {2, 2}
      refute with_id(s, id)
      s = pass_until(s, at(3, :main1))
      up = s |> act!({:activate, id, 0}) |> resolve()
      assert size(up, id) == {3, 3}
      s = s |> act!({:activate, id, 1}) |> resolve()
      assert {size(s, id), size(s, bears), size(s, theirs)} == {{1, 1}, {3, 3}, {2, 2}}
    end
  end

  describe "Repurposed Enforcer" do
    test "a Jace with as many loyalty as creatures; then more on the same one" do
      {s, a, b} = table()
      {enforcer, s} = put(s, a, "Repurposed Enforcer")
      {_, s} = put(s, a, "Grizzly Bears")
      s = attacking(s, a, b) |> declare([enforcer]) |> resolve()
      assert [jace] = tokens(s, a)
      assert counters(s, jace.id, :loyalty) == 2

      assert Characteristics.colours(s, jace) == [:U] and
               Characteristics.types(s, jace) == [:planeswalker]

      s = pass_until(s, at(3, :main2))
      assert {:activate, jace.id, 0} in options(s) and {:activate, jace.id, 1} not in options(s)
      s = pass_until(s, &(&1.turn == 5 and &1.step == :declare_attackers))
      s = s |> declare([enforcer]) |> resolve()
      assert [%{id: id}] = tokens(s, a)
      assert id == jace.id and counters(s, id, :loyalty) == 4
      s = s |> pass_until(at(5, :main2)) |> no_hand(a)
      s = s |> act!({:activate, id, 1}) |> resolve()
      assert length(hand(s, a)) == 1 and counters(s, id, :loyalty) == 1
      refute {:activate, id, 0} in options(s)
    end
  end

  describe "Turncoat Kunoichi" do
    setup do
      {s, a, b} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Wurmcoil Engine")
      {card, s} = give(s, a, "Turncoat Kunoichi")
      %{s: s, a: a, b: b, bears: bears, theirs: theirs, card: card}
    end

    test "hard cast: until it leaves", c do
      s = c.s |> lands(c.a, "Plains", 3) |> cast(c.card) |> until_asked()
      s = if s.pending, do: act!(s, perm(c.theirs)), else: s
      gone = kill(s, [the(s, c.a, "Turncoat Kunoichi")]) |> resolve()
      assert on_battlefield?(gone, c.theirs)
      s = resolve(s)
      assert exiled(s, c.b) == ["Wurmcoil Engine"]
      s = kill(s, [the(s, c.a, "Turncoat Kunoichi")])
      assert [_] = mine(s, c.b, "Wurmcoil Engine")
    end

    test "sneak: only after blocks, tapped and attacking, exiled for good", c do
      s = c.s |> lands(c.a, "Plains", 2) |> lands(c.a, "Swamp", 2)
      refute {:cast_with, c.card, :sneak} in options(s)
      s = pass_until(s, &(&1.step == :declare_attackers and &1.pending != nil))
      s = declare(s, [c.bears])
      refute {:cast_with, c.card, :sneak} in options(s)
      s = s |> pass_until(&(&1.pending != nil)) |> act!(:done)
      s = act!(s, {:cast_with, c.card, :sneak})
      s = if with_id(s, c.bears), do: act!(s, with_id(s, c.bears)), else: s
      s = s |> pay() |> until_asked()
      s = if s.pending, do: act!(s, perm(c.theirs)), else: s
      id = the(s, c.a, "Turncoat Kunoichi")
      assert State.permanent(s, id).tapped and id in s.attackers
      assert "Grizzly Bears" in hand(s, c.a)
      s = s |> resolve() |> kill([id])
      assert exiled(s, c.b) == ["Wurmcoil Engine"] and mine(s, c.b, "Wurmcoil Engine") == []
    end
  end

  describe "Welcoming Vampire" do
    test "power 2 or less as they enter, counters counted; once a turn; not itself" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Welcoming Vampire")
      s = s |> no_hand(b) |> lands(a, "Plains", 3) |> cast(card) |> resolve()
      s = no_hand(s, a)
      assert has?(s, the(s, a, "Welcoming Vampire"), :flying)
      {big, s} = give(s, a, "Dyadrine, Synthesis Amalgam")
      {bears, s} = give(s, a, "Grizzly Bears")
      {dog, s} = give(s, a, "Doomed Traveler")
      s = s |> lands(a, "Plains", 1) |> lands(a, "Forest", 2)
      s = s |> cast_choosing(big, [{:x, 1}]) |> resolve()
      assert length(hand(s, a)) == 2
      s = s |> lands(a, "Forest", 2) |> cast(bears) |> resolve()
      assert length(hand(s, a)) == 2
      s = s |> lands(a, "Plains", 1) |> cast(dog) |> resolve()
      assert length(hand(s, a)) == 1
      # Each turn, an opponent's too.
      s = pass_until(s, at(3, :main1)) |> no_hand(a)
      {dog, s} = give(s, a, "Doomed Traveler")
      s = s |> cast(dog) |> resolve()
      assert length(hand(s, a)) == 1
    end
  end
end
