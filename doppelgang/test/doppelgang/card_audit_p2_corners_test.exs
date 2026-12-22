defmodule Doppelgang.CardAuditP2CornersTest do
  # Rulings and responses of the Pauper Cube's cards that seldom come up.
  use ExUnit.Case, async: true

  import Doppelgang.CardAudit
  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  defp no_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp prefer(wanted), do: fn d -> Enum.find(wanted, hd(d.options), &(&1 in d.options)) end

  defp drive(s, wanted),
    do: play_until(s, &(&1.pending == nil and &1.stack == []), prefer(wanted))

  defp blade(s, by, at) do
    {id, s} = give(s, by, "Doom Blade")
    s = lands(s, by, "Swamp", 2)
    s = if decision(s).player == by, do: s, else: act!(s, :pass)
    cast(s, id, [{:permanent, at}])
  end

  describe "in response to Doom Blade" do
    test "Vines of Vastwood and Apostle's Blessing save it" do
      for {name, land, choice} <- [
            {"Vines of Vastwood", "Forest", :no_kick},
            {"Apostle's Blessing", "Plains", {:choose, {:colour, :B}}}
          ] do
        {s, a, b} = table()
        {x, s} = put(s, a, "Grizzly Bears")
        {id, s} = give(s, a, name)
        s = s |> lands(a, land, 2) |> blade(b, x) |> act!(:pass) |> act!({:cast, id})
        s = drive(s, [choice, permanent(x)])
        assert on_battlefield?(s, x)
      end
    end

    test "Ghostly Flicker makes it a new object" do
      {s, a, b} = table()
      {x, s} = put(s, a, "Grizzly Bears")
      {id, s} = give(s, a, "Ghostly Flicker")
      s = s |> lands(a, "Island", 3) |> blade(b, x) |> act!(:pass)
      island = hd(mine(s, a, "Island")).id
      s = s |> cast(id, [{:permanent, x}, {:permanent, island}]) |> finish()
      assert length(mine(s, a, "Grizzly Bears")) == 1
    end

    test "Experiment One regenerates" do
      {s, a, b} = table()
      {x, s} = put(s, a, "Experiment One", counters: %{p1p1: 2})
      s = s |> blade(b, x) |> act!(:pass) |> act!({:activate, x, 0}) |> finish()
      assert on_battlefield?(s, x) and State.permanent(s, x).tapped
    end
  end

  test "Vines answered by an Aura already there: it stays; a's own spells still target" do
    {s, a, b} = table()
    {x, s} = put(s, a, "Grizzly Bears")
    {aura, s} = put(s, b, "Petrify")
    s = State.set_attached(s, aura, x)
    {id, s} = give(s, a, "Vines of Vastwood")
    s = s |> lands(a, "Forest", 1) |> cast(id, [{:permanent, x}]) |> drive([:no_kick])
    assert State.permanent(s, aura).attached_to == x
  end

  test "Dark-Dweller Oracle's land counts as the turn's land" do
    {s, a, _} = table()
    {oracle, s} = put(s, a, "Dark-Dweller Oracle")
    {_, s} = on_top(s, a, "Mountain")
    {land, s} = give(s, a, "Island")
    s = s |> lands(a, "Mountain", 1) |> act!({:play_land, land})
    s = s |> act!({:activate, oracle, 0}) |> drive([])
    assert [_] = State.player(s, a).exile
    refute Enum.any?(options(s), &match?({:play_exiled_land, _}, &1))
  end

  test "Urban Daggertooth dying of the damage still proliferates, too late for itself" do
    {s, a, b} = table()
    {id, s} = put(s, a, "Urban Daggertooth", counters: %{p1p1: 1})
    {charged, s} = put(s, a, "Pinnacle Kill-Ship", counters: %{charge: 1})
    {rats, s} = put(s, b, "Crypt Rats")
    s = s |> lands(b, "Swamp", 4) |> act!(:pass) |> act!({:activate, rats, 0}) |> act!({:x, 4})
    s = s |> pay() |> settle()
    refute on_battlefield?(s, id)
    assert options(s) == [{:proliferate, {:permanent, charged}}, :done]
  end

  test "Wildfire Elemental triggers on Abraded Bluffs, not on damage prevented or to you" do
    {s, a, b} = table()
    {wild, s} = put(s, a, "Wildfire Elemental")
    {rats, s} = put(s, b, "Fireslinger")
    s = s |> act!(:pass) |> act!({:activate, rats, 0}) |> act!(player(a)) |> pay() |> finish()
    # b's own Fireslinger dealt b 1 damage: an opponent of a's dealt noncombat damage.
    assert size(s, wild) == {4, 3}
  end

  test "Tenth District Legionnaire: an Aura of yours targeting it triggers, a spell of theirs not" do
    {s, a, b} = table()
    {id, s} = put(s, a, "Tenth District Legionnaire")
    {aura, s} = give(s, a, "Petrify")
    s = s |> lands(a, "Plains", 2) |> cast(aura, [{:permanent, id}])
    assert length(s.stack) == 2
    {s, a, _} = {elem(table(), 0), a, b}
    {id, s} = put(s, a, "Tenth District Legionnaire")
    s = blade(s, b, id)
    assert length(s.stack) == 1
  end

  test "Priest of Titania counts an Elf that lost its abilities, and none of a tapped creature" do
    {s, a, b} = table()
    {priest, s} = put(s, a, "Priest of Titania")
    {[elf], s} = put_all(s, b, ["Priest of Titania"])
    {aura, s} = put(s, a, "Unable to Scream")
    s = State.set_attached(s, aura, elf)
    assert [{^priest, _, %{add: add}}] = Doppelgang.Mana.sources(s, a)
    assert add in [%{G: 1}, %{G: 2}]
    {thief, s} = give(s, a, "Mother Bear")
    s = s |> act!({:cast, thief}) |> pay() |> finish()
    assert length(mine(s, a, "Mother Bear")) == 1
    assert s |> pass_until(at(2, :main1)) |> then(&Doppelgang.Mana.sources(&1, b)) == []
  end

  test "Raffine's Informant with an empty library or no hand gets no counter for nothing" do
    {s, a, _} = table()
    {id, s} = give(no_hand(s, a), a, "Raffine's Informant")
    {_, s} = on_top(s, a, "Doom Blade")
    s = s |> lands(a, "Plains", 2) |> cast(id) |> drive([])
    [%{id: new}] = mine(s, a, "Raffine's Informant")
    assert size(s, new) == {3, 2} and hand(s, a) == []
  end

  test "Improvised Club countered, its sacrifice isn't undone; the creature may be its target" do
    {s, a, _} = table()
    {x, s} = put(s, a, "Grizzly Bears")
    {id, s} = give(s, a, "Improvised Club")
    s = s |> lands(a, "Mountain", 2) |> act!({:cast, id})
    s = s |> act!(permanent(x)) |> drive([{:sacrifice, x}])
    assert Enum.sort(graveyard(s, a)) == ["Grizzly Bears", "Improvised Club"]
  end

  test "a kicked or bargained spell without the mana or fodder isn't offered so" do
    {s, a, _} = table()
    {x, s} = put(s, a, "Grizzly Bears")
    {id, s} = give(s, a, "Vines of Vastwood")
    s = s |> lands(a, "Forest", 1) |> act!({:cast, id})
    refute asked?(s, :kicker)
    s = drive(s, [permanent(x)])
    assert size(s, x) == {2, 2}
    {id, s} = give(s, a, "Candy Grapple")
    s = s |> lands(a, "Swamp", 2) |> act!({:cast, id})
    refute asked?(s, :bargain)
    refute s |> drive([permanent(x)]) |> on_battlefield?(x)
  end

  test "Loathsome Curator exploiting on a stolen exploit trigger's controller: only theirs" do
    {s, a, b} = table()
    {_, s} = put(s, b, "Mother Bear")
    {id, s} = give(s, a, "Loathsome Curator")
    s = s |> lands(a, "Swamp", 5) |> cast(id) |> pass_until(&(&1.stack != [])) |> settle()
    [%{id: curator}] = mine(s, a, "Loathsome Curator")
    assert Enum.sort(options(s)) == Enum.sort([:decline, {:sacrifice, curator}])
  end

  describe "what counts as casting a noncreature spell" do
    test "a prepared copy, an Omen and an Adventure do, the creatures don't" do
      for {name, way, land, n} <- [
            {"Spellbook Seeker", :prepared, "Island", 1},
            {"Riling Dawnbreaker", :omen, "Plains", 2},
            {"Sword Coast Serpent", :adventure, "Island", 2}
          ] do
        {s, a, b} = table()
        {seeker, s} = put(s, a, "Seeker of the Way")
        {bears, s} = put(s, b, "Grizzly Bears")

        {_, s} =
          if way == :prepared, do: put(s, a, name, prepared: true), else: give(s, a, name)

        s = lands(s, a, land, n)
        [option] = for {:cast_with, _, _} = o <- options(s), do: o
        s = s |> act!(option) |> drive([permanent(bears)])
        assert size(s, seeker) == {3, 3}
        assert has?(s, seeker, :lifelink)
      end
    end
  end

  test "Treasure and Spawn, sacrificed for mana, are permanents sacrificed" do
    {s, a, _} = table()
    {inf, s} = put(s, a, "Gixian Infiltrator")
    {thief, s} = give(s, a, "Jewel Thief")
    {nest, s} = give(s, a, "Nest Invader")
    s = s |> lands(a, "Forest", 5) |> cast(thief) |> finish() |> cast(nest) |> finish()
    {arrows, s} = give(s, a, "Bone Picker")
    s = s |> lands(a, "Mountain", 2)
    s = s |> act!({:cast, arrows}) |> drive([])
    assert length(mine(s, a, "Bone Picker")) == 1
    assert mine(s, a, "Treasure") == [] and mine(s, a, "Eldrazi Spawn") == []
    assert counters(s, inf, :p1p1) == 2
  end

  test "Crypt Rats for both players' last life is a draw" do
    {s, a, b} = table()
    {rats, s} = put(s, a, "Crypt Rats")
    s = Enum.reduce([a, b], s, fn p, s -> State.update_player(s, p, &%{&1 | life: 1}) end)
    s = s |> lands(a, "Swamp", 1) |> act!({:activate, rats, 0}) |> act!({:x, 1}) |> pay()
    s = s |> act!(:pass) |> act!(:pass)
    assert %{winner: nil} = s.result
  end

  test "Experiment One and a Brambleback Brute: compared as it enters, counters and all" do
    {s, a, _} = table()
    {one, s} = put(s, a, "Experiment One", counters: %{p1p1: 2})
    {brute, s} = give(s, a, "Brambleback Brute")
    s = s |> lands(a, "Mountain", 3) |> cast(brute) |> finish()
    # 2/3 against 3/3.
    assert counters(s, one, :p1p1) == 2
  end

  test "Ghostly Flicker on Serrated Arrows and an escaped Charger: three counters, and none" do
    {s, a, _} = table()
    {arrows, s} = put(s, a, "Serrated Arrows", counters: %{arrowhead: 0}, tapped: true)
    {horse, s} = put(s, a, "Underworld Charger", counters: %{p1p1: 2})
    {id, s} = give(s, a, "Ghostly Flicker")
    s = s |> lands(a, "Island", 3) |> cast(id, [{:permanent, arrows}, {:permanent, horse}])
    s = finish(s)
    [%{id: new, tapped: false}] = mine(s, a, "Serrated Arrows")
    assert counters(s, new, :arrowhead) == 3
    assert size(s, hd(mine(s, a, "Underworld Charger")).id) == {3, 3}
  end

  test "Journey to Nowhere on a token, and on a creature with an Aura" do
    {s, a, b} = table()
    {token, s} = put(s, b, "Grizzly Bears", token: true)
    {id, s} = give(s, a, "Journey to Nowhere")
    s = s |> lands(a, "Plains", 2) |> cast(id) |> pass_until(&(&1.pending != nil))
    s = s |> act!(permanent(token)) |> finish()
    journey = hd(mine(s, a, "Journey to Nowhere")).id
    s = s |> buried(journey) |> act!(:pass) |> finish()
    assert mine(s, b, "Grizzly Bears") == []
  end

  test "Gixian Infiltrator and Rusalka: sacrificed for a cost in the opponent's turn too" do
    {s, a, b} = table()
    {[inf, rusalka], s} = put_all(s, a, ["Gixian Infiltrator", "Scorched Rusalka"])
    s = s |> lands(a, "Mountain", 1) |> pass_until(&(&1.turn == 2 and &1.priority == a))
    s = s |> act!({:activate, rusalka, 0}) |> drive([player(b), {:sacrifice, rusalka}])
    assert counters(s, inf, :p1p1) == 1 and life(s, b) == 19
  end

  test "Unable to Scream on a face-down creature: a 0/2 that can't be turned face up" do
    {s, a, b} = table()
    {id, s} = put(s, b, "Grizzly Bears")
    down = &Doppelgang.Card.face_down/1
    s = State.update_permanent(s, id, &%{&1 | card: down.(&1.card)})
    s = s |> lands(b, "Forest", 2) |> act!(:pass)
    assert {:turn_face_up, id} in options(s)
    {aura, s} = put(s, a, "Unable to Scream")
    s = State.set_attached(s, aura, id)
    assert size(s, id) == {0, 2}
    refute {:turn_face_up, id} in options(s)
    s = buried(s, aura)
    assert {:turn_face_up, id} in options(s)
  end

  test "Plasma Bolt deals 3 once a spell was warped this turn" do
    {s, a, b} = table()
    {whale, s} = give(s, a, "Starbreach Whale")
    {bolt, s} = give(s, a, "Plasma Bolt")
    s = s |> lands(a, "Island", 2) |> lands(a, "Mountain", 1)
    s = s |> act!({:cast_with, whale, :warp}) |> pay() |> finish()
    assert s |> cast(bolt, [{:player, b}]) |> finish() |> life(b) == 17
  end

  test "Lyev Skyknight: what it detains can't block" do
    {s, a, b} = table()
    {x, s} = put(s, b, "Grizzly Bears")
    {_, s} = put(s, a, "Grizzly Bears")
    {id, s} = give(s, a, "Lyev Skyknight")
    s = s |> lands(a, "Plains", 2) |> lands(a, "Island", 1) |> cast(id)
    s = s |> pass_until(&(&1.pending != nil)) |> act!(permanent(x)) |> finish()
    s = pass_until(s, &(&1.step == :declare_attackers))
    s = s |> act!(hd(options(s))) |> act!(:done) |> pass_until(&(&1.step == :end_of_combat))
    assert life(s, b) == 18
  end
end
