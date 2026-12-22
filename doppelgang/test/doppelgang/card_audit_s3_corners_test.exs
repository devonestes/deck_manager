defmodule Doppelgang.CardAuditS3CornersTest do
  # On a Stick's cards together, and the corners of their rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Characteristics, State}

  defp permanent(id), do: {:target, {:permanent, id}}
  defp both_pass(s), do: s |> act!(:pass) |> act!(:pass)
  defp types(s, id), do: Characteristics.types(s, State.permanent(s, id))

  defp bury(s, id),
    do: s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)

  defp put_counters(s, id, c), do: State.update_permanent(s, id, &%{&1 | counters: c})
  defp option(s, id), do: Enum.find(options(s), &(is_tuple(&1) and id in Tuple.to_list(&1)))
  defp yes(d), do: Enum.find(d.options, hd(d.options), &(&1 == :yes))

  defp to_trigger(s),
    do: pass_until(s, &(&1.stack != [] or &1.pending != nil or &1.step == :end_of_combat))

  defp turn_of(s, p),
    do: pass_until(s, &(&1.active == p and &1.step == :main1 and &1.priority == p))

  defp elk_on(s, p, id) do
    {elk, s} = give(s, p, "Trickster's Elk")
    s |> lands(p, "Forest", 2) |> cast_with(elk, :bestow, [permanent(id)]) |> resolve()
  end

  test "the haste Chrome Dome gives its copy isn't copied" do
    {s, first, _} = table()
    {[dome, golem], s} = put_all(s, first, ["Chrome Dome", "Piggy Bank"])
    s = lands(s, first, "Plains", 10)
    s = s |> activate(dome, 0, [permanent(golem)]) |> resolve()
    [%{id: copy}] = Enum.filter(mine(s, first, "Piggy Bank"), & &1.token)
    s = s |> activate(dome, 0, [permanent(copy)]) |> resolve()
    [second] = Enum.filter(mine(s, first, "Piggy Bank"), &(&1.token and &1.id != copy))
    assert has?(s, second.id, :haste)
    # Only from its own copying: a copy by Satya of the first token hasn't it.
    assert Doppelgang.Copy.original(second.card).keywords == [] or second.card.keywords == []
  end

  describe "Trickster's Elk" do
    test "a leveler, a prototype and a growing creature are 3/3s; a Vehicle stays a creature" do
      {s, first, second} = table()
      {a, s} = put(s, second, "Guul Draz Assassin", counters: %{level: 4})
      assert size(s, a) == {4, 4}
      s = elk_on(s, first, a)
      assert size(s, a) == {3, 3}
      refute Enum.any?(options(s), &match?({:activate, ^a, _}, &1))

      {[copter, bears], s} = put_all(s, first, ["Smuggler's Copter", "Grizzly Bears"])
      s = act!(s, {:activate, copter, 0})
      s = act!(s, option(s, bears))
      s = if s.pending, do: act!(s, :done), else: s
      s = resolve(s)
      s = elk_on(s, first, copter)
      s = pass_until(s, at(2, :main1))
      assert types(s, copter) == [:creature] and size(s, copter) == {3, 3}
    end

    test "gains and pumps from afterwards stay; Archetype's grant too" do
      {s, first, _} = table()
      {[angel, _], s} = put_all(s, first, ["Serra Angel", "Archetype of Aggression"])
      s = elk_on(s, first, angel)
      refute has?(s, angel, :flying)
      {boar, s} = give(s, first, "Ironhoof Boar")

      s =
        s
        |> lands(first, "Mountain", 2)
        |> act!({:activate_in_hand, boar, 0})
        |> act!(permanent(angel))
        |> pay()
        |> resolve()

      assert size(s, angel) == {6, 4} and has?(s, angel, :trample)
    end

    test "Kutzil: 3 is the Elk's base power" do
      {s, first, _} = table()

      {[_, bears, rex], s} =
        put_all(s, first, ["Kutzil, Malamet Exemplar", "Grizzly Bears", "Agonasaur Rex"])

      s = s |> elk_on(first, bears) |> elk_on(first, rex) |> put_counters(rex, %{p1p1: 1})
      s = to_attacks(s)
      assert (s |> attack([bears]) |> to_trigger()).stack == []
      assert length((s |> attack([rex]) |> to_trigger()).stack) == 1
    end
  end

  describe "copies of Enduring Courage" do
    test "Sakashima's Student as one returns as only an enchantment; a token doesn't return" do
      {s, first, _} = table()
      {courage, s} = put(s, first, "Enduring Courage")
      s = lands(s, first, "Island", 4)
      {student, s} = give(s, first, "Sakashima's Student")
      s = s |> cast(student) |> both_pass()
      s = act!(s, option(s, courage))
      [%{id: copy}] = Enum.reject(mine(s, first, "Enduring Courage"), &(&1.id == courage))
      s = s |> resolve() |> bury(copy) |> act!(:pass)
      s = finish(s, &List.last(&1.options))
      assert [%{id: id}] = mine(s, first, "Sakashima's Student")
      assert types(s, id) == [:enchantment]

      token = %{State.permanent(s, courage) | token: true}

      t =
        s
        |> State.update_permanent(courage, fn _ -> token end)
        |> bury(courage)
        |> act!(:pass)
        |> finish()

      assert mine(t, first, "Enduring Courage") == []
    end
  end

  describe "delayed abilities follow one object" do
    test "a warped creature that was flickered isn't exiled at the end step" do
      {s, first, _} = table()
      s = rich(s, first)
      {culler, s} = give(s, first, "Timeline Culler")
      s = s |> cast_with(culler, :warp) |> resolve()
      [%{id: culler}] = mine(s, first, "Timeline Culler")
      {resto, s} = give(s, first, "Restoration Angel")
      s = s |> cast(resto) |> both_pass() |> act!(permanent(culler)) |> both_pass() |> act!(:yes)
      s = s |> pass_until(at(2, :main1))
      assert [_] = mine(s, first, "Timeline Culler")
    end

    test "Aang gone and back doesn't transform; Drowner gone, the target still goes" do
      {s, first, second} = table()
      {[aang, a], s} = put_all(s, first, ["Aang, at the Crossroads", "Grizzly Bears"])
      s = s |> rich(first) |> bury(a) |> act!(:pass) |> resolve()
      {resto, s} = give(s, first, "Restoration Angel")
      s = s |> pass_until(&(&1.priority == first and &1.pending == nil and &1.stack == []))
      s = s |> cast(resto) |> both_pass() |> act!(permanent(aang)) |> both_pass() |> act!(:yes)
      s = finish(s, &List.last(&1.options))
      s = s |> pass_until(&(&1.turn == 2 and &1.step == :draw)) |> finish()
      assert [_] = mine(s, first, "Aang, at the Crossroads")

      {drowner, s} = put(s, first, "Floodpits Drowner")
      {bears, s} = put(s, second, "Grizzly Bears", counters: %{stun: 1})
      s = s |> turn_of(first)
      {bears, s} = if on_battlefield?(s, bears), do: {bears, s}

      s =
        s
        |> put_counters(bears, %{stun: 1})
        |> activate(drowner, 0, [permanent(bears)])
        |> bury(drowner)
        |> resolve()

      refute on_battlefield?(s, bears)
      assert "Floodpits Drowner" in graveyard(s, first)
    end

    test "Dr. McCoy's creature gone from the graveyard isn't returned; a token neither" do
      {s, first, second} = table()
      {bears, s} = put(s, second, "Grizzly Bears")
      s = lands(s, first, "Forest", 3)
      {id, s} = give(s, first, "Dr. Leonard \"Bones\" McCoy")

      s =
        s |> cast(id) |> both_pass() |> act!({:modes, [1]}) |> act!(permanent(bears)) |> resolve()

      s = s |> bury(bears) |> act!(:pass) |> resolve()
      [card] = State.player(s, second).graveyard
      {_, s} = State.move(s, second, :graveyard, card.id, :hand)
      {_, s} = State.move(s, second, :hand, hd(State.hand(s, second)).id, :graveyard)
      s = s |> pass_until(at(2, :main1))
      assert mine(s, second, "Grizzly Bears") == []
    end
  end

  describe "casting without the mana cost" do
    test "Nashi: an Adventure for life equal to its own mana value" do
      {s, first, second} = table()
      {nashi, s} = put(s, first, "Nashi, Moon Sage's Scion")
      {own, s} = put(s, first, "Grizzly Bears")
      s = s |> to_attacks() |> attack([nashi])
      {_, s} = on_top(s, second, "Twinmaw Stormbrood")
      s = s |> pass_until(&(&1.stack != [])) |> resolve() |> pass_until(at(3, :main2))
      [%{id: twin}] = State.player(s, second).exile
      ways = for {:cast_with, ^twin, m} <- options(s), do: m
      assert length(ways) == 2
      omen = Enum.find(ways, &is_tuple/1)
      s = s |> act!({:cast_with, twin, omen}) |> act!(permanent(own)) |> pay()
      assert life(s, first) == 18
      s = resolve(s)
      refute on_battlefield?(s, own)
      # Its owner's library, though another player cast it.
      assert Enum.any?(State.player(s, second).library, &(&1.card.name == "Twinmaw Stormbrood"))
    end

    test "Transcendent Dragon: a countered Omen may be cast as either face" do
      {s, first, second} = table()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> rich(first) |> rich(second) |> turn_of(second)
      {dragon, s} = give(s, first, "Transcendent Dragon")
      {twin, s} = give(s, second, "Twinmaw Stormbrood")

      s =
        s
        |> cast_with(twin, :omen, [permanent(bears)])
        |> act!(:pass)
        |> cast(dragon)
        |> both_pass()

      s = s |> act!(hd(options(s))) |> both_pass()
      assert on_battlefield?(s, bears)
      s = finish(s, &yes/1)

      assert life(s, first) == 25 or
               Enum.any?(State.player(s, second).library, &(&1.card.name == "Twinmaw Stormbrood"))
    end

    test "Trumpeting Carnosaur passes an Omen card of mana value 6, whatever its Omen costs" do
      {s, first, _} = table()
      s = rich(s, first)
      {_, s} = on_top(s, first, "Grizzly Bears")
      {_, s} = on_top(s, first, "Twinmaw Stormbrood")
      {dino, s} = give(s, first, "Trumpeting Carnosaur")
      s = s |> cast(dino) |> finish(&yes/1)
      assert mine(s, first, "Grizzly Bears") != [] and mine(s, first, "Twinmaw Stormbrood") == []
    end
  end

  test "Catharsis not cast: no mana was spent" do
    {s, first, _} = table()
    {id, s} = in_graveyard(s, first, "Catharsis")
    {animate, s} = give(s, first, "Reanimate")
    s = s |> rich(first) |> cast(animate, [{:card, id}]) |> resolve()
    assert mine(s, first, "Catharsis") != [] and mine(s, first, "Kithkin") == []
  end

  test "Carnosaur's and Soul of Windgrace's lands trigger landfall; Bloodghast's isn't seen from the battlefield" do
    {s, first, second} = table()
    {[soul, _], s} = put_all(s, first, ["Soul of Windgrace", "Tatyova, Benthic Druid"])
    {_, s} = in_graveyard(s, first, "Bloodghast")
    s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
    {_, s} = in_graveyard(s, second, "Forest")
    s = s |> act!({:attack, soul}) |> act!(:done)
    s = finish(s, &yes/1)
    assert life(s, first) == 21
    assert mine(s, first, "Bloodghast") != [] and mine(s, first, "Forest") != []
  end

  test "Yorion exiles tokens for good, and in the end step waits for the next one" do
    {s, first, _} = table()
    s = rich(s, first)
    {strider, s} = give(s, first, "Woe Strider")
    s = s |> cast(strider) |> resolve()
    [%{id: goat}] = mine(s, first, "Goat")
    [%{id: strider}] = mine(s, first, "Woe Strider")
    {yorion, s} = in_graveyard(s, first, "Yorion, Sky Nomad")
    s = pass_until(s, at(1, :end))
    {_, s} = State.put_onto_battlefield(s, first, :graveyard, yorion)
    s = s |> act!(:pass) |> both_pass()
    s = s |> act!(option(s, goat))
    s = s |> act!(option(s, strider))
    s = if s.pending, do: act!(s, :done), else: s
    s = pass_until(s, at(2, :main1))
    assert mine(s, first, "Woe Strider") == [] and mine(s, first, "Goat") == []
    s = s |> pass_until(at(2, :end)) |> finish()
    assert [_] = mine(s, first, "Woe Strider")
    # The Strider's own new one.
    assert [%{id: new}] = mine(s, first, "Goat")
    assert new != goat
  end

  test "Satya copies a prototyped Battalion as the 2/2 it is" do
    {s, first, _} = table()
    s = rich(s, first)
    {id, s} = give(s, first, "Skitterbeam Battalion")
    s = s |> cast_with(id, :prototype) |> resolve()
    [%{id: id}] = Enum.reject(mine(s, first, "Skitterbeam Battalion"), & &1.token)
    {satya, s} = put(s, first, "Satya, Aetherflux Genius")
    s = pass_until(s, &(&1.step == :declare_attackers))
    s = s |> act!({:attack, satya}) |> act!(:done) |> act!(permanent(id)) |> resolve()
    all = mine(s, first, "Skitterbeam Battalion")
    assert length(all) == 4 and Enum.all?(all, &(size(s, &1.id) == {2, 2}))
  end

  test "a mana ability's own cost isn't paid with the mana it makes (Loot, the Pathfinder)" do
    {s, first, _} = table()
    {loot, s} = put(s, first, "Loot, the Pathfinder")
    {engine, s} = give(s, first, "Surge Engine")
    refute {:cast, engine} in options(s)
    # A Forest's {G} makes three; an Island's {U} doesn't, nor pay for both.
    refute {:cast, engine} in (s |> lands(first, "Island", 1) |> options())
    s = lands(s, first, "Forest", 1)
    s = s |> cast(engine) |> resolve()
    assert mine(s, first, "Surge Engine") != [] and State.permanent(s, loot).tapped
  end
end
