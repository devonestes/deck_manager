defmodule Doppelgang.CardAuditS3GoldTest do
  # On a Stick's gold cards, against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Card, Characteristics, State}

  defp permanent(id), do: {:target, {:permanent, id}}
  defp both_pass(s), do: s |> act!(:pass) |> act!(:pass)
  defp types(s, id), do: Characteristics.types(s, State.permanent(s, id))

  defp bury(s, id),
    do: s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)

  defp put_counters(s, id, c), do: State.update_permanent(s, id, &%{&1 | counters: c})
  defp option(s, id), do: Enum.find(options(s), &(is_tuple(&1) and id in Tuple.to_list(&1)))

  defp to_trigger(s),
    do: pass_until(s, &(&1.stack != [] or &1.pending != nil or &1.step == :end_of_combat))

  defp declare(s, ids), do: ids |> Enum.reduce(s, &act!(&2, {:attack, &1})) |> act!(:done)
  defp energy(s, p), do: State.player(s, p).energy

  describe "Honest Rutstein" do
    test "a creature card back; creature spells cost {1} less, not their coloured mana" do
      {s, first, second} = table()
      {bears, s} = in_graveyard(s, first, "Grizzly Bears")
      {_, s} = in_graveyard(s, first, "Sol Ring")
      {_, s} = in_graveyard(s, second, "Serra Angel")
      {id, s} = give(s, first, "Honest Rutstein")
      s = s |> lands(first, "Swamp", 1) |> lands(first, "Forest", 2) |> cast(id) |> both_pass()
      assert options(s) == [{:target, {:card, bears}}]
      s = s |> act!({:target, {:card, bears}}) |> resolve()
      s = lands(s, first, "Forest", 1)
      [%{id: bears}] = Enum.filter(State.hand(s, first), &(&1.card.name == "Grizzly Bears"))
      {elf, s} = give(s, first, "Llanowar Elves")
      {rancor, s} = give(s, first, "Rancor")
      s2 = s |> cast(bears) |> resolve()
      assert mine(s2, first, "Grizzly Bears") != []
      refute {:cast, elf} in options(s2)
      refute {:cast, rancor} in options(s2)
    end
  end

  describe "Soul of Windgrace" do
    test "entering or attacking, a land card of any graveyard onto the battlefield tapped under your control" do
      {s, first, second} = table()
      {land, s} = in_graveyard(s, second, "Fetid Pools")
      {ring, s} = in_graveyard(s, second, "Sol Ring")
      {id, s} = give(s, first, "Soul of Windgrace")

      s =
        s |> lands(first, "Swamp", 1) |> lands(first, "Mountain", 2) |> lands(first, "Forest", 1)

      s = s |> cast(id) |> both_pass() |> both_pass()
      s = act!(s, :yes)
      assert options(s) == [take: [land]]
      assert ring != land
      s = act!(s, {:take, [land]})
      assert [%{tapped: true, owner: ^second, id: pools}] = mine(s, first, "Fetid Pools")
      # It stays theirs: it goes to their graveyard.
      s = bury(s, pools)
      assert "Fetid Pools" in graveyard(s, second)
      [%{id: soul}] = mine(s, first, "Soul of Windgrace")

      s =
        s
        |> pass_until(&(&1.turn == 3 and &1.step == :declare_attackers))
        |> declare([soul])
        |> both_pass()

      assert :yes in options(s) and :no in options(s)
      assert State.player(act!(s, :no), first).graveyard == []
    end

    test "with no land in a graveyard there's nothing to choose; each ability discards a land card" do
      {s, first, _} = table()
      {soul, s} = put(s, first, "Soul of Windgrace")
      s = rich(s, first)
      s = State.update_player(s, first, &%{&1 | hand: []})
      {_, s} = give(s, first, "Sol Ring")
      for i <- 0..2, do: refute({:activate, soul, i} in options(s))
      s = Enum.reduce(1..3, s, fn _, s -> s |> give(first, "Forest") |> elem(1) end)
      s = s |> act!({:activate, soul, 0}) |> discard_land() |> resolve()
      assert life(s, first) == 23
      s = s |> act!({:activate, soul, 1}) |> discard_land() |> resolve()
      assert length(hand(s, first)) == 3

      s =
        s
        |> State.update_permanent(soul, &%{&1 | tapped: true})
        |> act!({:activate, soul, 2})
        |> discard_land()
        |> resolve()

      assert has?(s, soul, :indestructible) and State.permanent(s, soul).tapped
      assert length(graveyard(s, first)) == 3 and "Sol Ring" in hand(s, first)
    end

    defp discard_land(s) do
      case s.pending && decision(s) do
        nil -> s
        %{kind: :pay} -> s |> pay() |> discard_land()
        %{options: options} -> s |> act!(hd(options)) |> discard_land()
      end
    end
  end

  describe "Carnage, Crimson Chaos" do
    test "returns a creature card with mana value 3 or less that must attack, and goes when it connects" do
      {s, first, second} = table()
      {bears, s} = in_graveyard(s, first, "Grizzly Bears")
      {angel, s} = in_graveyard(s, first, "Serra Angel")
      {hydra, s} = in_graveyard(s, first, "Guiding Hydra")
      {id, s} = give(s, first, "Carnage, Crimson Chaos")
      s = s |> rich(first) |> cast(id) |> both_pass()
      refute option(s, angel)
      assert {:target, {:card, hydra}} in options(s)
      s = s |> act!({:target, {:card, bears}}) |> resolve()
      [%{id: bears}] = mine(s, first, "Grizzly Bears")
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
      # Declaring nothing, it attacks all the same.
      s = s |> act!(:done) |> to_trigger()
      s = if s.pending, do: act!(s, :done) |> to_trigger(), else: s
      s = resolve(s)
      assert life(s, second) == 18
      refute on_battlefield?(s, bears)
    end

    test "mayhem {B}{R} from the graveyard only the turn it was discarded" do
      {s, first, _} = table()
      s = lands(s, first, "Mountain", 2)
      {gecko, s} = put(s, first, "Flamecache Gecko")
      {old, s} = in_graveyard(s, first, "Carnage, Crimson Chaos")
      refute Enum.any?(options(s), &match?({:cast_with, ^old, _}, &1))
      s = State.update_player(s, first, &%{&1 | hand: [], graveyard: []})
      {_, s} = give(s, first, "Carnage, Crimson Chaos")
      s = act!(s, {:activate, gecko, 0})
      s = s |> act!(Enum.find(options(s), &match?({:discard, _}, &1)) || hd(options(s))) |> pay()
      s = s |> resolve() |> lands(first, "Swamp", 1) |> lands(first, "Mountain", 1)
      [%{id: card}] = State.player(s, first).graveyard
      assert o = Enum.find(options(s), &match?({:cast_with, ^card, _}, &1))
      cast = s |> act!(o) |> pay() |> resolve()
      assert [_] = mine(cast, first, "Carnage, Crimson Chaos")
      later = pass_until(s, at(3, :main1))
      refute Enum.any?(options(later), &match?({:cast_with, ^card, _}, &1))
    end
  end

  describe "Typhoid Mary, Fractured" do
    test "at random, or as you choose if you discarded a card this turn" do
      {s, first, second} = table()
      {mary, s} = put(s, first, "Typhoid Mary, Fractured")
      s = s |> pass_until(&(&1.turn == 3 and &1.step == :declare_attackers))
      r = declare(s, [mary])
      assert r.pending == nil and length(r.stack) == 1
      n = length(hand(r, first))
      r = resolve(r)

      assert Enum.count(
               [
                 mine(r, first, "Treasure") != [],
                 length(hand(r, first)) == n + 1,
                 life(r, second) == 18 and life(r, first) == 22
               ],
               & &1
             ) == 1

      s = State.event(s, {:discard, first, "Forest", 1})
      s = declare(s, [mary])
      assert options(s) == [modes: [0], modes: [1], modes: [2]]
      s = s |> act!({:modes, [2]}) |> resolve()
      assert life(s, second) == 18 and life(s, first) == 22
    end
  end

  describe "Locke Cole and Raffine" do
    test "Locke loots" do
      {s, first, second} = table()
      {locke, s} = put(s, first, "Locke Cole")
      s = s |> to_attacks() |> attack([locke]) |> to_trigger()
      assert life(s, second) == 18 and life(s, first) == 22
      n = length(hand(s, first))
      s = both_pass(s)
      assert decision(s).kind == :discard and length(hand(s, first)) == n + 1
      s = act!(s, hd(options(s)))
      assert length(hand(s, first)) == n
    end

    test "Raffine: an attacking creature connives X, the attackers as it resolves; one trigger" do
      {s, first, second} = table()

      {[raffine, bears, angel], s} =
        put_all(s, first, ["Raffine, Scheming Seer", "Grizzly Bears", "Serra Angel"])

      s = s |> pass_until(&(&1.turn == 3 and &1.step == :declare_attackers))
      s = State.update_player(s, first, &%{&1 | hand: []})
      {_, s} = give(s, first, "Sol Ring")
      {_, s} = on_top(s, first, "Rancor")
      s = declare(s, [bears, angel])
      refute permanent(raffine) in options(s)
      s = act!(s, permanent(bears))
      assert length(s.stack) == 1
      s = both_pass(s)
      # Two drawn, two discarded: Sol Ring, Rancor and a Plains in hand.
      assert length(hand(s, first)) == 3

      pick = fn s ->
        act!(
          s,
          Enum.find(options(s), fn {_, id} ->
            Enum.any?(State.hand(s, first), &(&1.id == id and &1.card.name != "Plains"))
          end)
        )
      end

      s = s |> pick.() |> pick.()
      assert counters(s, bears, :p1p1) == 2
      assert hand(s, first) == ["Plains"]
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> lands(second, "Mountain", 1) |> pass_until(&(&1.priority == second))
      s = s |> cast(bolt, [{:permanent, raffine}]) |> resolve()
      assert State.permanent(s, raffine).damage == 0
    end
  end

  describe "Elenda, the Dusk Rose" do
    test "a counter for each other creature that dies; Vampires with lifelink by her power as it was" do
      {s, first, second} = table()
      {elenda, s} = put(s, first, "Elenda, the Dusk Rose")
      {[a], s} = put_all(s, second, ["Grizzly Bears"])
      s = s |> bury(a) |> act!(:pass) |> resolve()
      assert counters(s, elenda, :p1p1) == 1
      s = s |> State.add_effect(elenda, %{power: 2}) |> bury(elenda) |> hold()
      vampires = mine(s, first, "Vampire")
      assert length(vampires) == 4

      for v <- vampires,
          do:
            assert(
              size(s, v.id) == {1, 1} and has?(s, v.id, :lifelink) and
                Characteristics.colours(s, v) == [:W]
            )
    end

    defp hold(s), do: s |> act!(:pass) |> resolve()
  end

  describe "Ghor-Clan Rampager" do
    test "bloodrush: an attacking creature gets +4/+4 and trample" do
      {s, first, _} = table()
      {[bears, angel], s} = put_all(s, first, ["Grizzly Bears", "Serra Angel"])
      s = s |> lands(first, "Mountain", 1) |> lands(first, "Forest", 1) |> to_attacks()
      {id, s} = give(s, first, "Ghor-Clan Rampager")
      s = declare(s, [bears])
      s = act!(s, {:activate_in_hand, id, 0})
      assert options(s) == [permanent(bears)]
      s = s |> act!(permanent(bears)) |> pay() |> resolve()
      assert size(s, bears) == {6, 6} and has?(s, bears, :trample) and size(s, angel) == {4, 4}
    end
  end

  describe "Wildsear, Scouring Maw" do
    test "an enchantment spell from hand cascades, also bestowed or an enchantment creature; not another spell, nor from elsewhere" do
      {s, first, _} = table()
      {[_w, bears], s} = put_all(s, first, ["Wildsear, Scouring Maw", "Grizzly Bears"])
      s = rich(s, first)
      {_, s} = on_top(s, first, "Llanowar Elves")
      {_, s} = on_top(s, first, "Trickster's Elk")
      {elk, s} = give(s, first, "Trickster's Elk")
      s1 = cast(s, elk)
      assert length(s1.stack) == 2
      s1 = both_pass(s1)
      s1 = finish(s1, fn d -> Enum.find(d.options, hd(d.options), &(&1 == :yes)) end)
      # The Elk on top costs as much: past it to the Elves.
      assert mine(s1, first, "Llanowar Elves") != []
      assert length(mine(s1, first, "Trickster's Elk")) == 1
      s2 = s |> act!({:cast_with, elk, :bestow}) |> act!(permanent(bears)) |> pay()
      assert length(s2.stack) == 2
      {plain, s3} = give(s, first, "Cloudblazer")
      assert length(cast(s3, plain).stack) == 1
    end
  end

  describe "Aang, at the Crossroads" do
    defp aang() do
      {s, first, second} = table()

      s =
        Enum.reduce(
          ["Forest", "Serra Angel", "Cloudblazer", "Grizzly Bears", "Rancor"],
          s,
          &(&2 |> on_top(first, &1) |> elem(1))
        )

      {id, s} = give(s, first, "Aang, at the Crossroads")
      s = s |> rich(first) |> cast(id) |> both_pass() |> both_pass()
      {s, first, second}
    end

    test "one creature card with mana value 4 or less of the top five; or none; the rest to the bottom" do
      {s, first, _} = aang()
      n = length(State.player(s, first).library)
      no = act!(s, if(:no in options(s), do: :no, else: List.last(options(s)))) |> finish()

      assert length(State.player(no, first).library) == n and
               mine(no, first, "Grizzly Bears") == []

      s = if :yes in options(s), do: act!(s, :yes), else: s

      s =
        if s.pending,
          do:
            s
            |> tap(&assert(length(Enum.filter(options(&1), fn o -> is_tuple(o) end)) == 1))
            |> act!(hd(options(s))),
          else: s

      s = finish(s)

      assert mine(s, first, "Grizzly Bears") != [] and
               length(State.player(s, first).library) == n - 1

      refute "Serra Angel" in hand(s, first)
    end

    test "another creature leaving: he transforms at the next upkeep, once, though several left" do
      {s, first, second} = table()

      {[aang, a, b], s} =
        put_all(s, first, ["Aang, at the Crossroads", "Grizzly Bears", "Grizzly Bears"])

      {theirs, s} = put(s, second, "Grizzly Bears")
      no = s |> bury(theirs) |> act!(:pass) |> pass_until(at(2, :main1))
      assert State.permanent(no, aang).card.name == "Aang, at the Crossroads"
      s = s |> bury(a) |> bury(b) |> act!(:pass) |> finish()
      s = pass_until(s, &(&1.turn == 2 and &1.step == :upkeep))
      s = finish(s)
      assert State.permanent(s, aang).card.name == "Aang, Destined Savior"
      assert size(s, aang) == {4, 4} and has?(s, aang, :flying)
      {forest, s} = put(s, first, "Forest")
      s = pass_until(s, &(&1.turn == 3 and &1.pending != nil and &1.step == :beginning_of_combat))
      s = s |> act!(permanent(forest)) |> resolve()
      assert size(s, forest) == {2, 2} and has?(s, forest, :haste) and has?(s, forest, :vigilance)
      assert types(s, forest) == [:land, :creature] or types(s, forest) == [:creature, :land]
      s = s |> bury(forest) |> act!(:pass) |> finish()
      assert [%{tapped: true, id: new}] = mine(s, first, "Forest")
      assert types(s, new) == [:land]
    end
  end

  describe "Kutzil, Malamet Exemplar" do
    test "one card for all creatures above their base power; opponents can't cast in your turn" do
      {s, first, second} = table()

      {[kutzil, a, b, plain], s} =
        put_all(s, first, [
          "Kutzil, Malamet Exemplar",
          "Grizzly Bears",
          "Serra Angel",
          "Grizzly Bears"
        ])

      s = s |> put_counters(a, %{p1p1: 1}) |> put_counters(b, %{p1p1: 1})
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> lands(second, "Mountain", 1)
      refute {:cast, bolt} in options(pass_until(s, &(&1.priority == second)))
      s = s |> to_attacks()
      n = length(hand(s, first))
      no = s |> attack([kutzil, plain]) |> to_trigger()
      assert no.stack == []
      s = s |> attack([a, b, plain]) |> to_trigger()
      assert length(s.stack) == 1
      assert length(hand(resolve(s), first)) == n + 1
      s = pass_until(s, &(&1.turn == 4 and &1.priority == second))
      {bolt, s} = give(s, second, "Lightning Bolt")
      assert {:cast, bolt} in options(s)
    end

    test "a */* creature's base power is what its text says; a set power is its base; Death's Shadow kinds aren't" do
      {s, first, _} = table()

      {[_, goyf, data], s} =
        put_all(s, first, ["Kutzil, Malamet Exemplar", "Nethergoyf", "Data, New Life"])

      s = Enum.reduce(["Forest", "Sol Ring"], s, &(&2 |> in_graveyard(first, &1) |> elem(1)))
      s = to_attacks(s)
      assert (s |> attack([goyf]) |> to_trigger()).stack == []
      # Counters: above the base 0.
      assert counters(s, data, :p1p1) == 1
      assert length((s |> attack([data]) |> to_trigger()).stack) == 1
    end
  end

  describe "Satya, Aetherflux Genius" do
    test "copies up to one nontoken; {E}{E} either way; sacrificed at the end step unless its mana value is paid" do
      {s, first, second} = table()
      {[satya, regent], s} = put_all(s, first, ["Satya, Aetherflux Genius", "Bloomvine Regent"])
      s = s |> to_attacks() |> declare([satya])
      assert :no_target in options(s)
      none = s |> act!(:no_target) |> resolve()
      assert energy(none, first) == 2
      assert Enum.empty?((none |> pass_until(at(3, :end))).stack)
      s = s |> act!(permanent(regent)) |> resolve()
      # The token's own trigger and that of the first.
      assert life(s, first) == 26
      assert [_, %{tapped: true, token: true} = token] = mine(s, first, "Bloomvine Regent")
      assert token.id in s.attackers
      s = s |> pass_until(at(3, :end)) |> both_pass()
      refute s.pending && :yes in options(s)
      s = resolve(s)
      refute on_battlefield?(s, token.id)
      assert energy(s, first) == 2 and second != first
    end
  end

  describe "Catharsis" do
    test "{W}{W} makes two green and white Kithkin, {R}{R} pumps with haste, both do both; evoke too" do
      for {plains, mountains, how} <- [
            {6, 0, :cast},
            {0, 6, :cast},
            {3, 3, :cast},
            {2, 0, :evoke},
            {0, 2, :evoke},
            {1, 1, :evoke}
          ] do
        {s, first, _} = table()
        {bears, s} = put(s, first, "Grizzly Bears")
        s = s |> lands(first, "Plains", plains) |> lands(first, "Mountain", mountains)
        {id, s} = give(s, first, "Catharsis")
        s = if how == :cast, do: cast(s, id), else: cast_with(s, id, :evoke)
        s = finish(s)
        kithkin = mine(s, first, "Kithkin")
        assert length(kithkin) == if(plains >= 2, do: 2, else: 0)

        if k = List.first(kithkin),
          do: assert(Enum.sort(Characteristics.colours(s, k)) == [:G, :W])

        assert has?(s, bears, :haste) == mountains >= 2
        assert elem(size(s, bears), 0) == if(mountains >= 2, do: 3, else: 2)
        assert length(mine(s, first, "Catharsis")) == if(how == :cast, do: 1, else: 0)
      end
    end
  end

  describe "Yorion, Sky Nomad" do
    test "any number of nonland permanents you own and control, back at the next end step under their owner" do
      {s, first, second} = table()
      {[blazer, ring, forest], s} = put_all(s, first, ["Cloudblazer", "Sol Ring", "Forest"])
      {stolen, s} = put(s, first, "Serra Angel")
      s = State.update_permanent(s, stolen, &%{&1 | owner: second})
      {id, s} = give(s, first, "Yorion, Sky Nomad")
      s = s |> rich(first) |> cast(id) |> both_pass() |> both_pass()
      for x <- [forest, stolen], do: refute(option(s, x))
      s = s |> act!(option(s, blazer))
      s = s |> act!(option(s, ring))
      s = if s.pending, do: act!(s, :done), else: s
      refute on_battlefield?(s, blazer) or on_battlefield?(s, ring)
      n = length(hand(s, first))
      s = s |> pass_until(at(1, :end)) |> finish()
      assert [_] = mine(s, first, "Cloudblazer")
      assert [_] = mine(s, first, "Sol Ring")
      assert life(s, first) == 22 and length(hand(s, first)) == n + 2
      assert Card.get("Yorion, Sky Nomad").power == 4
    end
  end
end
