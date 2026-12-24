defmodule Doppelgang.NextNamedPermanentsTest do
  # Job select Equipment and the planeswalkers of `priv/cards/next_named.txt`, played out.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:permanent, id}

  defp later do
    {s, a, b} = start()
    s = pass_until(s, at(3, :main1))
    s = State.update_player(s, a, &%{&1 | hand: []})
    {rich(s, a), a, b}
  end

  defp walker(s, p, name) do
    card = Doppelgang.Card.get(name)
    put(s, p, name, counters: %{loyalty: card.loyalty})
  end

  defp loyalty(s, id), do: counters(s, id, :loyalty)

  # An Equipment cast, its Hero made: `{hero, equipment, state}`.
  defp job(s, a, name) do
    {card, s} = give(s, a, name)
    s = s |> cast(card) |> resolve() |> resolve()
    [hero] = mine(s, a, "Hero")
    [equipment] = mine(s, a, name)
    assert equipment.attached_to == hero.id
    {hero.id, equipment.id, s}
  end

  defp types(s, id), do: Characteristics.subtypes(s, State.permanent(s, id))

  describe "job select" do
    test "what the Hero gets, has and is besides" do
      for {name, size, type, keywords} <- [
            {"White Mage's Staff", {2, 2}, :cleric, []},
            {"Bard's Bow", {3, 3}, :bard, [:reach]},
            {"Paladin's Arms", {3, 2}, :knight, []},
            {"Samurai's Katana", {3, 3}, :samurai, [:trample, :haste]},
            {"Warrior's Sword", {4, 3}, :warrior, []},
            {"Monk's Fist", {2, 1}, :monk, []}
          ] do
        {s, a, _b} = later()
        {hero, _, s} = job(s, a, name)
        assert {name, size(s, hero)} == {name, size}
        assert Enum.sort(types(s, hero)) == Enum.sort([:hero, type])
        for k <- keywords, do: assert(has?(s, hero, k))
      end
    end

    test "Black Mage's Rod: the ability is the creature's" do
      {s, a, b} = later()
      {hero, _, s} = job(s, a, "Black Mage's Rod")
      assert size(s, hero) == {2, 1}
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(bolt, [{:player, b}]) |> resolve() |> resolve()
      assert life(s, b) == 16
    end

    test "Machinist's Arsenal counts artifacts" do
      {s, a, _b} = later()
      s = lands(s, a, "Plains", 2)
      {hero, _, s} = job(s, a, "Machinist's Arsenal")
      assert size(s, hero) == {3, 3}
      {_, s} = put(s, a, "Mind Stone")
      assert size(s, hero) == {5, 5}
      assert :artificer in types(s, hero)
    end

    test "Dark Knight's Greatsword is equipped for 3 life, once each turn" do
      {s, a, _b} = later()
      {hero, sword, s} = job(s, a, "Dark Knight's Greatsword")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> activate(sword, 0, [{:target, perm(bears)}]) |> resolve()
      assert life(s, a) == 17
      assert size(s, bears) == {5, 2}
      assert size(s, hero) == {1, 1}
      refute {:activate, sword, 0} in options(s)
    end

    test "Dragoon's Lance gives flying during your turn" do
      {s, a, _b} = later()
      {hero, _, s} = job(s, a, "Dragoon's Lance")
      assert has?(s, hero, :flying)
      s = pass_until(s, at(4, :main1))
      refute has?(s, hero, :flying)
    end

    test "Ninja's Blades: the player hit loses life equal to the discarded card's mana value" do
      {s, a, b} = later()
      {hero, _, s} = job(s, a, "Ninja's Blades")
      s = State.update_permanent(s, hero, &%{&1 | summoning_sick: false})
      {_, s} = on_top(s, a, "Serra Angel")
      s = s |> to_attacks_now() |> attack([hero])
      s = if s.pending, do: block(s, []), else: s
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :discard))
      angel = Enum.find(options(s), &match?({:discard, _}, &1))
      s = act!(s, angel)
      assert life(s, b) == 20 - 2 - 5
    end

    test "Summoner's Grimoire: an enchantment creature enters tapped and attacking" do
      {s, a, _b} = later()
      {hero, _, s} = job(s, a, "Summoner's Grimoire")
      s = State.update_permanent(s, hero, &%{&1 | summoning_sick: false})

      enchantment = "Fang of Shigeki"
      {plain, s} = give(s, a, "Grizzly Bears")
      {summon, s} = give(s, a, enchantment)
      s = s |> to_attacks_now() |> act!({:attack, hero}) |> act!(:done) |> resolve() |> act!(:yes)
      one = act!(s, {:put, plain})
      [bears] = mine(one, a, "Grizzly Bears")
      refute bears.tapped or bears.id in one.attackers
      two = act!(s, {:put, summon})
      [made] = mine(two, a, enchantment)
      assert made.tapped and made.id in two.attackers
    end
  end

  defp to_attacks_now(s),
    do: pass_until(s, &(&1.step == :declare_attackers and &1.pending != nil))

  describe "planeswalkers" do
    test "Koth: a Mountain attacks, and his emblem gives Mountains an ability" do
      {s, a, b} = later()
      {koth, s} = walker(s, a, "Koth of the Hammer")
      [mountain | _] = mine(s, a, "Mountain")
      s = s |> act!({:activate, koth, 0}) |> act!({:target, perm(mountain.id)}) |> resolve()
      assert loyalty(s, koth) == 4
      assert size(s, mountain.id) == {4, 4}
      assert Doppelgang.Card.land?(State.permanent(s, mountain.id).card)
      s = %{s | activated: []}
      s = State.update_permanent(s, koth, &%{&1 | counters: %{loyalty: 5}})
      s = s |> act!({:activate, koth, 2}) |> resolve()
      [_, m2 | _] = mine(s, a, "Mountain")

      i =
        Enum.find_index(
          Characteristics.abilities(s, State.permanent(s, m2.id)),
          &(&1.kind == :activated)
        )

      s = s |> act!({:activate, m2.id, i}) |> act!({:target, {:player, b}}) |> resolve()
      assert life(s, b) == 19
    end

    test "Nissa's Horror is as big as her loyalty was as it resolved" do
      {s, a, _b} = later()
      {nissa, s} = walker(s, a, "Nissa, Ascended Animist")
      s = s |> act!({:activate, nissa, 0}) |> resolve()
      [horror] = for o <- s.battlefield, o.token, do: o
      assert size(s, horror.id) == {8, 8}
      s = State.update_permanent(%{s | activated: []}, nissa, &%{&1 | counters: %{loyalty: 7}})
      s = s |> act!({:activate, nissa, 2}) |> resolve()
      assert size(s, horror.id) == {11, 11}
      assert has?(s, horror.id, :trample)
    end

    test "Chandra's emblem is the opponent's" do
      {s, a, b} = later()
      {chandra, s} = walker(s, a, "Chandra, Awakened Inferno")
      s = s |> act!({:activate, chandra, 0}) |> resolve()
      s = pass_until(s, at(4, :main1))
      assert {life(s, a), life(s, b)} == {20, 19}
      s = pass_until(s, at(6, :main1))
      assert {life(s, a), life(s, b)} == {20, 18}
    end

    test "Kasmina makes spells that target her or a creature cost {2} more" do
      {s, a, b} = later()
      {_, s} = put(s, b, "Kasmina, Enigmatic Mentor", counters: %{loyalty: 5})
      {bears, s} = put(s, b, "Grizzly Bears")
      {bolt, s} = give(s, a, "Lightning Bolt")

      cost = fn s ->
        decision(s).context.cost |> Enum.map(&if(is_integer(&1), do: &1, else: 1)) |> Enum.sum()
      end

      s1 = s |> act!({:cast, bolt}) |> act!({:target, perm(bears)})
      assert cost.(s1) == 3
      s2 = s |> act!({:cast, bolt}) |> act!({:target, {:player, b}})
      assert cost.(s2) == 1
    end

    test "with one Mountain, Bolt can't be aimed at Kasmina's creatures" do
      {s, a, b} = start()
      s = pass_until(s, at(3, :main1))
      s = lands(s, a, "Mountain", 1)
      {_, s} = put(s, b, "Kasmina, Enigmatic Mentor", counters: %{loyalty: 5})
      {bears, s} = put(s, b, "Grizzly Bears")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = act!(s, {:cast, bolt})
      refute {:target, perm(bears)} in options(s)
      assert {:target, {:player, b}} in options(s)
    end

    test "Tomik: only one creature can attack each planeswalker" do
      {s, a, b} = later()
      {_, s} = put(s, b, "Tomik, Orzhov Lawmage")
      {kasmina, s} = put(s, b, "Kasmina, Enigmatic Mentor", counters: %{loyalty: 5})
      {[x, y], s} = put_all(s, a, ["Grizzly Bears", "Savannah Lions"])
      s = s |> to_attacks_now() |> act!({:attack, x, kasmina})
      refute {:attack, y, kasmina} in options(s)
      assert {:attack, y} in options(s)
    end

    test "Teferi: the opponent keeps a permanent in hand and shuffles away the rest" do
      {s, a, b} = later()
      {teferi, s} = put(s, a, "Teferi, Temporal Pilgrim", counters: %{loyalty: 12})
      {bears, s} = put(s, b, "Grizzly Bears")
      {_, s} = put(s, b, "Serra Angel")
      s = lands(s, b, "Forest", 1)

      s =
        s
        |> act!({:activate, teferi, 2})
        |> act!({:target, {:player, b}})
        |> act!(:pass)
        |> act!(:pass)

      assert decision(s).player == b
      s = act!(s, {:choose, bears})
      assert "Grizzly Bears" in hand(s, b)
      assert for(o <- s.battlefield, o.controller == b, do: o.card.name) == ["Forest"]
      assert Enum.any?(State.player(s, b).library, &(&1.card.name == "Serra Angel"))
    end

    test "Vivien exiles a card face down, castable only if it's a creature spell" do
      {s, a, b} = later()
      {vivien, s} = walker(s, a, "Vivien, Champion of the Wilds")
      {_, s} = on_top(s, a, "Lightning Bolt")
      {_, s} = on_top(s, a, "Serra Angel")
      s = s |> act!({:activate, vivien, 1}) |> resolve()
      name = fn s, id -> Enum.find(State.player(s, a).library, &(&1.id == id)).card.name end

      pick = fn s, n ->
        Enum.find(options(s), fn {_, ids} -> Enum.any?(List.wrap(ids), &(name.(s, &1) == n)) end)
      end

      castable = fn s ->
        Enum.any?(options(s), &(match?({:cast_with, _, _}, &1) or match?({:cast_exiled, _}, &1)))
      end

      angel = finish(act!(s, pick.(s, "Serra Angel")))
      assert castable.(angel)
      # The opponent doesn't know what it is.
      view = Doppelgang.View.for_player(angel, b)
      refute inspect(view.players[a].exile) =~ "Serra Angel"
      bolt = finish(act!(s, pick.(s, "Lightning Bolt")))
      refute castable.(bolt)
    end

    test "Garruk: the Beast is only for your own sacrifice, and opponents' creatures are exiled" do
      {s, a, b} = later()
      {garruk, s} = walker(s, a, "Garruk, Veiled Butcher")
      {_, s} = put(s, b, "Grizzly Bears")
      without = s |> act!({:activate, garruk, 1}) |> finish()
      assert mine(without, a, "Beast") == []
      assert Enum.any?(State.player(without, b).exile, &(&1.card.name == "Grizzly Bears"))
      {_, s} = put(s, a, "Savannah Lions")
      s = s |> act!({:activate, garruk, 1}) |> finish()
      assert length(mine(s, a, "Beast")) == 1
    end

    test "Garruk: a card unless the opponent discards two nonland cards" do
      {s, a, b} = later()
      {garruk, s} = walker(s, a, "Garruk, Veiled Butcher")
      s = State.update_player(s, b, &%{&1 | hand: []})
      {_, s} = give(s, b, "Lightning Bolt")
      {_, s} = give(s, b, "Grizzly Bears")
      s1 = s |> act!({:activate, garruk, 2}) |> finish()
      assert {hand(s1, a), hand(s1, b)} == {[], []}
      s = State.update_player(s, b, &%{&1 | hand: tl(&1.hand)})
      {_, s} = give(s, b, "Plains")
      s2 = s |> act!({:activate, garruk, 2}) |> finish()
      assert length(hand(s2, a)) == 1
    end

    test "Chandra, Chill of Compliance: a card surveiled away comes to the hand, unless a land" do
      {s, a, _b} = later()
      {chandra, s} = walker(s, a, "Chandra, Chill of Compliance")
      bin = fn d -> Enum.find(d.options, hd(d.options), &match?({:surveil, [], [_]}, &1)) end
      {_, with_bolt} = on_top(s, a, "Lightning Bolt")
      with_bolt = with_bolt |> act!({:activate, chandra, 0}) |> finish(bin)
      assert hand(with_bolt, a) == ["Lightning Bolt"]
      s = s |> act!({:activate, chandra, 0}) |> finish(bin)
      assert hand(s, a) == []
      assert graveyard(s, a) == ["Plains"]
    end

    test "Chandra, Chill of Compliance: {U} only for a noncreature spell" do
      {s, a, _b} = start()
      s = pass_until(s, at(3, :main1))
      s = State.update_player(s, a, &%{&1 | hand: []})
      {chandra, s} = walker(s, a, "Chandra, Chill of Compliance")
      {elf, s} = give(lands(s, a, "Forest", 1), a, "Coiling Oracle")
      {unsummon, s} = give(s, a, "Unsummon")
      s = s |> act!({:activate, chandra, 1}) |> resolve()
      refute {:cast, elf} in options(s)
      {_, s} = put(s, a, "Grizzly Bears")
      assert {:cast, unsummon} in options(s)
    end

    test "Vial Smasher's damage goes to the player or a planeswalker of theirs" do
      {s, a, b} = later()
      {_, s} = put(s, a, "Vial Smasher the Fierce")
      {kasmina, s} = put(s, b, "Kasmina, Enigmatic Mentor", counters: %{loyalty: 5})
      {bears, s} = give(s, a, "Grizzly Bears")
      s = s |> cast(bears) |> resolve()
      assert decision(s).kind == :damage_one_of
      s = act!(s, {:choose, perm(kasmina)})
      assert loyalty(s, kasmina) == 3
      assert life(s, b) == 20
    end

    test "Ajani hits everything but your tokens" do
      {s, a, b} = later()
      {ajani, s} = walker(s, a, "Ajani Unrelenting")
      {mine, s} = put(s, a, "Grizzly Bears")
      {token, s} = put(s, a, "Savannah Lions", token: true)
      {theirs, s} = put(s, b, "Savannah Lions", token: true)
      s = s |> act!({:activate, ajani, 2}) |> finish()
      assert length(mine(s, a, "Cadet")) == 1
      assert on_battlefield?(s, token)
      refute on_battlefield?(s, mine) or on_battlefield?(s, theirs)
    end

    test "Kiora of Salt and Sand untaps an attacker only after a loyalty ability" do
      {s, a, _b} = later()
      {_, s} = put(s, a, "Kiora of Salt and Sand")
      {kasmina, s} = walker(s, a, "Kasmina, Enigmatic Mentor")
      {bears, s} = put(s, a, "Grizzly Bears")
      without = s |> to_attacks_now() |> act!({:attack, bears}) |> act!(:done)
      assert without.stack == []
      assert length(Characteristics.abilities(s, State.permanent(s, kasmina))) == 2
      s = s |> act!({:activate, kasmina, 0}) |> finish()
      s = s |> to_attacks_now() |> act!({:attack, bears}) |> act!(:done)
      s = s |> act!({:target, perm(bears)}) |> resolve()
      refute State.permanent(s, bears).tapped
      assert has?(s, bears, :unblockable)
    end

    test "The Theorist: three cards, then as many counters as cards in hand" do
      {s, a, b} = later()
      {jace, s} = put(s, a, "The Theorist, Jace Beleren", counters: %{loyalty: 7})
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> act!({:activate, jace, 2}) |> finish()
      assert counters(s, bears, :p1p1) == 3
      n = length(hand(s, a))
      s = pass_until(s, at(4, :main1))
      assert length(hand(s, a)) == n + 1
      assert s.active == b
    end

    test "Jace, Reality Sculptor empowers by Islands, and shrinks attackers till your next turn" do
      {s, a, b} = later()
      {jace, s} = walker(s, a, "Jace, Reality Sculptor")
      made = s |> act!({:activate, jace, 0}) |> finish()
      assert loyalty(made, hd(mine(made, a, "Jace")).id) == 3
      {angel, s} = put(s, b, "Serra Angel")
      s = s |> act!({:activate, jace, 1}) |> finish()
      s = pass_until(s, &(&1.turn == 4 and &1.step == :declare_attackers and &1.pending != nil))
      s = s |> act!({:attack, angel}) |> act!(:done) |> resolve()
      assert size(s, angel) == {-1, 4}
      refute Enum.any?(options(made), &match?({:activate, ^jace, 2}, &1))
    end

    test "Jace, Reality Sculptor with twenty-five loyalty among Jaces exiles a library but a card" do
      {s, a, b} = later()
      {jace, s} = put(s, a, "Jace, Reality Sculptor", counters: %{loyalty: 25})
      s = s |> act!({:activate, jace, 2}) |> finish()
      assert length(State.player(s, b).library) == 1
    end

    test "Teyo's counter is a loyalty counter on a planeswalker, a +1/+1 on a creature" do
      {s, a, _b} = later()
      {kasmina, s} = walker(s, a, "Kasmina, Enigmatic Mentor")
      {bears, s} = put(s, a, "Grizzly Bears")
      {teyo, s} = give(s, a, "Teyo, Lightshield Expert")
      s = s |> cast(teyo) |> resolve()
      one = s |> act!({:target, perm(kasmina)}) |> resolve()
      assert {loyalty(one, kasmina), counters(one, kasmina, :p1p1)} == {6, 0}
      two = s |> act!({:target, perm(bears)}) |> resolve()
      assert {counters(two, bears, :loyalty), counters(two, bears, :p1p1)} == {0, 1}
      assert has?(two, bears, :hexproof)
    end

    test "Tam proliferates for each planeswalker type" do
      {s, a, _b} = later()
      {tam, s} = put(s, a, "Tam, the Possibility")
      {kasmina, s} = walker(s, a, "Kasmina, Enigmatic Mentor")
      {koth, s} = walker(s, a, "Koth of the Hammer")

      all = fn d ->
        if :done in d.options and length(d.options) > 1,
          do: hd(d.options -- [:done]),
          else: hd(d.options)
      end

      s = s |> activate(tam, 0) |> finish(all)
      assert loyalty(s, kasmina) == 7
      assert loyalty(s, koth) == 5
    end
  end

  describe "others" do
    test "Inalla copies another Wizard for {1}, exiled at the end step" do
      {s, a, _b} = later()
      {inalla, s} = put(s, a, "Inalla, Archmage Ritualist")
      {chaser, s} = give(s, a, "Variable Chaser")
      yes = fn d -> if(:yes in d.options, do: :yes, else: hd(d.options)) end
      s = s |> cast(chaser) |> finish(yes)
      [_, copy] = mine(s, a, "Variable Chaser") |> Enum.sort_by(& &1.token)
      assert copy.token and has?(s, copy.id, :haste)
      assert on_battlefield?(s, inalla)
      s = pass_until(s, at(4, :main1))
      assert length(mine(s, a, "Variable Chaser")) == 1
    end

    test "Lich's Relic destroys for {2} as it enters, even a planeswalker" do
      {s, a, b} = later()
      {kasmina, s} = walker(s, b, "Kasmina, Enigmatic Mentor")
      {relic, s} = give(s, a, "Lich's Relic")
      s = s |> cast(relic) |> resolve() |> act!(:yes) |> pay()
      s = s |> act!({:target, perm(kasmina)}) |> resolve()
      refute on_battlefield?(s, kasmina)
    end

    test "colours in a target: Terminal Criticism only a blue or red one" do
      {s, a, b} = later()
      {kasmina, s} = walker(s, b, "Kasmina, Enigmatic Mentor")
      {bears, s} = put(s, b, "Grizzly Bears")
      {criticism, s} = give(s, a, "Terminal Criticism")
      s = act!(s, {:cast, criticism})
      assert {:target, perm(kasmina)} in options(s)
      refute {:target, perm(bears)} in options(s)
    end

    test "Flourishing Grapple takes its abilities, then the damage" do
      {s, a, b} = later()
      {bears, s} = put(s, a, "Grizzly Bears")
      {angel, s} = put(s, b, "Serra Angel")
      {grapple, s} = give(s, a, "Flourishing Grapple")
      s = s |> cast(grapple, [perm(angel), perm(bears)]) |> resolve()
      refute has?(s, angel, :flying)
      assert State.permanent(s, angel).damage == 2
    end

    test "The rules agent plays these cards without a crash" do
      for name <- [
            "Teferi, Temporal Pilgrim",
            "Garruk, Veiled Butcher",
            "Vivien, Champion of the Wilds"
          ] do
        {s, a, _b} = later()
        {id, s} = walker(s, a, name)

        for {:activate, ^id, _} = option <- options(s) do
          s = act!(s, option)
          view = Doppelgang.View.for_player(s, decision(s).player)

          choice =
            Doppelgang.Agents.Rules.choose(
              view,
              decision(s),
              Doppelgang.Agents.Rules.init(decision(s).player, [])
            )

          assert elem(choice, 0) in options(s)
        end
      end
    end
  end
end
