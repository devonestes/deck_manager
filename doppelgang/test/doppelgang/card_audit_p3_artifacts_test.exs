defmodule Doppelgang.CardAuditP3ArtifactsTest do
  # The Pauper Cube's artifacts and lands, against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{Characteristics, State}

  defp types(s, id), do: Characteristics.types(s, State.permanent(s, id))
  defp exile(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp activations(s, id), do: for({:activate, ^id, i} <- options(s), do: i)

  describe "Giant's Boulder" do
    test "scry 2, any colour for {1}, destroys anything for {7} and itself" do
      {s, a, b} = table()
      {boulder, s} = give(s, a, "Giant's Boulder")
      s = s |> lands(a, "Plains", 1) |> cast(boulder) |> both_pass() |> both_pass()
      assert decision(s).kind == :scry
      s = finish(s)

      {theirs, s} = put(s, b, "Island")
      [%{id: id}] = mine(s, a, "Giant's Boulder")
      s = lands(s, a, "Plains", 6)
      # Seven mana and the Boulder's tap: its own mana can't help.
      assert activations(s, id) |> Enum.count(&(&1 >= 5)) == 0
      s = lands(s, a, "Plains", 1)
      s = s |> activate(id, 5, [permanent(theirs)])
      assert graveyard(s, a) == ["Giant's Boulder"]
      s = both_pass(s)
      refute on_battlefield?(s, theirs)
    end

    test "its mana casts a card of another colour" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Giant's Boulder")
      s = lands(s, a, "Plains", 1)
      {growth, s} = give(s, a, "Giant Growth")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> cast(growth, [{:permanent, bears}]) |> both_pass()
      assert size(s, bears) == {5, 5}
    end
  end

  describe "Tithing Blade" do
    setup do
      {s, a, b} = table()
      {blade, s} = put(s, a, "Tithing Blade")
      {:ok, s: lands(s, a, "Swamp", 5), a: a, b: b, blade: blade}
    end

    test "the opponent chooses what they sacrifice", %{s: s, a: a, b: b} do
      {_, s} = put_all(s, b, ["Grizzly Bears", "Serra Angel"])
      {card, s} = give(s, a, "Tithing Blade")
      s = s |> cast(card) |> both_pass() |> both_pass()
      assert decision(s).player == b and offered(s) == ["Grizzly Bears", "Serra Angel"]
      s = pick(s, "Grizzly Bears")
      assert graveyard(s, b) == ["Grizzly Bears"]
    end

    test "craft with a creature card: back transformed, black, draining at your upkeeps only",
         c do
      %{s: s, a: a, b: b, blade: blade} = c
      # No material: no craft. An opponent's creature or card is none.
      {_, s} = put(s, b, "Grizzly Bears")
      {_, s} = in_graveyard(s, b, "Grizzly Bears")
      assert activations(s, blade) == []
      {_, s} = in_graveyard(s, a, "Serra Angel")
      s = activate(s, blade, 0)
      s = if s.pending, do: pay(pick(s, "Serra Angel")), else: s
      assert Enum.sort(exile(s, a)) == ["Serra Angel", "Tithing Blade"]
      assert length(s.stack) == 1
      s = both_pass(s)
      [back] = mine(s, a, "Consuming Sepulcher")
      assert Characteristics.colours(s, back) == [:B]
      assert exile(s, a) == ["Serra Angel"]
      s = s |> pass_until(at(2, :draw))
      assert {life(s, a), life(s, b)} == {20, 20}
      s = s |> pass_until(at(3, :draw))
      assert {life(s, a), life(s, b)} == {21, 19}
    end

    test "craft with a creature, a token too; as a sorcery", %{s: s, a: a, blade: blade} do
      {angel, s} = put(s, a, "Serra Angel", token: true)
      off_turn = pass_until(s, at(2, :main1))
      assert activations(act!(off_turn, :pass), blade) == []
      s = activate(s, blade, 0)
      s = if s.pending, do: pay(pick(s, "Serra Angel")), else: s
      refute on_battlefield?(s, angel)
      s = both_pass(s)
      assert [_] = mine(s, a, "Consuming Sepulcher")
      assert exile(s, a) == []
    end

    test "one taken from an opponent goes back to its owner", %{s: s, a: a, b: b} do
      {blade, s} = put(s, a, "Tithing Blade", owner: b)
      {_, s} = in_graveyard(s, a, "Serra Angel")
      s = activate(s, blade, 0)
      s = if s.pending, do: pay(pick(s, "Serra Angel")), else: s
      s = both_pass(s)
      assert [_] = mine(s, b, "Consuming Sepulcher")
    end
  end

  test "Filigree Familiar: 2 life entering, a card dying" do
    {s, a, _} = table()
    {id, s} = give(s, a, "Filigree Familiar")
    s = s |> lands(a, "Swamp", 3) |> cast(id) |> resolve()
    assert life(s, a) == 22
    [%{id: id}] = mine(s, a, "Filigree Familiar")
    n = length(hand(s, a))
    s = s |> buried(id) |> act!(:pass) |> both_pass()
    assert length(hand(s, a)) >= n + 1
  end

  test "Perilous Myr: 2 damage to any target, chosen by its controller, even an opponent's turn" do
    {s, a, b} = table()
    {myr, s} = put(s, a, "Perilous Myr")
    {angel, s} = put(s, b, "Serra Angel")
    {bolt, s} = give(s, a, "Lightning Strike")
    s = s |> lands(a, "Mountain", 2) |> cast(bolt, [{:permanent, myr}]) |> both_pass()
    assert decision(s).kind == :target and decision(s).player == a
    assert player(b) in options(s) and player(a) in options(s)
    s = s |> act!(permanent(angel)) |> both_pass()
    assert damage(s, angel) == 2
  end

  test "Retrofitted Transmogrant: from the graveyard, tapped, 3/3, at instant speed" do
    {s, a, _} = table()
    {id, s} = in_graveyard(s, a, "Retrofitted Transmogrant")
    s = lands(s, a, "Swamp", 4)
    s = pass_until(s, at(2, :main1)) |> act!(:pass)
    s = s |> act!({:activate_in_graveyard, id, 0}) |> pay() |> both_pass()
    [o] = mine(s, a, "Retrofitted Transmogrant")
    assert o.tapped and size(s, o.id) == {3, 3}
    assert graveyard(s, a) == []
  end

  test "Colossal Dreadmask: a black 0/0 Germ wears it; moved, the Germ dies" do
    {s, a, _} = table()
    {id, s} = give(s, a, "Colossal Dreadmask")
    {bears, s} = put(s, a, "Grizzly Bears")
    s = s |> lands(a, "Forest", 6) |> cast(id) |> both_pass() |> both_pass()
    [germ] = mine(s, a, "Phyrexian Germ")
    assert size(s, germ.id) == {6, 6} and has?(s, germ.id, :trample)
    assert Characteristics.colours(s, germ) == [:B]
    [mask] = mine(s, a, "Colossal Dreadmask")
    s = s |> lands(a, "Forest", 5) |> activate(mask.id, 0, [permanent(bears)]) |> both_pass()
    refute on_battlefield?(s, germ.id)
    assert size(s, bears) == {8, 8} and has?(s, bears, :trample)
    s = s |> buried(bears) |> act!(:pass)
    assert State.permanent(s, mask.id).attached_to == nil
  end

  describe "Leonin Bola" do
    test "the creature taps and lets go of it, tapping any creature" do
      {s, a, b} = table()
      {[bola, bears], s} = put_all(s, a, ["Leonin Bola", "Grizzly Bears"])
      {angel, s} = put(s, b, "Serra Angel")
      {sick, s} = put(s, a, "Llanowar Elves", summoning_sick: true)
      s = s |> lands(a, "Plains", 2) |> activate(bola, 0, [permanent(bears)]) |> both_pass()
      # The equipped creature's ability: there while it's untapped and equipped.
      [i] = activations(s, bears)
      s = activate(s, bears, i, [permanent(angel)])
      assert State.permanent(s, bola).attached_to == nil
      assert State.permanent(s, bears).tapped
      s = both_pass(s)
      assert State.permanent(s, angel).tapped
      assert activations(s, bears) == []
      # A summoning-sick creature can't pay {T}.
      s = s |> activate(bola, 0, [permanent(sick)]) |> both_pass()
      refute Enum.any?(activations(s, sick), &(&1 != 0))
    end

    test "its controller uses it, whoever controls the Bola" do
      {s, a, b} = table()
      {bola, s} = put(s, a, "Leonin Bola")
      {angel, s} = put(s, b, "Serra Angel")
      s = State.set_attached(s, bola, angel)
      assert activations(s, angel) == []
      s = act!(s, :pass)
      assert [i] = activations(s, angel)
      s = s |> activate(angel, i, [permanent(angel)])
      assert State.permanent(s, bola).attached_to == nil
      assert State.permanent(s, bola).controller == a
    end
  end

  describe "Renegade Freighter" do
    test "crewed by creatures just arrived, power 2 in all; 5/4 with trample attacking" do
      {s, a, _} = table()
      {freighter, s} = put(s, a, "Renegade Freighter")
      {_, s} = put(s, a, "Llanowar Elves", summoning_sick: true)
      s = pass_until(s, at(3, :main1))
      assert activations(s, freighter) == []
      refute :creature in types(s, freighter)
      {_, s} = put(s, a, "Goblin Motivator", summoning_sick: true)
      s = activate(s, freighter, 0)
      s = if s.pending, do: s |> finish(), else: both_pass(s)
      assert :creature in types(s, freighter) and :artifact in types(s, freighter)
      assert size(s, freighter) == {4, 3}
      s = to_attacks(s) |> attack([freighter])
      s = resolve(s)
      assert size(s, freighter) == {5, 4} and has?(s, freighter, :trample)
      s = pass_until(s, at(4, :main1))
      refute :creature in types(s, freighter)
      assert State.permanent(s, freighter).card.power == 4
    end
  end
end
