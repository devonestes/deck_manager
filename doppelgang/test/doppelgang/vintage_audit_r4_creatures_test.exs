defmodule Doppelgang.VintageAuditR4CreaturesTest do
  # The Vintage Cube's creatures that fight, against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Card, Characteristics, MadeUp, State}

  defp player(p), do: {:target, {:player, p}}
  defp permanent(id), do: {:target, {:permanent, id}}
  defp types(s, id), do: Characteristics.types(s, State.permanent(s, id))
  defp both_pass(s), do: s |> act!(:pass) |> act!(:pass)

  defp buried(s, _p, id),
    do: s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)

  defp yes(d), do: if(:yes in d.options, do: :yes, else: hd(d.options))
  defp graves(s, p, names), do: Enum.reduce(names, s, &(&2 |> in_graveyard(p, &1) |> elem(1)))

  defp walker(s, p, name) do
    {id, s} = put(s, p, name)
    {id, State.update_permanent(s, id, &%{&1 | counters: %{loyalty: Card.get(name).loyalty}})}
  end

  describe "the Lhurgoyfs" do
    test "count card types, a kindred instant two, yours or all graveyards'" do
      {s, first, second} = table()
      {[n, b, p], s} = put_all(s, first, ["Nethergoyf", "Barrowgoyf", "Pyrogoyf"])
      assert size(s, n) == {0, 1} and size(s, p) == {0, 1}
      s = graves(s, first, ["Haywire Mite", "Sol Ring", "Forest"])
      s = graves(s, second, ["Tarfire", "Grizzly Bears"])
      # Artifact, creature, land; kindred and instant are the opponent's.
      assert size(s, n) == {3, 4}
      assert size(s, b) == {5, 6} and size(s, p) == {5, 6}
    end

    test "Nethergoyf escapes for {2}{B} and four or more types among the others, again and again" do
      {s, first, _} = table()
      s = lands(s, first, "Swamp", 3)
      {goyf, s} = in_graveyard(s, first, "Nethergoyf")
      s = graves(s, first, ["Tarfire", "Grizzly Bears"])
      # Kindred, instant and creature, the Nethergoyf itself not counted.
      refute Enum.any?(options(s), &match?({:cast_with, ^goyf, _}, &1))
      s = graves(s, first, ["Sol Ring"])
      s = act!(s, Enum.find(options(s), &match?({:cast_with, ^goyf, _}, &1)))
      s = finish_cost(s)
      s = resolve(s)
      assert [%{id: id}] = mine(s, first, "Nethergoyf")
      types = Card.types_among(State.player(s, first).graveyard)
      assert size(s, id) == {types, types + 1}
      assert length(State.player(s, first).exile) >= 2
    end

    defp finish_cost(s) do
      case s.pending && decision(s) do
        nil -> s
        %{kind: :pay} -> s |> pay() |> finish_cost()
        d -> s |> act!(Enum.find(d.options, hd(d.options), &(&1 != :done))) |> finish_cost()
      end
    end

    test "Barrowgoyf mills as many as the damage dealt, and may take one creature card of them" do
      {s, first, second} = table()
      {goyf, s} = put(s, first, "Barrowgoyf")
      s = graves(s, second, ["Forest", "Tarfire"])
      s = graves(s, first, ["Llanowar Elves"])
      s = to_attacks(s)

      s =
        Enum.reduce(
          ["Sol Ring", "Serra Angel", "Grizzly Bears", "Forest", "Birds of Paradise"],
          s,
          &(&2 |> on_top(first, &1) |> elem(1))
        )

      s = attack(s, [goyf])
      s = pass_until(s, &(&1.stack != []))
      assert life(s, second) == 16 and life(s, first) == 24
      s = both_pass(s)
      no = s |> act!(:no) |> resolve()
      assert graveyard(no, first) == ["Llanowar Elves"]
      s = act!(s, :yes)
      assert length(graveyard(s, first)) == 5
      s = finish(s, fn d -> Enum.find(d.options, hd(d.options), &(&1 == :yes)) end)
      assert length(graveyard(s, first)) == 4
      # Not the Elves, there before.
      assert "Llanowar Elves" in graveyard(s, first)
      refute "Sol Ring" in hand(s, first)
    end

    test "Pyrogoyf: its own power and another Lhurgoyf's, dead by then or not, each its own source" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      s = graves(s, second, ["Forest", "Sol Ring", "Tarfire"])
      {pyro, s} = give(s, first, "Pyrogoyf")
      s = s |> cast(pyro) |> both_pass() |> act!(player(second))
      [%{id: id}] = mine(s, first, "Pyrogoyf")
      # It dies in response: its power as it last was, 4.
      dead = s |> buried(first, id) |> resolve()
      assert life(dead, second) == 16
      s = resolve(s)
      assert life(s, second) == 16

      {barrow, s} = give(s, first, "Barrowgoyf")
      s = s |> cast(barrow) |> both_pass() |> act!(player(second)) |> resolve()
      # Barrowgoyf deals the damage, so its lifelink works.
      assert life(s, second) == 12 and life(s, first) == 24

      # Not for a creature that isn't a Lhurgoyf.
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> cast(bears) |> both_pass()
      assert s.stack == [] and s.pending == nil
    end
  end

  describe "Adeline, Resplendent Cathar" do
    test "attacking without her makes a Human too; it may attack a planeswalker" do
      {s, first, second} = table()
      {[adeline, bears], s} = put_all(s, first, ["Adeline, Resplendent Cathar", "Grizzly Bears"])
      {dack, s} = walker(s, second, "Dack Fayden")
      assert size(s, adeline) == {2, 4}
      s = pass_until(s, &(&1.step == :declare_attackers))
      s = s |> act!({:attack, bears}) |> act!(:done) |> both_pass()
      assert decision(s).kind == :choose_attacked
      assert {:attack_permanent, dack} in options(s) and {:attack_player, second} in options(s)
      s = act!(s, {:attack_permanent, dack})
      assert [%{tapped: true}] = mine(s, first, "Human")
      assert size(s, adeline) == {3, 4}

      s =
        s
        |> pass_until(&(&1.pending != nil or &1.step == :end_of_combat))
        |> finish_combat()

      assert life(s, second) == 18 and counters(s, dack, :loyalty) == 2
    end
  end

  describe "exalted" do
    test "each instance, only when exactly one creature is declared; Adeline's Human changes nothing" do
      {s, first, second} = table()

      {[noble, ignoble, bears, other], s} =
        put_all(s, first, [
          "Noble Hierarch",
          "Ignoble Hierarch",
          "Grizzly Bears",
          "Savannah Lions"
        ])

      s = pass_until(s, &(&1.step == :declare_attackers))
      two = s |> act!({:attack, bears}) |> act!({:attack, other}) |> act!(:done)
      assert two.stack == []
      one = s |> act!({:attack, bears}) |> act!(:done) |> finish()
      assert size(one, bears) == {4, 4}
      self = s |> act!({:attack, noble}) |> act!(:done) |> finish()
      assert size(self, noble) == {2, 3}
      assert on_battlefield?(self, ignoble)

      {_, s} = put(s, first, "Adeline, Resplendent Cathar")
      s = s |> act!({:attack, bears}) |> act!(:done) |> finish()
      assert size(s, bears) == {4, 4} and length(s.attackers) == 2
      assert second
    end
  end

  test "mana creatures: one of the right colours, by a mana ability; Birds fly" do
    {s, first, _} = table()

    for {name, colours} <- [
          {"Noble Hierarch", [:G, :U, :W]},
          {"Ignoble Hierarch", [:B, :G, :R]},
          {"Birds of Paradise", [:B, :G, :R, :U, :W]}
        ] do
      {id, s} = put(s, first, name)

      made =
        for {:activate, ^id, i} <- options(s) do
          s = act!(s, {:activate, id, i})
          assert s.stack == [] and State.permanent(s, id).tapped
          [{colour, 1}] = for {c, n} <- State.player(s, first).mana, n > 0, do: {c, n}
          colour
        end

      assert Enum.sort(made) == colours
      assert has?(s, id, :flying) == (name == "Birds of Paradise")
    end
  end

  describe "backup" do
    test "Guardian Scalelord on another creature: flying and the attack trigger until end of turn" do
      {s, first, _} = table()
      s = rich(s, first)
      {[bears, elves], s} = put_all(s, first, ["Grizzly Bears", "Llanowar Elves"])

      s =
        graves(s, first, [
          "Grizzly Bears",
          "Giant Spider",
          "Forest",
          "Lightning Bolt",
          "Sol Ring",
          "Mishra's Bauble"
        ])

      {card, s} = give(s, first, "Guardian Scalelord")
      s = s |> cast(card) |> both_pass() |> act!(permanent(bears))
      # The Scalelord gone in response, the Bears still gain what it had as it triggered.
      [%{id: lord}] = mine(s, first, "Guardian Scalelord")
      gone = s |> buried(first, lord) |> resolve()
      assert has?(gone, bears, :flying) and size(gone, bears) == {3, 3}

      s = resolve(s)
      assert size(s, bears) == {3, 3} and has?(s, bears, :flying) and has?(s, lord, :flying)
      assert size(s, lord) == {3, 4}
      s = pass_until(s, &(&1.step == :declare_attackers))
      s = s |> act!({:attack, bears}) |> act!({:attack, elves}) |> act!(:done)
      names = for {:target, {:card, id}} <- options(s), do: card_name(s, first, id)
      # Nonland permanent cards of mana value 3 or less.
      assert Enum.sort(names) == ["Grizzly Bears", "Mishra's Bauble", "Sol Ring"]

      ring =
        Enum.find(options(s), fn {:target, {:card, id}} ->
          card_name(s, first, id) == "Sol Ring"
        end)

      s = s |> act!(ring) |> resolve()
      assert [%{tapped: false}] = mine(s, first, "Sol Ring")
      s = pass_until(s, at(2, :upkeep))
      refute has?(s, bears, :flying)
      assert size(s, bears) == {3, 3}
    end

    test "on itself a counter and no more: one trigger as it attacks, for mana value 4" do
      {s, first, _} = table()
      s = rich(s, first)
      s = graves(s, first, ["Giant Spider", "Serra Angel"])
      {card, s} = give(s, first, "Guardian Scalelord")
      s = s |> cast(card) |> both_pass()
      [%{id: lord}] = mine(s, first, "Guardian Scalelord")
      s = s |> act!(permanent(lord)) |> resolve()
      assert size(s, lord) == {4, 5}
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
      s = s |> act!({:attack, lord}) |> act!(:done)
      assert [{:target, {:card, spider}}] = options(s)
      assert card_name(s, first, spider) == "Giant Spider"
      s = act!(s, hd(options(s)))
      assert length(s.stack) == 1
      # Its power less than the card's mana value by then: the target's illegal.
      small = State.update_permanent(s, lord, &%{&1 | counters: %{}})
      assert small |> resolve() |> mine(first, "Giant Spider") == []
      assert [_] = s |> resolve() |> mine(first, "Giant Spider")
    end

    test "Death-Greeter's Champion: dashed, it hastes and comes back; double strike for another" do
      {s, first, second} = table()
      s = rich(s, first)
      {bears, s} = put(s, first, "Grizzly Bears")
      {card, s} = give(s, first, "Death-Greeter's Champion")
      s = s |> cast_with(card, :dash) |> both_pass() |> act!(permanent(bears)) |> resolve()
      [%{id: champion}] = mine(s, first, "Death-Greeter's Champion")
      assert has?(s, champion, :double_strike) and has?(s, bears, :double_strike)
      s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([champion, bears])
      s = finish_combat(s)
      assert life(s, second) == 20 - 4 - 6
      returned = s |> pass_until(&(&1.step == :end and &1.stack != [])) |> resolve()
      assert "Death-Greeter's Champion" in hand(returned, first)
      s = pass_until(s, at(2, :upkeep))
      refute on_battlefield?(s, champion) or has?(s, bears, :double_strike)
      assert size(s, bears) == {3, 3}
    end
  end

  defp card_name(s, p, id),
    do: Enum.find(State.player(s, p).graveyard, &(&1.id == id)).card.name

  describe "Alpha Deathclaw" do
    test "destroys as it enters and once as it becomes monstrous" do
      {s, first, second} = table()
      s = rich(s, first)
      {theirs, s} = put_all(s, second, ["Forest", "Sol Ring", "Grizzly Bears"])
      [forest, ring, bears] = theirs
      {card, s} = give(s, first, "Alpha Deathclaw")
      s = s |> cast(card) |> both_pass() |> act!(permanent(forest)) |> resolve()
      refute on_battlefield?(s, forest)
      [%{id: id}] = mine(s, first, "Alpha Deathclaw")
      s = pass_until(s, at(3, :main1))
      s = activate(s, id, 0)
      # Activated twice: the second does nothing.
      s = s |> activate(id, 0) |> both_pass() |> act!(permanent(ring)) |> resolve()
      assert size(s, id) == {10, 10}
      refute on_battlefield?(s, ring)
      assert on_battlefield?(s, bears)
    end
  end

  describe "Broadside Bombardiers" do
    test "boast after it attacked, once a turn: 2 and the mana value of another creature or artifact" do
      {s, first, second} = table()

      {[b, elves, ring], s} =
        put_all(s, first, ["Broadside Bombardiers", "Llanowar Elves", "Sol Ring"])

      s = lands(s, first, "Mountain", 1)
      refute {:activate, b, 0} in options(s)
      s = s |> pass_until(&(&1.step == :declare_attackers))
      s = s |> act!({:attack, b}) |> act!(:done)
      s = s |> act!({:activate, b, 0}) |> act!(player(second))
      assert Enum.sort(options(s)) == Enum.sort([{:sacrifice, elves}, {:sacrifice, ring}])
      s = s |> act!({:sacrifice, ring}) |> resolve()
      assert life(s, second) == 17
      refute {:activate, b, 0} in options(s)
      s = pass_until(s, at(3, :main1))
      refute {:activate, b, 0} in options(s)
    end
  end

  describe "Soul-Scar Mage" do
    test "noncombat damage to their creatures is -1/-1 counters; combat's, yours and players' isn't" do
      {s, first, second} = table()
      s = rich(s, first)
      {[mage, own], s} = put_all(s, first, ["Soul-Scar Mage", "Giant Spider"])
      {[angel, myr], s} = put_all(s, second, ["Serra Angel", "Darksteel Myr"])
      {bolt, s} = give(s, first, "Lightning Bolt")
      s1 = s |> cast(bolt, [{:permanent, angel}]) |> resolve()
      assert size(s1, angel) == {1, 1} and State.permanent(s1, angel).damage == 0
      assert size(s1, mage) == {2, 3}
      # Indestructible is no help.
      s2 = s |> cast(bolt, [{:permanent, myr}]) |> resolve()
      refute on_battlefield?(s2, myr)
      s3 = s |> cast(bolt, [{:permanent, own}]) |> resolve()
      assert State.permanent(s3, own).damage == 3 and size(s3, own) == {2, 4}
      s4 = s |> cast(bolt, [{:player, second}]) |> resolve()
      assert life(s4, second) == 17
      s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([mage])
      s = s |> block([{angel, mage}]) |> finish_combat()
      assert counters(s, angel, :m1m1) == 0
    end
  end

  describe "Questing Beast" do
    test "can't be blocked by power 2 or less; damage through protection; then a planeswalker" do
      {s, first, second} = table()
      {beast, s} = put(s, first, "Questing Beast")
      {[bears, angel], s} = put_all(s, second, ["Grizzly Bears", "Serra Angel"])
      {dack, s} = walker(s, second, "Dack Fayden")
      {own, s} = walker(s, first, "Dack Fayden")
      s = State.update_permanent(s, dack, &%{&1 | counters: %{loyalty: 6}})
      s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([beast])
      refute {:block, bears, beast} in options(s)
      assert {:block, angel, beast} in options(s)
      s = act!(s, :done)

      # Protection from everything (The One Ring's) prevents nothing of its combat damage.
      s = %{
        s
        | effects: [
            %{object: nil, power: 0, toughness: 0, player_protection: :everything, player: second}
            | s.effects
          ]
      }

      s = pass_until(s, &(life(&1, second) == 16 and &1.pending != nil))
      refute permanent(own) in options(s)
      s = s |> act!(permanent(dack)) |> resolve()
      assert counters(s, dack, :loyalty) == 2
    end

    test "with no planeswalker nothing goes on the stack; vigilance, haste" do
      {s, first, second} = table()
      s = rich(s, first)
      {card, s} = give(s, first, "Questing Beast")
      s = s |> cast(card) |> resolve()
      [%{id: beast}] = mine(s, first, "Questing Beast")
      s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([beast])
      refute State.permanent(s, beast).tapped
      s = finish_combat(s)
      assert life(s, second) == 16 and s.stack == []
    end
  end

  describe "Screaming Nemesis" do
    test "blocked by two, one trigger for all of it; not itself; no life gained ever after" do
      {s, first, second} = table()
      {nemesis, s} = put(s, first, "Screaming Nemesis")
      {[a, b], s} = put_all(s, second, ["Serra Angel", "Grizzly Bears"])
      s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([nemesis])
      s = s |> block([{a, nemesis}, {b, nemesis}])
      s = pass_until_target(s)
      refute permanent(nemesis) in options(s)
      s = s |> act!(player(second))
      assert length(s.stack) == 1
      s = resolve(s)
      assert life(s, second) == 14
      s = s |> pass_until(at(2, :main1))
      s = Doppelgang.Events.apply(s, {:gain_life, second, 5})
      assert life(s, second) == 14
      s = Doppelgang.Events.apply(s, {:gain_life, first, 5})
      assert life(s, first) == 25
    end

    defp pass_until_target(s) do
      case decision(s) do
        %{kind: :target} -> s
        %{kind: :assign_damage, options: [o | _]} -> s |> act!(o) |> pass_until_target()
        _ -> s |> act!(:pass) |> pass_until_target()
      end
    end

    test "damage to a creature stops no life; prevented damage to a player neither" do
      {s, first, second} = table()
      s = rich(s, first)
      {nemesis, s} = put(s, first, "Screaming Nemesis")
      {bears, s} = put(s, second, "Grizzly Bears")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> cast(bolt, [{:permanent, nemesis}]) |> both_pass()
      hit = s |> act!(permanent(bears)) |> resolve()
      hit = Doppelgang.Events.apply(hit, {:gain_life, second, 5})
      assert life(hit, second) == 25

      s = act!(s, player(second))

      s = %{
        s
        | effects: [
            %{object: nil, power: 0, toughness: 0, player_protection: :everything, player: second}
            | s.effects
          ]
      }

      s = resolve(s)
      s = Doppelgang.Events.apply(s, {:gain_life, second, 5})
      assert life(s, second) == 25
    end
  end

  describe "Giver of Runes" do
    test "protection from colorless or a colour chosen as it resolves, for another creature" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {[giver, bears], s} = put_all(s, first, ["Giver of Runes", "Grizzly Bears"])
      {myr, s} = put(s, second, "Darksteel Myr")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = act!(s, {:activate, giver, 0})
      assert options(s) == [permanent(bears)]
      s = s |> act!(permanent(bears)) |> both_pass()
      assert length(options(s)) == 6
      red = act!(s, {:choose, {:colour, :R}})
      s1 = red |> act!(:pass) |> act!({:cast, bolt})
      refute permanent(bears) in options(s1)

      s = act!(s, {:choose, :colourless})
      s2 = s |> act!(:pass) |> act!({:cast, bolt})
      assert permanent(bears) in options(s2)
      s = s |> pass_until(&(&1.step == :declare_attackers))
      s = s |> act!({:attack, bears}) |> act!(:done)
      s = pass_until(s, &(&1.step in [:declare_blockers, :combat_damage, :end_of_combat, :main2]))
      if s.pending, do: refute({:block, myr, bears} in options(s))
      s = pass_until(s, &(&1.step == :main2))
      assert life(s, second) == 18
    end
  end

  describe "Hexdrinker" do
    test "3 to 7 and 8 level counters; protection from instants only at first" do
      {s, first, second} = table()
      s = s |> lands(first, "Forest", 8) |> rich(second)
      {id, s} = put(s, first, "Hexdrinker")
      s = Enum.reduce(1..3, s, fn _, s -> s |> activate(id, 0) |> resolve() end)
      assert size(s, id) == {4, 4} and counters(s, id, :level) == 3
      {bolt, s} = give(s, second, "Lightning Bolt")
      refute s |> act!(:pass) |> act!({:cast, bolt}) |> options() |> Enum.member?(permanent(id))
      seven = State.update_permanent(s, id, &%{&1 | counters: %{level: 7, p1p1: 1}})
      assert size(seven, id) == {5, 5}
      {slay, theirs} = give(seven, second, "Damn")
      theirs = pass_until(theirs, at(2, :main1))
      assert theirs |> act!({:cast, slay}) |> options() |> Enum.member?(permanent(id))
      s = Enum.reduce(4..8, s, fn _, s -> s |> activate(id, 0) |> resolve() end)
      assert size(s, id) == {6, 6}
      {blocker, s} = put(s, second, "Serra Angel")
      s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([id])
      if s.pending, do: refute({:block, blocker, id} in options(s))
      # No level up but as a sorcery.
      refute {:activate, id, 0} in options(s)
    end
  end

  describe "Gut, True Soul Zealot" do
    test "another creature or an artifact for a 4/1 menace Skeleton, attacking with anyone" do
      {s, first, second} = table()
      {[gut, bears], s} = put_all(s, first, ["Gut, True Soul Zealot", "Grizzly Bears"])
      s = pass_until(s, &(&1.step == :declare_attackers))
      alone = State.update_permanent(s, gut, &%{&1 | tapped: false})
      s = s |> act!({:attack, bears}) |> act!(:done) |> both_pass()
      assert decision(s).kind == :may
      no = s |> act!(:no) |> resolve()
      assert mine(no, first, "Skeleton") == []
      s = s |> act!(:yes) |> finish()
      refute on_battlefield?(s, bears)
      assert [skeleton] = mine(s, first, "Skeleton")
      assert size(s, skeleton.id) == {4, 1} and has?(s, skeleton.id, :menace)
      assert skeleton.tapped and skeleton.id in s.attackers
      assert s |> finish_combat() |> life(second) == 16

      # Gut himself can't be the one.
      {_, only} = {nil, buried(alone, first, bears)}
      only = only |> act!({:attack, gut}) |> act!(:done) |> resolve()
      assert mine(only, first, "Skeleton") == [] and on_battlefield?(only, gut)
    end
  end

  describe "Otharri, Suns' Glory" do
    test "a Rebel for each experience counter, more each attack; back for a Rebel tapped, tapped" do
      {s, first, second} = table()
      s = rich(s, first)
      {id, s} = put(s, first, "Otharri, Suns' Glory")

      s =
        s
        |> pass_until(&(&1.step == :declare_attackers))
        |> act!({:attack, id})
        |> act!(:done)
        |> resolve()

      assert [%{id: rebel, tapped: true}] = mine(s, first, "Rebel")
      s = s |> finish_combat()
      assert life(s, second) == 15 and life(s, first) == 23
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
      s = s |> act!({:attack, id}) |> act!(:done) |> resolve()
      assert length(mine(s, first, "Rebel")) == 3
      s = pass_until(s, at(5, :main1))
      s = buried(s, first, id)

      [%{id: card}] =
        State.player(s, first).graveyard |> Enum.filter(&(&1.card.name =~ "Otharri"))

      s = act!(s, {:activate_in_graveyard, card, 0})
      s = finish_tapping(s, rebel) |> resolve()
      assert [%{tapped: true}] = mine(s, first, "Otharri, Suns' Glory")
      assert State.permanent(s, rebel).tapped
    end

    defp finish_tapping(s, id) do
      case s.pending && decision(s) do
        nil ->
          s

        %{kind: :pay} ->
          s |> pay() |> finish_tapping(id)

        %{options: options} ->
          s |> act!(Enum.find(options, hd(options), &(&1 == {:tap, id}))) |> finish_tapping(id)
      end
    end
  end

  describe "Ouroboroid" do
    test "X once for all creatures; its last power if it's gone" do
      {s, first, second} = table()
      {[id, bears], s} = put_all(s, first, ["Ouroboroid", "Grizzly Bears"])
      {theirs, s} = put(s, second, "Grizzly Bears")
      s = State.update_permanent(s, id, &%{&1 | counters: %{p1p1: 1}})
      s = pass_until(s, &(&1.stack != []))
      done = resolve(s)
      assert size(done, id) == {4, 6} and size(done, bears) == {4, 4}
      assert size(done, theirs) == {2, 2}
      gone = s |> buried(first, id) |> resolve()
      assert size(gone, bears) == {4, 4}
    end
  end

  describe "Woodfall Primus" do
    test "persists once, destroying a noncreature each time; not with a -1/-1 counter" do
      {s, first, second} = table()
      s = rich(s, first, 5)
      {[forest, ring, bears], s} = put_all(s, second, ["Forest", "Sol Ring", "Grizzly Bears"])
      {id, s} = put(s, first, "Woodfall Primus")
      s = State.update_permanent(s, id, &%{&1 | counters: %{p1p1: 1}})
      {[a, b], s} = Enum.map_reduce(1..2, s, fn _, s -> give(s, first, "Fatal Push") end)
      assert a && b
      s = %{s | effects: s.effects}
      {damn, s} = give(s, first, "Damn")
      s = s |> cast(damn, [{:permanent, id}]) |> both_pass() |> both_pass()
      refute permanent(bears) in options(s)
      s = s |> act!(permanent(forest)) |> resolve()
      refute on_battlefield?(s, forest)
      [%{id: again}] = mine(s, first, "Woodfall Primus")
      assert again != id and size(s, again) == {5, 5} and counters(s, again, :m1m1) == 1
      {damn, s} = give(s, first, "Damn")
      s = s |> cast(damn, [{:permanent, again}]) |> resolve()
      assert mine(s, first, "Woodfall Primus") == [] and on_battlefield?(s, ring)
      assert "Woodfall Primus" in graveyard(s, first)
    end
  end

  test "Generous Plunderer: a Treasure by choice, then a tapped one for them; damage for their artifacts" do
    {s, first, second} = table()
    {id, s} = put(s, first, "Generous Plunderer")
    {_, s} = put_all(s, second, ["Sol Ring", "Haywire Mite"])
    {_, s} = put(s, first, "Sol Ring")
    s = pass_until(s, &(&1.turn == 3 and &1.pending != nil))
    no = s |> act!(:no) |> resolve()
    assert mine(no, first, "Treasure") == [] and mine(no, second, "Treasure") == []
    s = s |> act!(:yes) |> finish()
    assert [%{tapped: false}] = mine(s, first, "Treasure")
    assert [%{tapped: true}] = mine(s, second, "Treasure")
    s = pass_until(s, &(&1.step == :declare_attackers))
    s = s |> act!({:attack, id}) |> act!(:done) |> resolve()
    assert life(s, second) == 17
  end

  test "Ursine Monstrosity attacks the player if able, bigger and indestructible this turn" do
    {s, first, second} = table()
    {id, s} = put(s, first, "Ursine Monstrosity")
    {dack, s} = walker(s, second, "Dack Fayden")
    s = graves(s, first, ["Tarfire"])
    s = Enum.reduce(["Sol Ring", "Haywire Mite"], s, &(&2 |> on_top(first, &1) |> elem(1)))
    s = pass_until(s, &(&1.step == :declare_attackers))
    # Haywire Mite was milled: kindred, instant, artifact, creature.
    assert size(s, id) == {7, 7} and has?(s, id, :indestructible)
    # Declared already, attacking the player.
    assert decision(s).context.declared == [id]
    refute {:attack, id, dack} in options(s)
    s = act!(s, :done)
    assert Doppelgang.Combat.attacked(s, id) == {:player, second}
    s = pass_until(s, at(2, :upkeep))
    assert size(s, id) == {3, 3}
    refute has?(s, id, :indestructible)
  end

  test "Kaldra Compleat: the Germ, its keywords; a creature damaged that lives is exiled, a player not" do
    {s, first, second} = table()
    s = rich(s, first)
    {card, s} = give(s, first, "Kaldra Compleat")
    s = s |> cast(card) |> resolve()
    [%{id: germ}] = mine(s, first, "Phyrexian Germ")
    [%{id: kaldra}] = mine(s, first, "Kaldra Compleat")
    assert size(s, germ) == {5, 5}
    assert Enum.all?([:first_strike, :trample, :indestructible, :haste], &has?(s, germ, &1))
    {myr, s} = put(s, second, "Darksteel Myr")
    s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([germ])
    s = s |> block([{myr, germ}]) |> finish_combat()
    refute on_battlefield?(s, myr)
    assert Enum.any?(State.player(s, second).exile, &(&1.card.name == "Darksteel Myr"))
    assert on_battlefield?(s, germ) and has?(s, kaldra, :indestructible)
    assert types(s, germ) == [:creature]
    assert MadeUp && (&yes/1)
  end
end
