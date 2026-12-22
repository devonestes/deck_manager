defmodule Doppelgang.CardAuditP1Creatures2Test do
  # More of Pauper's creatures against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{CardsInZones, Characteristics, MadeUp, State}

  defp card(id), do: {:target, {:card, id}}
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp tapped?(s, id), do: State.permanent(s, id).tapped
  defp energy(s, p), do: State.player(s, p).energy
  defp swing(s, ids), do: Enum.reduce(ids, s, &act!(&2, {:attack, &1})) |> act!(:done)

  defp enter(s, p, name, choose \\ &hd(&1.options)) do
    {id, s} = give(s, p, name)
    s |> cast(id) |> finish(choose)
  end

  # To where the player may act, whatever is asked on the way answered with `choose`.
  defp until(s, turn, step, choose),
    do: play_until(s, &(&1.turn == turn and &1.step == step and &1.priority != nil), choose)

  describe "Conduit Goblin" do
    test "two energy; paying one gives another creature +1/+0 and haste; not on their turn" do
      {s, a, _} = table()
      {bears, s} = put(s, a, "Grizzly Bears", summoning_sick: true)
      s = s |> lands(a, "Plateau", 2) |> enter(a, "Conduit Goblin")
      assert energy(s, a) == 2
      [%{id: goblin}] = mine(s, a, "Conduit Goblin")
      no = play_until(s, &(&1.step == :declare_attackers), &no/1)
      assert energy(no, a) == 2 and not has?(no, bears, :haste)
      s = play_until(s, &(&1.step == :declare_attackers and &1.pending != nil), &yes/1)
      assert energy(s, a) == 1 and size(s, bears) == {3, 2}
      assert {:attack, bears} in options(s) and {:attack, goblin} not in options(s)
      s = play_until(s, at(2, :declare_attackers), &yes/1)
      assert energy(s, a) == 1 and size(s, bears) == {2, 2}
    end

    test "with the target gone nothing is paid" do
      {s, a, _} = table()
      {[_, bears], s} = put_all(s, a, ["Conduit Goblin", "Grizzly Bears"])
      s = State.update_player(s, a, &%{&1 | energy: 2})

      s =
        pass_until(
          s,
          &(&1.step == :beginning_of_combat and (&1.pending != nil or &1.stack != []))
        )

      s = if s.pending, do: act!(s, permanent(bears)), else: s
      s = s |> buried(bears) |> resolve()
      assert energy(s, a) == 2 and s.pending == nil
    end
  end

  test "Werebear and Spelleater Wolverine count their controller's graveyard as it is" do
    {s, a, b} = table()
    {[bear, wolf], s} = put_all(s, a, ["Werebear", "Spelleater Wolverine"])
    s = Enum.reduce(1..7, s, fn _, s -> s |> in_graveyard(b, "Opt") |> elem(1) end)
    assert size(s, bear) == {1, 1} and not has?(s, wolf, :double_strike)

    s =
      Enum.reduce(["Opt", "Divination", "Forest", "Forest", "Forest", "Forest"], s, fn n, s ->
        s |> in_graveyard(a, n) |> elem(1)
      end)

    assert size(s, bear) == {1, 1} and not has?(s, wolf, :double_strike)
    {_, s} = in_graveyard(s, a, "Shock")
    assert size(s, bear) == {4, 4} and has?(s, wolf, :double_strike)
    s = s |> to_attacks() |> attack([wolf]) |> finish_combat()
    assert life(s, b) == 14
  end

  describe "extort" do
    test "each of two extorters, paid with either colour, before the spell; only its controller's" do
      {s, a, b} = table()
      {_, s} = put_all(s, a, ["Syndic of Tithes", "Tithe Drinker"])
      s = s |> lands(a, "Island", 1) |> lands(a, "Swamp", 1) |> lands(b, "Island", 1)
      {opt, s} = give(s, a, "Opt")
      s = act!(s, {:cast, opt})
      s = act!(s, Enum.find(options(s), hd(options(s)), &(&1 == {:pay, :U})))
      s = pay(s)
      s = if s.pending && decision(s).kind != :may, do: act!(s, hd(options(s))), else: s
      assert length(s.stack) == 3
      s = finish(s, fn d -> if d.kind == :scry, do: hd(d.options), else: yes(d) end)
      assert life(s, b) == 19 and life(s, a) == 21
      {opt, s} = give(s, b, "Opt")
      s = s |> act!(:pass) |> cast(opt)
      assert length(s.stack) == 1
    end

    test "declined, or with no mana, nothing happens" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Syndic of Tithes")
      s = lands(s, a, "Plains", 1)
      {thopter, s} = give(s, a, "Ornithopter")
      s = s |> cast(thopter) |> both_pass()
      assert :yes in options(s) and :no in options(s)
      s = s |> act!(:no) |> resolve()
      assert life(s, b) == 20 and life(s, a) == 20
    end
  end

  test "Tithe Drinker's lifelink" do
    {s, a, b} = table()
    {t, s} = put(s, a, "Tithe Drinker")
    s = s |> to_attacks() |> attack([t]) |> finish_combat()
    assert life(s, a) == 22 and life(s, b) == 18
  end

  describe "Ardenvale Tactician" do
    test "Dizzying Swoop: none, one or two different creatures; one gone, the other is tapped" do
      {s, a, b} = table()
      {[x, y], s} = put_all(s, b, ["Grizzly Bears", "Serra Angel"])
      s = lands(s, a, "Plains", 5)
      {id, s} = give(s, a, "Ardenvale Tactician")
      s0 = act!(s, {:cast_with, id, :adventure})

      none =
        s0 |> play_until(&(&1.pending == nil or decision(&1).kind == :pay), &no_target/1) |> pay()

      assert exiled(resolve(none), a) == ["Ardenvale Tactician"]
      s1 = act!(s0, permanent(x))
      refute permanent(x) in options(s1)
      two = s1 |> act!(permanent(y)) |> pay()
      one = two |> buried(x) |> resolve()
      assert tapped?(one, y) and exiled(one, a) == ["Ardenvale Tactician"]
      gone = two |> buried(x) |> buried(y) |> resolve()
      assert exiled(gone, a) == [] and graveyard(gone, a) == ["Ardenvale Tactician"]
    end
  end

  defp no_target(d), do: Enum.find([:no_target, :done], hd(d.options), &(&1 in d.options))

  describe "Moonblade Shinobi" do
    test "ninjutsu for an unblocked attacker, only once blockers are declared; a flying Illusion" do
      {s, a, b} = table()
      {[bears, elf], s} = put_all(s, a, ["Grizzly Bears", "Llanowar Elves"])
      {foe, s} = put(s, b, "Grizzly Bears")
      s = lands(s, a, "Island", 3)
      s = to_attacks(s)
      {ninja, s} = give(s, a, "Moonblade Shinobi")
      s = s |> swing([bears, elf])
      assert options(s) |> Enum.filter(&match?({:activate_in_hand, ^ninja, _}, &1)) == []
      s = pass_until(s, &(&1.pending != nil)) |> block([{foe, bears}])
      s = pass_until(s, &(&1.priority == a))
      s = act!(s, Enum.find(options(s), &match?({:activate_in_hand, ^ninja, _}, &1)))
      s = if s.pending && decision(s).kind != :pay, do: act!(s, hd(options(s))), else: s
      s = pay(s)
      assert "Llanowar Elves" in hand(s, a)
      # Gone from the hand, nothing enters.
      lost = State.update_player(s, a, &%{&1 | hand: []}) |> resolve()
      assert mine(lost, a, "Moonblade Shinobi") == []
      s = resolve(s)
      [%{id: id, tapped: true}] = mine(s, a, "Moonblade Shinobi")
      s = finish_combat(s)
      assert life(s, b) == 17
      s = resolve(s)
      [%{id: i} = o] = mine(s, a, "Illusion")

      assert size(s, i) == {1, 1} and has?(s, i, :flying) and
               Characteristics.colours(s, o) == [:U]

      assert id
    end
  end

  describe "Fireblade Artist" do
    test "sacrificing (itself too), then the target; gone, it still deals the damage" do
      {s, a, b} = table()
      {[artist, bears], s} = put_all(s, a, ["Fireblade Artist", "Grizzly Bears"])
      {walker, s} = put(s, b, "Jace, the Mind Sculptor", counters: %{loyalty: 3})
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.pending != nil))
      no = s |> act!(:no) |> resolve()
      assert on_battlefield?(no, bears) and life(no, b) == 20
      s = act!(s, :yes)
      assert length(options(s)) == 2
      self = act!(s, {:sacrifice, artist})
      assert Enum.sort(options(self)) == Enum.sort([player(b), permanent(walker)])
      self = self |> act!(player(b)) |> finish()
      assert life(self, b) == 18
      s = s |> act!({:sacrifice, bears}) |> act!(permanent(walker)) |> finish()
      assert counters(s, walker, :loyalty) == 1 and on_battlefield?(s, artist)
      # Only once each upkeep, only its controller's.
      s = until(s, 4, :draw, &no/1)
      assert on_battlefield?(s, artist)
    end
  end

  test "Search Party Captain: {1} less for each creature you attacked with, dead ones too" do
    {s, a, b} = table()
    {[x, y], s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears"])
    {big, s} = put(s, b, "Serra Angel")
    s = lands(s, a, "Plains", 2)
    s = to_attacks(s)
    {captain, s} = give(s, a, "Search Party Captain")
    s = s |> attack([x, y]) |> block([{big, x}]) |> finish_combat()
    refute on_battlefield?(s, x)
    s = pass_until(s, at(3, :main2))
    n = length(hand(s, a))
    s = s |> cast(captain) |> finish()
    assert length(hand(s, a)) == n and length(mine(s, a, "Search Party Captain")) == 1
  end

  test "Mardu Skullhunter: tapped always; the discard only after attacking" do
    {s, a, b} = table()
    s = lands(s, a, "Swamp", 4)
    n = length(hand(s, b))
    s = enter(s, a, "Mardu Skullhunter")
    [%{id: one, tapped: true}] = mine(s, a, "Mardu Skullhunter")
    assert length(hand(s, b)) == n
    s = s |> to_attacks() |> attack([one]) |> finish_combat() |> pass_until(at(3, :main2))
    {id, s} = give(s, a, "Mardu Skullhunter")
    n = length(hand(s, b))
    s = s |> buried(one) |> cast(id) |> both_pass()
    s = if s.pending && decision(s).kind == :target, do: s |> act!(player(b)) |> settle(), else: s
    assert decision(s).kind == :discard and decision(s).player == b
    s = finish(s)
    assert length(hand(s, b)) == n - 1
  end

  describe "Ecstatic Awakener" do
    test "another creature, a card, then a black 4/4 Demon that keeps no ability" do
      {s, a, _} = table()
      {awake, s} = put(s, a, "Ecstatic Awakener")
      s = lands(s, a, "Swamp", 6)
      refute {:activate, awake, 0} in options(s)
      {[x, _y], s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears"])
      n = length(hand(s, a))
      s = act!(s, {:activate, awake, 0})
      refute {:sacrifice, awake} in options(s)
      s = s |> act!({:sacrifice, x}) |> pay()
      refute {:activate, awake, 0} in options(s)
      s = resolve(s)
      assert length(hand(s, a)) == n + 1
      demon = State.permanent(s, awake)
      assert demon.card.name == "Awoken Demon" and size(s, awake) == {4, 4}
      assert Characteristics.colours(s, demon) == [:B]
      assert Characteristics.subtypes(s, demon) == [:demon]
      s = pass_until(s, at(3, :main1))
      refute Enum.any?(options(s), &match?({:activate, ^awake, _}, &1))
      s = buried(s, awake)
      assert "Ecstatic Awakener" in graveyard(s, a)
    end
  end

  test "Murmuring Mystic: a blue 1/1 Bird Illusion for your instants and sorceries only" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Murmuring Mystic")
    s = s |> lands(a, "Island", 4) |> lands(b, "Island", 1)
    s = enter(s, a, "Ornithopter")
    assert mine(s, a, "Bird Illusion") == []
    {opt, s} = give(s, a, "Opt")
    s = s |> cast(opt) |> both_pass()
    [%{id: bird} = o] = mine(s, a, "Bird Illusion")
    assert length(s.stack) == 1 and has?(s, bird, :flying)
    assert Characteristics.colours(s, o) == [:U]
    assert Enum.sort(Characteristics.subtypes(s, o)) == [:bird, :illusion]
    s = finish(s)
    {opt, s} = give(s, b, "Opt")
    s = s |> act!(:pass) |> cast(opt)
    assert length(s.stack) == 1
  end

  describe "Scholar of Combustion" do
    test "the card castable for its cost until the end of your next turn" do
      {s, a, _} = table()
      s = s |> lands(a, "Mountain", 4) |> lands(a, "Island", 3)
      {div, s} = in_graveyard(s, a, "Divination")
      {_, s} = in_graveyard(s, a, "Grizzly Bears")
      {id, s} = give(s, a, "Scholar of Combustion")
      s = s |> cast(id) |> both_pass()
      assert :no_target in options(s) and card(div) in options(s) and length(options(s)) == 2
      s = s |> act!(card(div)) |> resolve()
      assert exiled(s, a) == ["Divination"]
      [%{id: div}] = State.player(s, a).exile
      castable = fn s -> Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == div)) end
      assert castable.(s)
      s = pass_until(s, &(&1.turn == 2 and &1.priority == a))
      refute castable.(s)
      s = pass_until(s, at(3, :main1))
      assert castable.(s)
      done = s |> cast_with(div, :may_cast) |> finish()
      assert exiled(done, a) == [] and "Divination" in graveyard(done, a)
      s = s |> pass_until(at(5, :main1))
      refute castable.(s)
    end

    test "with no target, a card exiled by something else stays there" do
      {s, a, _} = table()
      s = lands(s, a, "Mountain", 5)
      {_, s} = MadeUp.into(s, a, :exile, "Shock")
      s = enter(s, a, "Scholar of Combustion", &no_target/1)
      [%{id: shock}] = State.player(s, a).exile
      refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == shock))
    end
  end

  test "Clockwork Percussionist: the top card, a land too, until the end of your next turn" do
    {s, a, _} = table()
    {_, s} = CardsInZones.library(s, a, ["Mountain", "Shock", "Island", "Island"])
    {monkey, s} = put(s, a, "Clockwork Percussionist", summoning_sick: true)
    assert has?(s, monkey, :haste)
    s = s |> buried(monkey) |> act!(:pass) |> finish()
    [%{id: land} = o] = State.player(s, a).exile
    assert o.card.name == "Mountain"
    s = pass_until(s, at(3, :main1))
    play = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == land))
    assert play
    played = act!(s, play)
    assert [_] = mine(played, a, "Mountain")
    s = pass_until(s, at(5, :main1))
    refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == land))
    # An empty library: nothing.
    {s, a, _} = table()
    {monkey, s} = put(s, a, "Clockwork Percussionist")
    s = State.update_player(s, a, &%{&1 | library: []})
    s = s |> buried(monkey) |> act!(:pass) |> finish()
    assert exiled(s, a) == []
  end

  test "Jackal Pup: its damage to you, once for all dealt at once, though it dies" do
    {s, a, b} = table()
    {pup, s} = put(s, a, "Jackal Pup")
    {[x, y], s} = put_all(s, b, ["Grizzly Bears", "Serra Angel"])
    s = s |> to_attacks() |> attack([pup]) |> block([{x, pup}, {y, pup}])
    s = play_until(s, &(not on_battlefield?(&1, pup)))
    assert length(s.stack) == 1
    s = resolve(s)
    assert life(s, a) == 14 and life(s, b) == 20
  end

  test "Kor Skyfisher returns a permanent of its controller's, chosen as it resolves; it can be itself" do
    {s, a, b} = table()
    {_, s} = put(s, b, "Grizzly Bears")
    s = lands(s, a, "Plains", 2)
    {stolen, s} = put(s, a, "Serra Angel")
    s = State.update_permanent(s, stolen, &%{&1 | owner: b})
    {id, s} = give(s, a, "Kor Skyfisher")
    s = s |> cast(id) |> both_pass()
    assert length(s.stack) == 1 and s.pending == nil
    s = both_pass(s)
    assert offered(s) == ["Kor Skyfisher", "Plains", "Plains", "Serra Angel"]
    self = pick(s, "Kor Skyfisher")
    assert "Kor Skyfisher" in hand(self, a)
    s = pick(s, "Serra Angel")
    assert "Serra Angel" in hand(s, b)
  end

  test "Shipwreck Dowser: prowess, and an instant or sorcery back" do
    {s, a, b} = table()
    s = lands(s, a, "Island", 6)
    {opt, s} = in_graveyard(s, a, "Opt")
    {_, s} = in_graveyard(s, a, "Grizzly Bears")
    {_, s} = in_graveyard(s, b, "Opt")
    {id, s} = give(s, a, "Shipwreck Dowser")
    s = s |> cast(id) |> both_pass()
    if s.pending, do: assert(options(s) == [card(opt)])
    s = finish(s)
    [%{id: d}] = mine(s, a, "Shipwreck Dowser")
    [%{id: opt}] = Enum.filter(State.hand(s, a), &(&1.card.name == "Opt"))
    s = s |> cast(opt) |> both_pass()
    assert size(s, d) == {4, 4}
    s = finish(s)
    s = enter(s, a, "Ornithopter")
    assert size(s, d) == {4, 4}
    assert s |> pass_until(at(2, :upkeep)) |> size(d) == {3, 3}
  end

  test "Tempest Angler: hybrid mana either way, a counter for each noncreature spell, artifacts too" do
    {s, a, _} = table()
    s = s |> lands(a, "Island", 1) |> lands(a, "Mountain", 3) |> enter(a, "Tempest Angler")
    [%{id: t}] = mine(s, a, "Tempest Angler")
    s = s |> lands(a, "Swamp", 1) |> enter(a, "Blood Fountain")
    assert size(s, t) == {3, 3}
    s = enter(s, a, "Ornithopter")
    assert size(s, t) == {3, 3}
  end

  describe "First-Sphere Gargantua" do
    test "a card and 1 life; unearthed at sorcery speed with haste, exiled at the end step" do
      {s, a, b} = table()
      {id, s} = in_graveyard(s, a, "First-Sphere Gargantua")
      s = lands(s, a, "Swamp", 3)
      n = length(hand(s, a))
      earth = fn s -> Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == id)) end
      s = act!(s, earth.(s)) |> pay()
      # Its card gone from the graveyard in response, nothing.
      lost = State.update_player(s, a, &%{&1 | graveyard: []}) |> resolve()
      assert mine(lost, a, "First-Sphere Gargantua") == []
      s = finish(s)
      [%{id: g}] = mine(s, a, "First-Sphere Gargantua")
      assert has?(s, g, :haste) and length(hand(s, a)) == n + 1 and life(s, a) == 19
      # Leaving any other way, it's exiled too.
      dead = buried(s, g)
      assert exiled(dead, a) == ["First-Sphere Gargantua"]
      assert exiled(buried(s, g, :hand), a) == ["First-Sphere Gargantua"]
      s = pass_until(s, at(2, :upkeep))
      assert exiled(s, a) == ["First-Sphere Gargantua"] and b
    end
  end

  test "Dreg Mangler: haste, and scavenge at sorcery speed only, for its power, on any creature" do
    {s, a, b} = table()
    {id, s} = in_graveyard(s, a, "Dreg Mangler")
    {bears, s} = put(s, b, "Grizzly Bears")
    s = s |> lands(a, "Swamp", 1) |> lands(a, "Forest", 4)
    option = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == id))
    s1 = s |> act!(option) |> act!(permanent(bears)) |> pay()
    assert exiled(s1, a) == ["Dreg Mangler"] and graveyard(s1, a) == []
    assert s1 |> resolve() |> counters(bears, :p1p1) == 3
    s = pass_until(s, &(&1.turn == 2 and &1.priority == a))
    refute option in options(s)
  end

  test "Gnarlback Rhino draws once for your spells that target it, not theirs or abilities" do
    {s, a, b} = table()
    {rhino, s} = put(s, a, "Gnarlback Rhino")
    s = s |> lands(a, "Forest", 1) |> lands(b, "Forest", 1)
    {g, s} = give(s, a, "Giant Growth")
    {h, s} = give(s, b, "Giant Growth")
    n = length(hand(s, a))
    s = s |> cast(g, [{:permanent, rhino}]) |> both_pass()
    assert length(hand(s, a)) == n and length(s.stack) == 1
    s = s |> resolve() |> act!(:pass) |> cast(h, [{:permanent, rhino}])
    assert length(s.stack) == 1
    {star, s} = s |> resolve() |> put(a, "Vulshok Morningstar")

    s =
      s
      |> pass_until(at(3, :main1))
      |> lands(a, "Forest", 2)
      |> activate(star, 0, [permanent(rhino)])

    assert length(s.stack) == 1
  end

  test "Tolarian Terror: {1} less for each instant and sorcery card, never {U}; ward {2}" do
    {s, a, b} = table()
    s = s |> lands(a, "Island", 1) |> lands(b, "Mountain", 3)
    s = Enum.reduce(1..5, s, fn _, s -> s |> in_graveyard(a, "Opt") |> elem(1) end)
    {_, s} = in_graveyard(s, a, "Grizzly Bears")
    {id, s} = give(s, a, "Tolarian Terror")
    refute {:cast, id} in options(s)
    {_, s} = in_graveyard(s, a, "Divination")
    {_, s} = in_graveyard(s, a, "Divination")
    s = s |> cast(id) |> resolve()
    [%{id: t}] = mine(s, a, "Tolarian Terror")
    {bolt, s} = give(s, b, "Lightning Bolt")
    s = s |> act!(:pass) |> cast(bolt, [{:permanent, t}])
    assert length(s.stack) == 2
    s = both_pass(s)
    declined = s |> act!(:decline) |> resolve()
    assert damage(declined, t) == 0 and graveyard(declined, b) == ["Lightning Bolt"]
    paid = s |> act!(yes(decision(s))) |> pay()
    paid = play_until(paid, &(&1.stack == []), &yes/1)
    assert damage(paid, t) == 3
  end

  test "Coiling Oracle: a land onto the battlefield untapped, anything else to hand" do
    {s, a, _} = table()
    s = lands(s, a, "Tropical Island", 4)
    {_, s} = CardsInZones.library(s, a, ["Island", "Opt", "Shock"])
    s = enter(s, a, "Coiling Oracle")
    assert [%{tapped: false}] = mine(s, a, "Island")
    s = enter(s, a, "Coiling Oracle")
    assert "Opt" in hand(s, a)
  end

  test "Treetop Snarespinner: reach, deathtouch, a counter at sorcery speed on a creature of yours" do
    {s, a, b} = table()
    {spider, s} = put(s, a, "Treetop Snarespinner")
    {_, s} = put(s, b, "Grizzly Bears")
    s = lands(s, a, "Forest", 3)
    assert has?(s, spider, :reach) and has?(s, spider, :deathtouch)
    s1 = act!(s, {:activate, spider, 0})
    s1 = if decision(s1).kind == :target, do: act!(s1, hd(options(s1))), else: s1
    assert s1 |> pay() |> resolve() |> size(spider) == {2, 5}
    s = pass_until(s, &(&1.turn == 2 and &1.priority == a))
    refute {:activate, spider, 0} in options(s)
  end

  test "Vampire Lacerator: 1 life at your upkeep, unless an opponent has 10 or less as it resolves" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Vampire Lacerator")
    s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.stack != []))
    assert s |> resolve() |> life(a) == 19
    low = s |> State.update_player(b, &%{&1 | life: 10}) |> resolve()
    assert life(low, a) == 20
  end

  test "Carnophage: 1 life or tapped, asked each of your upkeeps" do
    {s, a, _} = table()
    {c, s} = put(s, a, "Carnophage")
    s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.pending != nil))
    paid = act!(s, yes(decision(s)))
    assert life(paid, a) == 19 and not tapped?(paid, c)
    not_paid = act!(s, no(decision(s)))
    assert life(not_paid, a) == 20 and tapped?(not_paid, c)
  end

  test "Gurmag Angler and Hooting Mandrills: delve pays generic mana only, as much as wanted" do
    for {name, land} <- [{"Gurmag Angler", "Swamp"}, {"Hooting Mandrills", "Forest"}] do
      {s, a, _} = table()
      s = s |> lands(a, land, 1) |> lands(a, "Plains", 2)
      n = if name == "Gurmag Angler", do: 6, else: 5
      s = Enum.reduce(1..(n + 1), s, fn _, s -> s |> in_graveyard(a, "Opt") |> elem(1) end)
      {id, s} = give(s, a, name)
      s = act!(s, {:cast, id})
      s = play_until(s, &(&1.pending == nil), &hd(&1.options))
      assert length(graveyard(s, a)) in 1..3
      s = resolve(s)
      assert [_] = mine(s, a, name)
    end
  end

  describe "Grim Initiate" do
    test "a black 0/0 Zombie Army with a counter; then the same one grows" do
      {s, a, _} = table()
      {[i, j], s} = put_all(s, a, ["Grim Initiate", "Grim Initiate"])
      s = s |> buried(i) |> act!(:pass) |> finish()
      [%{id: army} = o] = for o <- s.battlefield, o.token, do: o
      assert size(s, army) == {1, 1} and Characteristics.colours(s, o) == [:B]
      s = s |> buried(j) |> act!(:pass) |> finish()
      assert size(s, army) == {2, 2} and length(for o <- s.battlefield, o.token, do: o) == 1
    end

    test "with two Armies, its controller chooses which" do
      {s, a, _} = table()
      {i, s} = put(s, a, "Grim Initiate")
      army = "Orc Army {1}{B}\nCreature — Orc Army 1/1"
      {one, s} = MadeUp.into(s, a, :battlefield, MadeUp.card(army))
      {two, s} = MadeUp.into(s, a, :battlefield, MadeUp.card(army))
      s = s |> buried(i) |> act!(:pass) |> settle()
      assert Enum.sort(options(s)) == [{:choose, one}, {:choose, two}]
      s = s |> act!({:choose, two}) |> finish()
      assert size(s, one) == {1, 1} and size(s, two) == {2, 2}
      assert Characteristics.subtypes(s, State.permanent(s, two)) == [:orc, :army, :zombie]
      assert Characteristics.subtypes(s, State.permanent(s, one)) == [:orc, :army]
    end
  end
end
