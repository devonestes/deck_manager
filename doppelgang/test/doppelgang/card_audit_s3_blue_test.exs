defmodule Doppelgang.CardAuditS3BlueTest do
  # On a Stick's blue cards, against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Characteristics, State}

  defp permanent(id), do: {:target, {:permanent, id}}
  defp both_pass(s), do: s |> act!(:pass) |> act!(:pass)

  defp bury(s, id),
    do: s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)

  defp put_counters(s, id, c), do: State.update_permanent(s, id, &%{&1 | counters: c})
  defp library(s, p), do: for(o <- State.player(s, p).library, do: o.card.name)
  defp yes(d), do: Enum.find(d.options, hd(d.options), &(&1 == :yes))

  defp turn_of(s, p),
    do: pass_until(s, &(&1.active == p and &1.step == :main1 and &1.priority == p))

  # `p`, who isn't the active player, with priority on an empty stack.
  defp hand_over(s, p), do: pass_until(s, &(&1.priority == p and &1.pending == nil))

  describe "Aether Channeler" do
    test "one of three: a flying Bird, another nonland permanent back to its owner, a card" do
      {s, first, second} = table()
      {[bears, forest], s} = put_all(s, second, ["Grizzly Bears", "Forest"])
      {id, s} = give(s, first, "Aether Channeler")
      s = s |> lands(first, "Island", 3) |> cast(id) |> both_pass()
      assert options(s) == [modes: [0], modes: [1], modes: [2]]
      n = length(hand(s, first))
      bird = s |> act!({:modes, [0]}) |> resolve()
      assert [%{token: true} = o] = mine(bird, first, "Bird")
      assert size(bird, o.id) == {1, 1} and has?(bird, o.id, :flying)
      assert Characteristics.colours(bird, o) == [:W]
      assert length(hand(s |> act!({:modes, [2]}) |> resolve(), first)) == n + 1
      s = act!(s, {:modes, [1]})
      assert options(s) == [permanent(bears)]
      refute permanent(forest) in options(s)
      s = s |> act!(permanent(bears)) |> resolve()
      assert "Grizzly Bears" in hand(s, second)
    end
  end

  describe "Data, New Life" do
    test "a counter for each card drawn, one at a time" do
      {s, first, _} = table()
      {data, s} = put(s, first, "Data, New Life")
      assert size(s, data) == {0, 1}
      s = s |> rich(first)
      {c, s} = give(s, first, "Cloudblazer")
      s = s |> cast(c) |> finish()
      assert counters(s, data, :p1p1) == 2
    end
  end

  describe "Floodpits Drowner" do
    test "taps and stuns; then shuffles both into their owners' libraries; any creature with a stun counter" do
      {s, first, second} = table()
      {[bears, angel], s} = put_all(s, second, ["Grizzly Bears", "Serra Angel"])
      {own, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Island", 4)
      {id, s} = give(s, first, "Floodpits Drowner")
      s = s |> cast(id) |> both_pass()
      refute permanent(own) in options(s)
      s = s |> act!(permanent(bears)) |> resolve()
      assert %{tapped: true, counters: %{stun: 1}} = State.permanent(s, bears)
      [%{id: drowner}] = mine(s, first, "Floodpits Drowner")
      # Summoning sick: {T}.
      refute {:activate, drowner, 0} in options(s)
      s = turn_of(s, second)
      assert %{tapped: true, counters: c} = State.permanent(s, bears)
      assert Map.get(c, :stun, 0) == 0
      s = put_counters(s, bears, %{stun: 1})
      s = s |> put_counters(own, %{stun: 1}) |> turn_of(first)
      s = act!(s, {:activate, drowner, 0})
      assert permanent(own) in options(s)
      refute permanent(angel) in options(s)
      s = s |> act!(permanent(bears)) |> pay()
      gone = s |> put_counters(bears, %{}) |> resolve()
      assert on_battlefield?(gone, drowner) and on_battlefield?(gone, bears)
      s = resolve(s)
      assert "Floodpits Drowner" in library(s, first) and "Grizzly Bears" in library(s, second)
      refute on_battlefield?(s, drowner) or on_battlefield?(s, bears)
    end
  end

  describe "Horned Loch-Whale" do
    test "tapped unless it's your turn; ward {2}" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {id, s} = give(s, first, "Horned Loch-Whale")
      mine = s |> cast(id) |> resolve()
      assert [%{tapped: false, id: whale}] = mine(mine, first, "Horned Loch-Whale")
      {blade, w} = give(mine, second, "Doom Blade")
      w = w |> hand_over(second) |> cast(blade, [{:permanent, whale}])
      assert length(w.stack) == 2
      w = both_pass(w)
      assert decision(w).player == second
      no = act!(w, if(:no in options(w), do: :no, else: List.last(options(w)))) |> resolve()
      assert on_battlefield?(no, whale)

      s = turn_of(s, second)
      {id, s} = give(s, first, "Horned Loch-Whale")
      s = s |> hand_over(first) |> cast(id) |> both_pass()
      assert Enum.any?(mine(s, first, "Horned Loch-Whale"), & &1.tapped)
    end

    test "Lagoon Breach: the owner chooses top or bottom; then the Whale from exile" do
      {s, first, second} = table()
      {angel, s} = put(s, second, "Serra Angel")
      s = s |> rich(first) |> pass_until(&(&1.turn == 2 and &1.step == :declare_attackers))
      {id, s} = give(s, first, "Horned Loch-Whale")
      s = s |> act!({:attack, angel}) |> act!(:done) |> hand_over(first)

      s =
        s |> act!({:cast_with, id, :adventure}) |> act!(permanent(angel)) |> pay()

      # Its target gone, it isn't on an adventure (715.4).
      gone = s |> bury(angel) |> resolve()

      assert graveyard(gone, first) == ["Horned Loch-Whale"] and
               State.player(gone, first).exile == []

      s = both_pass(s)

      assert decision(s).player == second
      ends = for o <- options(s), do: act!(s, o)

      assert Enum.sort(
               for(e <- ends, do: {hd(library(e, second)), List.last(library(e, second))})
             ) ==
               [{"Plains", "Serra Angel"}, {"Serra Angel", "Plains"}]

      s = hd(ends)
      assert [%{id: whale}] = State.player(s, first).exile
      assert {:cast_with, whale, :on_adventure} in options(hand_over(s, first))
    end
  end

  describe "Mirrorshell Crab" do
    test "channel counters a spell or an ability unless {3} is paid" do
      {s, first, second} = table()
      s = rich(s, first)
      {[oak], s} = put_all(s, second, ["Grizzly Bears"])
      s = lands(s, second, "Forest", 5)
      s = turn_of(s, second)
      {crab, s} = give(s, first, "Mirrorshell Crab")
      {bears, s} = give(s, second, "Grizzly Bears")
      refute {:activate_in_hand, crab, 0} in options(hand_over(s, first))
      s = s |> cast(bears) |> act!(:pass)

      s =
        s
        |> act!({:activate_in_hand, crab, 0})
        |> act!(hd(options(act!(s, {:activate_in_hand, crab, 0}))))
        |> pay()
        |> both_pass()

      assert decision(s).player == second
      paid = s |> pay_unless() |> resolve()
      assert length(mine(paid, second, "Grizzly Bears")) == 2
      s = s |> act!(:decline) |> resolve()
      assert graveyard(s, second) == ["Grizzly Bears"] and on_battlefield?(s, oak)
      assert "Mirrorshell Crab" in graveyard(s, first)
    end

    # Mana from lands, then the payment.
    defp pay_unless(s) do
      case s.pending && decision(s) do
        %{kind: :pay_unless, options: options} ->
          s
          |> act!(
            Enum.find(options, &(&1 not in [:decline] and not match?({:activate, _, _}, &1))) ||
              List.last(options)
          )
          |> pay_unless()

        _ ->
          pay(s)
      end
    end

    test "a triggered ability; ward {3} for each permanent targeted" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      s = turn_of(s, second)
      {crab, s} = give(s, first, "Mirrorshell Crab")
      {wall, s} = give(s, second, "Cloudblazer")
      s = s |> cast(wall) |> both_pass() |> act!(:pass)
      s = act!(s, {:activate_in_hand, crab, 0})
      s = s |> act!(hd(options(s))) |> pay() |> both_pass() |> act!(:decline) |> resolve()
      assert life(s, second) == 20
      assert mine(s, second, "Cloudblazer") != []
    end
  end

  describe "Overcharged Amalgam" do
    test "exploiting counters a spell; not exploiting doesn't; itself can be sacrificed" do
      {s, first, second} = table()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> rich(first) |> rich(second) |> turn_of(second)
      {amalgam, s} = give(s, first, "Overcharged Amalgam")
      {regent, s} = give(s, second, "Bloomvine Regent")
      s = s |> cast(regent) |> act!(:pass) |> cast(amalgam) |> both_pass() |> both_pass()
      no = finish(s, &if(:decline in &1.options, do: :decline, else: List.last(&1.options)))
      assert mine(no, second, "Bloomvine Regent") != [] and on_battlefield?(no, bears)
      s = if :yes in options(s), do: act!(s, :yes), else: s
      [%{id: self}] = mine(s, first, "Overcharged Amalgam")
      own = s |> act!({:sacrifice, self}) |> finish()
      assert mine(own, second, "Bloomvine Regent") == []
      assert "Overcharged Amalgam" in graveyard(own, first)
      s = act!(s, {:sacrifice, bears})
      s = if s.pending, do: act!(s, hd(options(s))), else: s
      s = resolve(s)
      assert "Bloomvine Regent" in graveyard(s, second)
      refute on_battlefield?(s, bears)
    end

    test "counters an activated or triggered ability" do
      {s, first, second} = table()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> rich(first) |> rich(second) |> turn_of(second)
      {amalgam, s} = give(s, first, "Overcharged Amalgam")
      {c, s} = give(s, second, "Cloudblazer")

      s =
        s |> cast(c) |> both_pass() |> act!(:pass) |> cast(amalgam) |> both_pass() |> both_pass()

      s =
        finish(s, &if({:sacrifice, bears} in &1.options, do: {:sacrifice, bears}, else: yes(&1)))

      assert life(s, second) == 20
    end
  end

  describe "Rescue, Pepper Potts" do
    test "another artifact or creature of yours back: a counter if it was an artifact; up to one" do
      {s, first, second} = table()
      {[ring, bears], s} = put_all(s, first, ["Sol Ring", "Grizzly Bears"])
      {theirs, s} = put(s, second, "Sol Ring")
      {id, s} = give(s, first, "Rescue, Pepper Potts")
      s = s |> lands(first, "Island", 2) |> cast(id) |> both_pass()
      [%{id: self}] = mine(s, first, "Rescue, Pepper Potts")
      assert Enum.sort(options(s)) == Enum.sort([:no_target, permanent(ring), permanent(bears)])
      refute permanent(theirs) in options(s) or permanent(self) in options(s)
      a = s |> act!(permanent(ring)) |> resolve()
      assert "Sol Ring" in hand(a, first) and counters(a, self, :p1p1) == 1
      b = s |> act!(permanent(bears)) |> resolve()
      assert "Grizzly Bears" in hand(b, first) and counters(b, self, :p1p1) == 0
      c = s |> act!(:no_target) |> resolve()
      assert counters(c, self, :p1p1) == 0
      gone = s |> act!(permanent(ring)) |> bury(ring) |> resolve()
      assert counters(gone, self, :p1p1) == 0
    end
  end

  describe "Sakashima's Student" do
    test "ninjutsu: enters as a copy that's a Ninja too, tapped and attacking, its abilities triggering" do
      {s, first, second} = table()
      {bears, s} = put(s, first, "Grizzly Bears")
      {golem, s} = put(s, second, "Cloudblazer")
      s = s |> lands(first, "Island", 2) |> to_attacks() |> attack([bears])
      s = if s.pending, do: act!(s, :done), else: s
      s = hand_over(s, first)
      {student, s} = give(s, first, "Sakashima's Student")
      s = act!(s, {:activate_in_hand, student, 0})

      s =
        s
        |> act!(Enum.find(options(s), &(is_tuple(&1) and bears in Tuple.to_list(&1))))
        |> pay()
        |> both_pass()

      # The attacker is back in hand: not to copy.
      assert "Grizzly Bears" in hand(s, first)
      copies = for o <- options(s), is_tuple(o), do: List.last(Tuple.to_list(o))
      assert copies == [golem]
      s = act!(s, Enum.find(options(s), &is_tuple/1))
      s = finish_combat(s)
      assert [o] = mine(s, first, "Cloudblazer")
      assert Characteristics.subtypes(s, o) == [:human, :scout, :ninja]
      assert o.tapped and life(s, first) == 22 and life(s, second) == 18
    end

    test "not copying, it's a 0/0; cast normally it copies too" do
      {s, first, second} = table()
      {angel, s} = put(s, second, "Serra Angel", counters: %{p1p1: 2})
      s = lands(s, first, "Island", 4)
      {student, s} = give(s, first, "Sakashima's Student")
      s = s |> cast(student) |> both_pass()
      no = act!(s, Enum.find(options(s), &(&1 in [:no, :none, :done, :no_copy])))
      assert graveyard(no, first) == ["Sakashima's Student"]
      s = act!(s, Enum.find(options(s), &(is_tuple(&1) and angel in Tuple.to_list(&1))))
      assert [%{id: id, counters: %{}}] = mine(s, first, "Serra Angel")
      assert size(s, id) == {4, 4}
    end
  end

  describe "Sicarian Infiltrator" do
    test "squad paid twice: three of them, three cards" do
      {s, first, _} = table()
      s = lands(s, first, "Island", 8)
      {id, s} = give(s, first, "Sicarian Infiltrator")
      n = length(hand(s, first))
      s = act!(s, {:cast, id})
      s = s |> act!({:squad, 2}) |> pay() |> finish()
      all = mine(s, first, "Sicarian Infiltrator")
      assert length(all) == 3 and Enum.count(all, & &1.token) == 2
      assert length(hand(s, first)) == n - 1 + 3
      assert Enum.count(mine(s, first, "Island"), & &1.tapped) == 7
    end
  end

  describe "Sower of Temptation" do
    test "control for as long as it remains; nothing if it's gone before" do
      {s, first, second} = table()
      {angel, s} = put(s, second, "Serra Angel")
      {id, s} = give(s, first, "Sower of Temptation")
      s = s |> lands(first, "Island", 4) |> cast(id) |> both_pass() |> act!(permanent(angel))
      [%{id: sower}] = mine(s, first, "Sower of Temptation")
      gone = s |> bury(sower) |> resolve()
      assert State.permanent(gone, angel).controller == second
      s = resolve(s)
      assert State.permanent(s, angel).controller == first
      # The Sower stolen: the Angel stays.
      stolen = s |> State.update_permanent(sower, &%{&1 | controller: second}) |> act!(:pass)
      assert State.permanent(stolen, angel).controller == first
      s = s |> pass_until(at(3, :main1))
      assert State.permanent(s, angel).controller == first
      s = s |> bury(sower) |> act!(:pass)
      assert State.permanent(s, angel).controller == second
    end
  end

  describe "Subcommander T'Pol" do
    test "counters an ability, not a spell; or taps and stuns up to one artifact or creature" do
      {s, first, second} = table()
      {[ring, forest], s} = put_all(s, second, ["Sol Ring", "Forest"])
      s = s |> rich(first) |> rich(second) |> turn_of(second)
      {tpol, s} = give(s, first, "Subcommander T'Pol")
      {c, s} = give(s, second, "Cloudblazer")
      s = s |> cast(c) |> both_pass() |> act!(:pass) |> cast(tpol) |> both_pass()
      a = s |> act!({:modes, [0]})
      a = a |> act!(hd(options(a))) |> resolve()
      assert life(a, second) == 20
      s = act!(s, {:modes, [1]})
      assert :no_target in options(s) and permanent(ring) in options(s)
      refute permanent(forest) in options(s)
      s = s |> act!(permanent(ring)) |> resolve()
      assert %{tapped: true, counters: %{stun: 1}} = State.permanent(s, ring)
      s = turn_of(s, first) |> turn_of(second)
      assert %{tapped: true} = State.permanent(s, ring)
      s = turn_of(s, first) |> turn_of(second)
      assert %{tapped: false} = State.permanent(s, ring)
    end
  end

  describe "Transcendent Dragon" do
    defp dragon(name, opts \\ []) do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second) |> turn_of(second)
      {dragon, s} = give(s, first, "Transcendent Dragon")
      {id, s} = give(s, second, name)

      s =
        if way = opts[:way],
          do: cast_with(s, id, way, opts[:choices] || []),
          else: cast(s, id, opts[:targets] || [])

      s = s |> act!(:pass) |> cast(dragon) |> both_pass()
      s = act!(s, hd(options(s)))
      {s |> both_pass(), first, second}
    end

    test "the countered spell is exiled and may be cast free, under your control" do
      {s, first, second} = dragon("Bloomvine Regent")
      assert graveyard(s, second) == []
      no = finish(s, &if(:no in &1.options, do: :no, else: List.last(&1.options)))
      assert [%{card: %{name: "Bloomvine Regent"}}] = State.player(no, second).exile
      s = finish(s, &yes/1)
      assert [%{owner: ^second}] = mine(s, first, "Bloomvine Regent")
      assert life(s, first) == 23
    end

    test "not cast, it counters nothing" do
      {s, first, _} = table()
      {id, s} = in_graveyard(s, first, "Transcendent Dragon")
      {animate, s} = give(s, first, "Reanimate")
      s = s |> rich(first) |> cast(animate, [{:card, id}]) |> both_pass()
      assert s.stack == []
    end

    test "a spell that can't be countered isn't exiled nor cast" do
      {s, first, second} = dragon("Curator of Destinies")
      assert State.player(s, second).exile == [] and s.pending == nil
      s = finish(s)

      assert mine(s, second, "Curator of Destinies") != [] and
               mine(s, first, "Curator of Destinies") == []
    end
  end

  describe "Whirlwing Stormbrood" do
    test "sorceries, Dragons and Omens of theirs at instant speed; its own Omen puts three counters" do
      {s, first, second} = table()
      s = s |> rich(first)
      {_, s} = put(s, first, "Whirlwing Stormbrood")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> turn_of(second)
      {regent, s} = give(s, first, "Bloomvine Regent")
      {whirl, s} = give(s, first, "Whirlwing Stormbrood")
      {elk, s} = give(s, first, "Trickster's Elk")
      s = hand_over(s, first)

      for o <- [
            {:cast, regent},
            {:cast_with, regent, :omen},
            {:cast, whirl},
            {:cast_with, whirl, :omen}
          ],
          do: assert(o in options(s))

      refute {:cast, elk} in options(s)
      s = s |> act!({:cast_with, whirl, :omen}) |> act!(permanent(bears)) |> pay() |> resolve()
      assert counters(s, bears, :p1p1) == 3
      assert "Whirlwing Stormbrood" in library(s, first)
    end
  end
end
