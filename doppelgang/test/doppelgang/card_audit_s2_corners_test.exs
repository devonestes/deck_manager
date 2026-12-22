defmodule Doppelgang.CardAuditS2CornersTest do
  # Cards of On a Stick together: what one makes of another.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp perm(id), do: {:target, {:permanent, id}}
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp no_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp prefer(words), do: fn d -> Enum.find(words, hd(d.options), &(&1 in d.options)) end
  defp activations(s, id), do: for({:activate, ^id, i} <- options(s), do: i)

  defp until_asked(s),
    do: if(s.pending || s.stack == [], do: s, else: s |> act!(:pass) |> until_asked())

  describe "Marvin, Murderous Mimic" do
    test "Jill's ability: Marvin has no other face, and stays in exile" do
      {s, a, _} = table()
      {marvin, s} = put(s, a, "Marvin, Murderous Mimic")
      {_, s} = put(s, a, "Jill, Shiva's Dominant")
      s = s |> lands(a, "Island", 5) |> activate(marvin, 0) |> finish()
      assert exiled(s, a) == ["Marvin, Murderous Mimic"]
      refute on_battlefield?(s, marvin)
    end

    test "Zahur's once each turn is Marvin's own once" do
      {s, a, _} = table()
      {marvin, s} = put(s, a, "Marvin, Murderous Mimic")
      {zahur, s} = put(s, a, "Zahur, Glory's Past")
      {[b1, b2, b3], s} = put_all(s, a, List.duplicate("Grizzly Bears", 3))
      s = s |> act!({:activate, marvin, 0}) |> act!({:sacrifice, b1}) |> finish()
      assert activations(s, marvin) == [] and activations(s, zahur) == [0]
      s = s |> act!({:activate, zahur, 0}) |> act!({:sacrifice, b2}) |> finish()
      assert activations(s, zahur) == [] and b3
      # A creature with an ability before Zahur's in the list doesn't renew it, nor use up
      # the new one.
      s =
        State.put_battlefield(s, [
          %{State.permanent(s, b3) | card: Doppelgang.Card.get("Umbral Collar Zealot")}
          | Enum.reject(s.battlefield, &(&1.id == b3))
        ])

      assert length(activations(s, marvin)) == 1
    end

    test "'another creature' is one other than Marvin" do
      {s, a, _} = table()
      {marvin, s} = put(s, a, "Marvin, Murderous Mimic")
      {zealot, s} = put(s, a, "Umbral Collar Zealot")
      s = act!(s, {:activate, marvin, 0})

      s =
        if s.pending && decision(s).kind == :sacrifice, do: act!(s, {:sacrifice, zealot}), else: s

      s = finish(s)
      assert on_battlefield?(s, marvin) and not on_battlefield?(s, zealot)
    end
  end

  test "a creature that has become a copy of Jill isn't two-faced: exiled, not returned" do
    {s, a, _} = table()
    {ninja, s} = put(s, a, "Grizzly Bears")

    s =
      State.update_permanent(s, ninja, fn o ->
        %{o | card: %{Doppelgang.Card.get("Jill, Shiva's Dominant") | original: o.card}}
      end)

    s = s |> lands(a, "Island", 5) |> activate(ninja, 0) |> finish()
    assert exiled(s, a) == ["Grizzly Bears"]
  end

  describe "Soulherder" do
    test "Jill exiling herself, and creatures of either player, are creatures exiled" do
      {s, a, _} = table()
      {herder, s} = put(s, a, "Soulherder")
      {jill, s} = put(s, a, "Jill, Shiva's Dominant")
      s = s |> lands(a, "Island", 5) |> activate(jill, 0) |> finish()
      assert counters(s, herder, :p1p1) == 1
    end
  end

  describe "Syr Konrad, the Grim" do
    setup do
      {s, a, b} = table()
      {_, s} = put(s, a, "Syr Konrad, the Grim")
      %{s: s |> no_hand(a) |> no_hand(b), a: a, b: b}
    end

    test "an Adventure countered or fizzled is a creature card going to a graveyard", c do
      %{a: a, b: b} = c
      {rider, s} = give(c.s, a, "Murderous Rider")
      {bears, s} = put(s, b, "Grizzly Bears")
      {snake, s} = give(s, b, "Counterspell")
      s = s |> lands(a, "Swamp", 3) |> lands(b, "Island", 2)
      s = s |> act!({:cast_with, rider, :adventure}) |> act!(perm(bears)) |> pay() |> act!(:pass)

      s =
        s
        |> act!({:cast, snake})
        |> act!(hd([{:target, {:spell, rider_spell(s)}}]))
        |> pay()
        |> finish()

      assert graveyard(s, a) == ["Murderous Rider"]
      assert life(s, b) == 19
    end

    test "discarded creatures; Hildibrand cast from the graveyard as an instant", c do
      %{a: a, b: b} = c
      {ox, s} = give(c.s, a, "Ox of Agonas")
      {_, s} = give(s, a, "Grizzly Bears")
      {_, s} = give(s, a, "Forest")
      s = s |> lands(a, "Mountain", 5) |> cast(ox) |> finish()
      assert life(s, b) == 19
      {hildi, s} = put(s, a, "Hildibrand Manderville")
      s = s |> State.destroy(State.permanent(s, hildi)) |> act!(:pass) |> finish()
      assert life(s, b) == 18
      id = Enum.find(State.player(s, a).graveyard, &(&1.card.name == "Hildibrand Manderville")).id
      s = lands(s, a, "Swamp", 3)
      way = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == id))
      s = s |> act!(way) |> pay() |> finish()
      assert life(s, b) == 17
    end
  end

  test "Academy Loremaster: the draw step the first player skips asks nothing" do
    {s, a, _} = start()
    {_, s} = put(s, a, "Academy Loremaster")
    s = pass_until(s, at(1, :main1))
    assert s.turn == 1 and length(hand(s, a)) == 7
  end

  test "Aerial Extortionist: an Adventure card exiled may be cast as either side" do
    {s, a, b} = table()
    {card, s} = give(s, a, "Aerial Extortionist")
    {rider, s} = put(s, b, "Murderous Rider")
    s = s |> lands(a, "Plains", 5) |> lands(b, "Swamp", 3) |> cast(card) |> until_asked()
    s = s |> act!(perm(rider)) |> resolve()
    [%{id: id}] = State.player(s, b).exile
    s = pass_until(s, at(2, :main1))
    assert length(for o <- options(s), is_tuple(o), elem(o, 1) == id, do: o) == 2
  end

  test "Olivia: the creature gone in response, the discard may still be made for nothing" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Olivia, Mobilized for War")
    s = no_hand(s, a)
    {bears, s} = give(s, a, "Grizzly Bears")
    {_, s} = give(s, a, "Forest")
    {bolt, s} = give(s, b, "Lightning Bolt")

    s =
      s
      |> lands(a, "Forest", 2)
      |> lands(b, "Mountain", 1)
      |> cast(bears)
      |> act!(:pass)
      |> act!(:pass)

    id = the(s, a, "Grizzly Bears")
    s = s |> act!(:pass) |> cast(bolt, [{:permanent, id}]) |> until_asked()
    refute on_battlefield?(s, id)
    s = finish(s, prefer([:yes]))
    assert hand(s, a) == [] and Enum.sort(graveyard(s, a)) == ["Forest", "Grizzly Bears"]
  end

  test "Welcoming Vampire: two entering at once are one card, a lord's bonus counted" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Welcoming Vampire")
    {_, s} = put(s, a, "Hildibrand Manderville")
    {wurm, s} = put(s, a, "Wurmcoil Engine")
    s = no_hand(s, a)
    s = s |> State.destroy(State.permanent(s, wurm)) |> act!(:pass) |> resolve()
    assert length(tokens(s, a)) == 2 and hand(s, a) == []
    {traveler, s} = put(s, a, "Doomed Traveler")
    # A 1/1 Spirit, 2/2 with Hildibrand.
    s = s |> State.destroy(State.permanent(s, traveler)) |> act!(:pass) |> resolve()
    assert length(hand(s, a)) == 1
  end

  test "Flitterwing Nuisance: with several kinds of counter, which one is chosen; twice, two cards" do
    {s, a, _} = table()
    {id, s} = put(s, a, "Flitterwing Nuisance", counters: %{m1m1: 1, p1p1: 2})
    s = lands(s, a, "Island", 6)
    s = act!(s, {:activate, id, 0})
    assert Enum.sort(for {:remove_counters, k} <- options(s), do: k) == [:m1m1, :p1p1]
    s = s |> act!({:remove_counters, :m1m1}) |> pay() |> resolve()
    assert size(s, id) == {4, 4}
    s = s |> act!({:activate, id, 0}) |> pay() |> resolve() |> no_hand(a)
    s = s |> pass_until(&(&1.step == :declare_attackers)) |> act!({:attack, id}) |> act!(:done)

    s =
      s
      |> pass_until(
        &(&1.step in [:end_of_combat, :main2] or
            (&1.pending != nil and decision(&1).kind != :block))
      )
      |> finish()

    s = finish_combat(s)
    assert length(hand(s, a)) == 2
  end

  test "Reservoir Kraken: which creature is tapped is the opponent's choice" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Reservoir Kraken")
    {[one, two], s} = put_all(s, b, ["Grizzly Bears", "Wurmcoil Engine"])
    s = s |> pass_until(&(&1.pending != nil)) |> act!(:yes) |> until_asked()
    assert decision(s).player == b
    choice = Enum.find(options(s), &(is_tuple(&1) and inspect(&1) =~ "#{one}"))
    s = s |> act!(choice) |> finish()
    assert State.permanent(s, one).tapped and not State.permanent(s, two).tapped
  end

  test "Thief of Sanity: fewer than three cards" do
    {s, a, b} = table()
    {thief, s} = put(s, a, "Thief of Sanity")
    s = s |> to_attacks()
    s = State.update_player(s, b, &%{&1 | library: Enum.take(&1.library, 1)})

    s =
      s
      |> act!({:attack, thief})
      |> act!(:done)
      |> pass_until(
        &(&1.step in [:end_of_combat, :main2] or
            (&1.pending != nil and decision(&1).kind != :block))
      )

    s = finish(s)
    assert length(State.player(s, b).exile) == 1 and State.player(s, b).library == []
  end

  defp rider_spell(s), do: hd(s.stack).id
end
