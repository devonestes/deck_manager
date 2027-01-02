defmodule Doppelgang.SynergyTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, Environment, Synergy}

  # The number a list of features has under a name.
  defp at(values, names, name) do
    index = Enum.find_index(names, &(&1 == name))
    assert index != nil, "no feature named #{inspect(name)}"
    Enum.at(values, index)
  end

  defp link(a, b, kind), do: at(Synergy.links(a, b), Synergy.link_names(), kind)

  # The kinds of link by which `a` feeds `b`.
  defp kinds(a, b) do
    Synergy.links(a, b)
    |> Enum.zip(Synergy.link_names())
    |> Enum.filter(fn {value, name} -> value > 0 and name in Synergy.kinds() end)
    |> Enum.map(&elem(&1, 1))
  end

  defp loop(cards, among) do
    Enum.find(Synergy.loops(among), &(Enum.sort(&1.cards) == Enum.sort(cards)))
  end

  defp environment_cards do
    Environment.all()
    |> Enum.flat_map(&(&1 |> Environment.source() |> Environment.cards()))
    |> Enum.map(& &1.name)
    |> Enum.uniq()
    |> Enum.sort()
  end

  describe "links/2, by kind" do
    test "a sacrifice outlet sets off a death trigger" do
      assert link("Goblin Bombardment", "The Meathook Massacre", :trigger_leaves) > 0
      assert link("Carrion Feeder", "Blood Artist", :trigger_leaves) > 0
      assert kinds("The Meathook Massacre", "Goblin Bombardment") == []
    end

    test "a creature that comes back by itself pays for a sacrifice outlet" do
      assert link("Reassembling Skeleton", "Ashnod's Altar", :pays_sacrifice) > 0
      assert link("Ashnod's Altar", "Reassembling Skeleton", :pays_mana) > 0
    end

    test "a blink spell sets a creature's enters trigger off again, and that returns the spell" do
      assert link("Ghostly Flicker", "Archaeomancer", :retriggers_self) > 0
      assert link("Archaeomancer", "Ghostly Flicker", :returns) > 0
    end

    test "drawing cards sets off a draw trigger" do
      assert link("Wheel of Fortune", "Sheoldred, the Apocalypse", :trigger_cards) > 0
    end

    test "a land put onto the battlefield is landfall" do
      assert link("Kodama of the West Tree", "Tatyova, Benthic Druid", :trigger_land) > 0
    end

    test "tokens made set off a token trigger" do
      assert link("Koma, World-Eater", "Staff of the Storyteller", :trigger_token) > 0
    end

    test "a card that makes tokens or counters feeds a doubler" do
      assert link("Drake Hatcher", "Doubling Season", :feeds_replacement) > 0
    end

    test "counters put on a creature pay for an ability that removes them" do
      assert link("Bone Sabres", "Walking Ballista", :pays_counters) > 0
    end

    test "an equip ability targets a creature that wants to be targeted" do
      assert link("Lightning Greaves", "Nadu, Winged Wisdom", :trigger_target) > 0
    end

    test "a tutor finds what it can search for, and nothing else" do
      assert link("Tinker", "Mox Opal", :finds) > 0
      assert link("Stoneforge Mystic", "Skullclamp", :finds) > 0
      assert link("Stoneforge Mystic", "Mox Opal", :finds) == 0.0
    end

    test "a reanimation spell returns a creature for its enters trigger" do
      assert link("Animate Dead", "Peregrine Drake", :retriggers_self) > 0
    end

    test "self-mill fills the graveyard for a card that counts it" do
      assert link("Jace, Vryn's Prodigy", "Nethergoyf", :raises_count) > 0
    end

    test "mana pays for a mana sink" do
      assert link("Llanowar Elves", "Walking Ballista", :pays_mana) > 0
    end

    test "a cost reducer with a trigger on casting what it makes cheaper" do
      assert link("Jukai Naturalist", "Generous Visitor", :cheapens) > 0
      assert Synergy.strength("Jukai Naturalist", "Generous Visitor") > 0.5
      # Not for a card that isn't an enchantment and doesn't care about them.
      assert link("Jukai Naturalist", "Grizzly Bears", :cheapens) == 0.0
    end

    test "a reducer of spells of a type and colour; what makes opponents' spells cost more is none" do
      assert link("Bontu's Monument", "Gravedigger", :cheapens) > 0
      assert link("Bontu's Monument", "Grizzly Bears", :cheapens) == 0.0
      assert link("Thalia, the Survivor", "Lightning Bolt", :cheapens) == 0.0
    end

    test "a counter makes a token, and a token puts a counter: each feeds the other" do
      assert link("Basking Broodscale", "Mighty Mutanimals", :trigger_enters) > 0
      assert link("Mighty Mutanimals", "Basking Broodscale", :trigger_counters) > 0
      assert Synergy.strength("Basking Broodscale", "Mighty Mutanimals") > 1.5
    end

    test "how often and how freely a link runs is told with it" do
      assert link("Carrion Feeder", "Blood Artist", :repeatable) > 0
      assert link("Carrion Feeder", "Blood Artist", :free) > 0
      assert link("Animate Dead", "Peregrine Drake", :once) > 0
      assert link("Animate Dead", "Peregrine Drake", :repeatable) == 0.0
    end
  end

  describe "links/2 and strength/2, where there's nothing" do
    test "unrelated cards have no link" do
      for {a, b} <- [
            {"Grizzly Bears", "Lightning Bolt"},
            {"Llanowar Elves", "Counterspell"},
            {"Grizzly Bears", "Counterspell"}
          ] do
        assert Enum.all?(Synergy.links(a, b), &(&1 == 0.0)), "#{a} -> #{b}"
        assert Enum.all?(Synergy.links(b, a), &(&1 == 0.0)), "#{b} -> #{a}"
        assert Synergy.strength(a, b) == 0.0
      end
    end

    test "a creature being a creature is no link to a card that wants just any creature" do
      assert kinds("Grizzly Bears", "Carrion Feeder") == []
    end

    test "a card nobody knows gives nothing and raises nothing" do
      assert Enum.all?(Synergy.links("No Such Card", "Blood Artist"), &(&1 == 0.0))
      assert Synergy.strength("Blood Artist", "No Such Card") == 0.0
      assert Synergy.loops(["No Such Card", "Blood Artist"]) == []
      assert length(Synergy.group(["No Such Card"])) == length(Synergy.group_names())
      assert length(Synergy.fit("No Such Card", ["Blood Artist"])) == length(Synergy.fit_names())
      assert length(Synergy.key("No Such Card", ["Blood Artist"])) == length(Synergy.key_names())

      assert length(Synergy.fit("Blood Artist", [nil, 7, "No Such Card"])) ==
               length(Synergy.fit_names())
    end

    test "strength is the same both ways round" do
      assert Synergy.strength("Blood Artist", "Carrion Feeder") ==
               Synergy.strength("Carrion Feeder", "Blood Artist")
    end

    test "a card struct and a token are read like a name" do
      assert Synergy.links(Card.get_any("Carrion Feeder"), Card.get_any("Blood Artist")) ==
               Synergy.links("Carrion Feeder", "Blood Artist")

      for name <- Card.tokens() do
        token = Card.token(name)
        assert length(Synergy.links(token, "Blood Artist")) == length(Synergy.link_names())

        assert length(Synergy.fit(token, ["Carrion Feeder", token])) ==
                 length(Synergy.fit_names())
      end
    end
  end

  describe "loops/1" do
    test "a loop that pays for itself is infinite" do
      assert %{infinite?: true, needs_mana: 0} =
               loop(["Ashnod's Altar", "Reassembling Skeleton"], [
                 "Ashnod's Altar",
                 "Reassembling Skeleton",
                 "Grizzly Bears"
               ])

      three = ["Ghostly Flicker", "Archaeomancer", "Peregrine Drake"]
      assert %{infinite?: true, gives: gives} = loop(three, three)
      assert :mana in gives and :enters in gives
    end

    test "a loop that costs mana each time round isn't, and says what it costs" do
      two = ["Ghostly Flicker", "Archaeomancer"]
      assert %{infinite?: false, needs_mana: 3, missing: []} = loop(two, two)

      foundry = ["Thopter Foundry", "Sword of the Meek"]
      assert %{infinite?: false, needs_mana: 1, gives: gives} = loop(foundry, foundry)
      assert :tokens in gives and :life in gives

      altar = ["Phyrexian Altar", "Reassembling Skeleton"]
      assert %{infinite?: false, needs_mana: 1} = loop(altar, altar)
    end

    test "the counter and token pair is a loop of two cards, but not of one" do
      pair = ["Basking Broodscale", "Mighty Mutanimals"]
      assert %{infinite?: true} = loop(pair, pair)
      assert Synergy.loops(["Basking Broodscale"]) == []
    end

    test "one card can be a loop: an artifact that untaps itself for the mana it makes" do
      assert [%{cards: ["Basalt Monolith"], infinite?: true}] = Synergy.loops(["Basalt Monolith"])

      assert [%{cards: ["Grim Monolith"], infinite?: false, needs_mana: 1}] =
               Synergy.loops(["Grim Monolith"])
    end

    test "a loop a piece short says which piece" do
      breach = ["Underworld Breach", "Lion's Eye Diamond"]
      assert %{infinite?: false, missing: [:graveyard]} = loop(breach, breach)

      all = breach ++ ["Brain Freeze"]
      assert %{infinite?: true, missing: []} = loop(all, all)
    end

    test "no loop where there is none" do
      assert Synergy.loops(["Grizzly Bears", "Lightning Bolt"]) == []
      assert Synergy.loops(["Carrion Feeder", "Blood Artist"]) == []
      assert Synergy.loops([]) == []
      # Once each turn isn't a loop.
      assert Synergy.loops(["Fear of Missing Out"]) == []
      # A creature that's sacrificed and doesn't come back isn't one either.
      assert loop(["Carrion Feeder", "Grim Initiate"], ["Carrion Feeder", "Grim Initiate"])
             |> then(&(&1 == nil or not &1.infinite?))
    end
  end

  describe "group/1" do
    test "counts the links and the loops of a collection" do
      names = Synergy.group_names()
      combo = ["Ghostly Flicker", "Archaeomancer", "Peregrine Drake", "Grizzly Bears"]
      group = Synergy.group(combo)

      assert at(group, names, :links) > 0
      assert at(group, names, :loops) > 0
      assert at(group, names, :loops_infinite) > 0
      assert at(group, names, :loop_cards) > 0
      assert at(group, names, :no_partner) > 0
      assert at(group, names, :pair_1) >= at(group, names, :pair_2)
      assert at(group, names, :retriggers_self) > 0

      short = Synergy.group(["Ghostly Flicker", "Archaeomancer", "Grizzly Bears"])
      assert at(short, names, :loops_infinite) == 0.0
      assert at(short, names, :loops_need_mana) > 0
    end

    test "a payoff with nothing to feed it is counted, and no longer once it's fed" do
      names = Synergy.group_names()
      alone = Synergy.group(["Blood Artist", "Grizzly Bears", "Counterspell"])
      # A removal spell makes a creature die.
      fed = Synergy.group(["Blood Artist", "Lightning Bolt", "Counterspell"])

      assert at(alone, names, :payoffs_unfed) > 0
      assert at(fed, names, :payoffs_unfed) < at(alone, names, :payoffs_unfed)
      assert at(alone, names, :links) == 0.0
      assert at(alone, names, :loops) == 0.0
    end

    test "nothing in common, nothing counted" do
      names = Synergy.group_names()
      group = Synergy.group(["Grizzly Bears", "Lightning Bolt", "Counterspell"])

      for name <- [:links, :density, :strength, :pair_1, :hub_1, :mutual, :loops] do
        assert at(group, names, name) == 0.0, "#{name}"
      end

      assert Enum.all?(Synergy.group([]), &(&1 == 0.0))
    end
  end

  describe "fit/2" do
    test "what a card gives to and gets from the cards it would join" do
      names = Synergy.fit_names()
      fit = Synergy.fit("Carrion Feeder", ["Blood Artist", "Counterspell"])

      assert at(fit, names, :gives) > 0
      assert at(fit, names, :partners) > 0
      assert at(fit, names, :best_partner) > 0
      assert at(fit, names, :gives_trigger_leaves) > 0
      assert at(fit, names, :first_enabler) > 0

      back = Synergy.fit("Blood Artist", ["Carrion Feeder", "Counterspell"])
      assert at(back, names, :gets) > 0
      assert at(back, names, :gets_trigger_leaves) > 0
    end

    test "the card that completes a loop" do
      names = Synergy.fit_names()
      fit = Synergy.fit("Peregrine Drake", ["Ghostly Flicker", "Archaeomancer", "Grizzly Bears"])
      assert at(fit, names, :loops_infinite) > 0

      none = Synergy.fit("Grizzly Bears", ["Ghostly Flicker", "Archaeomancer"])
      assert at(none, names, :loops) == 0.0
      assert at(none, names, :loops_infinite) == 0.0
      assert at(none, names, :gives) == 0.0
    end

    test "nothing for a card that fits nothing" do
      fit = Synergy.fit("Grizzly Bears", ["Lightning Bolt", "Counterspell"])
      names = Synergy.fit_names()

      for name <- [:gives, :gets, :partners, :best_partner, :loops, :first_enabler] do
        assert at(fit, names, name) == 0.0, "#{name}"
      end
    end
  end

  describe "key/2" do
    test "the piece a loop hangs on" do
      names = Synergy.key_names()
      cards = ["Ghostly Flicker", "Archaeomancer", "Peregrine Drake", "Grizzly Bears"]

      key = Synergy.key("Archaeomancer", cards)
      assert at(key, names, :lost) > 0
      assert at(key, names, :loops_broken) > 0
      assert at(key, names, :infinite_broken) > 0

      bears = Synergy.key("Grizzly Bears", cards)
      assert at(bears, names, :lost) == 0.0
      assert at(bears, names, :loops_broken) == 0.0
    end

    test "a second copy means less is lost" do
      names = Synergy.key_names()
      one = Synergy.key("Carrion Feeder", ["Carrion Feeder", "Blood Artist"])
      two = Synergy.key("Carrion Feeder", ["Carrion Feeder", "Carrion Feeder", "Blood Artist"])

      assert at(one, names, :copies_left) == 0.0
      assert at(two, names, :copies_left) > 0
      assert at(one, names, :share) > 0
    end
  end

  describe "the names" do
    test "are as many as the numbers, always" do
      assert length(Synergy.link_names()) == length(Enum.uniq(Synergy.link_names()))
      assert length(Synergy.group_names()) == length(Enum.uniq(Synergy.group_names()))
      assert length(Synergy.fit_names()) == length(Enum.uniq(Synergy.fit_names()))
      assert length(Synergy.key_names()) == length(Enum.uniq(Synergy.key_names()))

      for cards <- [[], ["Blood Artist"], ["Blood Artist", "Carrion Feeder", "No Such Card"]] do
        assert length(Synergy.group(cards)) == length(Synergy.group_names())
        assert length(Synergy.fit("Carrion Feeder", cards)) == length(Synergy.fit_names())
        assert length(Synergy.key("Carrion Feeder", cards)) == length(Synergy.key_names())
      end

      assert length(Synergy.links("Blood Artist", "Carrion Feeder")) ==
               length(Synergy.link_names())
    end
  end

  describe "every card of every environment" do
    @tag timeout: 300_000
    test "goes through without raising, in bounds" do
      names = environment_cards()
      assert length(names) > 1500
      :rand.seed(:exsss, {11, 12, 13})

      links = length(Synergy.link_names())
      groups = length(Synergy.group_names())
      fits = length(Synergy.fit_names())
      keys = length(Synergy.key_names())
      in_bounds? = fn values -> Enum.all?(values, &(is_float(&1) and &1 >= 0.0 and &1 <= 3.0)) end

      for name <- names do
        assert %Synergy.Profile{} = Synergy.profile(name)
        others = Enum.take_random(names, 12)

        for other <- others do
          forth = Synergy.links(name, other)
          assert length(forth) == links
          assert in_bounds?.(forth), "#{name} -> #{other}: #{inspect(forth)}"
          strength = Synergy.strength(name, other)
          assert strength >= 0.0 and strength <= 3.0
        end

        fit = Synergy.fit(name, others)
        assert length(fit) == fits
        assert in_bounds?.(fit), "fit of #{name}: #{inspect(fit)}"

        key = Synergy.key(name, [name | others])
        assert length(key) == keys
        assert in_bounds?.(key), "key of #{name}: #{inspect(key)}"
      end

      for _ <- 1..60 do
        deck = Enum.take_random(names, 40)
        group = Synergy.group(deck)
        assert length(group) == groups
        assert in_bounds?.(group), inspect(group)

        for loop <- Synergy.loops(deck) do
          assert %{cards: [_ | _], infinite?: _, needs_mana: _, gives: gives} = loop
          assert length(loop.cards) <= 4
          assert is_list(gives)
        end
      end
    end

    @tag :slow
    test "every card there is only to be played has a profile" do
      for name <- Card.known() -- Card.core() do
        assert %Synergy.Profile{} = Synergy.profile(name)
      end
    end

    test "every card of the cubes and sets, and every token, has a profile" do
      for name <- Card.core() do
        assert %Synergy.Profile{} = Synergy.profile(name)
      end

      for name <- Card.tokens() do
        assert %Synergy.Profile{} = Synergy.profile(Card.token(name))
      end
    end
  end
end
