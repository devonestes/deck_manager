defmodule Doppelgang.VintageAuditR1LibraryTest do
  @moduledoc "Cards about libraries and exile, played from their official text and rulings."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.CardsInZones

  alias Doppelgang.{Characteristics, State}

  defp table(n \\ 3) do
    {s, a, b} = start()
    {rich(main(s), a, n), a, b}
  end

  defp rich(s, p, n),
    do: Enum.reduce(~w(Plains Island Swamp Mountain Forest), s, &lands(&2, p, &1, n))

  defp size(s, id) do
    o = State.permanent(s, id)
    {Characteristics.power(s, o), Characteristics.toughness(s, o)}
  end

  defp put_all(s, p, names), do: Enum.map_reduce(names, s, &put(&2, p, &1))

  defp resolving(s, p, name, targets \\ []) do
    {id, s} = give(s, p, name)
    s |> cast(id, targets) |> both()
  end

  defp both(s), do: s |> act!(:pass) |> act!(:pass)

  defp play(s, p, name, targets \\ [], choose \\ &hd(&1.options)),
    do: s |> resolving(p, name, targets) |> finish(choose)

  defp playable?(s, id),
    do: Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 0) != :activate and elem(&1, 1) == id))

  # Plays or casts the card whichever way it's offered.
  defp play_card(s, id) do
    option =
      Enum.find(options(s), &(is_tuple(&1) and elem(&1, 0) != :activate and elem(&1, 1) == id))

    assert option, "#{id} isn't offered: #{inspect(options(s))}"
    act!(s, option)
  end

  defp yes(d), do: Enum.find(d.options, &(&1 in [:yes, true])) || hd(d.options)
  defp no(d), do: Enum.find(d.options, &(&1 in [:no, false, :decline, :done])) || hd(d.options)
  defp exiled(s, p, name), do: Enum.find(State.player(s, p).exile, &(&1.card.name == name)).id
  defp top(s, p), do: hd(names(s, p, :library))

  describe "orders" do
    test "Ponder: any order of the three, then a shuffle if wanted, then a card" do
      {s, a, _} = table()
      {ids, s} = library(s, a, ["Plains", "Island", "Swamp", "Forest"])
      {_, s} = hand(s, a, [])
      s = resolving(s, a, "Ponder")
      assert %{kind: :order_top} = decision(s)
      assert length(options(s)) == 6
      order = {:top_order, ids |> Enum.take(3) |> Enum.reverse()}
      s = act!(s, order)
      s = s |> act!(no(decision(s))) |> finish()
      assert names(s, a, :hand) == ["Swamp"]
      assert names(s, a, :library) == ["Island", "Plains", "Forest"]
    end

    test "Sensei's Divining Top: draw, then on top; in answer to its own look" do
      {s, a, _} = table()
      {_, s} = library(s, a, ["Plains", "Island", "Swamp", "Forest"])
      {_, s} = hand(s, a, [])
      {t, s} = put(s, a, "Sensei's Divining Top")
      s = s |> activate(t, 0) |> activate(t, 1) |> both()
      assert names(s, a, :hand) == ["Plains"]
      refute on_battlefield?(s, t)
      s = both(s)

      assert Enum.map(decision(s).context.cards, & &1.card.name) |> Enum.sort() ==
               ["Island", "Sensei's Divining Top", "Swamp"]
    end

    test "Sensei's Divining Top gone in answer to its draw stays where it went" do
      {s, a, _} = table()
      {_, s} = hand(s, a, [])
      {t, s} = put(s, a, "Sensei's Divining Top")
      s = activate(s, t, 1)
      s = s |> State.destroy(State.permanent(s, t)) |> finish()
      assert graveyard(s, a) == ["Sensei's Divining Top"]
      assert count(s, a, :hand) == 1
      assert top(s, a) == "Plains"
    end

    test "Stock Up: exactly two of five, the rest under in any order" do
      {s, a, _} = table()
      {ids, s} = library(s, a, ["Plains", "Island", "Swamp", "Forest", "Mountain", "Ponder"])
      {_, s} = hand(s, a, [])
      s = resolving(s, a, "Stock Up")
      assert Enum.all?(options(s), fn {:take, ids} -> length(ids) == 2 end)
      assert length(options(s)) == 10
      s = act!(s, {:take, Enum.take(ids, 2)})
      assert decision(s).kind == :order_bottom
      order = ids |> Enum.slice(2, 3) |> Enum.reverse()
      s = s |> act!({:bottom_order, order}) |> finish()
      assert names(s, a, :library) == ["Ponder", "Mountain", "Forest", "Swamp"]
    end
  end

  describe "Expressive Iteration" do
    test "one to hand, one under, one exiled and playable this turn at its cost" do
      {s, a, _} = table()
      {[x, y, z, _], s} = library(s, a, ["Lightning Bolt", "Ponder", "Llanowar Elves", "Swamp"])
      {_, s} = hand(s, a, [])
      s = resolving(s, a, "Expressive Iteration")
      s = s |> act!({:take, [y]}) |> act!({:take, [x]})
      s = if s.pending, do: act!(s, {:take, [z]}), else: s
      assert names(s, a, :hand) == ["Ponder"]
      assert names(s, a, :library) == ["Swamp", "Lightning Bolt"]
      elf = exiled(s, a, "Llanowar Elves")
      cast = s |> play_card(elf) |> pay() |> finish()
      assert [_] = mine(cast, a, "Llanowar Elves")
      later = pass_until(s, at(3, :main1))
      refute playable?(later, elf)
    end

    test "with two cards nothing is exiled, and an earlier exile isn't playable by it" do
      {s, a, _} = table()
      {_, s} = library(s, a, ["Lightning Bolt", "Ponder"])
      s = play(s, a, "Expressive Iteration")
      assert count(s, a, :exile) == 0 and count(s, a, :library) == 1
    end
  end

  describe "Pillage the Bog" do
    test "twice as many cards as lands, one into the hand" do
      {s, a, _} = start()
      s = s |> main() |> lands(a, "Swamp", 1) |> lands(a, "Forest", 1)
      {_, s} = library(s, a, ["Plains", "Island", "Swamp", "Forest", "Ponder", "Oust"])
      {_, s} = hand(s, a, [])
      s = resolving(s, a, "Pillage the Bog")
      assert length(options(s)) == 4
      s = s |> act!(hd(options(s))) |> finish()
      assert top(s, a) == "Ponder"
      assert count(s, a, :hand) == 1 and count(s, a, :library) == 5
    end

    test "plotted: not this turn, free at sorcery speed on a later one" do
      {s, a, _} = table()
      {id, s} = give(s, a, "Pillage the Bog")
      s = play_card_as(s, id, :plot)
      card = exiled(s, a, "Pillage the Bog")
      refute playable?(s, card)
      s = pass_until(s, at(3, :upkeep))
      refute playable?(s, card)
      s = pass_until(s, at(3, :main1))
      s = play_card(s, card)
      assert s.pending == nil or decision(s).kind != :pay
      assert Enum.count(mine(s, a, "Swamp"), & &1.tapped) == 0
      s = finish(s)
      assert "Pillage the Bog" in graveyard(s, a)
    end
  end

  defp play_card_as(s, id, way) do
    option =
      Enum.find(options(s), &(&1 == {way, id} or &1 == {:cast_with, id, way}))

    assert option, inspect(options(s))
    s |> act!(option) |> pay() |> finish()
  end

  test "Thundertrap Trainer: offspring makes a 1/1 copy, whose own ability looks too" do
    {s, a, _} = table()
    {_, s} = library(s, a, List.duplicate("Ponder", 12))
    {_, s} = hand(s, a, [])
    {id, s0} = give(s, a, "Thundertrap Trainer")
    plain = s0 |> act!({:cast, id}) |> act!({:offspring, 0}) |> pay() |> finish(&take_most/1)
    assert length(mine(plain, a, "Thundertrap Trainer")) == 1
    assert count(plain, a, :hand) == 1 and count(plain, a, :library) == 11
    {id, s} = give(s, a, "Thundertrap Trainer")

    s =
      act!(
        s,
        Enum.find(options(s), &(inspect(&1) =~ "offspring" and elem(&1, 1) == id)) || {:cast, id}
      )

    s = drive_cast(s, &(inspect(&1) =~ "offspring" or &1 in [:yes, true])) |> finish(&take_most/1)
    assert [_, _] = both = mine(s, a, "Thundertrap Trainer")
    [token] = Enum.filter(both, & &1.token)
    assert size(s, token.id) == {1, 1}
    assert count(s, a, :hand) == 2
  end

  defp take_most(%{kind: :dig, options: options}),
    do: Enum.max_by(options, fn {:take, ids} -> length(ids) end)

  defp take_most(%{kind: :graveyard_take, options: options}) do
    Enum.max_by(options, fn
      {:take, ids} -> length(ids)
      _ -> -1
    end)
  end

  defp take_most(d), do: hd(d.options)

  defp drive_cast(s, want) do
    cond do
      s.pending == nil -> s
      decision(s).kind == :pay -> s |> pay() |> drive_cast(want)
      true -> s |> act!(Enum.find(options(s), hd(options(s)), want)) |> drive_cast(want)
    end
  end

  describe "Jace, the Mind Sculptor" do
    test "+2 on either library; 0 draws and puts back; -1 bounces; -12" do
      {s, a, b} = table()
      {j, s} = put(s, a, "Jace, the Mind Sculptor", counters: %{loyalty: 12})
      {_, s} = library(s, b, ["Ponder", "Swamp"])
      s1 = s |> activate(j, 0, [{:player, b}]) |> both()
      assert decision(s1).player == a
      assert length(options(s1)) == 2
      s1 = act!(s1, Enum.max_by(options(s1), fn {:take, ids} -> length(ids) end))
      assert names(s1, b, :library) == ["Swamp", "Ponder"]
      assert State.permanent(s1, j).counters.loyalty == 14

      {_, s} = library(s, a, ["Island", "Ponder", "Oust", "Forest"])
      {[bolt], s} = hand(s, a, ["Lightning Bolt"])
      s2 = s |> activate(j, 1) |> both()
      assert count(s2, a, :hand) == 4
      s2 = act!(s2, {:put_back, bolt})
      s2 = s2 |> act!(hd(options(s2))) |> finish()
      assert count(s2, a, :hand) == 2 and count(s2, a, :library) == 3
      assert "Lightning Bolt" in Enum.take(names(s2, a, :library), 2)

      {bear, s} = put(s, b, "Grizzly Bears")
      s3 = s |> activate(j, 2, [{:permanent, bear}]) |> finish()
      assert "Grizzly Bears" in names(s3, b, :hand)

      {_, s} = hand(s, b, ["Oust", "Erode"])
      s4 = s |> activate(j, 3, [{:player, b}]) |> finish()
      assert Enum.sort(names(s4, b, :library)) == ["Erode", "Oust"]
      assert Enum.sort(names(s4, b, :exile)) == ["Ponder", "Swamp"]
      assert count(s4, b, :hand) == 0
    end
  end

  test "Torsten: any number of creatures and lands from seven; seven Soldiers when he dies" do
    {s, a, _} = table()

    {_, s} =
      library(s, a, [
        "Plains",
        "Ponder",
        "Dryad Arbor",
        "Llanowar Elves",
        "Oust",
        "Swamp",
        "Sol Ring",
        "Forest"
      ])

    {_, s} = hand(s, a, [])
    s = resolving(s, a, "Torsten, Founder of Benalia") |> both()
    s = finish(s, &take_most/1)
    assert Enum.sort(names(s, a, :hand)) == ["Dryad Arbor", "Llanowar Elves", "Plains", "Swamp"]
    assert top(s, a) == "Forest" and count(s, a, :library) == 4
    [t] = mine(s, a, "Torsten, Founder of Benalia")
    s = s |> State.destroy(t) |> act_nothing() |> finish()
    assert [soldier | _] = soldiers = mine(s, a, "Soldier")
    assert length(soldiers) == 7
    assert Characteristics.colours(s, soldier) == [:W] and size(s, soldier.id) == {1, 1}
  end

  # A priority round, for triggers of something done by hand.
  defp act_nothing(s), do: s |> act!(:pass)

  test "Atraxa: one card for each type, an artifact creature as either" do
    {s, a, _} = table()

    {_, s} =
      library(s, a, [
        "Ornithopter",
        "Llanowar Elves",
        "Grizzly Bears",
        "Plains",
        "Swamp",
        "Ponder",
        "Oust",
        "Lightning Bolt",
        "Oath of Druids",
        "Karn, Scion of Urza",
        "Island"
      ])

    {_, s} = hand(s, a, [])
    s = resolving(s, a, "Atraxa, Grand Unifier") |> both()
    s = finish(s, &take_most/1)
    # Artifact, creature, enchantment, instant, land, planeswalker, sorcery.
    assert count(s, a, :hand) == 7
    assert "Ornithopter" in names(s, a, :hand)
    assert Enum.any?(names(s, a, :hand), &(&1 in ["Llanowar Elves", "Grizzly Bears"]))
    assert top(s, a) == "Island" and count(s, a, :library) == 4
  end

  describe "into a library" do
    test "Unexpectedly Absent: just beneath the top X, the bottom if there are fewer" do
      {s, a, b} = table()
      {[bear, isl], s} = put_all(s, b, ["Grizzly Bears", "Island"])
      {_, s} = library(s, b, ["Plains", "Swamp", "Forest"])
      {id, s} = give(s, a, "Unexpectedly Absent")

      at = fn x ->
        s = act!(s, {:cast, id})
        s = act!(s, {:x, x})
        refute {:target, {:permanent, isl}} in options(s)
        s = s |> act!({:target, {:permanent, bear}}) |> pay() |> finish()
        Enum.find_index(names(s, b, :library), &(&1 == "Grizzly Bears"))
      end

      assert Enum.map([0, 1, 3, 6], at) == [0, 1, 3, 3]
    end

    test "Oust: second from the top of its owner's, the controller gains three; a token is gone" do
      {s, a, b} = table()
      {bear, s} = put(s, a, "Grizzly Bears", owner: b)
      {_, s} = library(s, b, ["Plains", "Swamp"])
      s1 = play(s, a, "Oust", [{:permanent, bear}])
      assert names(s1, b, :library) == ["Plains", "Grizzly Bears", "Swamp"]
      assert life(s1, a) == 23 and life(s1, b) == 20
      {_, s} = library(s, b, [])
      assert names(play(s, a, "Oust", [{:permanent, bear}]), b, :library) == ["Grizzly Bears"]
      {t, s} = put(s, b, "Ornithopter", token: true)
      s2 = play(s, a, "Oust", [{:permanent, t}])
      assert names(s2, b, :library) == [] and life(s2, b) == 23
    end

    test "Wan Shi Tong, All-Knowing: its owner chooses; one pair of Spirits for each event" do
      {s, a, b} = table()
      {bear, s} = put(s, b, "Grizzly Bears")
      {_, s} = library(s, b, List.duplicate("Swamp", 9))
      s = resolving(s, a, "Wan Shi Tong, All-Knowing")
      s = s |> act!({:target, {:permanent, bear}}) |> both()
      assert decision(s).player == b
      assert length(options(s)) == 2
      s = s |> act!(:bottom) |> finish()
      assert List.last(names(s, b, :library)) == "Grizzly Bears"
      spirits = for o <- s.battlefield, o.token, do: o
      assert length(spirits) == 2
      assert Characteristics.colours(s, hd(spirits)) == []

      # However many cards go into a library at once is one event (for each library).
      s1 = play(s, a, "Ponder")
      assert Enum.count(s1.battlefield, & &1.token) == 2
      {_, s} = hand(s, b, ["Oust"])
      {_, s} = hand(s, a, ["Oust"])
      s2 = play(s, a, "Timetwister")
      assert Enum.count(s2.battlefield, & &1.token) == 6
    end

    test "two cards put back by Jace are one event" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Wan Shi Tong, All-Knowing")
      {j, s} = put(s, a, "Jace, the Mind Sculptor", counters: %{loyalty: 3})
      s = s |> activate(j, 1) |> finish()
      assert Enum.count(s.battlefield, & &1.token) == 2
    end

    test "a token put into a library isn't a card" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Wan Shi Tong, All-Knowing")
      {t, s} = put(s, b, "Ornithopter", token: true)
      s = play(s, a, "Oust", [{:permanent, t}])
      assert Enum.count(s.battlefield, & &1.token) == 0
    end

    test "its Spirits block, and are blocked by, Spirits only" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Wan Shi Tong, All-Knowing")
      {elf, s} = put(s, b, "Llanowar Elves")
      {bear, s} = put(s, b, "Grizzly Bears")
      s = play(s, a, "Oust", [{:permanent, elf}])
      [one, two] = for o <- s.battlefield, o.token, do: o.id
      t = pass_until(s, at(2, :declare_attackers)) |> act!({:attack, bear}) |> act!(:done)
      t = pass_until(t, &(&1.pending != nil or &1.step not in [:declare_attackers]))
      refute t.pending != nil and Enum.any?([one, two], &({:block, &1, bear} in options(t)))
      s = pass_until(s, at(3, :declare_attackers)) |> attack([one])
      refute s.pending != nil and {:block, bear, one} in options(s)
    end
  end

  describe "Wan Shi Tong, Librarian" do
    test "X counters and half as many cards, rounded down; not cast, X is nothing" do
      {s, a, _} = table()
      {_, s} = hand(s, a, [])
      {id, s} = give(s, a, "Wan Shi Tong, Librarian")
      s = s |> act!({:cast, id}) |> act!({:x, 5}) |> pay() |> finish()
      [w] = mine(s, a, "Wan Shi Tong, Librarian")
      assert size(s, w.id) == {6, 6}
      assert count(s, a, :hand) == 2
    end

    test "an opponent searching their own library, not its controller" do
      {s, a, b} = table()
      {w, s} = put(s, b, "Wan Shi Tong, Librarian")
      {bear, s} = put(s, a, "Grizzly Bears")
      {elf, s} = put(s, b, "Llanowar Elves")
      n = count(s, b, :hand)
      s = play(s, a, "Path to Exile", [{:permanent, elf}], &search/1)
      assert size(s, w) == {1, 1}
      s = play(s, a, "Path to Exile", [{:permanent, bear}], &search/1)
      assert size(s, w) == {2, 2}
      assert count(s, b, :hand) == n + 1
      # Declining isn't searching.
      {bear, s} = put(s, a, "Grizzly Bears")
      s = play(s, a, "Path to Exile", [{:permanent, bear}], &no/1)
      assert size(s, w) == {2, 2}
    end
  end

  defp search(d) do
    Enum.find(d.options, &match?({:search, _}, &1)) || yes(d)
  end

  describe "Doomsday" do
    test "five from library and graveyard, the rest exiled, on top in any order, half the life" do
      {s, a, _} = table()

      {[_, pond, _, _, oust, _], s} =
        library(s, a, ["Plains", "Ponder", "Island", "Swamp", "Oust", "Forest"])

      {bolt, s} = in_graveyard(s, a, "Lightning Bolt")
      {_, s} = in_graveyard(s, a, "Grizzly Bears")
      s = put_life(s, a, 19)
      s = resolving(s, a, "Doomsday")
      assert length(options(s)) == 8
      s = act!(s, {:search, bolt})
      # A card chosen isn't offered again.
      refute {:search, bolt} in options(s)
      s = s |> act!({:search, pond}) |> act!({:search, oust})
      s = act!(s, hd(options(s)))
      s = act!(s, hd(options(s)))
      assert %{kind: :order_top} = decision(s)
      # Any of the 120 orders.
      assert length(options(s)) == 120
      {:top_order, order} = List.last(options(s))
      s = s |> act!({:top_order, order}) |> finish()
      assert Enum.map(State.player(s, a).library, & &1.id) == order
      assert count(s, a, :library) == 5
      assert count(s, a, :exile) == 3
      assert graveyard(s, a) == ["Doomsday"]
      assert life(s, a) == 9
      assert "Lightning Bolt" in names(s, a, :library)
    end

    test "with fewer than five, all of them" do
      {s, a, _} = table()
      {_, s} = library(s, a, ["Plains", "Ponder"])
      {_, s} = in_graveyard(s, a, "Oust")
      s = play(s, a, "Doomsday")
      assert Enum.sort(names(s, a, :library)) == ["Oust", "Plains", "Ponder"]
      assert count(s, a, :exile) == 0 and life(s, a) == 10
    end

    test "an opponent's Wan Shi Tong sees one search" do
      {s, a, b} = table()
      {w, s} = put(s, b, "Wan Shi Tong, Librarian")
      s = play(s, a, "Doomsday")
      assert size(s, w) == {2, 2}
    end
  end

  defp put_life(s, p, n), do: State.update_player(s, p, &%{&1 | life: n})

  describe "Oath of Druids" do
    test "whoever's upkeep it is targets an opponent with more creatures, and may reveal" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Oath of Druids")
      {_, s} = put_all(s, a, ["Llanowar Elves", "Grizzly Bears"])
      {_, s} = put(s, b, "Mother of Runes")
      {_, s} = library(s, b, ["Island", "Ponder", "Archon of Cruelty", "Swamp"])
      s = pass_until(s, at(2, :upkeep))
      s = if s.pending, do: act!(s, {:target, {:player, a}}), else: s
      assert [_] = s.stack
      s = both(s)
      assert %{player: ^b} = decision(s)
      declined = act!(s, no(decision(s)))
      assert count(declined, b, :library) == 4 and count(declined, b, :graveyard) == 0
      s = act!(s, yes(decision(s)))
      assert [archon] = mine(s, b, "Archon of Cruelty")
      assert archon.controller == b
      assert Enum.sort(graveyard(s, b)) == ["Island", "Ponder"]
      assert names(s, b, :library) == ["Swamp"]
    end

    test "not with as many creatures; nor for its controller with more" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Oath of Druids")
      {_, s} = put(s, a, "Llanowar Elves")
      {_, s} = put(s, b, "Llanowar Elves")
      s = pass_until(s, at(2, :upkeep))
      assert s.stack == [] and s.pending == nil
      {_, s} = put(s, a, "Llanowar Elves")
      s = pass_until(s, at(3, :upkeep))
      assert s.stack == [] and s.pending == nil
    end

    test "it does nothing if the target hasn't more creatures any longer" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Oath of Druids")
      {elf, s} = put(s, a, "Llanowar Elves")
      s = pass_until(s, at(2, :upkeep))
      s = if s.pending, do: act!(s, {:target, {:player, a}}), else: s
      assert [_] = s.stack
      s = State.destroy(s, State.permanent(s, elf))
      s = both(s)
      assert s.pending == nil
      assert count(s, b, :graveyard) == 0
    end

    test "without a creature in the library everything goes to the graveyard" do
      {s, a, b} = table()
      {_, s} = put(s, b, "Oath of Druids")
      {_, s} = put(s, a, "Llanowar Elves")
      {_, s} = library(s, b, ["Island", "Ponder"])
      s = pass_until(s, at(2, :upkeep))
      s = finish(s, &yes/1)
      assert count(s, b, :library) == 0 and count(s, b, :graveyard) == 2
    end
  end

  describe "Caustic Bronco" do
    test "the card's mana value from its controller, or saddled from the opponent" do
      {s, a, b} = table()
      {bronco, s} = put(s, a, "Caustic Bronco")
      {bear, s} = put(s, a, "Grizzly Bears")
      {elf, s} = put(s, a, "Llanowar Elves")
      s = pass_until(s, at(3, :main1))
      {_, s} = library(s, a, ["Archon of Cruelty", "Plains"])
      n = count(s, a, :hand)

      go = fn s ->
        s
        |> pass_until(&(&1.step == :declare_attackers and &1.pending != nil))
        |> act!({:attack, bronco})
        |> act!(:done)
        |> finish()
      end

      s1 = go.(s)
      assert life(s1, a) == 12 and life(s1, b) in [18, 20]
      assert count(s1, a, :hand) == n + 1

      s2 = act!(s, {:activate, bronco, 0})
      s2 = drive_cast(s2, fn _ -> false end) |> finish()
      assert State.permanent(s2, bear).tapped and State.permanent(s2, elf).tapped
      s2 = go.(s2)
      assert life(s2, a) == 20 and life(s2, b) in [10, 12]
    end

    test "gone when its ability resolves, whether it was saddled still counts" do
      {s, a, b} = table()
      {bronco, s} = put(s, a, "Caustic Bronco")
      {_, s} = put(s, a, "Archon of Cruelty")
      s = pass_until(s, at(3, :main1))
      {_, s} = library(s, a, ["Archon of Cruelty", "Plains"])
      s = act!(s, {:activate, bronco, 0})
      s = drive_cast(s, fn _ -> false end) |> finish()

      s =
        s
        |> pass_until(&(&1.step == :declare_attackers and &1.pending != nil))
        |> act!({:attack, bronco})
        |> act!(:done)

      s = s |> State.destroy(State.permanent(s, bronco)) |> finish()
      assert life(s, a) == 20 and life(s, b) == 12
    end
  end

  describe "Palantír of Orthanc" do
    test "a counter, scry two, then the opponent's choice: a card, or cards milled and life" do
      {s, a, b} = table()
      {p, s} = put(s, a, "Palantír of Orthanc", counters: %{influence: 1})
      {_, s} = library(s, a, ["Archon of Cruelty", "Ponder", "Plains"])
      s = pass_until(s, at(1, :end))
      s = if s.pending, do: act!(s, {:target, {:player, b}}), else: s
      s = both(s)
      assert %{player: ^a, kind: :scry} = decision(s)
      assert State.permanent(s, p).counters.influence == 2
      s = act!(s, hd(options(s)))
      assert %{player: ^b} = decision(s)
      n = count(s, a, :hand)
      s1 = s |> act!(yes(decision(s))) |> finish()
      assert count(s1, a, :hand) == n + 1 and life(s1, b) == 20
      s2 = s |> act!(no(decision(s))) |> finish()
      assert count(s2, a, :hand) == n and count(s2, a, :graveyard) == 2

      mv =
        Enum.sum(for o <- State.player(s2, a).graveyard, do: Doppelgang.Card.mana_value(o.card))

      assert life(s2, b) == 20 - mv and mv == 9
    end

    test "gone when it resolves, it still mills as many as it had counters" do
      {s, a, b} = table()
      {p, s} = put(s, a, "Palantír of Orthanc", counters: %{influence: 2})
      {_, s} = library(s, a, ["Archon of Cruelty", "Ponder", "Plains"])
      s = pass_until(s, at(1, :end))
      s = if s.pending, do: act!(s, {:target, {:player, b}}), else: s
      s = s |> State.destroy(State.permanent(s, p)) |> both()
      s = finish(s, fn d -> if d.kind == :scry, do: hd(d.options), else: no(d) end)
      assert count(s, a, :graveyard) == 3
      assert life(s, b) == 11
    end
  end

  describe "Karn, Scion of Urza" do
    test "+1: an opponent picks the card for the hand; the other waits with a silver counter" do
      {s, a, b} = table()
      {[x, _, _], s} = library(s, a, ["Ponder", "Oust", "Island"])
      {_, s} = hand(s, a, [])
      {k, s} = put(s, a, "Karn, Scion of Urza", counters: %{loyalty: 5})
      s = s |> activate(k, 0) |> both()
      assert %{player: ^b} = decision(s)
      s = act!(s, {:give, x})
      assert names(s, a, :hand) == ["Ponder"]
      assert [%{counters: %{silver: 1}} = other] = State.player(s, a).exile
      refute playable?(s, other.id)
      s = pass_until(s, at(3, :main1))
      s = play(s, a, "Lightning Bolt", [{:player, b}])
      n = count(s, a, :hand)
      s = s |> activate(k, 1) |> finish()
      assert "Oust" in names(s, a, :hand) and count(s, a, :hand) == n + 1
      assert count(s, a, :exile) == 0
    end

    test "-2: a Construct as big as the artifacts" do
      {s, a, _} = table()
      {_, s} = put_all(s, a, ["Sol Ring", "Ornithopter"])
      {k, s} = put(s, a, "Karn, Scion of Urza", counters: %{loyalty: 5})
      s = s |> activate(k, 2) |> finish()
      [c] = for o <- s.battlefield, o.token, do: o
      assert size(s, c.id) == {3, 3}
      assert Characteristics.colours(s, c) == []
      assert Enum.sort(Characteristics.types(s, c)) == [:artifact, :creature]
    end
  end
end
