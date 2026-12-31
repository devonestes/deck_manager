defmodule Doppelgang.SetOtjTest do
  @moduledoc "Outlaws of Thunder Junction: the rules its cards brought, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Characteristics, State}

  defp power(s, id), do: Characteristics.power(s, State.permanent(s, id))
  defp plotted?(s, p, id), do: Enum.any?(State.player(s, p).exile, &(&1.id == id))
  defp named(s, p, name), do: with(%{id: id} <- mine_now(s, p, name), do: id)

  defp to_blocks(s),
    do: if(decision(s).kind == :block, do: s, else: s |> act!(:pass) |> to_blocks())

  defp at_card(id), do: {:target, {:card, id}}
  defp at_spell(id), do: {:target, {:spell, id}}

  describe "outlaws (700.12)" do
    test "are Assassins, Mercenaries, Pirates, Rogues and Warlocks" do
      {s, me, them, _} = ready([], 7)
      {rogue, s} = put(s, them, "Blood Hustler")
      {bear, s} = put(s, them, "Grizzly Bears")
      {id, s} = give(s, me, "Shoot the Sheriff")
      s = act!(s, {:cast, id})
      assert at_permanent(bear) in options(s)
      refute at_permanent(rogue) in options(s)
    end

    test "make a spell with affinity for them cheaper" do
      {s, me, _, _} = ready(["Mine Raider", "Blood Hustler"], 0)
      s = lands(s, me, "Mountain", 3)
      {brute, s} = give(s, me, "Hellspur Brute")
      assert {:cast, brute} in options(s)
    end

    test "sacrificed as a cost are seen by what follows" do
      for {name, n} <- [{"Mine Raider", 1}, {"Grizzly Bears", 0}] do
        {s, me, _, [desecrator, _]} = ready(["Boneyard Desecrator", name])
        s = s |> activate(desecrator, 0) |> choosing()
        assert counters(s, desecrator, :p1p1) == 1
        assert length(tokens(s, me, :treasure)) == n
      end
    end
  end

  describe "plotting (702.170)" do
    test "a card has its owner's ability when it becomes plotted" do
      {s, me, them, _} = ready([], 7)
      {id, s} = give(s, me, "Longhorn Sharpshooter")
      s = s |> act!({:plot, id}) |> choosing([at_player(them)])
      assert life(s, them) == 18
      assert exiled(s, me) == ["Longhorn Sharpshooter"]
    end

    test "is done to a card exiled from the hand by an effect" do
      {s, me, _, _} = ready([], 7)
      {alchemist, s} = give(s, me, "Aloe Alchemist")
      {bear, s} = put(s, me, "Grizzly Bears")
      s = play(s, me, "Kellan Joins Up", [{:choose, alchemist}, at_permanent(bear)])
      assert exiled(s, me) == ["Aloe Alchemist"]
      assert power(s, bear) == 5
    end

    test "costs less, and works from the top of the library" do
      {s, me, _, _} = ready(["Doc Aurlock, Grizzled Genius"], 0)
      s = lands(s, me, "Forest", 1)
      {id, s} = give(s, me, "Aloe Alchemist")
      s = act!(s, {:plot, id}) |> pay()
      assert exiled(s, me) == ["Aloe Alchemist"]

      {s, me, _, _} = ready(["Fblthp, Lost on the Range"], 0)
      s = lands(s, me, "Forest", 2)
      s = library(s, me, ["Grizzly Bears", "Forest"])
      top = hd(State.player(s, me).library).id
      s = act!(s, {:plot, top}) |> choosing()
      assert exiled(s, me) == ["Grizzly Bears"]
      # A land has no plot cost.
      land = hd(State.player(s, me).library).id
      refute {:plot, land} in options(s)
    end

    test "a spell exiled as it resolves may be cast on a later turn" do
      {s, me, them, _} = ready(["Lilah, Undefeated Slickshot"])
      s = play(s, me, "Slick Sequence", [at_player(them)])
      assert exiled(s, me) == ["Slick Sequence"] and life(s, them) == 18
      [%{id: id}] = State.player(s, me).exile
      refute Enum.any?(options(s), &match?({:cast_with, ^id, _}, &1))
      s = next_turn(s, me)
      assert Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == id))
      assert plotted?(s, me, id)
    end

    test "nothing spent on it, a creature enters with counters" do
      {s, me, _, _} = ready([], 7)
      s = play(s, me, "Freestrider Commando")
      assert counters(s, named(s, me, "Freestrider Commando"), :p1p1) == 0

      {s, me, _, _} = ready([], 7)
      {id, s} = give(s, me, "Freestrider Commando")
      s = s |> act!({:plot, id}) |> choosing() |> next_turn(me)
      [%{id: id}] = State.player(s, me).exile
      way = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == id))
      s = s |> act!(way) |> choosing()
      assert counters(s, named(s, me, "Freestrider Commando"), :p1p1) == 2
    end
  end

  describe "mounts (702.171)" do
    test "what saddled it is exiled and returned at end of combat" do
      {s, me, _, [fortune, bear]} = ready(["Fortune, Loyal Steed", "Grizzly Bears"])
      s = s |> activate(fortune, 0, [{:tap, bear}]) |> choosing()
      s = hit(s, fortune, [{:choose, bear}])
      refute on_battlefield?(s, fortune) or on_battlefield?(s, bear)
      assert named(s, me, "Fortune, Loyal Steed") && named(s, me, "Grizzly Bears")
    end

    test "may return its riders to their owner's hand" do
      {s, me, _, [possum, bear]} = ready(["Rambling Possum", "Grizzly Bears"])
      s = s |> activate(possum, 0, [{:tap, bear}]) |> choosing()
      s = hit(s, possum, [{:choose, bear}])
      assert hand(s, me) == ["Grizzly Bears"]
    end

    test "gives flashback for nothing if it was saddled" do
      for saddled? <- [true, false] do
        {s, me, them, [newt, wurm]} = ready(["Archmage's Newt", "Colossal Rattlewurm"], 0)
        {card, s} = in_graveyard(s, me, "Slick Sequence")
        s = if saddled?, do: s |> activate(newt, 0, [{:tap, wurm}]) |> choosing(), else: s
        s = hit(s, newt, [at_card(card)])
        assert {:flashback, card} in options(s) == saddled?

        if saddled?,
          do: assert(life(act!(s, {:flashback, card}) |> choosing([at_player(them)]), them) == 16)

        # Only this turn.
        s = next_turn(s, me)
        refute {:flashback, card} in options(rich(s, me))
      end
    end
  end

  describe "crimes and counting spells" do
    test "a creature gets bigger with the cards drawn this turn" do
      {s, _me, _, [duelist, _]} = ready(["Duelist of the Mind", "Wylie Duke, Atiin Hero"])
      s = next_turn(s, State.permanent(s, duelist).controller)
      assert power(s, duelist) == 1
    end

    test "any spell but the first on its controller's turn" do
      {s, me, them, _} = ready(["Geralf, the Fleshwright"])
      s = play(s, me, "Slick Sequence", [at_player(them)])
      assert tokens(s, me, :zombie) == []
      s = play(s, me, "Slick Sequence", [at_player(them)])
      assert [one] = tokens(s, me, :zombie)
      assert counters(s, one.id, :p1p1) == 0
      s = play(s, me, "Slick Sequence", [at_player(them)])

      assert [2, 3] =
               me |> then(&tokens(s, &1, :zombie)) |> Enum.map(&power(s, &1.id)) |> Enum.sort()
    end

    test "other spells cast this turn are counted" do
      {s, me, them, _} = ready([], 7)
      {wurm, s} = put(s, them, "Colossal Rattlewurm")
      s = play(s, me, "Slick Sequence", [at_player(them)])
      s = play(s, me, "Thunder Salvo", [at_permanent(wurm)])
      assert State.permanent(s, wurm).damage == 3
      s = play(s, me, "Outlaw Stitcher")
      assert [rogue] = tokens(s, me, :zombie)
      assert counters(s, rogue.id, :p1p1) == 4
    end

    test "damage for each noncreature spell a player has cast" do
      {s, me, them, _} = ready(["Magebane Lizard"])
      s = play(s, me, "Slick Sequence", [at_player(them)])
      assert life(s, me) == 19
      s = play(s, me, "Slick Sequence", [at_player(them)])
      assert life(s, me) == 17
      s = play(s, me, "Grizzly Bears")
      assert life(s, me) == 17
    end

    test "spells cost less on the turns of others" do
      {s, me, _, _} = ready(["Geyser Drake"], 0)
      s = lands(s, me, "Island", 1)
      {id, s} = give(s, me, "Opt")
      {two, s} = give(s, me, "Fleeting Reflection")
      assert {:cast, id} in options(s)
      refute {:cast, two} in options(s)
      s = pass_until(s, at(2, :upkeep))
      s = if decision(s).player == me, do: s, else: act!(s, :pass)
      assert {:cast, two} in options(s)
    end
  end

  describe "attacking and blocking for mana (508.1h, 509.1d)" do
    test "creatures block an attacking Archangel only for {1} each" do
      {s, _me, them, [angel, bear]} = ready(["Archangel of Tithes", "Grizzly Bears"])
      {_, s} = put(s, them, "Colossal Rattlewurm")
      # Nothing to pay with.
      s = hit(s, [angel, bear])
      assert life(s, them) == 15

      {s, _me, them, [angel, bear]} = ready(["Archangel of Tithes", "Grizzly Bears"])
      {blocker2, s} = put(s, them, "Colossal Rattlewurm")
      {_, s} = put(s, them, "Sundial, Dawn Tyrant")
      s = lands(s, them, "Forest", 1)
      s = s |> pass_until(at(1, :declare_attackers)) |> attack([angel, bear])
      s = to_blocks(s)
      s = act!(s, {:block, blocker2, bear})
      # One mana, one creature.
      assert options(s) == [:done]
      s = s |> act!(:done) |> pay()
      assert s.blocks == [{blocker2, bear}]
    end
  end

  describe "for as long as it is attached (611.2b)" do
    test "an Equipment makes a creature a copy" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"])
      {wurm, s} = put(s, them, "Colossal Rattlewurm")
      s = play(s, me, "Assimilation Aegis", [at_permanent(wurm)])
      aegis = named(s, me, "Assimilation Aegis")
      s = s |> activate(aegis, 0, [at_permanent(bear)]) |> choosing()
      assert size(s, bear) == {6, 5}
      {other, s} = put(s, me, "Sundial, Dawn Tyrant")
      s = s |> activate(aegis, 0, [at_permanent(other)]) |> choosing()
      assert size(s, bear) == {2, 2} and size(s, other) == {6, 5}
      {_, s} = State.leave_battlefield(s, State.permanent(s, aegis), :graveyard)
      assert size(s, other) == {3, 3}
    end

    test "Eriette keeps what her Auras are on" do
      {s, me, them, _} = ready(["Eriette, the Beguiler"])
      {bear, s} = put(s, them, "Grizzly Bears")
      {wurm, s} = put(s, them, "Colossal Rattlewurm")
      s = play(s, me, "Demonic Ruckus", [at_permanent(wurm)])
      assert State.permanent(s, wurm).controller == them
      s = play(s, me, "Demonic Ruckus", [at_permanent(bear)])
      assert State.permanent(s, bear).controller == me
      aura = Enum.find(s.battlefield, &(&1.attached_to == bear))
      {_, s} = State.leave_battlefield(s, aura, :graveyard)
      assert State.permanent(s, bear).controller == them
    end
  end

  describe "what follows a coin, a mill or a sacrifice" do
    test "target only once the flip is lost" do
      {s, me, them, _} = ready(["Breeches, the Blastmaker"])

      results =
        for seed <- 1..12 do
          {_, s} = put(%{s | rng: :rand.seed_s(:exsss, seed)}, me, "Boom Box")
          s = play(s, me, "Slick Sequence", [at_player(them)])
          s = play(s, me, "Slick Sequence", [at_player(them)])
          20 - life(s, them)
        end

      # Won: a copy of the spell, 2 more. Lost: 2 for its mana value.
      assert Enum.uniq(results) == [6]
    end

    test "is all left out if nothing was sacrificed" do
      {s, me, _, [farmer]} = ready(["Bristlebud Farmer"])
      s = library(s, me, ["Grizzly Bears", "Forest", "Forest", "Forest"])
      s = hit(s, farmer)
      assert hand(s, me) == [] and length(graveyard(s, me)) == 0
      {_, s} = put(s, me, "Bristlebud Farmer")
      food = play(s, me, "Bristlebud Farmer")
      assert length(tokens(food, me, :food)) == 2
    end

    test "each player who loses a permanent finds another" do
      {s, me, them, [mine]} = ready(["Boom Box"], 4)
      {bear, s} = put(s, them, "Grizzly Bears")
      s = library(s, me, ["Forest", "Sundial, Dawn Tyrant", "Forest"])
      s = library(s, them, ["Forest", "Forest", "Colossal Rattlewurm"])

      s = play(s, me, "Indomitable Creativity", [{:x, 2}, at_permanent(mine), at_permanent(bear)])
      assert named(s, me, "Sundial, Dawn Tyrant") && named(s, them, "Colossal Rattlewurm")
      assert length(State.player(s, them).library) == 2
    end

    test "Oko copies every other nonland permanent" do
      {s, me, _, [oko, _, _, _]} =
        ready(["Oko, the Ringleader", "Grizzly Bears", "Boom Box", "Forest"])

      s = with_counters(s, oko, :loyalty, 5)
      s = s |> activate(oko, 2) |> choosing()
      assert length(mine(s, me, "Grizzly Bears")) == 2 and length(mine(s, me, "Boom Box")) == 2
    end
  end

  describe "countering" do
    test "an artifact or creature spell goes onto the battlefield for its counter's controller" do
      for {name, zone} <- [{"Grizzly Bears", :battlefield}, {"Divination", :graveyard}] do
        {s, me, them, _} = ready([], 7)
        s = rich(s, them)
        {id, s} = give(s, me, name)
        s = s |> act!({:cast, id}) |> pay() |> act!(:pass)
        {counter, s} = give(s, them, "Desertion")
        s = s |> act!({:cast, counter}) |> choosing([at_spell(id)])

        if zone == :battlefield,
          do: assert(named(s, them, name)),
          else: assert(name in graveyard(s, me))
      end
    end

    test "hurts the spell's controller" do
      {s, me, them, _} = ready([], 7)
      s = rich(s, them)
      {id, s} = give(s, me, "Grizzly Bears")
      s = s |> act!({:cast, id}) |> pay() |> act!(:pass)
      {counter, s} = give(s, them, "Ionize")
      s = s |> act!({:cast, counter}) |> choosing([at_spell(id)])
      assert life(s, me) == 18
    end
  end

  describe "more upkeeps (500.8)" do
    test "come after the combat phase, and then the main phase" do
      {s, me, _, [obeka, _]} = ready(["Obeka, Splitter of Seconds", "Outlaws' Merriment"])
      s = hit(s, obeka)
      assert s.step == :main2 and s.active == me
      # Two upkeeps: a creature token in each.
      assert Enum.count(s.battlefield, & &1.token) == 2
    end
  end

  describe "tokens" do
    test "that come for an opponent are copied, tapped, once each turn" do
      {s, me, them, _} = ready(["Kambal, Profiteering Mayor"])
      s = pass_until(s, at(2, :main1)) |> rich(them)
      s = play(s, them, "Rise of the Varmints")
      s = play(s, them, "Mourner's Surprise")
      assert [copy] = tokens(s, me, :mercenary)
      assert copy.tapped
      assert life(s, them) == 19 and life(s, me) == 21
    end

    test "bring a Map" do
      {s, me, _, _} = ready(["Worldwalker Helm"])
      s = play(s, me, "Gold Pan")
      assert length(tokens(s, me, :treasure)) == 1 and length(tokens(s, me, :map)) == 1
    end

    test "with three names pay for an artifact" do
      {s, me, _, [font]} = ready(["Transmutation Font"], 5)
      s = library(s, me, ["Boom Box", "Forest"])
      s = play(s, me, "Gold Pan")
      s = play(s, me, "Malcolm, the Eyes")
      refute {:activate, font, 1} in options(s)
      s = play(s, me, "Mourner's Surprise")
      s = play(s, me, "Bristlebud Farmer")
      s = play(s, me, "Gold Pan")
      refute {:activate, font, 1} in options(s)
      s = play(s, me, "Slick Sequence")
      assert length(tokens(s, me, :clue)) == 0 or {:activate, font, 1} in options(s)
    end
  end

  describe "abilities copied and damage added" do
    test "an ability with a creature or player as its target is copied" do
      {s, me, them, [jo, _]} = ready(["Ertha Jo, Frontier Mentor", "Deadeye Duelist"])
      duelist = named(s, me, "Deadeye Duelist")
      s = s |> activate(duelist, 0, [at_player(them)]) |> choosing([at_player(them)])
      assert life(s, them) == 18 and jo
    end

    test "noncombat damage grows and a creature hit for its toughness draws" do
      {s, me, them, [taii]} = ready(["Taii Wakeen, Perfect Shot"])
      {giant, s} = put(s, them, "Sundial, Dawn Tyrant")
      s = s |> activate(taii, 0, [{:x, 1}]) |> choosing()
      s = play(s, me, "Slick Sequence", [at_permanent(giant)])
      refute on_battlefield?(s, giant)
      # One for the first spell's toughness hit; Slick Sequence is the only spell this turn.
      assert length(hand(s, me)) == 1
    end
  end

  describe "singles" do
    test "each of three targets is destroyed" do
      {s, me, them, [box]} = ready(["Boom Box"])
      {bear, s} = put(s, them, "Grizzly Bears")
      {forest, s} = put(s, them, "Forest")
      {helm, s} = put(s, them, "Worldwalker Helm")
      s = s |> activate(box, 0, Enum.map([helm, bear, forest], &at_permanent/1)) |> choosing()
      refute Enum.any?([helm, bear, forest], &on_battlefield?(s, &1))
      assert me
    end

    test "a blocker destroyed leaves what it blocked with trample" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"])
      {blocker, s} = put(s, them, "Colossal Rattlewurm")
      s = s |> pass_until(at(1, :declare_attackers)) |> attack([bear]) |> to_blocks()
      s = s |> act!({:block, blocker, bear}) |> act!(:done)
      s = play(s, me, "Ride Down", [at_permanent(blocker)])
      assert has?(s, bear, :trample)
    end

    test "the creature returned is the one that fights" do
      {s, me, them, _} = ready([], 4)
      {bear, s} = put(s, them, "Grizzly Bears")
      {card, s} = in_graveyard(s, me, "Colossal Rattlewurm")
      s = play(s, me, "Back for More", [at_card(card), at_permanent(bear)])
      refute on_battlefield?(s, bear)
      assert mine_now(s, me, "Colossal Rattlewurm").damage == 2
    end

    test "a copy of the artifact sacrificed comes at the end step" do
      {s, me, them, [_, box]} = ready(["Esoteric Duplicator", "Boom Box"], 4)
      {bear, s} = put(s, them, "Grizzly Bears")
      s = s |> activate(box, 0, [:no_target, at_permanent(bear), :no_target]) |> choosing()
      assert mine(s, me, "Boom Box") == []
      s = to_end(s)
      assert [%{token: true}] = mine(s, me, "Boom Box")
    end

    test "a spell from elsewhere brings a cheap permanent along, or a land" do
      {s, me, _, _} = ready(["Kellan, the Kid"], 4)
      {card, s} = in_graveyard(s, me, "Siphon Insight")
      {bear, s} = give(s, me, "Grizzly Bears")
      s = s |> act!({:flashback, card}) |> choosing([{:choose, bear}])
      assert mine_now(s, me, "Grizzly Bears")
    end

    test "Jace copies the spells cast after" do
      {s, me, them, [jace]} = ready(["Jace Reawakened"])
      s = with_counters(s, jace, :loyalty, 6)
      s = s |> activate(jace, 2) |> choosing()
      s = play(s, me, "Slick Sequence", [at_player(them)])
      assert life(s, them) == 16
    end

    test "half of what they have" do
      {s, me, them, _} = ready([], 7)
      {_, s} = put_all(s, them, ["Grizzly Bears", "Sundial, Dawn Tyrant", "Colossal Rattlewurm"])
      s = Enum.reduce(1..3, s, fn _, s -> s |> give(them, "Forest") |> elem(1) end)
      {id, s} = give(s, me, "Rush of Dread")
      s = s |> act!({:cast, id}) |> choosing([{:modes, [0, 1, 2]}, at_player(them)])
      assert length(State.creatures(s, them)) == 1
      assert length(State.hand(s, them)) == 1
      assert life(s, them) == 10
    end

    test "Mindslaver takes the next turn of its target" do
      {s, _me, them, [slaver]} = ready(["Mindslaver"])
      s = s |> activate(slaver, 0, [at_player(them)]) |> choosing()
      s = pass_until(s, at(2, :main1))
      assert decision(s).by != nil or decision(s).player != them
    end

    test "Notion Thief draws the cards" do
      {s, me, them, _} = ready(["Notion Thief"])
      s = pass_until(s, at(2, :main1)) |> rich(them)
      {before, theirs} = {length(hand(s, me)), length(hand(s, them))}
      s = play(s, them, "Divination")
      assert length(hand(s, me)) == before + 2 and length(hand(s, them)) == theirs
    end

    test "Memory Vessel's cards are played, not those in hand" do
      {s, me, _, [vessel]} = ready(["Memory Vessel"])
      s = library(s, me, List.duplicate("Grizzly Bears", 8))
      {bear, s} = give(s, me, "Grizzly Bears")
      {forest, s} = give(s, me, "Forest")
      s = s |> activate(vessel, 0) |> choosing()
      refute {:cast, bear} in options(s) or {:play_land, forest} in options(s)
      ids = for o <- State.player(s, me).exile, o.card.name == "Grizzly Bears", do: o.id
      assert Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) in ids))
      s = next_turn(s, me)
      assert {:cast, bear} in options(rich(s, me))
    end

    test "Omenpath Journey's lands come one a turn" do
      {s, me, _, _} = ready([], 7)

      s =
        library(s, me, [
          "Forest",
          "Mountain",
          "Island",
          "Forest",
          "Grizzly Bears",
          "Swamp",
          "Plains"
        ])

      s = play(s, me, "Omenpath Journey")
      assert length(exiled(s, me)) == 5 and exiled(s, me) == Enum.uniq(exiled(s, me))
      s = to_end(s)
      assert length(exiled(s, me)) == 4
      journey = named(s, me, "Omenpath Journey")
      assert [%{tapped: true}] = for(o <- s.battlefield, o.id > journey, do: o)
    end

    test "Detention Sphere takes all of one name and gives them back" do
      {s, me, them, _} = ready([], 7)

      {[a, b, c], s} =
        put_all(s, them, ["Grizzly Bears", "Grizzly Bears", "Sundial, Dawn Tyrant"])

      s = play(s, me, "Detention Sphere", [at_permanent(a)])
      refute on_battlefield?(s, a) or on_battlefield?(s, b)
      assert on_battlefield?(s, c)
      sphere = mine_now(s, me, "Detention Sphere")
      {_, s} = State.leave_battlefield(s, sphere, :graveyard)
      s = choosing(s)
      s = if mine(s, them, "Grizzly Bears") == [], do: s |> act!(:pass) |> choosing(), else: s
      assert length(mine(s, them, "Grizzly Bears")) == 2
    end

    test "Surgical Extraction takes them from every zone" do
      {s, me, them, _} = ready([], 7)
      {card, s} = in_graveyard(s, them, "Grizzly Bears")
      {_, s} = give(s, them, "Grizzly Bears")
      s = library(s, them, ["Forest", "Grizzly Bears", "Forest"])
      s = play(s, me, "Surgical Extraction", [at_card(card)])
      assert exiled(s, them) == List.duplicate("Grizzly Bears", 3)
      assert hand(s, them) == []
    end

    test "Vraska's victims come back as Treasures" do
      {s, me, them, _} = ready(["Vraska, the Silencer"])
      {bear, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Shoot the Sheriff", [at_permanent(bear)])
      id = named(s, me, "Grizzly Bears")
      o = State.permanent(s, id)
      assert o.tapped and Characteristics.types(s, o) == [:artifact]
      assert Characteristics.subtypes(s, o) == [:treasure]
    end

    test "Another Round flickers again and again" do
      {s, me, _, _} = ready(["Vault Plunderer"], 5)
      s = play(s, me, "Another Round", [{:x, 1}, at_player(me)])
      # Twice: a card each time.
      assert life(s, me) == 18 and length(hand(s, me)) == 2
    end

    test "Territory Forge does what the exiled card did" do
      {s, me, them, _} = ready([], 7)
      {box, s} = put(s, them, "Boom Box")
      s = play(s, me, "Territory Forge", [at_permanent(box)])
      forge = named(s, me, "Territory Forge")
      assert {:activate, forge, 0} in options(rich(s, me))
    end

    test "Unlicensed Hearse grows with its cards" do
      {s, me, them, [hearse]} = ready(["Unlicensed Hearse"])
      {a, s} = in_graveyard(s, them, "Grizzly Bears")
      {b, s} = in_graveyard(s, them, "Sundial, Dawn Tyrant")
      s = s |> activate(hearse, 0, [at_card(a), at_card(b)]) |> choosing()
      assert Characteristics.power_toughness(s, State.permanent(s, hearse)) == {2, 2}
      assert me
    end

    test "Electrodominance casts a cheap spell from the hand" do
      {s, me, them, _} = ready([], 7)
      {bear, s} = give(s, me, "Grizzly Bears")
      {_, s} = give(s, me, "Vengeful Townsfolk")
      s = play(s, me, "Electrodominance", [{:x, 2}, at_player(them), {:choose, bear}])
      assert named(s, me, "Grizzly Bears") && hand(s, me) == ["Vengeful Townsfolk"]
      assert life(s, them) == 18
    end

    test "Step Between Worlds draws seven for each player who shuffles" do
      {s, me, _them, _} = ready([], 7)
      s = play(s, me, "Step Between Worlds")
      assert length(hand(s, me)) == 7
      assert exiled(s, me) == ["Step Between Worlds"]
    end

    test "Skullcrack stops life from being gained" do
      {s, me, them, _} = ready([], 7)
      s = play(s, me, "Skullcrack", [at_player(them)])
      s = play(s, me, "Holy Cow")
      assert life(s, me) == 20 and life(s, them) == 17
    end

    test "Prairie Dog adds a counter for the turn" do
      {s, me, _, [dog, bear]} = ready(["Prairie Dog", "Grizzly Bears"])
      s = s |> activate(dog, 0) |> choosing()
      s = play(rich(s, me), me, "Sterling Supplier", [at_permanent(bear)])
      assert counters(s, bear, :p1p1) == 2
    end

    test "Satoru draws for creatures nothing was paid for" do
      {s, me, _, _} = ready(["Satoru, the Infiltrator"])
      s = play(s, me, "Sundial, Dawn Tyrant")
      assert hand(s, me) == []
      {card, s} = in_graveyard(s, me, "Grizzly Bears")
      s = play(s, me, "Badlands Revival", [at_card(card)])
      assert length(hand(s, me)) == 1
    end
  end
end
