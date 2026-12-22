defmodule Doppelgang.CardAuditS3WhiteTest do
  # On a Stick's white cards, against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Characteristics, State}

  defp permanent(id), do: {:target, {:permanent, id}}
  defp both_pass(s), do: s |> act!(:pass) |> act!(:pass)
  defp types(s, id), do: Characteristics.types(s, State.permanent(s, id))

  defp bury(s, id),
    do: s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)

  defp put_counters(s, id, c), do: State.update_permanent(s, id, &%{&1 | counters: c})
  defp option(s, id), do: Enum.find(options(s), &(is_tuple(&1) and id in Tuple.to_list(&1)))
  defp to_turn3_attack(s), do: pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
  defp declare(s, ids), do: ids |> Enum.reduce(s, &act!(&2, {:attack, &1})) |> act!(:done)

  describe "Angel of Invention" do
    test "two counters or two Servos, chosen as it resolves; Servos if she's gone; others get +1/+1" do
      {s, first, second} = table()
      {bears, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Grizzly Bears")
      {id, s} = give(s, first, "Angel of Invention")
      s = s |> rich(first) |> cast(id) |> both_pass()
      [%{id: angel}] = mine(s, first, "Angel of Invention")
      gone = s |> bury(angel) |> both_pass()
      gone = if gone.pending, do: act!(gone, List.last(options(gone))), else: gone
      assert length(mine(gone, first, "Servo")) == 2
      s = both_pass(s)
      a = act!(s, :yes)
      assert size(a, angel) == {4, 3} and mine(a, first, "Servo") == []
      b = act!(s, :no)
      assert size(b, angel) == {2, 1}
      assert [t, _] = mine(b, first, "Servo")
      assert size(b, t.id) == {2, 2} and types(b, t.id) == [:artifact, :creature]
      assert size(b, bears) == {3, 3} and size(b, theirs) == {2, 2}
    end
  end

  describe "Bulwark Ox" do
    test "saddled attack puts a counter; sacrificed, creatures with any counter get hexproof and indestructible" do
      {s, first, second} = table()
      {[ox, bears, angel], s} = put_all(s, first, ["Bulwark Ox", "Grizzly Bears", "Serra Angel"])
      {theirs, s} = put(s, second, "Grizzly Bears", counters: %{p1p1: 1})
      s = pass_until(s, at(3, :main1))
      s = act!(s, {:activate, ox, 1})
      s = act!(s, option(s, bears))
      s = if s.pending, do: act!(s, :done), else: s
      s = resolve(s)
      s = s |> to_turn3_attack() |> declare([ox])
      s = s |> act!(permanent(angel)) |> resolve()
      assert counters(s, angel, :p1p1) == 1
      s = put_counters(s, bears, %{stun: 1})
      s = s |> act!({:activate, ox, 0}) |> resolve()
      refute on_battlefield?(s, ox)
      for id <- [angel, bears], k <- [:hexproof, :indestructible], do: assert(has?(s, id, k))
      refute has?(s, theirs, :hexproof)
      s = pass_until(s, at(4, :main1))
      refute has?(s, angel, :hexproof)
    end
  end

  describe "Elesh Norn" do
    test "each source and each thing it damages: 2 life or {1}, its controller's choice" do
      {s, first, second} = table()
      {_, s} = put(s, first, "Elesh Norn")
      {bears, s} = put(s, first, "Grizzly Bears")
      {angel, s} = put(s, first, "Serra Angel")
      {foe, s} = put(s, second, "Grizzly Bears")
      s = s |> to_turn3_attack() |> declare([angel, bears])
      s = s |> pass_until(&(&1.pending != nil)) |> act!({:block, foe, bears}) |> act!(:done)
      s = pass_until(s, &(&1.stack != [] and &1.step == :combat_damage))
      # The Bears dealt damage to the attacker; the attackers' damage isn't an opponent's.
      assert length(s.stack) == 1
      s = both_pass(s)
      assert decision(s).player == second or life(s, second) == 14
      s = if s.pending, do: act!(s, List.last(options(s))), else: s
      s = finish(s, &if(:decline in &1.options, do: :decline, else: List.last(&1.options)))
      assert life(s, second) == 20 - 4 - 2
      assert life(s, first) == 20
    end

    test "damage to you too, paid with {1}: nothing lost" do
      {s, first, second} = table()
      {_, s} = put(s, second, "Elesh Norn")
      s = lands(s, first, "Mountain", 2)
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> cast(bolt, [{:player, second}]) |> both_pass()
      assert life(s, second) == 17 and length(s.stack) == 1
      s = both_pass(s)
      assert decision(s).player == first

      no =
        finish(
          s,
          &if(:decline in &1.options,
            do: :decline,
            else:
              List.last([:no | &1.options])
              |> then(fn o -> if :no in options(s), do: :no, else: o end)
          )
        )

      assert life(no, first) == 18

      yes =
        finish(s, fn d -> Enum.find(d.options, hd(d.options), &(&1 not in [:no, :decline])) end)

      assert life(yes, first) == 20
    end

    test "three other creatures: the Argent Etchings, and back again" do
      {s, first, second} = table()
      {norn, s} = put(s, first, "Elesh Norn")
      {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Grizzly Bears"])

      {[angel, ring, enchant, forest], s} =
        put_all(s, second, ["Serra Angel", "Sol Ring", "Enduring Courage", "Forest"])

      s = lands(s, first, "Plains", 3)
      refute {:activate, norn, 0} in options(s)
      {c, s} = put(s, first, "Grizzly Bears")
      s = act!(s, {:activate, norn, 0})

      s =
        Enum.reduce([a, b, c], s, fn id, s ->
          if o = option(s, id),
            do: act!(s, o),
            else: s |> pay() |> then(&act!(&1, option(&1, id)))
        end)

      s = s |> pay() |> both_pass()
      assert [%{counters: %{lore: 1}, id: saga}] = mine(s, first, "The Argent Etchings")
      s = finish(s)
      phyrexians = for o <- s.battlefield, o.token, o.controller == first, do: o
      assert length(phyrexians) == 5

      for o <- phyrexians,
          do:
            assert(
              size(s, o.id) == {2, 2} and :phyrexian in Characteristics.subtypes(s, o) and
                types(s, o.id) == [:artifact, :creature]
            )

      s = s |> pass_until(&(&1.turn == 3 and &1.step == :main1)) |> resolve()
      t = hd(phyrexians).id
      assert size(s, t) == {3, 3} and has?(s, t, :double_strike)
      s = s |> pass_until(&(&1.turn == 5 and &1.step == :main1))
      assert on_battlefield?(s, saga)
      s = resolve(s)
      for id <- [angel, enchant], do: refute(on_battlefield?(s, id))
      for id <- [ring, forest, t], do: assert(on_battlefield?(s, id))
      assert [%{counters: c}] = mine(s, first, "Elesh Norn")
      assert c == %{} and mine(s, first, "The Argent Etchings") == []
    end
  end

  describe "Guiding Hydra" do
    test "X counters; at your combat one of them may become one on each other creature of yours" do
      {s, first, second} = table()
      {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Serra Angel"])
      {theirs, s} = put(s, second, "Grizzly Bears")
      s = lands(s, first, "Plains", 3)
      {id, s} = give(s, first, "Guiding Hydra")
      s = s |> act!({:cast, id})

      s =
        s |> act!(Enum.find(options(s), &(&1 in [{:x, 2}, {:choose_x, 2}]))) |> pay() |> resolve()

      [%{id: hydra}] = mine(s, first, "Guiding Hydra")
      assert size(s, hydra) == {3, 2}
      s = pass_until(s, &(&1.step == :beginning_of_combat)) |> both_pass()
      no = act!(s, :no)
      assert size(no, hydra) == {3, 2} and counters(no, a, :p1p1) == 0
      s = act!(s, :yes)
      assert size(s, hydra) == {2, 1}

      assert counters(s, a, :p1p1) == 1 and counters(s, b, :p1p1) == 1 and
               counters(s, theirs, :p1p1) == 0
    end
  end

  describe "Hopeful Initiate" do
    test "trains with a stronger attacker; two counters among your creatures destroy an artifact or enchantment" do
      {s, first, second} = table()

      {[init, bears, bot], s} =
        put_all(s, first, ["Hopeful Initiate", "Grizzly Bears", "Nesting Bot"])

      {[ring, foe], s} = put_all(s, second, ["Sol Ring", "Grizzly Bears"])
      s = s |> lands(first, "Plains", 3) |> to_turn3_attack()
      assert declare(s, [init, bot]).stack == []
      s = declare(s, [init, bears])
      s = s |> bury(bears) |> resolve()
      assert size(s, init) == {2, 3}
      refute {:activate, init, 0} in options(s)
      s = put_counters(s, bot, %{p1p1: 1})
      s = s |> State.update_permanent(foe, &%{&1 | counters: %{p1p1: 3}})
      s = act!(s, {:activate, init, 0})

      s =
        Enum.reduce(1..8, s, fn _, s ->
          if s.pending,
            do:
              act!(
                s,
                Enum.find(
                  options(s),
                  hd(options(s)),
                  &(&1 == permanent(ring) or &1 == option(s, bot))
                )
              ),
            else: s
        end)

      assert counters(s, init, :p1p1) == 0 and counters(s, bot, :p1p1) == 0 and
               counters(s, foe, :p1p1) == 3

      s = pay(s)

      s = resolve(s)
      refute on_battlefield?(s, ring)
    end
  end

  describe "Mentor of the Meek" do
    test "power 2 or less as it enters, counters and effects counted: {1} for one card" do
      {s, first, _} = table()
      {_, s} = put(s, first, "Mentor of the Meek")
      s = s |> lands(first, "Forest", 9) |> lands(first, "Plains", 5)
      {bears, s} = give(s, first, "Grizzly Bears")
      n = length(hand(s, first))
      s = s |> cast(bears) |> both_pass() |> both_pass()

      no =
        finish(s, &Enum.find(&1.options, List.last(&1.options), fn o -> o in [:no, :decline] end))

      assert length(hand(no, first)) == n - 1
      s = finish(s, fn d -> Enum.find(d.options, hd(d.options), &(&1 == :yes)) end)
      assert length(hand(s, first)) == n
      {hydra, s1} = give(s, first, "Guiding Hydra")
      s1 = act!(s1, {:cast, hydra})

      s1 =
        s1
        |> act!(Enum.find(options(s1), &(&1 in [{:x, 2}, {:choose_x, 2}])))
        |> pay()
        |> both_pass()

      # A 3/2 as it enters.
      assert s1.stack == []
      {_, s2} = put(s, first, "Angel of Invention")
      {bears, s2} = give(s2, first, "Grizzly Bears")
      s2 = s2 |> cast(bears) |> both_pass()
      assert s2.stack == []
    end
  end

  describe "Nesting Bot" do
    test "starts the engines at 1, up once a turn of yours; at 4 it gets +1/+0; a Servo as it dies" do
      {s, first, second} = table()
      {id, s} = give(s, first, "Nesting Bot")
      s = s |> lands(first, "Plains", 1) |> cast(id) |> resolve()
      [%{id: bot}] = mine(s, first, "Nesting Bot")
      assert State.player(s, first).speed == 1 and size(s, bot) == {1, 1}
      s = lands(s, first, "Mountain", 2)

      s =
        Enum.reduce(1..2, s, fn _, s ->
          {bolt, s} = give(s, first, "Lightning Bolt")
          s |> cast(bolt, [{:player, second}]) |> resolve()
        end)

      assert State.player(s, first).speed == 2
      s = State.update_player(s, first, &%{&1 | speed: 4})
      assert size(s, bot) == {2, 1}
      s = s |> bury(bot) |> act!(:pass) |> resolve()
      assert [%{token: true}] = mine(s, first, "Servo")
    end
  end

  describe "Restoration Angel" do
    test "exiles a non-Angel of yours and returns it under your control, one you took too" do
      {s, first, second} = table()
      {[blazer, serra], s} = put_all(s, first, ["Cloudblazer", "Serra Angel"])
      {stolen, s} = put(s, first, "Agonasaur Rex", counters: %{p1p1: 1})
      s = State.update_permanent(s, stolen, &%{&1 | owner: second})
      {theirs, s} = put(s, second, "Grizzly Bears")
      {id, s} = give(s, first, "Restoration Angel")
      s = s |> rich(first) |> cast(id) |> both_pass()
      assert permanent(blazer) in options(s) and permanent(stolen) in options(s)
      refute permanent(serra) in options(s) or permanent(theirs) in options(s)
      a = s |> act!(permanent(blazer)) |> both_pass()
      assert act!(a, :no) |> on_battlefield?(blazer)
      a = a |> act!(:yes) |> finish()
      assert life(a, first) == 22 and mine(a, first, "Cloudblazer") != []
      b = s |> act!(permanent(stolen)) |> both_pass() |> act!(:yes) |> finish()

      assert [%{owner: ^second, counters: %{}, summoning_sick: true}] =
               mine(b, first, "Agonasaur Rex")

      b = pass_until(b, at(3, :main1))
      assert mine(b, first, "Agonasaur Rex") != []
    end
  end

  describe "Starfield Shepherd" do
    test "a basic Plains or a creature card with mana value 1 or less, X being 0; warp" do
      {s, first, _} = table()
      s = State.update_player(s, first, &%{&1 | library: []})
      {no1, s} = on_top(s, first, "Scattered Groves")
      {no2, s} = on_top(s, first, "Grizzly Bears")
      {no3, s} = on_top(s, first, "Sol Ring")
      {plains, s} = on_top(s, first, "Plains")
      {elf, s} = on_top(s, first, "Llanowar Elves")
      {hydra, s} = on_top(s, first, "Guiding Hydra")
      {id, s} = give(s, first, "Starfield Shepherd")
      s = s |> lands(first, "Plains", 2) |> cast_with(id, :warp) |> both_pass() |> both_pass()
      for x <- [plains, elf, hydra], do: assert(option(s, x))
      for x <- [no1, no2, no3], do: refute(option(s, x))
      s = s |> act!(option(s, elf)) |> finish()
      assert "Llanowar Elves" in hand(s, first)
      s = s |> pass_until(at(1, :end)) |> resolve()
      assert [%{card: %{name: "Starfield Shepherd"}}] = State.player(s, first).exile
    end
  end

  describe "Twinmaw Stormbrood" do
    test "Charring Bite: 5 to a creature without flying, then shuffled in; countered, to the graveyard" do
      {s, first, second} = table()
      {[bears, angel], s} = put_all(s, second, ["Grizzly Bears", "Serra Angel"])
      {id, s} = give(s, first, "Twinmaw Stormbrood")
      s = s |> lands(first, "Mountain", 2) |> act!({:cast_with, id, :omen})
      assert options(s) == [permanent(bears)]
      s = s |> act!(permanent(bears)) |> pay()
      fizzled = s |> bury(bears) |> resolve()
      assert graveyard(fizzled, first) == ["Twinmaw Stormbrood"]
      s = resolve(s)
      refute on_battlefield?(s, bears)
      assert on_battlefield?(s, angel) and graveyard(s, first) == []
      assert Enum.any?(State.player(s, first).library, &(&1.card.name == "Twinmaw Stormbrood"))
    end
  end

  describe "Zack Fair" do
    test "all his counters and one Equipment that was on him, chosen as it resolves; indestructible" do
      {s, first, second} = table()
      {id, s} = give(s, first, "Zack Fair")
      s = s |> lands(first, "Plains", 2) |> cast(id) |> resolve()
      [%{id: zack}] = mine(s, first, "Zack Fair")
      assert size(s, zack) == {1, 2}
      {[bears, a, b], s} = put_all(s, first, ["Grizzly Bears", "Bonesplitter", "Bonesplitter"])
      {theirs, s} = put(s, second, "Grizzly Bears")
      s = s |> State.set_attached(a, zack) |> State.set_attached(b, zack)
      s = put_counters(s, zack, %{p1p1: 2, flying: 1})
      s = act!(s, {:activate, zack, 0})
      refute permanent(theirs) in options(s)
      s = s |> act!(permanent(bears)) |> pay() |> both_pass()
      assert option(s, a) && option(s, b)
      s = s |> act!(option(s, b)) |> resolve()

      assert State.permanent(s, b).attached_to == bears and
               State.permanent(s, a).attached_to == nil

      assert counters(s, bears, :p1p1) == 2 and has?(s, bears, :flying) and
               has?(s, bears, :indestructible)

      assert size(s, bears) == {6, 4}
    end

    test "with no Equipment, the counters still" do
      {s, first, _} = table()
      {[zack, bears], s} = put_all(s, first, ["Zack Fair", "Grizzly Bears"])
      s = s |> put_counters(zack, %{p1p1: 1}) |> lands(first, "Plains", 1)
      s = s |> activate(zack, 0, [permanent(bears)]) |> resolve()
      assert size(s, bears) == {3, 3}
    end
  end
end
