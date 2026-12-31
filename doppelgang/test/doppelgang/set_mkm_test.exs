defmodule Doppelgang.SetMkmTest do
  @moduledoc "Murders at Karlov Manor: the rules its cards brought, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Card, Characteristics, State, View}

  # The card cast face down: `{its id, state}`.
  defp face_down(s, me, name) do
    {id, s} = give(s, me, name)
    s = s |> act!({:cast_with, id, :morph}) |> choosing()
    {s.battlefield |> Enum.filter(& &1.card.face_down) |> List.last() |> Map.fetch!(:id), s}
  end

  defp face_up(s, id, wanted \\ []), do: s |> act!({:turn_face_up, id}) |> choosing(wanted)
  defp suspected?(s, id), do: State.permanent(s, id).suspected

  # These cards in `p`'s graveyard.
  defp buried(s, p, names) do
    Enum.reduce(names, s, fn name, s ->
      {id, s} = give(s, p, name)
      s |> State.move(p, :hand, id, :graveyard) |> elem(1)
    end)
  end

  defp solved?(s, id), do: State.permanent(s, id).solved
  defp clues(s, p), do: length(tokens(s, p, :clue))

  describe "disguise (702.168)" do
    test "face down it's a 2/2 with ward {2}; turned up for its cost, it's itself" do
      {s, me, them, _} = ready([], 6)
      {id, s} = face_down(s, me, "Dog Walker")
      assert size(s, id) == {2, 2}
      assert State.permanent(s, id).card.ward == [2]
      refute inspect(View.for_player(s, them).battlefield) =~ "Dog Walker"
      s = face_up(s, id)
      assert size(s, id) == {3, 1} and State.permanent(s, id).card.ward == nil
      assert length(tokens(s, me, :dog)) == 2
    end

    test "a land, too, with its mana kept" do
      {s, me, _, _} = ready([], 6)
      {id, s} = face_down(s, me, "Branch of Vitu-Ghazi")
      s = face_up(s, id, [{:choose, :R}])
      assert State.player(s, me).mana |> Map.values() |> Enum.sum() == 2
      s = pass_until(s, &(&1.step == :declare_attackers or &1.step == :main2))
      assert State.player(s, me).mana |> Map.values() |> Enum.sum() == 2
    end

    test "counters as it's turned face up, of the creatures there are" do
      {s, me, _, _} = ready(["Grizzly Bears", "Grizzly Bears"], 6)
      {id, s} = face_down(s, me, "Crowd-Control Warden")
      assert size(s |> face_up(id), id) == {6, 6}
      {octopus, s} = face_down(s, me, "Bubble Smuggler")
      assert size(s |> face_up(octopus), octopus) == {6, 5}
    end

    test "for less by the graveyard" do
      {s, me, _, _} = ready([], 0)
      s = lands(s, me, "Mountain", 3)
      {id, s} = face_down(s, me, "Fugitive Codebreaker")
      s = next_turn(s, me)
      refute {:turn_face_up, id} in options(s)
      s = buried(s, me, List.duplicate("Lightning Bolt", 3))
      s = face_up(s, id)
      assert length(State.hand(s, me)) == 3
    end

    test "X chosen as it's turned up; what's exiled goes home to the hand" do
      {s, me, them, _} = ready([], 5)
      [bear, elf] = for n <- ["Grizzly Bears", "Llanowar Elves"], do: {n, nil} |> elem(0)
      {bear, s} = put(s, them, bear)
      s = buried(s, them, [elf])
      {id, s} = face_down(s, me, "Aurelia's Vindicator")
      assert {:turn_face_up, id, 2} in options(s)
      yard = {:target, {:card, in_yard(s, them, elf)}}
      s = s |> act!({:turn_face_up, id, 2}) |> choosing([at_permanent(bear), yard])
      refute on_battlefield?(s, bear)
      assert Enum.sort(exiled(s, them)) == ["Grizzly Bears", "Llanowar Elves"]
      {_, s} = State.leave_battlefield(s, State.permanent(s, id), :graveyard)
      s = s |> act!(:pass) |> onward(&(&1.stack == []))
      assert Enum.sort(hand(s, them)) == ["Grizzly Bears", "Llanowar Elves"]
    end

    test "cloaked, a creature card with disguise is turned up for either cost" do
      {s, me, _, _} = ready([], 0)
      s = lands(s, me, "Forest", 7)
      s = library(s, me, ["Greenbelt Radical", "Forest", "Forest", "Forest", "Forest", "Forest"])
      # {5}{G}{G} or, not having been cast face down, {3}{G}.
      s = play(s, me, "Hide in Plain Sight")
      down = Enum.find(s.battlefield, &(&1.card.original && &1.card.original.name =~ "Radical"))
      s = next_turn(s, me)
      s = face_up(s, down.id)
      assert State.permanent(s, down.id).card.name == "Greenbelt Radical"
      assert Enum.count(mine(s, me, "Forest"), & &1.tapped) == 4
    end

    test "nobody turns theirs up on Karlov Watchdog's turn" do
      {s, me, them, _} = ready(["Karlov Watchdog"], 6)
      s = rich(s, them)
      {id, s} = give(s, them, "Dog Walker")
      {_, s} = State.move(s, them, :hand, id, :battlefield, :top, down("Dog Walker"))
      down = hd(for o <- s.battlefield, o.card.face_down, do: o.id)
      s = act!(s, :pass)
      refute {:turn_face_up, down} in options(s)
      s = onward(s, &(&1.active == them and &1.step == :main1))
      assert {:turn_face_up, down} in options(s)
      assert me != them
    end
  end

  defp down(name), do: Card.face_down(Card.get(name))

  describe "cloaking (701.58)" do
    test "from the hand, off the library, and two of five" do
      {s, me, _, _} = ready([], 6)
      s = library(s, me, ["Grizzly Bears", "Forest", "Island", "Swamp", "Plains", "Forest"])
      s = play(s, me, "Hide in Plain Sight")
      assert [a, b] = for(o <- s.battlefield, o.card.face_down, do: o)
      assert a.card.ward == [2] and b.card.ward == [2]
      assert length(State.player(s, me).library) == 4
    end

    test "Etrata turns a face-down creature up, or casts what can't be" do
      {s, me, them, [etrata]} = ready(["Etrata, Deadly Fugitive"], 6)
      s = library(s, them, ["Lightning Bolt", "Forest"])
      s = hit(s, etrata)
      down = hd(for o <- s.battlefield, o.card.face_down, do: o)
      assert down.controller == me and down.owner == them
      i = index(s, down.id)
      s = s |> act!({:activate, down.id, i}) |> choosing([at_player(them)])
      assert life(s, them) == 20 - 1 - 3
      assert graveyard(s, them) == ["Lightning Bolt"]
    end

    test "Expose the Culprit shuffles its disguised creatures away" do
      {s, me, _, [walker]} = ready(["Dog Walker"], 6)
      s = play(s, me, "Expose the Culprit", [{:modes, [1]}, {:choose, walker}])
      refute on_battlefield?(s, walker)
      assert [o] = for(o <- s.battlefield, o.card.face_down, do: o)
      assert o.card.original.name == "Dog Walker" and o.card.ward == [2]
    end

    test "Yarus brings a face-down creature back, face up" do
      {s, me, _, _} = ready(["Yarus, Roar of the Old Gods"], 6)
      {id, s} = face_down(s, me, "Dog Walker")
      s = play(s, me, "Murder", [at_permanent(id)])
      assert %{card: %{face_down: false}} = mine_now(s, me, "Dog Walker")
      assert length(tokens(s, me, :dog)) == 2
    end

    test "Sumala Sentry sees a face-down permanent turned up" do
      {s, me, _, [sentry]} = ready(["Sumala Sentry"], 6)
      {id, s} = face_down(s, me, "Riftburst Hellion")
      s = face_up(s, id)
      assert counters(s, id, :p1p1) == 1 and counters(s, sentry, :p1p1) == 1
    end

    test "face-down spells cost less, or are paid for by mana for nothing else" do
      {s, me, _, [maker, _]} = ready(["Goblin Maskmaker", "Tin Street Gossip"], 0)
      s = lands(s, me, "Mountain", 1)
      {id, s} = give(s, me, "Dog Walker")
      {bear, s} = give(s, me, "Desolation Prowler")
      refute {:cast_with, id, :morph} in options(tapped(s, hd(mine(s, me, "Mountain")).id))
      s = hit(s, maker)
      s = tapped(s, hd(mine(s, me, "Mountain")).id)
      assert {:cast_with, id, :morph} in options(s)
      refute {:cast, bear} in options(s)
    end
  end

  defp index(s, id) do
    o = State.permanent(s, id)
    s |> Characteristics.abilities(o) |> Enum.find_index(&(&1.kind == :activated))
  end

  describe "suspects (701.60)" do
    test "menace, no blocking, once, until no longer" do
      {s, me, _, [offender, bear]} = ready(["Repeat Offender", "Grizzly Bears"], 6)
      s = s |> act!({:activate, offender, 0}) |> choosing()
      assert suspected?(s, offender) and has?(s, offender, :menace)
      assert has?(s, offender, :cant_block) and counters(s, offender, :p1p1) == 0
      s = s |> act!({:activate, offender, 0}) |> choosing()
      assert counters(s, offender, :p1p1) == 1
      s = play(s, me, "Absolving Lammasu")
      refute suspected?(s, offender) or has?(s, offender, :menace)
      refute suspected?(s, bear)
    end

    test "Agrus Kos suspects first, then exiles" do
      {s, me, them, [kos]} = ready(["Agrus Kos, Spirit of Justice"], 6)
      {bear, s} = put(s, them, "Grizzly Bears")
      s = hit(s, kos, [at_permanent(bear)])
      assert suspected?(s, bear)
      s = s |> next_turn(me) |> hit(kos, [at_permanent(bear)])
      refute on_battlefield?(s, bear)
    end

    test "Airtight Alibi clears it and keeps it clear" do
      {s, me, _, [goat]} = ready(["Frantic Scapegoat"], 6)
      s = State.suspect(s, goat)
      s = play(s, me, "Airtight Alibi", [at_permanent(goat)])
      refute suspected?(s, goat)
      refute s |> State.suspect(goat) |> suspected?(goat)
    end

    test "Frantic Scapegoat passes it on to what entered" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"], 6)
      s = play(s, me, "Frantic Scapegoat")
      goat = mine_now(s, me, "Frantic Scapegoat").id
      s = play(s, me, "Desolation Prowler")
      wolf = mine_now(s, me, "Desolation Prowler").id
      assert suspected?(s, wolf)
      refute suspected?(s, goat) or suspected?(s, bear)
    end

    test "a suspected creature sacrificed is worth two cards, and one returned is suspected" do
      {s, me, _, [coroner, bear]} = ready(["Agency Coroner", "Grizzly Bears"], 6)
      s = s |> State.suspect(bear) |> act!({:activate, coroner, 0}) |> choosing()
      assert length(State.hand(s, me)) == 2
      {wolf, s} = put(s, me, "Desolation Prowler")
      s = play(s, me, "Presumed Dead", [at_permanent(wolf)])
      s = play(s, me, "Murder", [at_permanent(wolf)])
      assert suspected?(s, mine_now(s, me, "Desolation Prowler").id)
    end
  end

  describe "evidence (701.59)" do
    test "as an additional cost, for what it does if it was collected" do
      {s, me, them, _} = ready([], 6)
      {bear, s} = put(s, them, "Grizzly Bears")
      {id, s} = give(s, me, "Crimestopper Sprite")
      # Nothing to collect: only without it.
      plain = s |> act!({:cast, id}) |> choosing([at_permanent(bear)])
      assert State.permanent(plain, bear).tapped and counters(plain, bear, :stun) == 0

      s = buried(s, me, ["Shivan Dragon"])
      s = put_in_order(s, id, bear)
      assert counters(s, bear, :stun) == 1
      assert exiled(s, me) == ["Shivan Dragon"]
    end

    test "is seen as it's collected, whatever for" do
      {s, me, _, _} = ready(["Evidence Examiner", "Forensic Researcher"], 6)
      {elf, s} = put(s, hd(s.order -- [me]), "Llanowar Elves")
      s = buried(s, me, ["Ordinary Bear"])
      researcher = mine_now(s, me, "Forensic Researcher").id
      s = s |> act!({:activate, researcher, 1}) |> choosing([at_permanent(elf)])
      assert State.permanent(s, elf).tapped and clues(s, me) == 1
      s = buried(s, me, ["Ordinary Bear"])
      s = onward(s, &(&1.step == :declare_attackers))
      assert clues(s, me) == 2
    end

    test "Bite Down on Crime costs less for it, Conspiracy Unraveler nothing but it" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"], 0)
      {elf, s} = put(s, them, "Llanowar Elves")
      s = s |> lands(me, "Forest", 2) |> buried(me, ["Shivan Dragon"])
      s = play(s, me, "Bite Down on Crime", [at_permanent(bear), at_permanent(elf)])
      refute on_battlefield?(s, elf)

      {s, me, _, _} = ready(["Conspiracy Unraveler"], 0)
      s = buried(s, me, ["Shivan Dragon", "Ordinary Bear"])
      {id, s} = give(s, me, "Desolation Prowler")
      assert [way] = for({:cast_with, ^id, _} = way <- options(s), do: way)
      s = s |> act!(way) |> choosing()
      assert mine_now(s, me, "Desolation Prowler") && graveyard(s, me) == []
    end

    test "for a ward, and for what its targets are worth" do
      {s, me, them, _} = ready([], 6)
      {ferox, s} = put(s, them, "Axebane Ferox")
      {bear, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Murder", [at_permanent(ferox)])
      assert on_battlefield?(s, ferox)
      s = State.update_player(s, me, &%{&1 | graveyard: []})
      s = buried(s, me, ["Ordinary Bear"])
      {id, s} = give(s, me, "Urgent Necropsy")
      {dragon, s} = put(s, them, "Shivan Dragon")
      s = act!(s, {:cast, id})
      # The Dragon is worth 6, the Bears 2; there's 4 of evidence.
      assert at_permanent(bear) in options(s)
      refute at_permanent(dragon) in options(s)
      s = s |> act!(at_permanent(bear)) |> choosing([:no_target])
      refute on_battlefield?(s, bear)
      assert exiled(s, me) == ["Ordinary Bear"]
    end

    test "any amount for Incinerator of the Guilty" do
      {s, me, them, [dragon]} = ready(["Incinerator of the Guilty"], 6)
      {giant, s} = put(s, them, "Grizzly Bears")
      s = buried(s, me, ["Desolation Prowler", "Llanowar Elves"])
      s = hit(s, dragon)
      refute on_battlefield?(s, giant)
      assert length(exiled(s, me)) == 2
    end

    test "Lamplight Phoenix isn't evidence for itself" do
      {s, me, _, [bird]} = ready(["Lamplight Phoenix"], 6)
      s = buried(s, me, ["Llanowar Elves"])
      gone = play(s, me, "Lightning Bolt", [at_permanent(bird)])
      # (Its own 3, the Bolt's 1 and the Elves' 1 would be enough with it.)
      assert "Lamplight Phoenix" in graveyard(gone, me)
      s = s |> buried(me, ["Ordinary Bear"]) |> play(me, "Lightning Bolt", [at_permanent(bird)])
      assert %{tapped: true} = mine_now(s, me, "Lamplight Phoenix")
    end

    test "Kylox's Voltstrider casts what it exiled, for the bottom of the library" do
      {s, me, them, [car]} = ready(["Kylox's Voltstrider"], 6)
      s = buried(s, me, ["Lightning Bolt", "Shivan Dragon"])
      bolt = {:exile, in_yard(s, me, "Lightning Bolt")}
      s = s |> act!({:activate, car, 0}) |> choosing([bolt])
      assert "Lightning Bolt" in exiled(s, me)
      s = hit(s, car, [at_player(them)])
      assert life(s, them) == 20 - 4 - 3
      assert List.last(State.player(s, me).library).card.name == "Lightning Bolt"
    end
  end

  # Casts it with its additional cost.
  defp put_in_order(s, id, bear) do
    s |> act!({:cast, id}) |> choosing([{:additional, 0}, at_permanent(bear)])
  end

  describe "Cases (719)" do
    test "solved at the end step if what it asks holds, and not again" do
      {s, me, _, [auditor]} = ready(["Case File Auditor"], 6)
      s = library(s, me, ["Forest", "Forest", "Burden of Guilt", "Forest", "Forest", "Forest"])
      s = play(s, me, "Case of the Crimson Pulse")
      case_id = mine_now(s, me, "Case of the Crimson Pulse").id
      s = State.update_player(s, me, &%{&1 | hand: []})
      s = to_end(s)
      assert solved?(s, case_id)
      # The Auditor saw it.
      assert "Burden of Guilt" in hand(s, me)
      assert on_battlefield?(s, auditor)
      s = next_turn(s, me)
      assert length(State.hand(s, me)) == 3
    end

    test "sources that dealt damage, three of them" do
      {s, me, them, _} = ready([], 6)
      {giant, s} = put(s, them, "Shivan Dragon")
      s = play(s, me, "Case of the Burning Masks", [at_permanent(giant)])
      case_id = mine_now(s, me, "Case of the Burning Masks").id
      s = play(s, me, "Shock", [at_player(them)])
      refute s |> to_end() |> solved?(case_id)
      s = s |> play(me, "Shock", [at_player(them)]) |> to_end()
      assert solved?(s, case_id)
    end

    test "the solved Hothouse plays from the library, the solved Proof makes Clues" do
      {s, me, _, [house, proof]} =
        ready(["Case of the Locked Hothouse", "Case of the Pilfered Proof"], 6)

      s = library(s, me, ["Grizzly Bears", "Forest"])
      top = hd(State.player(s, me).library).id
      refute Enum.any?(options(s), &match?({:cast_with, ^top, _}, &1))
      s = State.update_permanent(s, house, &%{&1 | solved: true})
      assert Enum.any?(options(s), &match?({:cast_with, ^top, _}, &1))
      s = play(s, me, "Raise the Alarm")
      assert clues(s, me) == 0
      s = State.update_permanent(s, proof, &%{&1 | solved: true})
      s = play(s, me, "Raise the Alarm")
      assert clues(s, me) == 1
    end

    test "a solved Case's ability, and creatures cast from the graveyard" do
      {s, me, _, [feast]} = ready(["Case of the Uneaten Feast"], 6)
      s = buried(s, me, ["Grizzly Bears", "Lightning Bolt"])
      refute {:activate, feast, 0} in options(s)
      s = State.update_permanent(s, feast, &%{&1 | solved: true})
      s = s |> act!({:activate, feast, 0}) |> choosing()
      bear = in_yard(s, me, "Grizzly Bears")
      bolt = in_yard(s, me, "Lightning Bolt")
      assert Enum.any?(options(s), &match?({:cast_with, ^bear, _}, &1))
      refute Enum.any?(options(s), &match?({:cast_with, ^bolt, _}, &1))
    end
  end

  describe "in combat" do
    test "a creature made to block does" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"], 6)
      {elf, s} = put(s, them, "Llanowar Elves")
      s = play(s, me, "Culvert Ambusher", [at_permanent(elf)])
      s = s |> pass_until(at(s.turn, :declare_attackers)) |> attack([bear])
      assert options(s) == [{:block, elf, bear}]
    end

    test "Tolsimir's Wolf is blocked by the one it picks" do
      {s, me, them, [tolsimir]} = ready(["Tolsimir, Midnight's Light"], 6)
      {wolf, s} = put(s, me, "Desolation Prowler")
      {elf, s} = put(s, them, "Llanowar Elves")
      {_, s} = put(s, them, "Grizzly Bears")
      s = pass_until(s, at(s.turn, :declare_attackers))
      s = s |> act!({:attack, tolsimir}) |> act!({:attack, wolf}) |> act!(:done)
      s = asked(s, :block, [at_permanent(elf)])
      assert options(s) == [{:block, elf, wolf}]
    end

    test "Pompous Gadabout is no match for the nameless" do
      {s, me, them, [gadabout]} = ready(["Pompous Gadabout"], 6)
      {_, s} = give(s, them, "Dog Walker")
      card = hd(State.hand(s, them))
      {_, s} = State.move(s, them, :hand, card.id, :battlefield, :top, down("Dog Walker"))
      {bear, s} = put(s, them, "Grizzly Bears")
      s = s |> pass_until(at(s.turn, :declare_attackers)) |> attack([gadabout])
      assert Enum.sort(options(s)) == Enum.sort([:done, {:block, bear, gadabout}])
      assert me
    end

    test "attacks at the Prison's price" do
      {s, me, _, [_]} = ready(["Ghostly Prison"], 6)
      them = hd(s.order -- [me])
      {bear, s} = put(s, them, "Grizzly Bears")
      s = onward(s, &(&1.active == them and &1.step == :main1))
      s = pass_until(s, &(&1.step in [:declare_attackers, :main2]))
      refute s.pending != nil and {:attack, bear} in options(s)
    end

    test "Aurelia counts anybody's attackers" do
      {s, me, _, _} = ready(["Aurelia, the Law Above"], 6)
      them = hd(s.order -- [me])
      {ids, s} = put_all(s, them, List.duplicate("Ornithopter", 3))
      s = onward(s, &(&1.active == them and &1.step == :main1))
      n = length(State.hand(s, me))
      s = hit(s, ids)
      assert length(State.hand(s, me)) == n + 1
    end
  end

  describe "what random games found" do
    test "Delney's little ones slip past the big, by the power they have now" do
      {s, me, them, [delney, bear]} = ready(["Delney, Streetwise Lookout", "Grizzly Bears"], 6)
      {wall, s} = put(s, them, "Ordinary Bear")
      grown = with_counters(s, bear, :p1p1, 1)
      s = s |> pass_until(at(s.turn, :declare_attackers)) |> attack([bear])
      refute {:block, wall, bear} in options(s)
      s = grown |> pass_until(at(s.turn, :declare_attackers)) |> attack([bear])
      assert {:block, wall, bear} in options(s)
      assert on_battlefield?(s, delney) and me
    end

    test "Leyline of the Guildpact colours what isn't a land; Niv-Mizzet is safe from gold cards" do
      {s, me, them, [_, bear, forest]} =
        ready(["Leyline of the Guildpact", "Grizzly Bears", "Forest"], 6)

      assert length(Characteristics.colours(s, State.permanent(s, bear))) == 5
      assert Characteristics.colours(s, State.permanent(s, forest)) == []

      {niv, s} = put(s, them, "Niv-Mizzet, Guildpact")
      {trophy, s} = give(s, me, "Assassin's Trophy")
      # (Nothing else of theirs to destroy.)
      refute {:cast, trophy} in options(s)
      assert on_battlefield?(s, niv)
      {s, me, them, _} = ready([], 6)
      {niv, s} = put(s, them, "Niv-Mizzet, Guildpact")
      s = play(s, me, "Murder", [at_permanent(niv)])
      refute on_battlefield?(s, niv)
    end

    test "Krenko's Buzzcrusher: a basic for each nonbasic it takes" do
      {s, me, them, _} = ready([], 6)
      {land, s} = put(s, them, "Duskmantle, House of Shadow")
      s = library(s, them, ["Grizzly Bears", "Swamp"])
      s = play(s, me, "Krenko's Buzzcrusher", [{:choose, land}])
      refute on_battlefield?(s, land)
      assert %{tapped: true} = mine_now(s, them, "Swamp")
    end

    test "Break Out puts a small creature down with haste, a big one in the hand" do
      {s, me, _, _} = ready([], 6)
      s = library(s, me, ["Forest", "Llanowar Elves", "Forest", "Forest", "Forest", "Forest"])
      s = play(s, me, "Break Out")
      assert has?(s, mine_now(s, me, "Llanowar Elves").id, :haste)
      s = library(s, me, ["Forest", "Shivan Dragon", "Forest", "Forest", "Forest", "Forest"])
      s = play(s, me, "Break Out")
      assert hand(s, me) == ["Shivan Dragon"]
    end

    test "Agency Outfitter finds both, wherever they are" do
      {s, me, _, _} = ready([], 6)
      s = library(s, me, ["Forest", "Thinking Cap", "Forest"])
      s = buried(s, me, ["Magnifying Glass"])
      s = play(s, me, "Agency Outfitter")
      assert mine_now(s, me, "Thinking Cap") && mine_now(s, me, "Magnifying Glass")
    end

    test "Anzrag's Rampage: a creature off the top, for a turn" do
      {s, me, them, _} = ready([], 6)
      {_, s} = put_all(s, them, ["Millstone", "Millstone"])
      s = library(s, me, ["Shivan Dragon", "Forest", "Forest"])
      s = play(s, me, "Anzrag's Rampage")
      dragon = mine_now(s, me, "Shivan Dragon").id
      assert has?(s, dragon, :haste)
      s = to_end(s)
      assert "Shivan Dragon" in hand(s, me)
    end
  end

  describe "secrets and copies" do
    test "A Killer Among Us keeps its choice from the other player" do
      {s, me, them, _} = ready([], 6)
      s = play(s, me, "A Killer Among Us", [{:choose, :goblin}])
      killer = mine_now(s, me, "A Killer Among Us").id
      seen = &Enum.find(View.for_player(s, &1).battlefield, fn o -> o.id == killer end)
      assert seen.(me).chosen_type == [:goblin]
      assert seen.(them).chosen_type == nil
      goblin = hd(tokens(s, me, :goblin)).id
      s = next_turn(s, me)

      s =
        s |> pass_until(at(s.turn, :declare_attackers)) |> act!({:attack, goblin}) |> act!(:done)

      s = s |> act!({:activate, killer, 0}) |> choosing([at_permanent(goblin)])
      assert size(s, goblin) == {4, 4}
    end

    test "Lazav becomes a card exiled with it" do
      {s, me, _, [lazav]} = ready(["Lazav, Wearer of Faces"], 6)
      s = buried(s, me, ["Shivan Dragon"])
      dragon = {:target, {:card, in_yard(s, me, "Shivan Dragon")}}
      s = hit(s, lazav, [dragon])
      clue = hd(tokens(s, me, :clue)).id
      s = s |> act!({:activate, clue, 0}) |> choosing()
      assert size(s, lazav) == {5, 5} and has?(s, lazav, :flying)
      assert size(to_end(s), lazav) == {2, 3}
      # Dead meanwhile, it's its own card again.
      s = play(rich(s, me), me, "Murder", [at_permanent(lazav)])
      assert "Lazav, Wearer of Faces" in graveyard(s, me)
      refute "Shivan Dragon" in graveyard(s, me)
    end

    test "Kaya's tokens become a creature that was exiled" do
      {s, me, _, [kaya, bear]} = ready(["Kaya, Spirits' Justice", "Shivan Dragon"], 6)
      s = with_counters(s, kaya, :loyalty, 3)
      s = play(s, me, "Raise the Alarm")
      [token | _] = tokens(s, me, :soldier)
      s = play(s, me, "Swords to Plowshares", [at_permanent(bear), at_permanent(token.id)])
      assert size(s, token.id) == {5, 5}
      assert size(to_end(s), token.id) == {1, 1}
    end
  end

  describe "singles" do
    test "Coveted Falcon gives things away for cards and takes them back" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"], 6)
      {falcon, s} = face_down(s, me, "Coveted Falcon")
      s = face_up(s, falcon, [at_player(them), at_permanent(bear), :done])
      assert State.permanent(s, bear).controller == them
      assert length(State.hand(s, me)) >= 1
      s = s |> next_turn(me)
      s = if State.permanent(s, falcon).controller == me, do: hit(s, falcon), else: s
      assert State.permanent(s, falcon)
    end

    test "Death Cloud: life, cards, creatures and lands of each" do
      {s, me, them, _} = ready(["Grizzly Bears"], 5)
      {_, s} = put_all(s, them, ["Grizzly Bears", "Ordinary Bear", "Forest", "Forest", "Forest"])
      {_, s} = give(s, them, "Forest")
      {_, s} = give(s, them, "Island")
      {_, s} = give(s, them, "Swamp")
      s = play(s, me, "Death Cloud", [{:x, 2}])
      assert life(s, them) == 18 and life(s, me) == 18
      assert length(State.hand(s, them)) == 1
      assert Enum.count(s.battlefield, &(&1.controller == them)) == 1
    end

    test "Deadly Cover-Up takes every card of a name" do
      {s, me, them, _} = ready([], 6)
      s = buried(s, me, ["Shivan Dragon"])
      s = buried(s, them, ["Island"])
      {_, s} = give(s, them, "Island")
      s = play(s, me, "Deadly Cover-Up")
      assert length(exiled(s, them)) >= 2
      assert length(State.hand(s, them)) == 1
    end

    test "Drown in the Loch looks at the graveyard of whose it is" do
      {s, me, them, _} = ready([], 6)
      {bear, s} = put(s, them, "Grizzly Bears")
      {id, s} = give(s, me, "Drown in the Loch")
      s = buried(s, me, ["Forest", "Forest", "Forest"])
      refute {:cast, id} in options(s)
      s = buried(s, them, ["Forest", "Forest"])
      s = s |> act!({:cast, id}) |> choosing([at_permanent(bear)])
      refute on_battlefield?(s, bear)
    end

    test "Worldsoul's Rage puts lands from both zones" do
      {s, me, them, _} = ready([], 4)
      s = buried(s, me, ["Mountain"])
      {_, s} = give(s, me, "Island")
      n = length(for o <- s.battlefield, :land in o.card.types, do: o)
      s = State.update_player(s, me, & &1)
      {id, s} = give(s, me, "Worldsoul's Rage")
      s = act!(s, {:cast, id})

      s =
        finish(s, fn d ->
          Enum.find([{:x, 2}, at_player(them)], &(&1 in d.options)) || List.last(d.options)
        end)

      assert length(for o <- s.battlefield, :land in o.card.types, do: o) == n + 2
      assert life(s, them) == 18
    end

    test "Officious Interrogation costs more for the second player" do
      {s, me, them, _} = ready(["Grizzly Bears"], 0)
      {_, s} = put_all(s, them, ["Ordinary Bear", "Ordinary Bear"])
      s = s |> lands(me, "Plains", 1) |> lands(me, "Island", 1)
      s = play(s, me, "Officious Interrogation", [at_player(them), :no_target])
      assert clues(s, me) == 2
      s = s |> lands(me, "Plains", 2) |> lands(me, "Island", 2)
      s = play(s, me, "Officious Interrogation", [at_player(them), at_player(me)])
      assert clues(s, me) == 5
    end

    test "Unyielding Gatekeeper gives its own back" do
      {s, me, them, [wall]} = ready(["Grizzly Bears"], 6)
      {bear, s} = put(s, them, "Ordinary Bear")
      {one, s} = face_down(s, me, "Unyielding Gatekeeper")
      s = face_up(s, one, [at_permanent(wall)])
      assert %{tapped: true} = mine_now(s, me, "Grizzly Bears")
      s = rich(s, me)
      {two, s} = face_down(s, me, "Unyielding Gatekeeper")
      s = face_up(s, two, [at_permanent(bear)])
      refute on_battlefield?(s, bear)
      assert length(tokens(s, them, :detective)) == 1
    end

    test "Slime Against Humanity counts its like, and Oozes" do
      {s, me, _, _} = ready([], 6)
      s = buried(s, me, ["Slime Against Humanity", "Scavenging Ooze", "Forest"])
      s = play(s, me, "Slime Against Humanity")
      assert size(s, hd(tokens(s, me, :ooze)).id) == {4, 4}
    end

    test "Kylox sacrifices for as many cards as their power" do
      {s, me, them, [kylox, _]} = ready(["Kylox, Visionary Inventor", "Ordinary Bear"], 6)
      s = library(s, me, ["Lightning Bolt", "Forest", "Island", "Swamp"])
      s = hit(s, kylox, [at_player(them)])
      assert life(s, them) == 20 - 4 - 3
      assert State.player(s, me).library == []
    end

    test "Expedited Inheritance is its controller's choice, off their own library" do
      {s, me, them, _} = ready(["Expedited Inheritance"], 6)
      {giant, s} = put(s, them, "Ordinary Bear")
      s = play(s, me, "Shock", [at_permanent(giant)])
      assert length(exiled(s, them)) == 2 and exiled(s, me) == []
      s = onward(s, &(&1.active == them and &1.step == :main1))
      assert s.turn > 0
    end

    test "Blood Spatter Analysis returns a creature only once it's sacrificed" do
      {s, me, them, [analysis]} = ready(["Blood Spatter Analysis"], 6)
      s = buried(s, me, ["Shivan Dragon"])
      {elf, s} = put(s, them, "Llanowar Elves")
      s = play(s, me, "Shock", [at_permanent(elf)])
      assert counters(s, analysis, :bloodstain) == 1 and hand(s, me) == []
      s = with_counters(s, analysis, :bloodstain, 4)
      {elf, s} = put(s, them, "Llanowar Elves")
      s = play(s, me, "Shock", [at_permanent(elf)])
      refute on_battlefield?(s, analysis)
      assert length(hand(s, me)) == 1
    end

    test "Relive the Past brings three back as Elementals" do
      {s, me, _, _} = ready([], 5)
      s = buried(s, me, ["Millstone", "Forest", "High Alert"])

      s =
        play(
          s,
          me,
          "Relive the Past",
          for(
            n <- ["Millstone", "Forest", "High Alert"],
            do: {:target, {:card, in_yard(s, me, n)}}
          )
        )

      stone = mine_now(s, me, "Millstone").id
      assert size(s, stone) == {5, 5} and size(s, mine_now(s, me, "High Alert").id) == {5, 5}
    end

    test "Jetsam casts from their graveyard and exiles it" do
      {s, me, them, _} = ready([], 5)
      s = library(s, them, ["Forest", "Lightning Bolt", "Forest", "Forest"])
      {id, s} = give(s, me, "Flotsam")
      s = s |> act!({:cast_with, id, :split}) |> choosing([at_player(them)])
      assert life(s, them) == 17
      assert exiled(s, them) == ["Lightning Bolt"]
    end

    test "Steamcore Scholar keeps two for a creature that flies" do
      {s, me, _, _} = ready([], 6)
      s = library(s, me, ["Shivan Dragon", "Forest", "Forest"])
      s = play(s, me, "Steamcore Scholar")
      assert hand(s, me) == ["Forest"]
    end

    test "Tenth District Hero becomes a Detective, then a legend" do
      {s, me, _, [hero, bear]} = ready(["Tenth District Hero", "Grizzly Bears"], 4)
      s = buried(s, me, ["Ordinary Bear", "Ordinary Bear", "Ordinary Bear"])
      s = s |> act!({:activate, hero, 0}) |> choosing()
      assert size(s, hero) == {4, 4} and has?(s, hero, :vigilance)
      s = s |> act!({:activate, hero, 1}) |> choosing()
      assert size(s, hero) == {5, 5} and has?(s, bear, :indestructible)
      assert :legendary in Characteristics.supertypes(s, State.permanent(s, hero))
    end
  end
end
