defmodule Doppelgang.VintageAuditR7Test do
  @moduledoc "Regression tests for the faults `mix doppelgang.audit vintage` found."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario, except: [resolve: 1]
  import Doppelgang.VintageW3Case

  alias Doppelgang.{Combat, State}

  test "117.3c, 704.3: a mana ability's damage is the last of a life at once" do
    {s, first, second} = start()
    s = main(s)
    {tomb, s} = put(s, first, "Ancient Tomb")
    s = State.update_player(s, first, &%{&1 | life: 2})
    s = act!(s, {:activate, tomb, 0})
    assert %{winner: ^second} = s.result
  end

  test "117.5: what a mana ability's cost triggers goes on the stack at once" do
    {s, first, _} = start()
    s = main(s)
    {blood, s} = put(s, first, "Blood Aspirant")
    {petal, s} = put(s, first, "Lotus Petal")
    s = act!(s, {:activate, petal, 0})
    assert [%{ability: %{source: ^blood}}] = s.stack
    assert %{W: 1} = State.player(s, first).mana
  end

  test "704.5b: a player who couldn't lose doesn't lose later for having drawn from nothing" do
    {s, first, second} = start()
    s = main(s)
    {angel, s} = put(s, first, "Herald of Eternal Dawn")
    s = State.update_player(s, first, &%{&1 | library: []})
    {_, s} = put(s, first, "Island")
    {brainstorm, s} = give(s, first, "Brainstorm")
    s = s |> cast(brainstorm) |> settle()
    assert s.result == nil
    {_, s} = State.leave_battlefield(s, State.permanent(s, angel), :hand)
    s = act!(s, :pass)
    assert s.result == nil
    assert State.player(s, second).life == 20
  end

  test "a card milled from the top is one fewer known there, and no other is shown for it" do
    {s, first, _} = start()
    s = main(s)
    {grindstone, s} = put(s, first, "Grindstone")
    s = lands(s, first, "Plains", 3)
    {_, s} = in_zone(s, first, :library, "Island")
    {_, s} = in_zone(s, first, :library, "Lightning Bolt")
    s = State.update_player(s, first, &%{&1 | known_top: 3})
    s = s |> activate(grindstone, 0, [{:player, first}]) |> settle()
    assert "Lightning Bolt" in names(s, first, :graveyard)
    assert State.player(s, first).known_top == 1
  end

  test "107.1b: a creature with power less than 0 puts no counters, rather than fewer than none" do
    {s, first, _} = start()
    {ouroboroid, s} = put(s, first, "Ouroboroid")
    {bear, s} = put(s, first, "Grizzly Bears")
    s = State.add_effect(s, ouroboroid, %{power: -3})
    s = s |> pass_until(&(&1.stack != [])) |> settle()
    assert State.permanent(s, bear).counters == %{}
    assert State.permanent(s, ouroboroid).counters == %{}
  end

  test "400.4a: a double-faced card whose front is a spell doesn't come back as a permanent" do
    {s, first, _} = start()
    s = main(s)
    {springs, s} = in_zone(s, first, :graveyard, "Sink into Stupor")
    assert {nil, s} = State.put_onto_battlefield(s, first, :graveyard, springs, tapped: true)
    assert names(s, first, :graveyard) == ["Sink into Stupor"]
  end

  test "702.94a: a card with miracle in an opening hand isn't the first drawn in a turn" do
    deck = ["Metamorphosis Fanatic" | List.duplicate("Swamp", 59)]
    {s, first, _} = start([deck, deck])
    assert "Metamorphosis Fanatic" in names(s, first, :hand)
    assert %{kind: :priority} = decision(s)
    assert s.stack == []
  end

  test "205.1a: what's no longer a creature neither attacks nor blocks nor counts as one" do
    {s, first, second} = start()
    {bear, s} = put(s, first, "Grizzly Bears")
    {_, s} = put(s, second, "Swift Reconfiguration", attached_to: bear)
    assert State.creatures(s, first) == []
    s = to_attacks(put(s, first, "Savannah Lions") |> elem(1))
    refute {:attack, bear} in options(s)
    assert Combat.planeswalkers(s, second) == []
  end
end

defmodule Doppelgang.FaceDownExileTest do
  @moduledoc "406.3: what's exiled face down is hidden from those who may not look at it."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario, except: [resolve: 1]
  import Doppelgang.VintageW3Case

  alias Doppelgang.{Determinize, State, View}

  defp exiled(s, viewer, owner),
    do: for(o <- View.for_player(s, viewer).players[owner].exile, do: o.card.name)

  defp told?(s, name),
    do: Enum.any?(s.events, &(name in Tuple.to_list(&1)))

  test "Memory Jar: each player knows only their own hand" do
    {s, first, second} = start()
    s = main(s)
    {_, s} = give(s, first, "Lightning Bolt")
    {_, s} = give(s, second, "Counterspell")
    {jar, s} = put(s, first, "Memory Jar")
    s = s |> activate(jar, 0) |> settle()
    assert "Lightning Bolt" in exiled(s, first, first)
    assert "Counterspell" in exiled(s, second, second)
    assert Enum.uniq(exiled(s, second, first)) == ["Face-down card"]
    assert Enum.uniq(exiled(s, first, second)) == ["Face-down card"]
    refute told?(s, "Lightning Bolt") or told?(s, "Counterspell")

    s = s |> end_step()
    assert "Lightning Bolt" in names(s, first, :hand)
  end

  test "Hideaway: only who looked knows the card, and playing it shows it" do
    {s, first, second} = start()
    s = main(s)
    {_, s} = in_zone(s, first, :library, "Lightning Bolt")
    {_, s} = give(s, first, "Shelldock Isle")
    isle = hd(State.hand(s, first)).id
    s = act!(s, {:play_land, isle})

    bolt = hd(State.player(s, first).library).id
    s = settle(s, answers(%{dig: {:take, [bolt]}}))
    assert exiled(s, first, first) == ["Lightning Bolt"]
    assert exiled(s, second, first) == ["Face-down card"]
    refute told?(s, "Lightning Bolt")
  end

  test "a card foretold is face down; the player it's hidden from can still guess a game" do
    {s, first, second} = start()
    s = main(s)
    {id, s} = give(s, first, "Delayed Blast Fireball")
    s = s |> lands(first, "Mountain", 2) |> act!({:foretell, id}) |> pay()
    assert exiled(s, second, first) == ["Face-down card"]
    refute told?(s, "Delayed Blast Fireball")

    decks = %{
      first =>
        ["Delayed Blast Fireball" | List.duplicate("Plains", 60)] ++ ["Mountain", "Mountain"],
      second => List.duplicate("Plains", 60)
    }

    view = View.for_player(s, second)
    {guess, _} = Determinize.sample(view, decks, :rand.seed_s(:exsss, 1))
    assert [%{card: %{name: name}}] = State.player(guess, first).exile
    assert name in ["Plains", "Delayed Blast Fireball"]
  end
end
