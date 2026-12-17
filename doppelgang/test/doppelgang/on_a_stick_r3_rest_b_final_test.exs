defmodule Doppelgang.OnAStickR3RestBFinalTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp tapped?(s, id), do: State.permanent(s, id).tapped

  describe "choosing how many as it resolves (Myr Battlesphere)" do
    test "taps the Myr chosen; +X/+0 and X damage to the defending player" do
      {s, first, second} = start()
      {sphere, s} = put(s, first, "Myr Battlesphere")
      {a, s} = put(s, first, "Myr Battlesphere")
      {b, s} = put(s, first, "Myr Battlesphere")
      s = to_attacks(s)
      s = s |> act!({:attack, sphere}) |> act!(:done)
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      s = act!(s, :yes)
      assert decision(s).kind == :choose_each
      # The attacking Battlesphere is tapped already.
      assert options(s) == [{:choose, a}, {:choose, b}, :done]
      s = s |> act!({:choose, a}) |> act!({:choose, b})
      assert tapped?(s, a) and tapped?(s, b)
      assert life(s, second) == 18
      assert Doppelgang.Characteristics.power(s, State.permanent(s, sphere)) == 6
    end
  end

  describe "an opponent's optional action (Reservoir Kraken)" do
    defp kraken_combat do
      {s, first, second} = start()
      {kraken, s} = put(s, first, "Reservoir Kraken")
      {bear, s} = put(s, second, "Grizzly Bears")
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      # The first combat of the game, on the Kraken's controller's turn.
      assert s.step == :beginning_of_combat and s.active == first
      {s, first, second, kraken, bear}
    end

    test "at each combat, the opponent may tap a creature: the Kraken taps, its controller gets a Fish" do
      {s, first, second, kraken, bear} = kraken_combat()
      assert %{kind: :may, player: ^second} = decision(s)
      s = act!(s, :yes)
      assert %{kind: :choose_each, player: ^second} = decision(s)
      s = act!(s, {:choose, bear})
      assert tapped?(s, bear) and tapped?(s, kraken)
      assert [%{controller: ^first}] = Enum.filter(s.battlefield, &(&1.card.name == "Fish"))
    end

    test "declining leaves it untapped" do
      {s, _first, _second, kraken, _bear} = kraken_combat()
      s = act!(s, :no)
      refute tapped?(s, kraken)
    end
  end

  describe "{2/G} and converge (Wildgrowth Archaic)" do
    defp main(s, p),
      do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

    test "{2/G} is paid with {G} or {2}; it enters with a counter for each colour spent" do
      {s, first, _} = start()
      s = s |> lands(first, "Forest", 1) |> lands(first, "Mountain", 2)
      {archaic, s} = give(s, first, "Wildgrowth Archaic")
      assert Doppelgang.Card.mana_value(Doppelgang.Card.get("Wildgrowth Archaic")) == 4
      s = s |> main(first) |> cast(archaic) |> resolve()
      [o] = Enum.filter(s.battlefield, &(&1.card.name == "Wildgrowth Archaic"))
      assert o.counters == %{p1p1: 2}
    end

    test "a creature spell cast enters with a counter for each colour spent on it" do
      {s, first, _} = start()
      {_archaic, s} = put(s, first, "Wildgrowth Archaic", counters: %{p1p1: 1})
      s = s |> lands(first, "Forest", 1) |> lands(first, "Mountain", 1)
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> main(first) |> cast(bears) |> resolve()
      [o] = Enum.filter(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      assert o.counters == %{p1p1: 2}
    end
  end

  describe "Summon Sagas" do
    defp to_chapter_two(name) do
      {s, first, second} = start()
      {saga, s} = put(s, first, name, counters: %{lore: 1})
      # Its controller's first precombat main phase: the second lore counter.
      s = pass_until(s, &(&1.turn == 1 and &1.step == :main1 and &1.stack != []))
      s = resolve(s)
      {s, first, second, saga}
    end

    defp cast_bears(s, p) do
      s = lands(s, p, "Forest", 2)
      {bears, s} = give(s, p, "Grizzly Bears")
      s = s |> cast(bears) |> resolve()
      {s, s.battlefield |> Enum.filter(&(&1.card.name == "Grizzly Bears")) |> List.last()}
    end

    test "Fenrir II: the next creature spell this turn enters with a +1/+1 counter, only the next" do
      {s, first, _second, _saga} = to_chapter_two("Summon: Fenrir")
      {s, bears} = cast_bears(s, first)
      assert bears.counters == %{p1p1: 1}
      {_s, bears} = cast_bears(s, first)
      assert bears.counters == %{}
    end

    test "Fenrir III: draws if you control the creature with the greatest power" do
      {s, first, second} = start()
      {_saga, s} = put(s, first, "Summon: Fenrir", counters: %{lore: 2})
      {_bear, s} = put(s, second, "Grizzly Bears")
      hand = length(State.player(s, first).hand)
      s = pass_until(s, &(&1.turn == 1 and &1.step == :main1 and &1.stack != [])) |> resolve()
      # Fenrir (3 power) is the greatest.
      assert length(State.player(s, first).hand) == hand + 1
    end

    test "Brynhildr II: the next creature spell this turn gains haste" do
      {s, first, _second, _saga} = to_chapter_two("Summon: Brynhildr")
      {s, bears} = cast_bears(s, first)
      assert Doppelgang.Characteristics.has?(s, bears, :haste)
    end

    test "Brynhildr I: the exiled card may be played during turns it gets a lore counter" do
      {s, first, _second} = start()
      s = lands(s, first, "Mountain", 2)
      {saga, s} = give(s, first, "Summon: Brynhildr")
      s = s |> pass_until(at(1, :main1)) |> State.update_player(first, &%{&1 | lands_played: 0})
      s = s |> cast(saga) |> resolve() |> resolve()
      [exiled] = State.player(s, first).exile
      assert {:play_exiled_land, exiled.id} in options(s)
      s = pass_until(s, at(2, :main1))
      refute {:play_exiled_land, exiled.id} in Doppelgang.Casting.exiled_lands(s, first)
      s = pass_until(s, &(&1.turn == 3 and &1.step == :main1 and &1.stack != [])) |> resolve()
      assert {:play_exiled_land, exiled.id} in options(s)
    end
  end

  describe "a reflexive trigger on a discard (Summon: Kujata III)" do
    test "deals damage equal to the discarded card's mana value to each opponent" do
      {s, first, second} = start()
      {_saga, s} = put(s, first, "Summon: Kujata", counters: %{lore: 2})
      {bears, s} = give(s, first, "Grizzly Bears")
      s = pass_until(s, &(&1.turn == 1 and &1.step == :main1 and &1.stack != [])) |> resolve()
      assert decision(s).kind == :discard
      s = s |> act!({:discard, bears}) |> resolve()
      assert life(s, second) == 18
    end
  end

  describe "Summon: Leviathan" do
    test "I returns each creature that isn't a Kraken, Leviathan, Merfolk, Octopus, or Serpent" do
      {s, first, second} = start()
      {saga, s} = give(s, first, "Summon: Leviathan")
      s = lands(s, first, "Island", 6)
      {bear, s} = put(s, second, "Grizzly Bears")
      {kraken, s} = put(s, second, "Reservoir Kraken")
      s = s |> pass_until(at(1, :main1)) |> cast(saga) |> resolve() |> resolve()
      refute on_battlefield?(s, bear)
      assert on_battlefield?(s, kraken)
      assert Enum.any?(s.battlefield, &(&1.card.name == "Summon: Leviathan"))
    end

    test "II: until end of turn, whenever a Kraken attacks, draw a card" do
      {s, first, _second} = start()
      {_saga, s} = put(s, first, "Summon: Leviathan", counters: %{lore: 1})
      {kraken, s} = put(s, first, "Reservoir Kraken")
      s = pass_until(s, &(&1.turn == 1 and &1.step == :main1 and &1.stack != [])) |> resolve()
      hand = length(State.player(s, first).hand)
      s = pass_until(s, &(&1.step == :declare_attackers and &1.pending != nil))
      s = s |> act!({:attack, kraken}) |> act!(:done)
      s = pass_until(s, &(&1.stack != [])) |> resolve()
      assert length(State.player(s, first).hand) == hand + 1
    end
  end

  describe "Zack Fair" do
    test "moves its counters and its Equipment to the target" do
      {s, first, _second} = start()
      {zack, s} = put(s, first, "Zack Fair", counters: %{p1p1: 1})
      {bears, s} = put(s, first, "Grizzly Bears")
      {sword, s} = put(s, first, "Bonesplitter", attached_to: zack)
      s = lands(s, first, "Plains", 1)
      s = s |> pass_until(at(1, :main1))
      s = s |> act!({:activate, zack, 0}) |> act!({:target, {:permanent, bears}}) |> pay()
      s = s |> resolve() |> act!({:choose, sword})
      refute on_battlefield?(s, zack)
      bear = State.permanent(s, bears)
      assert bear.counters == %{p1p1: 1}
      assert State.permanent(s, sword).attached_to == bears
      assert Doppelgang.Characteristics.has?(s, bear, :indestructible)
    end
  end

  describe "Tishana's Tidebinder" do
    test "counters a triggered ability; its creature loses all abilities while the Tidebinder stays" do
      {s, first, _second} = start()
      s = s |> lands(first, "Forest", 2) |> lands(first, "Island", 3)
      {visionary, s} = give(s, first, "Elvish Visionary")
      {binder, s} = give(s, first, "Tishana's Tidebinder")
      s = s |> pass_until(at(1, :main1)) |> cast(visionary) |> act!(:pass) |> act!(:pass)
      [%{ability: %{}} = trigger] = s.stack
      hand = length(State.player(s, first).hand)
      s = cast(s, binder) |> act!(:pass) |> act!(:pass)
      s = s |> act!({:target, {:spell, trigger.id}}) |> resolve()
      assert s.stack == []
      assert length(State.player(s, first).hand) == hand - 1
      [v] = Enum.filter(s.battlefield, &(&1.card.name == "Elvish Visionary"))
      assert Doppelgang.Characteristics.triggers(s, v) == []
      [b] = Enum.filter(s.battlefield, &(&1.card.name == "Tishana's Tidebinder"))
      s = State.destroy(s, b)
      assert Doppelgang.Characteristics.triggers(s, v) != []
    end
  end

  describe "Overlord of the Hauntwoods" do
    test "creates a tapped land token named Everywhere that is every basic land type" do
      {s, first, _second} = start()
      s = lands(s, first, "Forest", 5)
      {overlord, s} = give(s, first, "Overlord of the Hauntwoods")
      s = s |> pass_until(at(1, :main1)) |> cast(overlord) |> resolve() |> resolve()
      [everywhere] = Enum.filter(s.battlefield, &(&1.card.name == "Everywhere"))
      assert everywhere.tapped and everywhere.token
      assert Doppelgang.Card.land?(everywhere.card)
      assert everywhere.card.subtypes == [:plains, :island, :swamp, :mountain, :forest]
      added = for a <- Doppelgang.Characteristics.abilities(s, everywhere), do: a[:add]
      assert length(Enum.uniq(added)) == 5
    end
  end

  describe "Sephiroth, Fabled SOLDIER" do
    # Destroys a creature and resolves what it triggered, choosing the first target.
    defp kill(s, id) do
      s =
        s
        |> State.destroy(State.permanent(s, id))
        |> pass_until(&(&1.stack != [] or &1.pending != nil))

      settle(s)
    end

    defp settle(s) do
      cond do
        s.pending != nil and decision(s).kind == :target -> s |> act!(hd(options(s))) |> settle()
        s.stack != [] -> s |> act!(:pass) |> settle()
        true -> s
      end
    end

    test "transforms the fourth time its ability resolves in a turn, and its emblem stays" do
      {s, first, second} = start()
      {sephiroth, s} = put(s, first, "Sephiroth, Fabled SOLDIER")

      {bears, s} =
        Enum.map_reduce(1..5, s, fn _, s ->
          {id, s} = put(s, second, "Grizzly Bears")
          {id, s}
        end)

      s = pass_until(s, at(1, :main1))
      [b1, b2, b3, b4, b5] = bears
      s = s |> kill(b1) |> kill(b2) |> kill(b3)
      assert State.permanent(s, sephiroth).card.name == "Sephiroth, Fabled SOLDIER"
      s = kill(s, b4)
      assert State.permanent(s, sephiroth).card.name == "Sephiroth, One-Winged Angel"
      assert life(s, second) == 16
      # The emblem's ability: whenever a creature dies.
      s =
        s
        |> State.destroy(State.permanent(s, sephiroth))
        |> pass_until(&(&1.stack != [] or &1.pending != nil))
        |> settle()

      assert life(s, second) == 15
      s = kill(s, b5)
      assert life(s, second) == 14
      assert life(s, first) == 26
    end
  end

  describe "Spectral Adversary: paying any number of times, phasing" do
    test "pays twice: two counters, and up to two other targets phase out until their controller's untap step" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 6)
      {bears, s} = put(s, second, "Grizzly Bears")
      {adversary, s} = give(s, first, "Spectral Adversary")
      s = s |> pass_until(at(1, :main1)) |> cast(adversary) |> resolve() |> resolve()
      s = act!(s, :yes)
      assert decision(s).kind == :pay_times
      assert options(s) == [{:times, 2}, {:times, 1}]
      s = s |> act!({:times, 2}) |> pay()
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      [o] = Enum.filter(s.battlefield, &(&1.card.name == "Spectral Adversary"))
      assert o.counters == %{p1p1: 2}
      refute on_battlefield?(s, bears)
      s = pass_until(s, &(&1.turn == 2 and &1.step == :upkeep))
      assert on_battlefield?(s, bears)
    end

    test "declining pays nothing and nothing phases out" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 4)
      {bears, s} = put(s, second, "Grizzly Bears")
      {adversary, s} = give(s, first, "Spectral Adversary")
      s = s |> pass_until(at(1, :main1)) |> cast(adversary) |> resolve() |> resolve()
      s = s |> act!(:no) |> resolve()
      assert on_battlefield?(s, bears)
    end
  end
end
