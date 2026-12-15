defmodule Doppelgang.CubeCardsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp ready(card, lands) do
    {s, first, second} = start()
    s = Enum.reduce(lands, s, fn {name, n}, s -> lands(s, first, name, n) end)
    {id, s} = give(s, first, card)
    {pass_until(s, at(1, :main1)), first, second, id}
  end

  defp cast_and_resolve(s, id), do: s |> cast(id) |> act!(:pass) |> act!(:pass)

  test "Liliana's Specter: each opponent discards a card, untargeted" do
    {s, first, second, specter} = ready("Liliana's Specter", [{"Swamp", 3}])
    before = length(State.hand(s, second))
    s = cast_and_resolve(s, specter)
    assert [%{ability: %{targets: []}}] = s.stack
    s = act!(s, :pass) |> act!(:pass)
    assert Doppelgang.decision(s).kind == :discard and Doppelgang.decision(s).player == second
    s = act!(s, hd(options(s)))
    assert length(State.hand(s, second)) == before - 1
    assert s.priority == first
  end

  test "Faithful Watchdog enters with three +1/+1 counters (614.1c)" do
    {s, _first, _, dog} = ready("Faithful Watchdog", [{"Forest", 1}, {"Plains", 1}])
    s = cast_and_resolve(s, dog)
    [watchdog] = for o <- s.battlefield, o.card.name == "Faithful Watchdog", do: o
    assert watchdog.counters == %{p1p1: 3}
    assert Characteristics.power(s, watchdog) == 3 and Characteristics.toughness(s, watchdog) == 3
  end

  test "Guttersnipe deals 2 to each opponent when its controller casts an instant or sorcery" do
    {s, first, second, bolt} = ready("Lightning Bolt", [{"Mountain", 1}])
    {_snipe, s} = put(s, first, "Guttersnipe")
    s = cast(s, bolt, [{:player, second}])
    # The trigger goes on the stack above the Bolt and resolves first.
    assert [%{ability: %{}}, %{card: %{name: "Lightning Bolt"}}] = s.stack
    s = s |> resolve() |> resolve()
    assert life(s, second) == 20 - 2 - 3
  end

  test "Guttersnipe doesn't trigger on creature spells or the opponent's spells" do
    {s, first, _second, bears} = ready("Grizzly Bears", [{"Forest", 2}])
    {_snipe, s} = put(s, first, "Guttersnipe")
    s = cast(s, bears)
    assert [%{card: %{name: "Grizzly Bears"}}] = s.stack

    {s, first, second, _} = ready("Grizzly Bears", [{"Forest", 2}])
    {_snipe, s} = put(s, second, "Guttersnipe")
    {bolt, s} = give(s, first, "Lightning Bolt")
    s = lands(s, first, "Mountain", 1) |> cast(bolt, [{:player, second}])
    assert [%{card: %{name: "Lightning Bolt"}}] = s.stack
  end

  test "Murmuring Mystic makes a 1/1 flying Bird Illusion for each instant or sorcery" do
    {s, first, second, bolt} = ready("Lightning Bolt", [{"Mountain", 1}])
    {_mystic, s} = put(s, first, "Murmuring Mystic")
    s = s |> cast(bolt, [{:player, second}]) |> resolve()
    [bird] = for o <- s.battlefield, o.card.name == "Bird Illusion with flying", do: o
    assert bird.controller == first and Characteristics.has?(s, bird, :flying)
  end

  defp fill_graveyard(s, p, names) do
    State.update_player(s, p, fn player ->
      cards =
        for {name, i} <- Enum.with_index(names),
            do: %Doppelgang.Object{
              id: 10_000 + i,
              card: Doppelgang.Card.get(name),
              owner: p,
              controller: p
            }

      %{player | graveyard: cards ++ player.graveyard}
    end)
  end

  test "delve: Gurmag Angler can be cast with one Swamp and six cards to exile (702.66)" do
    {s, first, _, angler} = ready("Gurmag Angler", [{"Swamp", 1}])
    assert {:cast, angler} not in options(s)

    s = fill_graveyard(s, first, List.duplicate("Lightning Bolt", 6))
    assert {:cast, angler} in options(s)
    s = act!(s, {:cast, angler})
    assert Enum.count(options(s), &match?({:delve, _}, &1)) == 6

    s =
      Enum.reduce(1..6, s, fn _, s ->
        {:delve, id} = Enum.find(options(s), &match?({:delve, _}, &1))
        act!(s, {:delve, id})
      end)

    assert graveyard(s, first) == []
    assert length(State.player(s, first).exile) == 6
    s = s |> pay() |> resolve()
    assert Enum.any?(s.battlefield, &(&1.card.name == "Gurmag Angler"))
  end

  test "delve can pay only generic mana" do
    {s, first, _, cruise} = ready("Treasure Cruise", [{"Island", 1}])
    s = fill_graveyard(s, first, List.duplicate("Lightning Bolt", 9)) |> act!({:cast, cruise})

    s =
      Enum.reduce(1..7, s, fn _, s ->
        {:delve, id} = Enum.find(options(s), &match?({:delve, _}, &1))
        act!(s, {:delve, id})
      end)

    refute Enum.any?(options(s), &match?({:delve, _}, &1))
    assert length(graveyard(s, first)) == 2
  end

  test "Galvanic Discharge: get three energy, then pay any amount for that much damage" do
    {s, first, second, discharge} = ready("Galvanic Discharge", [{"Mountain", 1}])
    {angel, s} = put(s, second, "Serra Angel")
    s = s |> cast(discharge, [{:permanent, angel}]) |> act!(:pass) |> act!(:pass)
    assert decision(s).kind == :pay_energy_amount and decision(s).player == first
    assert options(s) == for(k <- 0..3, do: {:energy, k})
    s = act!(s, {:energy, 3})
    assert State.player(s, first).energy == 0
    assert State.permanent(s, angel).damage == 3
  end

  test "energy left over carries on; with none there's nothing to pay" do
    {s, first, second, discharge} = ready("Galvanic Discharge", [{"Mountain", 1}])
    {bears, s} = put(s, second, "Grizzly Bears")
    s = s |> cast(discharge, [{:permanent, bears}]) |> act!(:pass) |> act!(:pass)
    s = act!(s, {:energy, 2})
    refute on_battlefield?(s, bears)
    assert State.player(s, first).energy == 1
  end

  test "Thriving Grubs may pay two energy as it attacks for a +1/+1 counter" do
    {s, first, _} = start()
    {grubs, s} = put(s, first, "Thriving Grubs")
    s = State.update_player(s, first, &%{&1 | energy: 2})
    s = to_attacks(s) |> act!({:attack, grubs}) |> act!(:done) |> act!(:pass) |> act!(:pass)
    assert decision(s).kind == :pay_energy and options(s) == [:pay_energy, :decline]
    s = act!(s, :pay_energy)
    assert State.permanent(s, grubs).counters == %{p1p1: 1}
    assert State.player(s, first).energy == 0
  end

  test "Aether Chaser's attack trigger asks nothing without two energy" do
    {s, first, _} = start()
    {chaser, s} = put(s, first, "Aether Chaser")
    s = State.update_player(s, first, &%{&1 | energy: 1})
    s = to_attacks(s) |> act!({:attack, chaser}) |> act!(:done) |> act!(:pass) |> act!(:pass)
    assert decision(s).kind != :pay_energy
    refute Enum.any?(s.battlefield, &(&1.card.name == "Servo"))
  end

  test "Aether Chaser makes a colourless Servo for two energy" do
    {s, first, _, chaser} = ready("Aether Chaser", [{"Mountain", 2}])
    s = s |> cast(chaser) |> act!(:pass) |> act!(:pass) |> resolve()
    assert State.player(s, first).energy == 2
    s = to_attacks(s)
    [chaser] = for o <- s.battlefield, o.card.name == "Aether Chaser", do: o.id

    s =
      s
      |> act!({:attack, chaser})
      |> act!(:done)
      |> act!(:pass)
      |> act!(:pass)
      |> act!(:pay_energy)

    [servo] = for o <- s.battlefield, o.card.name == "Servo", do: o
    assert servo.token and Doppelgang.Card.colours(servo.card) == []
  end
end
