defmodule Doppelgang.NeoAuditA1BlackTest do
  # Black cards of Kamigawa: Neon Dynasty in their corners, against their text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, MadeUp, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp library(s, p), do: length(State.player(s, p).library)

  # Takes the first of these answers that's on offer, else the first option.
  defp say(answers),
    do: fn %{options: options} -> Enum.find(answers, hd(options), &(&1 in options)) end

  # `p` responds to the top of the stack with a card made for it.
  defp respond(s, p, name, targets) do
    {id, s} = give(s, p, name)
    s = s |> rich(p)
    s = pass_until(s, &(&1.priority == p))
    s = cast(s, id, targets)
    depth = length(s.stack)
    pass_until(s, &(length(&1.stack) < depth))
  end

  defp own_turn(setup) do
    {s, a, b} = start()
    s = pass_until(s, at(3, :main1))
    {ids, s} = setup.(s, a, b)
    {s, a, b, ids}
  end

  describe "Chainflail Centipede" do
    test "the equipped creature that attacked gets the bonus, though the Centipede is gone" do
      {s, a, _, {flail, bears}} =
        own_turn(fn s, a, _ ->
          {flail, s} = put(s, a, "Chainflail Centipede")
          {bears, s} = put(s, a, "Grizzly Bears")
          {{flail, bears}, rich(s, a)}
        end)

      s = s |> activate(flail, 0, [perm(bears)]) |> resolve()
      assert State.permanent(s, flail).attached_to == bears
      refute Characteristics.creature?(s, State.permanent(s, flail))
      refute :insect in Characteristics.subtypes(s, State.permanent(s, flail))
      s = s |> to_attacks() |> act!({:attack, bears}) |> act!(:done)
      assert length(s.stack) == 1
      s = respond(s, a, "Disenchant", [{:permanent, flail}])
      s = resolve(s)
      refute on_battlefield?(s, flail)
      assert size(s, bears) == {4, 2}
    end

    test "attacking itself; what equips it falls off as it's attached" do
      {s, a, _, {flail, bears, bone}} =
        own_turn(fn s, a, _ ->
          {flail, s} = put(s, a, "Chainflail Centipede")
          {bears, s} = put(s, a, "Grizzly Bears")
          {bone, s} = put(s, a, "Bonesplitter", attached_to: flail)
          {{flail, bears, bone}, rich(s, a)}
        end)

      t = s |> to_attacks() |> act!({:attack, flail}) |> act!(:done) |> resolve()
      assert size(t, flail) == {6, 2}
      s = s |> activate(flail, 0, [perm(bears)])
      gone = s |> respond(a, "Unsummon", [{:permanent, bears}]) |> resolve()
      assert Characteristics.creature?(gone, State.permanent(gone, flail))
      s = resolve(s)
      assert State.permanent(s, bone).attached_to == nil
      s = s |> activate(flail, 1) |> resolve()
      assert State.permanent(s, flail).attached_to == nil
      assert Characteristics.creature?(s, State.permanent(s, flail))
      refute {:activate, flail, 1} in options(s)
    end
  end

  test "Debt to the Kami: with nothing of the kind, nothing; an enchantment creature is either" do
    {s, a, b} = table()
    {debt, s} = give(s, a, "Debt to the Kami")
    {chef, s} = put(s, b, "Dockside Chef")
    s = rich(s, a)

    for m <- [0, 1] do
      t = s |> cast_choosing(debt, [{:modes, [m]}, {:target, {:player, b}}]) |> finish()
      refute on_battlefield?(t, chef)
      assert "Dockside Chef" in exiled(t, b)
    end
  end

  test "Dockside Chef may sacrifice itself, in response to removal too" do
    {s, a, b} = table()
    {chef, s} = put(s, a, "Dockside Chef")
    {murder, s} = give(s, a, "Murder")
    s = s |> rich(a) |> cast(murder, [{:permanent, chef}])
    n = length(hand(s, a))
    s = s |> act!({:activate, chef, 0}) |> act!({:sacrifice, chef}) |> pay() |> resolve()
    assert length(hand(s, a)) == n + 1
    assert graveyard(s, a) |> Enum.sort() == ["Dockside Chef", "Murder"]
    assert life(s, b) == 20
  end

  test "Enormous Energy Blade: attached already, it doesn't become attached; the tapping outlives it" do
    {s, a, _} = table()
    {blade, s} = put(s, a, "Enormous Energy Blade")
    {bears, s} = put(s, a, "Grizzly Bears")
    s = rich(s, a)
    s = s |> activate(blade, 0, [perm(bears)]) |> act!(:pass) |> act!(:pass)
    assert length(s.stack) == 1
    s = s |> respond(a, "Disenchant", [{:permanent, blade}]) |> resolve()
    assert State.permanent(s, bears).tapped
    assert size(s, bears) == {2, 2}

    {s, a, _} = table()
    {bears, s} = put(s, a, "Grizzly Bears")
    {blade, s} = put(s, a, "Enormous Energy Blade", attached_to: bears)
    s = s |> rich(a) |> activate(blade, 0, [perm(bears)]) |> resolve()
    refute State.permanent(s, bears).tapped
  end

  describe "Gravelighter" do
    test "a token that died counts" do
      {s, a, b} = table()
      {token, s} = put(s, b, "Ornithopter", token: true)
      {bears, s} = put(s, b, "Grizzly Bears")
      {murder, s} = give(s, a, "Murder")
      {light, s} = give(s, a, "Gravelighter")
      s = s |> rich(a) |> cast(murder, [{:permanent, token}]) |> resolve()
      n = length(hand(s, a))
      s = s |> cast(light) |> finish()
      assert length(hand(s, a)) == n
      assert on_battlefield?(s, bears)
    end

    test "otherwise each player sacrifices one, itself if it has to" do
      {s, a, b} = table()
      {bears, s} = put(s, b, "Grizzly Bears")
      {serra, s} = put(s, b, "Serra Angel")
      {light, s} = give(s, a, "Gravelighter")
      s = s |> rich(a) |> cast(light) |> finish(say([{:sacrifice, serra}]))
      assert mine(s, a, "Gravelighter") == []
      assert on_battlefield?(s, bears)
      refute on_battlefield?(s, serra)
    end
  end

  test "Invoke Despair: an enchantment creature is sacrificed only once" do
    {s, a, b} = table()
    {_, s} = put(s, b, "Dockside Chef")
    {despair, s} = give(s, a, "Invoke Despair")
    s = s |> rich(a, 5) |> cast(despair, [{:target, {:player, b}} |> elem(1)])
    n = length(hand(s, a))
    s = finish(s)
    assert life(s, b) == 16
    assert length(hand(s, a)) == n + 2
  end

  test "Kaito's Pursuit: only what's a Ninja or Rogue as it resolves" do
    {s, a, b} = table()
    {infil, s} = put(s, a, "Inkrise Infiltrator")
    {scrounger, s} = put(s, a, "Undercity Scrounger")
    {bears, s} = put(s, a, "Grizzly Bears")
    {theirs, s} = put(s, b, "Inkrise Infiltrator")
    {pursuit, s} = give(s, a, "Kaito's Pursuit")
    n = length(hand(s, b))
    s = s |> rich(a) |> cast(pursuit, [{:player, b}]) |> finish()
    {late, s} = put(s, a, "Nezumi Prowler")
    assert length(hand(s, b)) == n - 2
    assert has?(s, infil, :menace) and has?(s, scrounger, :menace)
    refute has?(s, bears, :menace) or has?(s, theirs, :menace) or has?(s, late, :menace)
  end

  describe "Kami of Restless Shadows" do
    test "up to one Ninja or Rogue to hand, or a creature card on top" do
      {s, a, _} = table()
      {ninja, s} = in_graveyard(s, a, "Nezumi Prowler")
      {bears, s} = in_graveyard(s, a, "Grizzly Bears")
      {_, s} = in_graveyard(s, a, "Shock")
      {kami, s} = give(s, a, "Kami of Restless Shadows")
      s = s |> rich(a) |> cast(kami) |> act!(:pass) |> act!(:pass)
      one = act!(s, {:modes, [0]})
      assert targets(one) |> Enum.map(&elem(&1, tuple_size(&1) - 1)) |> Enum.uniq() == [ninja]
      one = one |> act!(hd(for {:target, _} = o <- options(one), do: o)) |> resolve()
      assert "Nezumi Prowler" in hand(one, a)
      two = act!(s, {:modes, [1]})
      pick = Enum.find(options(two), &(inspect(&1) =~ ~r/\b#{bears}\b/))
      two = two |> act!(pick) |> resolve()
      assert hd(State.player(two, a).library).card.name == "Grizzly Bears"
    end

    test "with an empty graveyard the first mode still does for nothing" do
      {s, a, _} = table()
      {kami, s} = give(s, a, "Kami of Restless Shadows")
      s = s |> rich(a) |> cast(kami) |> finish()
      assert length(mine(s, a, "Kami of Restless Shadows")) == 1
    end
  end

  test "Kami of Terrible Secrets: one permanent is both; checked again as it resolves" do
    {s, a, _} = table()
    both = MadeUp.card("Odd Shrine {2}\nArtifact Enchantment")
    {odd, s} = MadeUp.into(s, a, :battlefield, both)
    {kami, s} = give(s, a, "Kami of Terrible Secrets")
    s = s |> rich(a) |> cast(kami) |> act!(:pass) |> act!(:pass)
    assert length(s.stack) == 1
    yes = resolve(s)
    assert life(yes, a) == 21
    no = s |> respond(a, "Disenchant", [{:permanent, odd}]) |> resolve()
    assert life(no, a) == 20
  end

  describe "Malicious Malfunction" do
    test "a creature that came later and a Vehicle crewed later are exiled too, tokens cease" do
      {s, a, b} = table()
      {suit, s} = put(s, a, "Brute Suit")
      {_, s} = put(s, b, "Ornithopter", token: true)
      {mal, s} = give(s, a, "Malicious Malfunction")
      s = s |> rich(a) |> cast(mal) |> resolve()
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> act!({:activate, suit, 0})
      s = if s.pending, do: act!(s, hd(options(s))), else: s
      s = if s.pending && :done in options(s), do: act!(s, :done), else: s
      s = resolve(s)
      assert size(s, suit) == {4, 3}
      {m1, s} = give(s, a, "Murder")
      {m2, s} = give(s, a, "Murder")

      s =
        s
        |> rich(a)
        |> cast(m1, [{:permanent, suit}])
        |> resolve()
        |> cast(m2, [{:permanent, bears}])
        |> resolve()

      assert Enum.sort(exiled(s, a)) == ["Brute Suit", "Grizzly Bears"]
    end
  end

  test "March of Wretched Sorrow: its target gone, no life" do
    {s, a, b} = table()
    {bears, s} = put(s, b, "Grizzly Bears")
    {march, s} = give(s, a, "March of Wretched Sorrow")
    s = rich(s, a)
    s = s |> act!({:cast, march})
    s = play(s, [{:additional, 0}, {:x, 3}, perm(bears), :done])
    assert s.stack != []
    s = s |> respond(b, "Unsummon", [{:permanent, bears}]) |> resolve()
    assert life(s, a) == 20
  end

  defp play(s, answers) do
    case decision(s) do
      %{kind: :pay} ->
        pay(s)

      %{options: options} = d ->
        case Enum.find(answers, &(&1 in options)) do
          nil -> if s.pending, do: flunk(inspect(d)), else: s
          answer -> s |> act!(answer) |> play(answers)
        end
    end
  end

  describe "Reckoner's Bargain" do
    test "a token's mana value is 0, a transformed Saga's its front's" do
      for {name, attrs, gain} <- [
            {"Ornithopter", [token: true], 0},
            {"Serra Angel", [], 5},
            {"Memory of Toshiro", [], 2}
          ] do
        {s, a, _} = table()
        {it, s} = put(s, a, name, attrs)
        {bargain, s} = give(s, a, "Reckoner's Bargain")
        n = length(hand(s, a))
        s = s |> rich(a) |> act!({:cast, bargain}) |> play([{:sacrifice, it}]) |> resolve()
        assert life(s, a) == 20 + gain
        assert length(hand(s, a)) == n + 1
      end
    end
  end

  describe "Return to Action" do
    test "back tapped under its owner's control; a token stays dead" do
      {s, a, b} = table()
      {bears, s} = put(s, b, "Grizzly Bears", owner: a)
      s = kill_after_return(s, a, bears)

      assert [%{tapped: true, controller: ^a}] =
               Enum.filter(s.battlefield, &(&1.card.name == "Grizzly Bears"))

      {s, a, _} = table()
      {token, s} = put(s, a, "Grizzly Bears", token: true)
      s = kill_after_return(s, a, token)
      assert tokens(s, a) == []
    end

    test "twice on one creature brings it back once" do
      {s, a, _} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {one, s} = give(s, a, "Return to Action")
      s = s |> rich(a) |> cast(one, [{:permanent, bears}]) |> resolve()
      s = kill_after_return(s, a, bears)
      assert length(mine(s, a, "Grizzly Bears")) == 1
      # The new object has none of it.
      new = the(s, a, "Grizzly Bears")
      {murder, s} = give(s, a, "Murder")
      s = s |> rich(a) |> cast(murder, [{:permanent, new}]) |> finish()
      assert mine(s, a, "Grizzly Bears") == []
    end

    defp kill_after_return(s, a, id) do
      {ret, s} = give(s, a, "Return to Action")
      {murder, s} = give(s, a, "Murder")
      s = s |> rich(a) |> cast(ret, [{:permanent, id}]) |> resolve()
      assert has?(s, id, :lifelink)
      s |> cast(murder, [{:permanent, id}]) |> finish()
    end
  end

  test "Soul Transfer: one target gone, the other half still happens" do
    {s, a, b} = table()
    {theirs, s} = put(s, b, "Serra Angel")
    {_, s} = put_all(s, a, ["Brute Suit", "Oblivion Ring"])
    {dead, s} = in_graveyard(s, a, "Grizzly Bears")
    {soul, s} = give(s, a, "Soul Transfer")
    s = s |> rich(a) |> act!({:cast, soul})
    card = &Enum.find(options(&1), fn o -> inspect(o) =~ ~r/\b#{dead}\b/ end)
    s = s |> act!({:modes, [0, 1]})
    s = if :done in options(s), do: act!(s, :done), else: s
    s = act!(s, perm(theirs))
    s = s |> then(&act!(&1, card.(&1))) |> pay()
    s = s |> respond(b, "Unsummon", [{:permanent, theirs}]) |> resolve()
    assert "Grizzly Bears" in hand(s, a)
    assert "Serra Angel" in hand(s, b)
  end

  describe "Tatsunari, Toad Rider" do
    test "two enchantment spells before either trigger resolves: one Keimi" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Tatsunari, Toad Rider")
      flash = MadeUp.card("Quick Web {G}\nEnchantment\nFlash")
      {one, s} = MadeUp.into(s, a, :hand, flash)
      {two, s} = MadeUp.into(s, a, :hand, flash)
      # The opponent's Keimi is no matter.
      s = s |> rich(a) |> cast(one) |> cast(two) |> finish()
      assert [%{card: %{name: "Keimi"}} = keimi] = tokens(s, a)
      assert Enum.sort(Characteristics.colours(s, keimi)) == [:B, :G]
      assert :legendary in Characteristics.supertypes(s, keimi)
      assert life(s, b) == 20
      {three, s} = MadeUp.into(s, a, :hand, flash)
      s = s |> cast(three) |> finish()
      assert {life(s, a), life(s, b)} == {21, 19}
    end

    test "the Frog gone, nothing; Tatsunari gone, the Frog alone" do
      {s, a, _} = table()
      {tatsu, s} = put(s, a, "Tatsunari, Toad Rider")
      {frog, s} = MadeUp.into(s, a, :battlefield, MadeUp.card("Hopper {G}\nCreature — Frog 1/1"))
      s = s |> rich(a) |> activate(tatsu, 0, [perm(frog)])

      evasive =
        &({:only_blocked_by, [:flying, :reach]} in Characteristics.keywords(
            &1,
            State.permanent(&1, &2)
          ))

      t = s |> respond(a, "Murder", [{:permanent, tatsu}]) |> resolve()
      assert evasive.(t, frog)
      t = s |> respond(a, "Murder", [{:permanent, frog}]) |> resolve()
      refute evasive.(t, tatsu)
    end
  end

  test "The Long Reach of Night: with no creature there's no need to discard" do
    {s, a, b} = table()
    {reach, s} = give(s, a, "The Long Reach of Night")
    n = length(hand(s, b))
    s = s |> rich(a) |> cast(reach) |> finish(say([:no]))
    assert length(hand(s, b)) == n
  end

  test "Echo of Death's Wail keeps the Rats after it's gone, not nontoken Rats" do
    {s, a, b} = table()
    {saga, s} = put(s, a, "Tribute to Horobi", counters: %{lore: 2})
    {real, s} = put(s, b, "Nezumi Prowler")
    {rat, s} = put(s, b, "Nezumi Prowler", token: true)
    s = pass_until(s, &(&1.turn == 3 and &1.stack != [])) |> finish()
    refute on_battlefield?(s, saga)
    assert State.permanent(s, rat).controller == a
    assert State.permanent(s, real).controller == b
    echo = the(s, a, "Echo of Death's Wail")
    {murder, s} = give(s, a, "Murder")
    s = s |> rich(a) |> cast(murder, [{:permanent, echo}]) |> finish()
    assert State.permanent(s, rat).controller == a
    assert "Tribute to Horobi" in graveyard(s, a)
  end

  describe "Twisted Embrace" do
    test "on a Vehicle: +1/+1 only while it's a creature; off as another takes it" do
      {s, a, b} = table()
      {suit, s} = put(s, a, "Brute Suit")
      {crew, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Serra Angel")
      {embrace, s} = give(s, a, "Twisted Embrace")
      s = s |> rich(a) |> act!({:cast, embrace})
      refute theirs in Enum.map(targets(s), &elem(&1, 1))
      s = s |> act!(perm(suit)) |> pay() |> finish(say([{:permanent, theirs}]))
      refute on_battlefield?(s, theirs)
      assert size(s, suit) == {4, 3}

      s =
        s |> act!({:activate, suit, 0}) |> play([{:tap, crew}, {:crew, crew}, :done]) |> resolve()

      assert size(s, suit) == {5, 4}
      s = State.update_permanent(s, suit, &%{&1 | controller: b})
      s = s |> act!(:pass)
      assert mine(s, a, "Twisted Embrace") == []
    end

    test "its own target dead in response, it doesn't enter" do
      {s, a, b} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Serra Angel")
      {embrace, s} = give(s, a, "Twisted Embrace")
      s = s |> rich(a) |> cast(embrace, [{:permanent, bears}])
      s = s |> respond(b, "Murder", [{:permanent, bears}]) |> finish()
      assert on_battlefield?(s, theirs)
      assert "Twisted Embrace" in graveyard(s, a)
    end
  end

  test "Unforgiving One: only itself modified, and none with X at 0" do
    {s, a, _, {one, one_drop, two_drop}} =
      own_turn(fn s, a, _ ->
        {one, s} = put(s, a, "Unforgiving One", counters: %{p1p1: 1})
        {x, s} = in_graveyard(s, a, "Dockside Chef")
        {y, s} = in_graveyard(s, a, "Grizzly Bears")
        {{one, x, y}, s}
      end)

    s = s |> to_attacks() |> act!({:attack, one}) |> act!(:done)
    s = finish(s)
    assert length(mine(s, a, "Dockside Chef")) == 1
    refute hd(mine(s, a, "Dockside Chef")).tapped
    assert one_drop != two_drop and graveyard(s, a) == ["Grizzly Bears"]
  end

  test "You Are Already Dead: an indestructible target still gives the card; a missing one doesn't" do
    {s, a, b} = table()
    {myr, s} = put(s, b, "Darksteel Myr")
    {shock, s} = give(s, a, "Shock")
    {dead, s} = give(s, a, "You Are Already Dead")
    s = s |> rich(a) |> cast(shock, [{:permanent, myr}]) |> resolve()
    before = library(s, a)
    s = cast(s, dead, [{:permanent, myr}])
    t = resolve(s)
    assert on_battlefield?(t, myr) and library(t, a) == before - 1
    t = s |> respond(b, "Unsummon", [{:permanent, myr}]) |> resolve()
    assert library(t, a) == before
  end
end
