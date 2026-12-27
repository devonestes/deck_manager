defmodule Doppelgang.SetMh3Test do
  @moduledoc "Modern Horizons 3: the rules its cards brought, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Characteristics, State}

  defp energy(s, p), do: State.player(s, p).energy
  defp with_energy(s, p, n), do: State.update_player(s, p, &%{&1 | energy: n})

  # The lands all tapped, with exactly this mana to pay with.
  defp only_mana(s, me, mana) do
    lands = for o <- s.battlefield, :land in o.card.types, do: o.id
    lands |> Enum.reduce(s, &tapped(&2, &1)) |> State.update_player(me, &%{&1 | mana: mana})
  end

  defp buried(s, me, names),
    do: Enum.reduce(names, s, fn name, s -> s |> in_graveyard(me, name) |> elem(1) end)

  defp draws(s, me, n), do: Enum.reduce(1..n, s, fn _, s -> State.draw(s, me) end)

  describe "energy (107.14)" do
    test "any amount is paid, and counts" do
      {s, me, them, _} = ready()
      s = s |> with_energy(me, 1)
      {bear, s} = put(s, them, "Grizzly Bears")
      {dread, s} = put(s, them, "Colossal Dreadmaw")
      # {X} is 4: five energy, two of which are paid.
      s = play(s, me, "Wrath of the Skies", [{:x, 4}, {:energy, 2}])
      assert energy(s, me) == 3
      refute on_battlefield?(s, bear)
      assert on_battlefield?(s, dread)
    end

    test "Suppression Ray stuns as many of those tapped" do
      {s, me, them, _} = ready()
      s = with_energy(s, me, 3)
      {ids, s} = put_all(s, them, ["Grizzly Bears", "Grizzly Bears", "Grizzly Bears"])
      s = play(s, me, "Suppression Ray", [at_player(them), {:energy, 2}])
      assert energy(s, me) == 1
      assert Enum.all?(ids, &State.permanent(s, &1).tapped)
      assert Enum.count(ids, &(counters(s, &1, :stun) == 1)) == 2
    end

    test "Aether Revolt deals as much as was got" do
      {s, me, them, [_]} = ready(["Aether Revolt"])
      s = play(s, me, "Tune the Narrative", [at_player(them)])
      assert life(s, them) == 18
    end

    test "Izzet Generatorium gives one more, and asks for four paid" do
      {s, me, them, [generatorium]} = ready(["Izzet Generatorium"])
      draw = {:activate, generatorium, 0}
      s = play(s, me, "Tune the Narrative")
      assert energy(s, me) == 3
      s = with_energy(s, me, 6)
      refute draw in options(s)
      {bolt, s} = give(s, me, "Reiterating Bolt")
      {bear, s} = put(s, them, "Colossal Dreadmaw")
      s = s |> act!({:cast, bolt}) |> choosing([{:replicate, 2}, at_permanent(bear)])
      # Replicated twice for six: three bolts.
      assert energy(s, me) == 0
      refute on_battlefield?(s, bear)
      assert draw in options(s)
    end

    test "X is chosen for a cost of X energy" do
      {s, me, _, [nightmare, bear]} = ready(["Chthonian Nightmare", "Grizzly Bears"], 0)
      {_, s} = in_graveyard(s, me, "Cloudkin Seer")
      refute {:activate, nightmare, 0} in options(with_energy(s, me, 2))
      s = with_energy(s, me, 4)
      s = s |> act!({:activate, nightmare, 0}) |> choosing()
      assert energy(s, me) == 1
      refute on_battlefield?(s, bear)
      assert [_] = mine(s, me, "Cloudkin Seer")
    end

    test "a cost to pay or suffer" do
      for {n, there} <- [{1, true}, {0, false}] do
        {s, me, _, [prison]} = ready(["Static Prison"])
        s = s |> with_energy(me, n) |> next_turn(me)
        assert on_battlefield?(s, prison) == there
        assert energy(s, me) == 0
      end
    end

    test "Amped Raptor casts what it finds for its mana value in energy" do
      {s, me, them, _} = ready()
      {_, s} = on_top(s, me, "Shock")
      s = play(s, me, "Amped Raptor", [at_player(them)])
      assert life(s, them) == 18 and energy(s, me) == 1
    end

    test "Voltstorm Angel's modes are of the ability that paying makes" do
      {s, me, _, [angel, bear]} = ready(["Voltstorm Angel", "Grizzly Bears"])
      s = with_energy(s, me, 2)
      s = pass_until(s, &(&1.pending != nil))
      s = choosing(s)
      assert energy(s, me) == 0
      assert has?(s, angel, :lifelink) or size(s, bear) == {3, 3}
    end
  end

  describe "what was spent (601.2h)" do
    test "Drowner of Truth asks for {C}" do
      for {mana, n} <- [{%{C: 1, U: 6}, 2}, {%{U: 7}, 0}] do
        {s, me, _, _} = ready([], 0)
        s = play(only_mana(s, me, mana), me, "Drowner of Truth")
        assert length(tokens(s, me, :spawn)) == n
      end
    end

    test "Vexing Bauble counters what cost nothing" do
      {s, me, them, [_]} = ready(["Vexing Bauble"])
      s = play(s, me, "Ornithopter")
      assert mine(s, me, "Ornithopter") == []
      s = play(s, me, "Shock", [at_player(them)])
      assert life(s, them) == 18
    end
  end

  describe "keywords that are triggered abilities, given" do
    test "fabricate, evolve, mentor, prowess, annihilator" do
      {s, me, _, [_]} = ready(["Cayth, Famed Mechanist"])
      s = play(s, me, "Grizzly Bears")
      assert size(s, mine_now(s, me, "Grizzly Bears").id) == {3, 3}

      {s, me, _, [_]} = ready(["Propagator Drone"])
      s = play(s, me, "Muster the Departed")
      [spirit] = tokens(s, me, :spirit)
      s = play(s, me, "Grizzly Bears")
      assert counters(s, spirit.id, :p1p1) == 1

      {s, me, _, [wave]} = ready(["Triton Wavebreaker"])
      s = play(s, me, "Tune the Narrative")
      assert size(s, wave) == {2, 2}

      {s, me, them, [idol]} = ready(["Idol of False Gods"])
      s = with_counters(s, idol, :p1p1, 7)
      refute Characteristics.creature?(s, State.permanent(s, idol))
      s = with_counters(s, idol, :p1p1, 8)
      assert size(s, idol) == {8, 8}
      there = Enum.count(s.battlefield, &(&1.controller == them))
      {_, s} = put_all(s, them, ["Mind Stone", "Mind Stone", "Mind Stone"])
      s = hit(s, idol)
      assert life(s, them) == 12
      assert Enum.count(s.battlefield, &(&1.controller == them)) == there + 1
      assert me != them
    end
  end

  describe "costs" do
    test "for each card drawn, and each life lost" do
      {s, me, them, _} = ready([], 0)
      s = s |> draws(me, 2) |> only_mana(me, %{U: 2})
      {deem, s} = give(s, me, "Deem Inferior")
      {_, s} = put(s, them, "Mind Stone")
      assert {:cast, deem} in options(s)
      s = only_mana(s, me, %{U: 1})
      refute {:cast, deem} in options(s)

      {s, me, them, _} = ready([], 3)
      s = play(s, me, "Shock", [at_player(them)])
      s = only_mana(s, me, %{B: 5})
      {insight, s} = give(s, me, "Bloodsoaked Insight")
      assert {:cast, insight} in options(s)
    end

    test "Kami of Jealous Thirst: nothing after three draws" do
      {s, me, them, [kami]} = ready(["Kami of Jealous Thirst"], 0)
      s = only_mana(s, me, %{})
      refute {:activate, kami, 0} in options(s)
      s = draws(s, me, 3)
      s = s |> act!({:activate, kami, 0}) |> choosing()
      assert life(s, them) == 18
    end

    test "Urza's Incubator, for whoever casts them" do
      {s, me, them, [incubator]} = ready(["Urza's Incubator"], 0)
      s = State.update_permanent(s, incubator, &%{&1 | chosen_type: :bear})
      {bear, s} = give(s, me, "Grizzly Bears")
      s = only_mana(s, me, %{G: 1})
      refute {:cast, bear} in options(only_mana(s, me, %{U: 1}))
      assert {:cast, bear} in options(s)
      assert them != me
    end

    test "Archway of Innovation gives the next spell improvise, and no other" do
      {s, me, _, [archway | _]} =
        ready(["Archway of Innovation", "Mind Stone", "Mind Stone", "Mind Stone"], 3)

      s = s |> act!({:activate, archway, 1}) |> choosing()
      stones = for o <- mine(s, me, "Mind Stone"), do: o.id
      lands = for o <- s.battlefield, :land in o.card.types, do: o.id
      s = Enum.reduce(lands, s, &tapped(&2, &1))

      s =
        Enum.reduce(stones, s, fn id, s ->
          State.update_permanent(s, id, &%{&1 | summoning_sick: true})
        end)

      s = State.update_player(s, me, &%{&1 | mana: %{U: 1}})
      {spell, s} = give(s, me, "Divination")
      assert {:cast, spell} in options(s)
      s = s |> act!({:cast, spell}) |> choosing()
      assert length(State.hand(s, me)) == 2
      assert s.effects == []
    end
  end

  describe "seen in play" do
    test "Lethal Throwdown draws for the modified creature" do
      for {n, drawn} <- [{1, 1}, {0, 0}] do
        {s, me, them, [bear]} = ready(["Grizzly Bears"])
        s = if n > 0, do: with_counters(s, bear, :p1p1, n), else: s
        {theirs, s} = put(s, them, "Grizzly Bears")
        s = play(s, me, "Lethal Throwdown", [{:additional, 0}, at_permanent(theirs)])
        assert length(State.hand(s, me)) == drawn
      end
    end

    test "Lion Umbra goes instead of its creature (702.89)" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"])
      s = with_counters(s, bear, :p1p1, 1)
      s = play(s, me, "Lion Umbra", [at_permanent(bear)])
      assert size(s, bear) == {6, 6}
      s = play(s, me, "Murder", [at_permanent(bear)])
      assert on_battlefield?(s, bear)
      assert mine(s, me, "Lion Umbra") == []
    end

    test "Depth Defiler does both, kicked" do
      {s, me, them, _} = ready()
      {bear, s} = put(s, them, "Grizzly Bears")
      s = State.update_player(s, me, &%{&1 | mana: %{C: 6, U: 6}})
      s = play(s, me, "Depth Defiler", [:kick, at_permanent(bear), at_player(me)])
      refute on_battlefield?(s, bear)
      assert length(State.hand(s, me)) == 1
    end

    test "Expel the Unworthy: any creature, kicked" do
      {s, me, them, _} = ready()
      {dread, s} = put(s, them, "Colossal Dreadmaw")
      s = play(s, me, "Expel the Unworthy", [:kick, at_permanent(dread)])
      refute on_battlefield?(s, dread)
      assert life(s, them) == 26
    end

    test "Fangs of Kalonia, overloaded" do
      {s, me, _, [a, b]} = ready(["Grizzly Bears", "Grizzly Bears"])
      s = with_counters(s, b, :p1p1, 1)
      {id, s} = give(s, me, "Fangs of Kalonia")
      s = s |> act!({:cast_with, id, :overload}) |> choosing()
      assert {counters(s, a, :p1p1), counters(s, b, :p1p1)} == {2, 4}
    end

    test "Grist from the graveyard, and back again" do
      {s, me, _, [_]} = ready(["Grist, Voracious Larva"])
      {bear, s} = in_graveyard(s, me, "Grizzly Bears")
      s = play(s, me, "Persist", [{:target, {:card, bear}}])
      grist = mine_now(s, me, "Grist, the Plague Swarm")
      assert grist.counters == %{loyalty: 3}
      s = buried(s, me, ["Grizzly Bears", "Colossal Dreadmaw", "Shock"])
      s = with_counters(s, grist.id, :loyalty, 7)
      s = s |> act!({:activate, grist.id, 2}) |> choosing()

      assert Enum.sort(for o <- tokens(s, me, :insect), do: o.card.name) ==
               ["Colossal Dreadmaw", "Grizzly Bears"]
    end

    test "Grist isn't moved by a card from the hand" do
      {s, me, _, [grist]} = ready(["Grist, Voracious Larva"])
      s = play(s, me, "Grizzly Bears")
      assert on_battlefield?(s, grist)
    end

    test "Birthing Ritual turns a creature into one that costs one more" do
      {s, me, _, [_, bear]} = ready(["Birthing Ritual", "Grizzly Bears"])
      {_, s} = on_top(s, me, "Colossal Dreadmaw")
      {seer, s} = on_top(s, me, "Cloudkin Seer")
      s = to_end(s, [{:take, [seer]}])
      refute on_battlefield?(s, bear)
      assert mine(s, me, "Colossal Dreadmaw") == []
      assert [_] = mine(s, me, "Cloudkin Seer")
    end

    test "Charitable Levy goes with its third counter" do
      {s, me, them, [levy]} = ready(["Charitable Levy"], 9)
      s = play(s, me, "Shock", [at_player(them)])
      s = play(s, me, "Shock", [at_player(them)])
      assert counters(s, levy, :collection) == 2 and State.hand(s, me) == []
      s = play(s, me, "Shock", [at_player(them)])
      refute on_battlefield?(s, levy)
      assert length(State.hand(s, me)) == 1
    end

    test "Shilgengar makes as much Blood as an Angel was tough" do
      {s, me, _, [shilgengar, angel, bear, other]} =
        ready(["Shilgengar, Sire of Famine", "Serra Angel", "Grizzly Bears", "Grizzly Bears"])

      s = s |> act!({:activate, shilgengar, 0}) |> choosing([{:sacrifice, bear}])
      assert length(tokens(s, me, :blood)) == 1
      s = s |> act!({:activate, shilgengar, 0}) |> choosing([{:sacrifice, angel}])
      assert length(tokens(s, me, :blood)) == 5
      s = s |> act!({:activate, shilgengar, 0}) |> choosing([{:sacrifice, other}])
      s = s |> act!({:activate, shilgengar, 1}) |> choosing()
      assert :vampire in Characteristics.subtypes(s, mine_now(s, me, "Grizzly Bears"))
      assert mine_now(s, me, "Serra Angel").counters == %{finality: 1}
    end

    test "Ugin's Binding again, from the graveyard" do
      {s, me, them, _} = ready([], 6)
      {_, s} = in_graveyard(s, me, "Ugin's Binding")
      {bear, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Warped Tusker")
      refute on_battlefield?(s, bear)
      assert exiled(s, me) == ["Ugin's Binding"]
    end

    test "Ulamog: half a library, and counters for the greatest card exiled" do
      {s, me, them, _} = ready([], 6)
      n = length(State.player(s, them).library)
      s = play(s, me, "Ulamog, the Defiler", [at_player(them)])
      assert length(State.player(s, them).library) == div(n, 2)

      most =
        State.player(s, them).exile
        |> Enum.map(&Doppelgang.Card.mana_value(&1.card))
        |> Enum.max()

      assert counters(s, mine_now(s, me, "Ulamog, the Defiler").id, :p1p1) == most
    end

    test "The Necrobloom gives lands dredge" do
      {s, me, _, [_]} = ready(["The Necrobloom"])
      {forest, s} = in_graveyard(s, me, "Forest")
      {_, s} = in_graveyard(s, me, "Grizzly Bears")
      assert State.dredgeable(s, me) == [forest]
      s = State.dredge(s, me, forest)
      assert length(State.hand(s, me)) == 1 and length(graveyard(s, me)) == 3
    end

    test "Ral, Leyline Prodigy enters with more loyalty for what was cast" do
      {s, me, them, [_]} = ready(["Ral, Monsoon Mage"], 12)

      s =
        Enum.reduce(1..5, s, fn _, s ->
          if mine(s, me, "Ral, Leyline Prodigy") == [],
            do: play(s, me, "Shock", [at_player(them)]),
            else: s
        end)

      case mine(s, me, "Ral, Leyline Prodigy") do
        [ral] -> assert ral.counters.loyalty == 2 + div(20 - life(s, them), 2)
        # (Five flips lost.)
        [] -> assert life(s, me) == 15
      end
    end

    test "Orim's Chant: that player casts nothing this turn" do
      {s, me, them, _} = ready()
      {bear, s} = put(s, me, "Grizzly Bears")
      s = play(s, me, "Orim's Chant", [:no_kick, at_player(me)])
      {id, s} = give(s, me, "Shock")
      refute {:cast, id} in options(s)
      s = next_turn(s, me)
      assert {:cast, id} in options(rich(s, me))
      assert bear && them
    end

    test "Eladamri puts a creature in from either place" do
      {s, me, _, [eladamri, _, _]} =
        ready(["Eladamri, Korvecdal", "Grizzly Bears", "Grizzly Bears"])

      {dread, s} = on_top(s, me, "Colossal Dreadmaw")
      s = s |> act!({:activate, eladamri, 0}) |> choosing([{:take, [dread]}])
      assert [_] = mine(s, me, "Colossal Dreadmaw")
    end

    test "Wheel of Potential: your own exiled cards, for seven" do
      {s, me, them, _} = ready()
      s = with_energy(s, me, 4)
      {_, s} = give(s, me, "Shock")
      {_, s} = give(s, them, "Shock")
      s = play(s, me, "Wheel of Potential", [{:energy, 7}])
      assert length(State.hand(s, me)) == 7 and length(State.hand(s, them)) == 7
      shock = Enum.find(State.player(s, me).exile, &(&1.card.name == "Shock")).id
      theirs = Enum.find(State.player(s, them).exile, &(&1.card.name == "Shock")).id
      s = rich(s, me)
      playable = for o <- options(s), is_tuple(o), x <- Tuple.to_list(o), do: x
      assert shock in playable and theirs not in playable
    end

    test "Argent Dais asks for two attackers" do
      {s, _, _, [dais, a, b]} = ready(["Argent Dais", "Grizzly Bears", "Grizzly Bears"])
      assert counters(hit(s, a), dais, :oil) == 0
      assert counters(hit(s, [a, b]), dais, :oil) == 1
    end

    test "Kudo makes everything else a Bear" do
      {s, _, them, [_]} = ready(["Kudo, King Among Bears"])
      {dread, s} = put(s, them, "Colossal Dreadmaw")
      assert size(s, dread) == {2, 2}
      assert :bear in Characteristics.subtypes(s, State.permanent(s, dread))
    end

    test "Cranial Ram counts artifacts for power alone" do
      {s, me, _, [_, _]} = ready(["Mind Stone", "Mind Stone"])
      s = play(s, me, "Cranial Ram")
      [germ] = tokens(s, me, :germ)
      assert size(s, germ.id) == {3, 1}
    end

    test "the land on the back of a spell is played tapped" do
      {s, me, _, _} = ready([], 0)
      {id, s} = give(s, me, "Drowner of Truth")
      s = act!(s, {:play_land_back, id})
      assert mine_now(s, me, "Drowned Jungle").tapped
    end

    test "Thief of Existence keeps what it gained as it was cast" do
      {s, me, them, _} = ready([], 6)
      {stone, s} = put(s, them, "Mind Stone")
      s = State.update_player(s, me, &%{&1 | mana: %{C: 1, G: 2}})
      s = play(s, me, "Thief of Existence", [at_permanent(stone)])
      refute on_battlefield?(s, stone)

      s =
        play(s, me, "Murder", [
          at_permanent(mine_now(s, me, "Thief of Existence").id),
          at_player(them)
        ])

      assert length(State.hand(s, them)) == 1
    end

    test "Sorin asks for a white permanent besides himself and what he took" do
      for {also, n} <- [{[], 0}, {["Healer's Hawk"], 1}] do
        {s, me, them, [sorin | _]} = ready(["Sorin of House Markov" | also], 6)
        {hawk, s} = put(s, them, "Healer's Hawk")
        s = State.update_player(s, me, &%{&1 | life: 30})
        s = Enum.reduce(1..3, s, fn _, s -> play(s, me, "Glidedive Duo") end)
        s = onward(s, &(&1.step == :main2))
        sorin = mine_now(s, me, "Sorin, Ravenous Neonate") || flunk("not turned: #{sorin}")
        s = s |> with_counters(sorin.id, :loyalty, 7) |> act!({:activate, sorin.id, 2})
        s = choosing(s, [at_permanent(hawk)])
        assert State.permanent(s, hawk).controller == me
        assert counters(s, hawk, :lifelink) == n
      end
    end

    test "Kozilek's Command: X with no target for the modes not chosen" do
      {s, me, them, _} = ready([], 0)
      s = only_mana(s, me, %{C: 3})
      {id, s} = give(s, me, "Kozilek's Command")
      s = act!(s, {:cast, id})
      # There's no creature to exile.
      refute {:modes, [0, 2]} in options(s)
      s = act!(s, {:modes, [0, 1]})
      assert {:x, 1} in options(s)
      s = choosing(s, [{:x, 1}, at_player(me)])
      assert [_] = tokens(s, me, :spawn)
      assert length(State.hand(s, me)) == 1 and State.hand(s, them) == []
    end

    test "Imskir draws and loses half the artifacts, rounded down" do
      {s, me, _, _} = ready(List.duplicate("Mind Stone", 5), 4)
      s = play(s, me, "Imskir Iron-Eater")
      assert length(State.hand(s, me)) == 2 and life(s, me) == 18
    end

    test "Territory Culler takes a creature from the top" do
      {s, me, _, [_]} = ready(["Territory Culler"])
      {bear, s} = on_top(s, me, "Grizzly Bears")
      {forest, s} = give(s, me, "Forest")
      s = s |> act!({:play_land, forest}) |> choosing([{:take, [bear]}])
      assert hand(s, me) == ["Grizzly Bears"]
    end

    test "Disciple of Freyalise: life and cards for the power sacrificed" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"], 6)
      s = play(s, me, "Disciple of Freyalise", [{:sacrifice, bear}])
      assert life(s, me) == 22 and length(State.hand(s, me)) == 2
    end
  end
end
