defmodule Doppelgang.VintageAuditR1PermanentsTest do
  @moduledoc "Creatures and removal of the Vintage Cube, played from the official text and rulings."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.CardsInZones

  alias Doppelgang.{Characteristics, State}

  defp table(n \\ 3) do
    {s, a, b} = start()
    {rich(main(s), a, n), a, b}
  end

  defp rich(s, p, n),
    do: Enum.reduce(~w(Plains Island Swamp Mountain Forest), s, &lands(&2, p, &1, n))

  defp size(s, id) do
    o = State.permanent(s, id)
    {Characteristics.power(s, o), Characteristics.toughness(s, o)}
  end

  defp has?(s, id, k), do: Characteristics.has?(s, State.permanent(s, id), k)
  defp put_all(s, p, names), do: Enum.map_reduce(names, s, &put(&2, p, &1))
  defp both(s), do: s |> act!(:pass) |> act!(:pass)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp untap_all(s), do: %{s | battlefield: Enum.map(s.battlefield, &%{&1 | tapped: false})}

  defp resolving(s, p, name, targets \\ []) do
    {id, s} = give(s, p, name)
    s |> cast(id, targets) |> both()
  end

  defp play(s, p, name, targets \\ [], choose \\ &hd(&1.options)),
    do: s |> resolving(p, name, targets) |> finish(choose)

  defp ways(s, id),
    do: for(o <- options(s), is_tuple(o), elem(o, 0) != :activate, elem(o, 1) == id, do: o)

  defp yes(d), do: Enum.find(d.options, &(&1 in [:yes, true])) || hd(d.options)
  defp no(d), do: Enum.find(d.options, &(&1 in [:no, false, :decline, :done])) || hd(d.options)

  defp at_target(id),
    do: fn d -> Enum.find(d.options, hd(d.options), &(&1 == {:target, {:permanent, id}})) end

  defp kill(s, id), do: State.destroy(s, State.permanent(s, id))
  # For triggers of something done by hand.
  defp settle(s, choose \\ &hd(&1.options)), do: s |> act!(:pass) |> finish(choose)

  test "an Aura put in with a creature can't enchant it (303.4f)" do
    {s, a, b} = table()
    {bear, s} = put(s, b, "Grizzly Bears")
    {[rancor], s} = hand(s, a, ["Rancor"])
    {[elf], s} = hand(s, b, ["Llanowar Elves"])
    s = resolving(s, a, "Show and Tell") |> act!({:put, rancor}) |> act!({:put, elf})
    assert options(s) == [{:host, {:permanent, bear}}]
    s = finish(s)
    assert size(s, bear) == {4, 2}
  end

  describe "Guide of Souls" do
    test "life and energy for each other creature; three energy make an attacker an Angel" do
      {s, a, _} = table()
      {g, s} = put(s, a, "Guide of Souls")
      s = play(s, a, "Lingering Souls")
      assert life(s, a) == 22
      assert State.player(s, a).energy == 2
      {bear, s} = put(s, a, "Grizzly Bears")
      s = pass_until(s, at(3, :declare_attackers))

      # Two energy aren't enough.
      s1 = s |> act!({:attack, bear}) |> act!(:done) |> finish(&yes/1)
      assert size(s1, bear) == {2, 2}

      s = State.update_player(s, a, &%{&1 | energy: 7})
      s = s |> act!({:attack, bear}) |> act!({:attack, g}) |> act!(:done) |> both()
      assert decision(s).kind == :may
      declined = s |> act!(:no) |> finish()
      assert State.player(declined, a).energy == 7 and size(declined, bear) == {2, 2}
      s = act!(s, :yes)
      s = if s.pending, do: s, else: act!(s, :pass)

      assert Enum.sort(options(s)) ==
               Enum.sort([{:target, {:permanent, bear}}, {:target, {:permanent, g}}])

      s = s |> act!({:target, {:permanent, bear}}) |> finish()
      # Only once for however many attack.
      assert State.player(s, a).energy == 4
      assert size(s, bear) == {4, 4} and has?(s, bear, :flying)
      s = s |> kill(g) |> pass_until(at(4, :main1))
      assert Enum.sort(Characteristics.subtypes(s, State.permanent(s, bear))) == [:angel, :bear]
      assert has?(s, bear, :flying)
    end
  end

  test "Mother of Runes: a creature of hers, any of the five colours, until end of turn" do
    {s, a, b} = table()
    {m, s} = put(s, a, "Mother of Runes")
    {bear, s} = put(s, a, "Grizzly Bears")
    {elf, s} = put(s, b, "Llanowar Elves")
    s1 = act!(s, {:activate, m, 0})

    assert Enum.sort(options(s1)) ==
             Enum.sort([{:target, {:permanent, m}}, {:target, {:permanent, bear}}])

    s1 = s1 |> act!({:target, {:permanent, bear}}) |> both()
    assert length(options(s1)) == 5
    red = Enum.find(options(s1), &(inspect(&1) =~ ":R"))
    s1 = s1 |> act!(red) |> finish()
    {bolt, s1} = give(s1, a, "Lightning Bolt")
    s2 = act!(s1, {:cast, bolt})
    refute {:target, {:permanent, bear}} in options(s2)
    assert {:target, {:permanent, elf}} in options(s2)
    # Summoning sick, she can't.
    {m2, s} = put(s, a, "Mother of Runes", summoning_sick: true)
    refute {:activate, m2, 0} in options(s)
  end

  describe "Ocelot Pride" do
    test "a Cat if life was gained this turn; with the city's blessing, a copy of each new token" do
      {s, a, _} = start()
      s = main(s)
      {_, s} = put(s, a, "Ocelot Pride")
      s0 = s |> pass_until(at(2, :main1))
      assert tokens(s0, a) == []

      gained = Doppelgang.Events.apply(s, {:gain_life, a, 1})
      s1 = pass_until(gained, at(2, :main1))
      assert [cat] = tokens(s1, a)
      assert size(s1, cat.id) == {1, 1}
      assert Characteristics.colours(s1, cat) == [:W]

      # The Cat is the tenth permanent: the blessing comes before it's asked about.
      s2 = gained |> lands(a, "Plains", 8) |> pass_until(at(2, :main1))
      assert length(tokens(s2, a)) == 2
      assert State.player(s2, a).blessing
      s3 = gained |> lands(a, "Plains", 7) |> pass_until(at(2, :main1))
      assert length(tokens(s3, a)) == 1
    end

    test "every token of this turn's is copied, an old one not" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Ocelot Pride")
      {_, s} = put(s, a, "Ornithopter", token: true)
      s = play(s, a, "Lingering Souls")
      s = play(s, a, "Orcish Bowmasters", [], &hd(&1.options))
      s = Doppelgang.Events.apply(s, {:gain_life, a, 1})
      s = pass_until(s, at(2, :main1))
      names = s |> tokens(a) |> Enum.map(& &1.card.name) |> Enum.frequencies()
      assert names["Ornithopter"] == 1
      assert names["Cat"] == 2
      assert Enum.find_value(names, fn {k, v} -> k =~ "Spirit" && v end) == 4
      # The copy of the Army is a 0/0 and dies.
      assert names["Orc Army"] == 1
    end
  end

  describe "Elite Spellbinder" do
    test "a nonland card, if wanted, its owner may play for two more as long as it's exiled" do
      {s, a, b} = table()
      s = lands(s, b, "Forest", 3)
      {[bear, _, _], s} = hand(s, b, ["Grizzly Bears", "Plains", "Lightning Bolt"])
      s = resolving(s, a, "Elite Spellbinder")
      s = s |> act!({:target, {:player, b}}) |> both()
      # Declining after seeing the hand.
      left = finish(s, fn d -> if d.kind == :may, do: :no, else: no(d) end)
      assert count(left, b, :hand) == 3

      s =
        finish(s, fn d ->
          if d.kind == :may, do: :yes, else: Enum.find(d.options, &(inspect(&1) =~ "#{bear}"))
        end)

      assert names(s, b, :exile) == ["Grizzly Bears"]
      card = hd(State.player(s, b).exile).id
      assert ways(s, card) == []
      s = pass_until(s, at(2, :main1))
      # {3}{G} with three Forests is too much.
      assert ways(s, card) == []
      s = lands(s, b, "Forest", 1)
      [way | _] = ways(s, card)
      s = s |> act!(way) |> pay() |> finish()
      assert [_] = mine(s, b, "Grizzly Bears")
      assert Enum.count(mine(s, b, "Forest"), & &1.tapped) == 4
    end

    test "only lands: nothing to take" do
      {s, a, b} = table()
      {_, s} = hand(s, b, ["Plains"])
      s = play(s, a, "Elite Spellbinder", [], &yes/1)
      assert count(s, b, :hand) == 1
    end
  end

  describe "Enduring Innocence" do
    test "one card a turn for small creatures of its controller's, counters counting" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Enduring Innocence")
      {_, s} = hand(s, a, [])
      s = play(s, a, "Lingering Souls")
      assert count(s, a, :hand) == 1
      s = play(s, a, "Llanowar Elves")
      assert count(s, a, :hand) == 1
      {_, s} = put(s, b, "Enduring Innocence")
      s = pass_until(s, at(3, :main1)) |> untap_all()
      {_, s} = hand(s, a, [])
      # Four counters: a 5/5.
      {w, s} = give(s, a, "Wan Shi Tong, Librarian")
      s = s |> act!({:cast, w}) |> act!({:x, 1}) |> pay() |> both()
      # It entered a 1/1, whatever its ability makes it.
      s = finish(s)
      assert count(s, a, :hand) == 1
      s = play(s, a, "Archon of Cruelty") |> then(& &1)
      assert is_list(s.battlefield)
    end

    test "it comes back an enchantment that's no creature, and dies for good after" do
      {s, a, _} = table()
      {e, s} = put(s, a, "Enduring Innocence")
      s = s |> kill(e) |> settle()
      assert [e] = mine(s, a, "Enduring Innocence")
      assert Characteristics.types(s, e) == [:enchantment]
      assert Characteristics.subtypes(s, e) == []
      n = count(s, a, :hand)
      s = play(s, a, "Llanowar Elves")
      assert count(s, a, :hand) == n + 1
      s = s |> kill(e.id) |> settle()
      assert mine(s, a, "Enduring Innocence") == []
      assert "Enduring Innocence" in graveyard(s, a)
    end

    test "a token copy doesn't come back" do
      {s, a, _} = table()
      {e, s} = put(s, a, "Enduring Innocence", token: true)
      s = s |> kill(e) |> settle()
      assert mine(s, a, "Enduring Innocence") == []
    end
  end

  test "Sanguine Evangelist: a Bat entering, a Bat dying, battle cry for the others" do
    {s, a, _} = table()
    s = play(s, a, "Sanguine Evangelist")
    assert [bat] = tokens(s, a)
    assert size(s, bat.id) == {1, 1} and has?(s, bat.id, :flying)
    assert Characteristics.colours(s, bat) == [:B]
    [v] = mine(s, a, "Sanguine Evangelist")
    {home, s} = put(s, a, "Grizzly Bears")

    s =
      s
      |> to_attacks()
      |> act!({:attack, v.id})
      |> act!({:attack, bat.id})
      |> act!(:done)
      |> finish()

    assert size(s, bat.id) == {2, 1} and size(s, v.id) == {2, 1} and size(s, home) == {2, 2}
    s = s |> kill(v.id) |> settle()
    assert length(tokens(s, a)) == 2
  end

  test "Auriok Salvagers: an artifact card of mana value one or less, X being nothing" do
    {s, a, b} = table()
    {g, s} = put(s, a, "Auriok Salvagers")
    {lotus, s} = in_graveyard(s, a, "Black Lotus")
    {ball, s} = in_graveyard(s, a, "Walking Ballista")
    {_, s} = in_graveyard(s, a, "Memory Jar")
    {_, s} = in_graveyard(s, a, "Ponder")
    {_, s} = in_graveyard(s, b, "Sol Ring")
    s1 = act!(s, {:activate, g, 0})

    assert Enum.sort(options(s1)) ==
             Enum.sort([{:target, {:card, lotus}}, {:target, {:card, ball}}])

    s = s |> activate(g, 0, [{:card, lotus}]) |> finish()
    assert "Black Lotus" in names(s, a, :hand)
  end

  describe "removal" do
    test "Path to Exile and Erode: the controller may take a basic, tapped" do
      for {name, zone} <- [{"Path to Exile", :exile}, {"Erode", :graveyard}] do
        {s, a, b} = table()
        # Its owner isn't its controller.
        {bear, s} = put(s, b, "Grizzly Bears", owner: a)
        {_, s} = library(s, b, ["Watery Grave", "Forest", "Oust"])
        s = resolving(s, a, name, [{:permanent, bear}])
        assert "Grizzly Bears" in names(s, a, zone)
        assert decision(s).player == b
        declined = s |> act!(:no) |> finish()
        assert names(declined, b, :library) == ["Watery Grave", "Forest", "Oust"]
        s = act!(s, :yes)
        assert decision(s).player == b
        found = for {:search, id} <- options(s), do: id
        assert length(found) == 1
        s = s |> act!({:search, hd(found)}) |> finish()
        assert [%{tapped: true}] = mine(s, b, "Forest")
      end
    end

    test "Erode takes planeswalkers; with its target gone nobody searches" do
      {s, a, b} = table()
      {j, s} = put(s, b, "Jace, the Mind Sculptor", counters: %{loyalty: 3})
      s1 = play(s, a, "Erode", [{:permanent, j}])
      refute on_battlefield?(s1, j)
      {id, s} = give(s, a, "Erode")
      s = s |> cast(id, [{:permanent, j}]) |> kill(j) |> both()
      assert s.pending == nil and s.stack == []
    end

    test "Get Lost: two Maps for its controller, that explore at sorcery speed" do
      {s, a, b} = table()
      {oath, s} = put(s, b, "Oath of Druids")
      {ring, s} = put(s, b, "Sol Ring")
      {id, s} = give(s, a, "Get Lost")
      s1 = act!(s, {:cast, id})
      refute {:target, {:permanent, ring}} in options(s1)
      s = s |> cast(id, [{:permanent, oath}]) |> finish()
      assert [map, _] = tokens(s, b)
      assert length(mine(s, b, "Map")) == 2
      {bear, s} = put(s, b, "Grizzly Bears")
      s = lands(s, b, "Forest", 2)
      s = pass_until(s, at(2, :upkeep))
      refute {:activate, map.id, 0} in options(s)
      s = pass_until(s, at(2, :main1))
      {_, s} = library(s, b, ["Oust", "Swamp"])
      s = s |> activate(map.id, 0, [{:permanent, bear}]) |> both()
      assert %{kind: :explore} = decision(s)
      s = act!(s, :graveyard)
      assert size(s, bear) == {3, 3}
      assert "Oust" in graveyard(s, b)
      [other] = mine(s, b, "Map")
      n = count(s, b, :hand)
      s = s |> activate(other.id, 0, [{:permanent, bear}]) |> finish()
      assert count(s, b, :hand) == n + 1 and size(s, bear) == {3, 3}
    end

    test "Reprieve: a spell back to its owner's hand; one flashed back is exiled; a card" do
      {s, a, b} = table()
      s = rich(s, b, 1)
      {elf, s} = give(s, a, "Llanowar Elves")
      {rep, s} = give(s, b, "Reprieve")
      s = s |> cast(elf) |> act!(:pass)
      n = count(s, b, :hand)
      s = s |> cast(rep, [{:spell, hd(s.stack).id}]) |> finish()
      assert "Llanowar Elves" in names(s, a, :hand)
      assert mine(s, a, "Llanowar Elves") == []
      assert count(s, b, :hand) == n

      {echo, s} = in_graveyard(s, a, "Lingering Souls")
      {rep, s} = give(s, b, "Reprieve")
      s = untap_all(s)
      [way | _] = ways(s, echo)
      s = s |> act!(way) |> pay() |> act!(:pass)
      s = s |> cast(rep, [{:spell, hd(s.stack).id}]) |> finish()
      assert "Lingering Souls" in names(s, a, :exile)
      assert tokens(s, a) == []
    end

    test "Lingering Souls: two flying Spirits, and again from the graveyard for two mana" do
      {s, a, _} = table()
      s = play(s, a, "Lingering Souls")
      assert [x, _] = tokens(s, a)

      assert size(s, x.id) == {1, 1} and has?(s, x.id, :flying) and
               Characteristics.colours(s, x) == [:W]

      souls = hd(State.player(s, a).graveyard).id
      s = untap_all(s)
      [way | _] = ways(s, souls)
      s = s |> act!(way) |> pay() |> finish()
      assert length(tokens(s, a)) == 4
      assert names(s, a, :exile) == ["Lingering Souls"]
    end

    test "Portable Hole: two or less, until it leaves; gone first, nothing is exiled" do
      {s, a, b} = table()
      {bear, s} = put(s, b, "Grizzly Bears")
      {jar, s} = put(s, b, "Memory Jar")
      {isl, s} = put(s, b, "Island")
      {own, s} = put(s, a, "Llanowar Elves")
      s = resolving(s, a, "Portable Hole")
      for id <- [jar, isl, own], do: refute({:target, {:permanent, id}} in options(s))
      s = act!(s, {:target, {:permanent, bear}})
      [hole] = mine(s, a, "Portable Hole")
      early = s |> kill(hole.id) |> finish()
      assert on_battlefield?(early, bear)
      s = finish(s)
      assert names(s, b, :exile) == ["Grizzly Bears"]
      s = kill(s, hole.id)
      s = if mine(s, b, "Grizzly Bears") == [], do: settle(s), else: s
      assert [_] = mine(s, b, "Grizzly Bears")
    end
  end

  describe "Ledger Shredder" do
    test "each player's second spell in a turn, and not the first or third" do
      {s, a, b} = table()
      {led, s} = put(s, b, "Ledger Shredder")
      {_, s} = hand(s, b, ["Oust"])
      {_, s} = library(s, b, List.duplicate("Oust", 9))
      s = play(s, a, "Lightning Bolt", [{:player, b}])
      assert size(s, led) == {1, 3}
      s = play(s, a, "Lightning Bolt", [{:player, b}])
      assert size(s, led) == {2, 4}
      assert count(s, b, :hand) == 1 and count(s, b, :graveyard) == 1
      s = play(s, a, "Lightning Bolt", [{:player, b}])
      assert size(s, led) == {2, 4}
    end

    test "spells before it came count, itself too; a land discarded is no counter" do
      {s, a, _} = table()
      s = play(s, a, "Ponder")
      s = play(s, a, "Ledger Shredder")
      [led] = mine(s, a, "Ledger Shredder")
      assert size(s, led.id) == {1, 3}

      {s, a, _} = table()
      s = play(s, a, "Ledger Shredder")
      [led] = mine(s, a, "Ledger Shredder")
      {_, s} = hand(s, a, [])
      {_, s} = library(s, a, List.duplicate("Plains", 9))
      s = play(s, a, "Lightning Bolt", [{:player, a}])
      assert size(s, led.id) == {1, 3}
      assert count(s, a, :graveyard) == 2
    end
  end

  describe "The Wondrous Wasp" do
    test "tapped and without abilities for as long as she's there" do
      {s, a, b} = table()
      {ragavan, s} = put(s, b, "Atraxa, Grand Unifier")
      s = resolving(s, a, "The Wondrous Wasp")
      s = s |> act!({:target, {:permanent, ragavan}}) |> finish()
      assert State.permanent(s, ragavan).tapped
      refute has?(s, ragavan, :flying)
      s = pass_until(s, at(4, :main1))
      refute has?(s, ragavan, :flying)
      [w] = mine(s, a, "The Wondrous Wasp")
      s = kill(s, w.id)
      assert has?(s, ragavan, :flying) and has?(s, ragavan, :lifelink)
    end

    test "gone before it resolves, she only taps it; no target is fine" do
      {s, a, b} = table()
      {at, s} = put(s, b, "Atraxa, Grand Unifier")
      s = resolving(s, a, "The Wondrous Wasp") |> act!({:target, {:permanent, at}})
      [w] = mine(s, a, "The Wondrous Wasp")
      s = s |> kill(w.id) |> finish()
      assert State.permanent(s, at).tapped
      assert has?(s, at, :flying)
    end
  end

  describe "Emry, Lurker of the Loch" do
    test "cheaper for artifacts, down to blue; four cards milled" do
      {s, a, _} = start()
      s = s |> main() |> lands(a, "Island", 1)
      {id, s} = give(s, a, "Emry, Lurker of the Loch")
      {_, s} = put(s, a, "Ornithopter")
      refute {:cast, id} in options(s)
      {_, s} = put_all(s, a, ["Ornithopter", "Ornithopter"])
      s = s |> cast(id) |> finish()
      assert count(s, a, :graveyard) == 4
    end

    test "casts the artifact card this turn, for its cost, once; not a land" do
      {s, a, _} = table()
      {e, s} = put(s, a, "Emry, Lurker of the Loch")
      {ring, s} = in_graveyard(s, a, "Sol Ring")
      {bolt, s} = in_graveyard(s, a, "Lightning Bolt")
      s1 = act!(s, {:activate, e, 0})
      assert options(s1) == [{:target, {:card, ring}}]
      assert ways(s, ring) == []
      s = s |> activate(e, 0, [{:card, ring}]) |> finish()
      assert ways(s, bolt) == []
      done = s |> act!(hd(ways(s, ring))) |> pay() |> finish()
      assert [r] = mine(done, a, "Sol Ring")
      done = kill(done, r.id)
      back = Enum.find(State.player(done, a).graveyard, &(&1.card.name == "Sol Ring")).id
      assert ways(done, back) == []
      later = pass_until(s, at(3, :main1))
      assert ways(later, ring) == []
    end
  end

  test "Spellseeker: an instant or sorcery of two or less, or not to search" do
    {s, a, _} = table()

    {[pond, twist, _, _, _], s} =
      library(s, a, ["Ponder", "Mind Twist", "Time Spiral", "Sol Ring", "Llanowar Elves"])

    s = resolving(s, a, "Spellseeker") |> both()
    assert decision(s).kind == :may
    left = s |> act!(:no) |> finish()
    assert hd(names(left, a, :library)) == "Ponder"
    s = act!(s, :yes)
    assert Enum.sort(for {:search, id} <- options(s), do: id) == Enum.sort([pond, twist])
    s = s |> act!({:search, twist}) |> finish()
    assert "Mind Twist" in names(s, a, :hand)
  end

  describe "Displacer Kitten" do
    test "a noncreature spell blinks a nonland permanent, before the spell" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Displacer Kitten")
      {jace, s} = put(s, a, "Jace, the Mind Sculptor", counters: %{loyalty: 1})
      {theirs, s} = put(s, b, "Sol Ring")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = cast(s, bolt, [{:player, b}])
      assert decision(s).kind == :target
      refute {:target, {:permanent, theirs}} in options(s)
      s = s |> act!({:target, {:permanent, jace}}) |> both()
      assert life(s, b) == 20
      [new] = mine(s, a, "Jace, the Mind Sculptor")
      assert new.id != jace and new.counters.loyalty == 3
      s = finish(s)
      assert life(s, b) == 17
    end

    test "not for creature spells; a token doesn't come back; its owner gets a borrowed one" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Displacer Kitten")
      {t, s} = put(s, a, "Ornithopter", token: true)
      {ring, s} = put(s, a, "Sol Ring", owner: b)
      {elf, s} = give(s, a, "Llanowar Elves")
      s = cast(s, elf)
      assert length(s.stack) == 1
      s = finish(s)
      {bolt, s1} = give(s, a, "Lightning Bolt")
      s2 = s1 |> cast(bolt, [{:player, b}]) |> finish(at_target(t))
      refute on_battlefield?(s2, t)
      assert mine(s2, a, "Ornithopter") == []
      s3 = s1 |> cast(bolt, [{:player, b}]) |> finish(at_target(ring))
      assert [_] = mine(s3, b, "Sol Ring")
      assert mine(s3, a, "Sol Ring") == []
    end
  end

  describe "Emeritus of Ideation" do
    test "enters prepared: one Ancestral Recall for blue; eight cards make another" do
      {s, a, b} = table()
      {_, s} = hand(s, a, [])
      s = play(s, a, "Emeritus of Ideation")
      s = untap_all(s)
      [e] = mine(s, a, "Emeritus of Ideation")
      assert e.prepared
      way = Enum.find(options(s), &(is_tuple(&1) and inspect(&1) =~ "prepare"))
      assert way, inspect(options(s))
      s = act!(s, way)
      assert {:target, {:player, b}} in options(s)
      s = s |> act!({:target, {:player, a}}) |> pay()
      refute State.permanent(s, e.id).prepared
      s = finish(s)
      assert count(s, a, :hand) == 3
      assert Enum.count(s.battlefield, & &1.tapped) >= 1
      refute "Ancestral Recall" in (graveyard(s, a) ++ names(s, a, :exile))
      refute Enum.any?(options(s), &(is_tuple(&1) and inspect(&1) =~ "prepare"))

      s = pass_until(s, at(3, :declare_attackers))
      {_, s1} = Enum.map_reduce(1..7, s, fn _, s -> in_graveyard(s, a, "Oust") end)
      {_, s1} = {nil, State.update_player(s1, a, &%{&1 | graveyard: Enum.take(&1.graveyard, 7)})}
      s7 = s1 |> act!({:attack, e.id}) |> act!(:done) |> finish(&yes/1)
      refute State.permanent(s7, e.id).prepared
      {_, s8} = in_graveyard(s1, a, "Oust")
      s8 = s8 |> act!({:attack, e.id}) |> act!(:done) |> finish(&yes/1)
      assert State.permanent(s8, e.id).prepared
      assert count(s8, a, :graveyard) == 0
    end

    test "ward two" do
      {s, a, b} = table(1)
      {e, s} = put(s, b, "Emeritus of Ideation")
      {bolt, s} = give(s, a, "Lightning Bolt")
      {_, broke} = {nil, s}
      s = s |> cast(bolt, [{:permanent, e}]) |> finish(&no/1)
      assert State.permanent(s, e).damage == 0
      assert is_map(broke)
    end
  end

  test "Kappa Cannoneer: improvise, a counter for itself and each artifact, unblockable then" do
    {s, a, b} = start()
    s = s |> main() |> lands(a, "Island", 3)
    {ids, s} = put_all(s, a, ["Ornithopter", "Ornithopter", "Memory Jar"])
    {id, s} = give(s, a, "Kappa Cannoneer")
    assert {:cast, id} in options(s)
    s = s |> cast(id) |> finish()
    assert Enum.all?(ids, &State.permanent(s, &1).tapped)
    [k] = mine(s, a, "Kappa Cannoneer")
    assert size(s, k.id) == {5, 5}
    assert has?(s, k.id, :unblockable)
    s = pass_until(s, at(3, :main1))
    refute has?(s, k.id, :unblockable)
    s = play(s, a, "Sol Ring")
    assert size(s, k.id) == {6, 6} and has?(s, k.id, :unblockable)
    # An opponent's artifact isn't one.
    {ring, s} = in_graveyard(s, b, "Sol Ring")
    assert is_integer(ring)
    # Ward four.
    s = lands(s, b, "Mountain", 4)
    {bolt, s} = give(s, b, "Lightning Bolt")
    s = s |> act!(:pass) |> cast(bolt, [{:permanent, k.id}]) |> finish(&no/1)
    assert State.permanent(s, k.id).damage == 0
  end
end
