defmodule Doppelgang.CardAuditS3BlackTest do
  # On a Stick's black cards, against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Characteristics, State}

  defp permanent(id), do: {:target, {:permanent, id}}
  defp both_pass(s), do: s |> act!(:pass) |> act!(:pass)

  defp bury(s, id),
    do: s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)

  defp put_counters(s, id, c), do: State.update_permanent(s, id, &%{&1 | counters: c})
  defp graves(s, p, names), do: Enum.reduce(names, s, &(&2 |> in_graveyard(p, &1) |> elem(1)))
  defp library(s, p), do: for(o <- State.player(s, p).library, do: o.card.name)
  defp hand_over(s, p), do: pass_until(s, &(&1.priority == p and &1.pending == nil))
  defp option(s, id), do: Enum.find(options(s), &(is_tuple(&1) and id in Tuple.to_list(&1)))

  # An unblocked attack by `attacker`, then ninjutsu with `name` from the hand, resolved.
  defp ninjutsu(s, first, attacker, name) do
    s = s |> to_attacks() |> attack([attacker])
    s = if s.pending, do: act!(s, :done), else: s
    s = hand_over(s, first)
    assert s.step == :declare_blockers
    {card, s} = give(s, first, name)
    s = act!(s, {:activate_in_hand, card, 0})
    s = s |> act!(option(s, attacker)) |> pay() |> both_pass()
    [%{id: id, tapped: true}] = mine(s, first, name)
    assert id in s.attackers
    {id, s |> pass_until(&(&1.stack != [] or &1.pending != nil or &1.step == :end_of_combat))}
  end

  describe "Archfiend of Ifnir" do
    test "a -1/-1 counter on each creature of theirs for each card discarded, once for cycling, before the draw" do
      {s, first, second} = table()
      {[a, own], s} = put_all(s, first, ["Archfiend of Ifnir", "Grizzly Bears"])
      {[bears, angel], s} = put_all(s, second, ["Grizzly Bears", "Serra Angel"])
      s = lands(s, first, "Swamp", 4)
      {other, s} = give(s, first, "Archfiend of Ifnir")
      n = length(hand(s, first))
      s = s |> act!({:activate_in_hand, other, 0}) |> pay()
      assert length(s.stack) == 2
      s = both_pass(s)
      assert length(hand(s, first)) == n - 1
      for id <- [bears, angel], do: assert(counters(s, id, :m1m1) == 1)
      for id <- [a, own], do: assert(counters(s, id, :m1m1) == 0)
      s = resolve(s)
      assert length(hand(s, first)) == n
    end

    test "discarding to hand size triggers it in the cleanup step" do
      {s, first, second} = table()
      {_, s} = put(s, first, "Archfiend of Ifnir")
      {bears, s} = put(s, second, "Grizzly Bears")
      {_, s} = give(s, first, "Sol Ring")
      s = Enum.reduce(1..3, s, fn _, s -> s |> give(first, "Sol Ring") |> elem(1) end)
      s = pass_until(s, at(2, :main1))
      refute on_battlefield?(s, bears)
    end
  end

  describe "Biting-Palm Ninja" do
    test "ninjutsu with a menace counter; removing it, a second trigger exiles a nonland card" do
      {s, first, second} = table()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Swamp", 3)
      s = State.update_player(s, second, &%{&1 | hand: Enum.take(&1.hand, 1)})
      {_, s} = give(s, second, "Serra Angel")
      {ninja, s} = ninjutsu(s, first, bears, "Biting-Palm Ninja")
      assert counters(s, ninja, :menace) == 1 and has?(s, ninja, :menace)
      assert life(s, second) == 17
      s = both_pass(s)
      no = s |> act!(:no) |> resolve()
      assert "Serra Angel" in hand(no, second)
      s = act!(s, :yes)
      assert length(s.stack) == 1
      refute has?(s, ninja, :menace)
      s = both_pass(s)
      assert decision(s).player == first
      assert length(for o <- options(s), is_tuple(o), do: o) == 1
      s = s |> act!(hd(options(s))) |> resolve()
      assert [%{card: %{name: "Serra Angel"}}] = State.player(s, second).exile
      # With none left, nothing more to do.
      s = s |> pass_until(&(&1.turn == 5 and &1.step == :declare_attackers)) |> attack([ninja])
      s = pass_until(s, &(&1.stack != [] or &1.step == :end_of_combat))
      s = if s.stack != [], do: both_pass(s), else: s
      refute s.pending && :yes in options(s)
    end
  end

  describe "Bloodghast" do
    test "can't block; haste at 10 or less; returns for a land of yours, if you like" do
      {s, first, second} = table()
      {ghast, s} = put(s, first, "Bloodghast")
      {theirs, s} = put(s, second, "Grizzly Bears")
      refute has?(s, ghast, :haste)
      s10 = State.update_player(s, second, &%{&1 | life: 10})
      assert has?(s10, ghast, :haste)
      assert s |> State.update_player(first, &%{&1 | life: 5}) |> has?(ghast, :haste) == false
      b = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
      b = b |> act!({:attack, theirs}) |> act!(:done)
      b = pass_until(b, &(&1.step not in [:declare_attackers]))
      assert b.pending == nil or not Enum.any?(options(b), &match?({:block, ^ghast, _}, &1))

      s = s |> bury(ghast)
      {land, s} = give(s, first, "Forest")
      s = s |> act!({:play_land, land}) |> both_pass()
      no = act!(s, :no)
      assert graveyard(no, first) == ["Bloodghast"]
      s = act!(s, :yes)
      assert [%{tapped: false}] = mine(s, first, "Bloodghast")
      s = s |> bury(hd(mine(s, first, "Bloodghast")).id)
      s = pass_until(s, at(2, :main1))
      s = act!(s, Enum.find(options(s), &match?({:play_land, _}, &1)))
      assert s.stack == []
    end
  end

  describe "Dokuchi Silencer" do
    test "discard a creature card: when you do, destroy a creature or planeswalker of that player" do
      {s, first, second} = table()
      {bears, s} = put(s, first, "Grizzly Bears")
      {[angel, ring], s} = put_all(s, second, ["Serra Angel", "Sol Ring"])
      s = lands(s, first, "Swamp", 2)
      {_, s} = ninjutsu(s, first, bears, "Dokuchi Silencer")
      # The Bears are the only creature card in hand.
      s = both_pass(s)
      s = act!(s, :yes)
      s = if decision(s).kind == :target, do: s, else: act!(s, hd(options(s)))
      assert "Grizzly Bears" in graveyard(s, first)
      assert permanent(angel) in options(s)
      refute permanent(ring) in options(s)
      s = s |> act!(permanent(angel)) |> resolve()
      refute on_battlefield?(s, angel)
    end

    test "no creature card, nothing to discard" do
      {s, first, second} = table()
      {ninja, s} = put(s, first, "Dokuchi Silencer")
      {_, s} = put(s, second, "Sol Ring")
      s = s |> to_attacks() |> attack([ninja]) |> pass_until(&(&1.stack != [])) |> both_pass()
      refute s.pending && :yes in options(s)
    end
  end

  describe "Guul Draz Assassin" do
    test "levels at sorcery speed: 2/2 and -2/-2 at 2 and 3, 4/4 and -4/-4 from 4" do
      {s, first, second} = table()
      {a, s} = put(s, first, "Guul Draz Assassin")
      {angel, s} = put(s, second, "Serra Angel")
      s = lands(s, first, "Swamp", 9)
      kill = fn s -> Enum.find(options(s), &match?({:activate, ^a, i} when i > 0, &1)) end
      assert size(s, a) == {1, 1} and kill.(s) == nil
      s = s |> activate(a, 0) |> resolve()
      assert size(s, a) == {1, 1} and kill.(s) == nil
      s = s |> activate(a, 0) |> resolve()
      assert size(s, a) == {2, 2}
      s2 = s |> act!(kill.(s)) |> act!(permanent(angel)) |> pay() |> resolve()
      assert size(s2, angel) == {2, 2}
      s = put_counters(s, a, %{level: 4, p1p1: 1})
      assert size(s, a) == {5, 5}
      assert length(Enum.filter(options(s), &match?({:activate, ^a, _}, &1))) == 2
      s = s |> act!(kill.(s)) |> act!(permanent(angel)) |> pay()
      refute {:activate, a, 0} in options(s)
      s = resolve(s)
      refute on_battlefield?(s, angel)
    end
  end

  describe "Massacre Girl" do
    test "-1/-1, and again for each creature that dies this turn, tokens and her own death too" do
      {s, first, second} = table()
      {[elf, bears], s} = put_all(s, second, ["Llanowar Elves", "Grizzly Bears"])
      {[angel, big], s} = put_all(s, first, ["Serra Angel", "Agonasaur Rex"])
      {girl, s} = give(s, first, "Massacre Girl")
      s = s |> rich(first) |> cast(girl) |> resolve() |> finish()
      # The Elves die (1), the Bears of the second -1/-1 (2), a third; the Angel is 1/1.
      for id <- [elf, bears], do: refute(on_battlefield?(s, id))
      assert size(s, angel) == {1, 1} and size(s, big) == {5, 5}
      [%{id: self}] = mine(s, first, "Massacre Girl")
      assert size(s, self) == {4, 4}
      # What enters later isn't affected, until another dies.
      {late, s} = put(s, second, "Serra Angel")
      s = s |> bury(self) |> act!(:pass) |> finish()
      refute on_battlefield?(s, angel)
      # Hers and then the Angel's.
      assert size(s, late) == {2, 2} and size(s, big) == {3, 3}
      s = pass_until(s, at(2, :main1))
      assert size(s, late) == {4, 4} and size(s, big) == {8, 8}
    end
  end

  describe "Nashi, Moon Sage's Scion" do
    test "one of the two cards this turn, for life equal to its mana value" do
      {s, first, second} = table()
      {nashi, s} = put(s, first, "Nashi, Moon Sage's Scion")
      s = s |> to_attacks() |> attack([nashi])
      {_, s} = on_top(s, second, "Serra Angel")
      {_, s} = on_top(s, first, "Grizzly Bears")
      s = s |> pass_until(&(&1.stack != [])) |> resolve()
      [%{id: angel}] = State.player(s, second).exile
      [%{id: bears}] = State.player(s, first).exile
      s = pass_until(s, at(3, :main2))
      for id <- [angel, bears], do: assert({:cast_with, id, :may_play} in options(s))
      # No lands: only life.
      s = act!(s, {:cast_with, angel, :may_play}) |> pay()
      assert life(s, first) == 15
      s = resolve(s)
      assert [%{owner: ^second}] = mine(s, first, "Serra Angel")
      refute {:cast_with, bears, :may_play} in options(s)
      later = pass_until(s, at(5, :main1))
      refute {:cast_with, bears, :may_play} in options(later)
    end

    test "a land played is that one card" do
      {s, first, second} = table()
      {nashi, s} = put(s, first, "Nashi, Moon Sage's Scion")
      s = s |> to_attacks() |> attack([nashi]) |> pass_until(&(&1.stack != [])) |> resolve()
      s = pass_until(s, at(3, :main2))
      land = Enum.find(options(s), &match?({:play_exiled_land, _}, &1))
      s = act!(s, land)
      refute Enum.any?(options(s), &match?({:cast_with, _, _}, &1))
    end

    test "with an empty library, a card exiled before isn't one of those cards" do
      {s, first, second} = table()
      {nashi, s} = put(s, first, "Nashi, Moon Sage's Scion")

      old = %Doppelgang.Object{
        id: 9_000,
        card: Doppelgang.Card.get("Sol Ring"),
        owner: second,
        controller: second
      }

      s = State.update_player(s, second, &%{&1 | exile: [old]})

      s =
        s |> to_attacks() |> attack([nashi]) |> State.update_player(second, &%{&1 | library: []})

      s = s |> pass_until(&(&1.stack != [])) |> resolve() |> pass_until(at(3, :main2))
      refute {:cast_with, 9_000, :may_play} in options(s)
      assert Enum.any?(options(s), &match?({:play_exiled_land, _}, &1))
    end
  end

  describe "Noxious Gearhulk" do
    test "may destroy another creature: life for its toughness as it was; none if it's indestructible" do
      {s, first, second} = table()
      {angel, s} = put(s, second, "Serra Angel", counters: %{p1p1: 2})
      {hulk, s} = give(s, first, "Noxious Gearhulk")
      s = s |> rich(first) |> cast(hulk) |> both_pass()
      assert options(s) == [permanent(angel)]
      s = s |> act!(permanent(angel)) |> both_pass()
      no = s |> act!(:no) |> resolve()
      assert on_battlefield?(no, angel) and life(no, first) == 20
      yes = s |> act!(:yes) |> resolve()
      assert life(yes, first) == 26
      refute on_battlefield?(yes, angel)
      s = s |> State.add_effect(angel, %{keywords: [:indestructible]}) |> act!(:yes) |> resolve()
      assert on_battlefield?(s, angel) and life(s, first) == 20
    end
  end

  describe "Qarsi Revenant" do
    test "renew: three keyword counters for {2}{B} from the graveyard, at sorcery speed" do
      {s, first, second} = table()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Swamp", 3)
      {rev, s} = in_graveyard(s, first, "Qarsi Revenant")
      act = Enum.find(options(s), &(is_tuple(&1) and rev in Tuple.to_list(&1)))
      off = pass_until(s, &(&1.turn == 2 and &1.priority == first))
      refute act in options(off)
      s = s |> act!(act) |> act!(permanent(bears)) |> pay()
      assert graveyard(s, first) == [] and length(State.player(s, first).exile) == 1
      s = resolve(s)

      for k <- [:flying, :deathtouch, :lifelink],
          do: assert(has?(s, bears, k) and counters(s, bears, k) == 1)

      s = pass_until(s, at(3, :main1))
      assert has?(s, bears, :flying) and second != first
    end
  end

  describe "Scavenger Regent" do
    test "Exude Toxin: -X/-X for each creature that's no Dragon; ward: discard a card" do
      {s, first, second} = table()
      {[bears, dragon], s} = put_all(s, second, ["Grizzly Bears", "Whirlwing Stormbrood"])
      {angel, s} = put(s, first, "Serra Angel")
      s = lands(s, first, "Swamp", 4)
      {id, s} = give(s, first, "Scavenger Regent")
      s = act!(s, {:cast_with, id, :omen})
      s = act!(s, Enum.find(options(s), &(&1 in [{:x, 2}, {:choose_x, 2}]))) |> pay() |> resolve()
      refute on_battlefield?(s, bears)
      assert size(s, dragon) == {4, 3} and size(s, angel) == {2, 2}
      assert "Scavenger Regent" in library(s, first)
    end

    test "ward" do
      {s, first, second} = table()
      {regent, s} = put(s, second, "Scavenger Regent")
      s = lands(s, first, "Swamp", 2)
      {blade, s} = give(s, first, "Doom Blade")
      _ = blade
      {bolt, s} = s |> lands(first, "Mountain", 1) |> give(first, "Lightning Bolt")
      n = length(hand(s, first))
      s = s |> cast(bolt, [{:permanent, regent}]) |> both_pass()
      assert decision(s).player == first
      no = finish(s, &if(:decline in &1.options, do: :decline, else: List.last(&1.options)))
      assert State.permanent(no, regent).damage == 0 and length(hand(no, first)) == n - 1
      yes = finish(s, &Enum.find(&1.options, hd(&1.options), fn o -> o != :decline end))
      assert State.permanent(yes, regent).damage == 3 and length(hand(yes, first)) == n - 2
    end
  end

  describe "Stalactite Stalker" do
    test "a counter if a permanent card went to your graveyard, not a token or an instant; -X/-X by its last power" do
      {s, first, second} = table()
      {stalker, s} = put(s, first, "Stalactite Stalker", counters: %{p1p1: 1})
      {angel, s} = put(s, second, "Serra Angel")
      s = s |> rich(first)
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> cast(bolt, [{:player, second}]) |> resolve()
      no = pass_until(s, at(1, :end))
      assert no.stack == []
      {bears, s} = put(s, first, "Grizzly Bears")
      yes = s |> bury(bears) |> pass_until(at(1, :end)) |> resolve()
      assert counters(yes, stalker, :p1p1) == 2
      s = s |> activate(stalker, 0, [permanent(angel)])
      assert "Stalactite Stalker" in graveyard(s, first)
      s = resolve(s)
      assert size(s, angel) == {2, 2}
    end
  end

  describe "Timeline Culler" do
    test "warp from hand or graveyard for {B} and 2 life; exiled at the end step, cast later" do
      {s, first, _} = table()
      s = lands(s, first, "Swamp", 3)
      {id, s} = in_graveyard(s, first, "Timeline Culler")
      refute {:cast, id} in options(s)
      warp = Enum.find(options(s), &match?({:cast_with, ^id, _}, &1))
      s = s |> act!(warp) |> pay() |> resolve()
      assert life(s, first) == 18
      [%{id: culler}] = mine(s, first, "Timeline Culler")
      assert has?(s, culler, :haste)
      s = s |> pass_until(at(1, :end)) |> resolve()
      assert [%{id: exiled}] = State.player(s, first).exile
      refute Enum.any?(options(s), &match?({:cast_with, ^exiled, _}, &1))
      s = pass_until(s, at(3, :main1))
      from = for {:cast_with, ^exiled, m} = o <- options(s), do: {m, o}
      assert from != []
      s = s |> act!(from |> hd() |> elem(1)) |> pay() |> resolve()
      assert [_] = mine(s, first, "Timeline Culler")
      s = pass_until(s, at(4, :main1))
      assert [_] = mine(s, first, "Timeline Culler")
    end
  end

  describe "Woe Strider" do
    test "a Goat; scry for another creature; escapes with two counters for four other cards" do
      {s, first, _} = table()
      s = lands(s, first, "Swamp", 8)
      {id, s} = give(s, first, "Woe Strider")
      s = s |> cast(id) |> resolve()
      [%{id: strider}] = mine(s, first, "Woe Strider")
      assert [%{id: goat} = g] = mine(s, first, "Goat")
      assert size(s, goat) == {0, 1} and Characteristics.colours(s, g) == [:W]
      s = s |> act!({:activate, strider, 0})
      refute option(s, strider)
      s = s |> act!(option(s, goat)) |> finish()
      assert mine(s, first, "Goat") == []
      refute {:activate, strider, 0} in options(s)
      s = s |> bury(strider) |> graves(first, ["Forest", "Forest", "Forest"])

      [%{id: dead}] =
        Enum.filter(State.player(s, first).graveyard, &(&1.card.name == "Woe Strider"))

      refute Enum.any?(options(s), &match?({:cast_with, ^dead, _}, &1))
      s = graves(s, first, ["Forest"])
      s = act!(s, Enum.find(options(s), &match?({:cast_with, ^dead, _}, &1)))

      s =
        Enum.reduce(1..12, s, fn _, s -> if s.pending, do: act!(s, hd(options(s))), else: s end)
        |> finish()

      assert [%{counters: %{p1p1: 2}}] = mine(s, first, "Woe Strider")
      assert length(State.player(s, first).exile) == 4 and graveyard(s, first) == []
    end
  end
end
