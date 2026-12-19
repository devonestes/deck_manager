defmodule Doppelgang.FdnCardsATest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Object, Oracle, State}

  defp card(text) do
    {:ok, card, _} = Oracle.parse(text)
    struct!(Card, card)
  end

  defp put_card(s, p, card, attrs \\ []) do
    object = struct!(Object, [id: s.next_id, card: card, owner: p, controller: p] ++ attrs)
    {object.id, %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}}
  end

  defp hand(s, p, card) do
    object = %Object{id: s.next_id, card: card, owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | hand: [object | &1.hand]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  defp in_graveyard(s, p, card) do
    object = %Object{id: s.next_id, card: card, owner: p, controller: p, moved: s.turn}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  @bear "Test Bear {1}\nCreature — Bear 2/2"

  # Casts Murder at `target` for `p`, and resolves it.
  defp kill(s, p, target) do
    s = lands(s, p, "Swamp", 3)
    {murder, s} = give(s, p, "Murder")
    s |> cast(murder, [{:permanent, target}]) |> resolve()
  end

  defp main(s), do: pass_until(s, at(1, :main1))

  describe "a noncreature or Dragon spell" do
    @whelp "Test Whelp {2}{R}\nCreature — Dragon 2/2\nFlying\nWhenever you cast a noncreature or Dragon spell, this creature deals 1 damage to each opponent."

    test "reads as one spell kind with either quality" do
      [trigger] = card(@whelp).triggers

      assert trigger.when ==
               {:cast,
                {:spell,
                 [{:any_of, [[not_type: :creature], [subtypes: [:dragon]]]}, {:controller, :you}]},
                %{}}
    end

    test "a noncreature spell, a Dragon spell, but not another creature spell, deal damage" do
      dragon = card("Test Drake {R}\nCreature — Dragon 1/1")

      run = fn spell ->
        {s, first, second} = start()
        {_, s} = put_card(s, first, card(@whelp))
        s = lands(s, first, "Mountain", 1)
        {id, s} = hand(s, first, spell)
        s = main(s)
        s = s |> cast(id) |> resolve()
        life(s, second)
      end

      assert run.(card("Test Bolt {R}\nInstant\nDraw a card.")) == 19
      assert run.(dragon) == 19
      assert run.(card("Test Cub {R}\nCreature — Bear 1/1")) == 20
    end
  end

  describe "dies, if it wasn't a Demon" do
    @vessel "Test Vessel {2}{B}\nCreature — Human Cleric 2/1\nWhen this creature dies, if it wasn't a Demon, return it to the battlefield under its owner's control with two +1/+1 counters on it. It's a Demon in addition to its other types."

    test "returns once as a Demon with two counters, then stays dead" do
      {s, first, _} = start()
      {id, s} = put_card(s, first, card(@vessel))
      s = main(s) |> kill(first, id)
      assert [vessel] = Enum.filter(s.battlefield, &(&1.card.name == "Test Vessel"))
      assert vessel.counters == %{p1p1: 2}
      assert :demon in Characteristics.subtypes(s, vessel)

      s = kill(s, first, vessel.id)
      refute Enum.any?(s.battlefield, &(&1.card.name == "Test Vessel"))
      assert "Test Vessel" in graveyard(s, first)
    end
  end

  describe "dies, if it had a revival counter on it" do
    @cat "Savannah Lions {1}{B}{B}\nCreature — Cat 1/1\nThis creature enters with eight revival counters on it if you cast it.\nWhen this creature dies, if it had a revival counter on it, return it to the battlefield with one fewer revival counter on it at the beginning of the next end step."

    test "enters with eight counters when cast" do
      assert card(@cat).enters_with_if == [cast: %{revival: 8}]
    end

    test "comes back at the end step with one fewer counter, and not without any" do
      {s, first, _} = start()
      {id, s} = put_card(s, first, card(@cat), counters: %{revival: 1})
      s = main(s) |> kill(first, id)
      refute Enum.any?(s.battlefield, &(&1.card.name == "Savannah Lions"))
      s = pass_until(s, &Enum.any?(&1.battlefield, fn o -> o.card.name == "Savannah Lions" end))
      [cat] = Enum.filter(s.battlefield, &(&1.card.name == "Savannah Lions"))
      assert cat.counters == %{}

      s = kill(s, first, cat.id)
      s = pass_until(s, &(&1.turn == 2))
      refute Enum.any?(s.battlefield, &(&1.card.name == "Savannah Lions"))
    end
  end

  describe "morbid, at the beginning of your end step" do
    @warden "Test Warden {1}{B}\nCreature — Elf 3/4\nMorbid — At the beginning of your end step, if a creature died this turn, choose one —\n• You gain 2 life.\n• You draw a card and you lose 1 life."

    test "only if a creature died, and its controller chooses a mode" do
      {s, first, _} = start()
      {_, s} = put_card(s, first, card(@warden))
      {bear, s} = put_card(s, first, card(@bear))
      s = main(s)
      quiet = pass_until(s, &(&1.step == :end and &1.turn == 1))
      assert quiet.stack == []
      assert life(quiet, first) == 20

      s = kill(s, first, bear)
      s = pass_until(s, &(&1.step == :end and &1.pending != nil))
      s = act!(s, hd(options(s))) |> resolve()
      assert life(s, first) in [22, 19]
    end
  end

  # The cards below borrow the name of a card the engine knows (as `Savannah Lions` does
  # above): what's read from the text is what plays, but events look a name up.

  describe "kicked: any number of target creatures" do
    @resilience "Burst Lightning {W}\nInstant\nKicker {2}{W}\nTarget creature you control gains indestructible until end of turn. If this spell was kicked, instead any number of target creatures you control gain indestructible until end of turn."

    test "reads the targets for a kicked spell apart from the printed one" do
      c = card(@resilience)
      assert c.spell.targets == [creature: [controller: :you]]
      assert c.spell.kicked_targets == [any_number_of: {:creature, [controller: :you]}]
    end

    test "kicked, every chosen creature survives destruction" do
      {s, first, _} = start()
      {a, s} = put(s, first, "Savannah Lions")
      {b, s} = put(s, first, "Savannah Lions")
      {c, s} = put(s, first, "Savannah Lions")
      s = lands(s, first, "Plains", 4)
      {spell, s} = hand(s, first, card(@resilience))
      s = main(s)
      s = act!(s, {:cast, spell})
      s = act!(s, :kick)
      assert {:target, {:permanent, a}} in options(s)
      assert :done in options(s)
      s = act!(s, {:target, {:permanent, a}})
      s = act!(s, {:target, {:permanent, b}})
      refute {:target, {:permanent, a}} in options(s)
      s = s |> act!(:done) |> pay() |> resolve()

      for id <- [a, b],
          do: assert(:indestructible in Characteristics.keywords(s, State.permanent(s, id)))

      refute :indestructible in Characteristics.keywords(s, State.permanent(s, c))
    end

    test "unkicked, it's one target" do
      {s, first, _} = start()
      {a, s} = put(s, first, "Savannah Lions")
      {b, s} = put(s, first, "Savannah Lions")
      s = lands(s, first, "Plains", 1)
      {spell, s} = hand(s, first, card(@resilience))
      s = main(s)
      s = act!(s, {:cast, spell})
      s = s |> act!({:target, {:permanent, a}}) |> pay() |> resolve()
      assert :indestructible in Characteristics.keywords(s, State.permanent(s, a))
      refute :indestructible in Characteristics.keywords(s, State.permanent(s, b))
    end
  end

  describe "gains flashback until end of turn" do
    @sphinx "Savannah Lions {2}{U}{U}\nCreature — Sphinx 3/3\nFlying\nWhenever this creature attacks, target instant or sorcery card in your graveyard gains flashback until end of turn. The flashback cost is equal to that card's mana cost."

    test "the card is cast from the graveyard for its mana cost, then exiled" do
      {s, first, second} = start()
      {sphinx, s} = put_card(s, first, card(@sphinx))
      {opt, s} = in_graveyard(s, first, Card.get("Shock"))
      s = lands(s, first, "Mountain", 1)
      s = to_attacks(s)
      refute {:flashback, opt} in options(s)
      s = s |> act!({:attack, sphinx}) |> act!(:done)
      s = pass_until(s, &(&1.pending != nil or &1.stack != []))
      s = if decision(s).kind == :target, do: act!(s, {:target, {:card, opt}}), else: s
      s = resolve(s)
      assert {:flashback, opt} in options(s)
      s = act!(s, {:flashback, opt})
      s = act!(s, {:target, {:player, second}}) |> pay() |> resolve()
      assert life(s, second) == 18
      refute "Shock" in graveyard(s, first)
      assert Enum.any?(State.player(s, first).exile, &(&1.card.name == "Shock"))
    end

    test "only until end of turn" do
      {s, first, _} = start()
      {sphinx, s} = put_card(s, first, card(@sphinx))
      {opt, s} = in_graveyard(s, first, Card.get("Shock"))
      s = lands(s, first, "Mountain", 1)
      s = to_attacks(s)
      s = s |> act!({:attack, sphinx}) |> act!(:done)
      s = pass_until(s, &(&1.pending != nil or &1.stack != []))
      s = if decision(s).kind == :target, do: act!(s, {:target, {:card, opt}}), else: s
      s = resolve(s)
      s = pass_until(s, &(&1.turn == 4 and &1.step == :main1 and &1.priority != nil))
      refute {:flashback, opt} in options(s)
    end
  end

  describe "may cast target Zombie creature card from your graveyard this turn" do
    @zul "Savannah Lions {1}{B}\nLegendary Creature — Zombie Warlock 2/2\n{T}: You may cast target Zombie creature card from your graveyard this turn."
    @zombie "Savannah Lions {1}{B}\nCreature — Zombie 2/2"

    test "that card, and only it, may be cast from the graveyard this turn" do
      {s, first, _} = start()
      {zul, s} = put_card(s, first, card(@zul))
      {zombie, s} = in_graveyard(s, first, card(@zombie))
      {bear, s} = in_graveyard(s, first, card(@bear))
      s = lands(s, first, "Swamp", 2)
      s = main(s)
      refute {:cast_with, zombie, :permitted} in options(s)
      s = act!(s, {:activate, zul, 0})
      s = if decision(s).kind == :target, do: act!(s, {:target, {:card, zombie}}), else: s
      refute {:card, bear} in for({:target, t} <- options(s), do: t)
      s = s |> pay() |> resolve()
      assert {:cast_with, zombie, :permitted} in options(s)
      refute {:cast_with, bear, :permitted} in options(s)
      s = act!(s, {:cast_with, zombie, :permitted}) |> pay() |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.subtypes == [:zombie]))
    end
  end

  describe "exile target creature card from a graveyard that was put there this turn" do
    @harvester "Savannah Lions {1}{B}{B}\nCreature — Demon Warlock 3/2\n{T}: Exile target creature card from a graveyard that was put there this turn. Create a token that's a copy of it, except it's a Nightmare in addition to its other types. Then exile all other Nightmare tokens you control."

    test "only a card put there this turn is a target" do
      {s, first, second} = start()
      {harvester, s} = put_card(s, first, card(@harvester))
      {old, s} = in_graveyard(s, second, card(@bear))

      s =
        State.update_player(s, second, fn p ->
          %{p | graveyard: for(o <- p.graveyard, do: %{o | moved: 0})}
        end)

      s = main(s)
      refute {:activate, harvester, 0} in options(s)
      assert old != nil
    end

    test "copies it as a Nightmare, replacing the Nightmare of the turn before" do
      {s, first, second} = start()
      {harvester, s} = put_card(s, first, card(@harvester))
      {lions, s} = put(s, second, "Savannah Lions")

      {old_token, s} =
        put_card(s, first, card("Savannah Lions {1}\nCreature — Nightmare 1/1"), token: true)

      s = main(s)
      s = kill(s, first, lions)
      [dead] = for(o <- State.player(s, second).graveyard, do: o)

      s = act!(s, {:activate, harvester, 0})
      s = if decision(s).kind == :target, do: act!(s, {:target, {:card, dead.id}}), else: s
      s = resolve(s)

      [token] = Enum.filter(s.battlefield, &(&1.token and &1.controller == first))
      assert token.card.name == "Savannah Lions"
      assert :nightmare in Characteristics.subtypes(s, token)
      assert token.id != old_token
      refute on_battlefield?(s, old_token)
      assert State.player(s, second).graveyard == []
    end
  end

  describe "cards exiled with stash counters" do
    @tinybones "Savannah Lions {1}{B}\nLegendary Creature — Skeleton Rogue 1/3\nWhenever an opponent discards a card, exile it from their graveyard with a stash counter on it.\nDuring your turn, you may play cards you don't own with stash counters on them from exile, and mana of any type can be spent to cast those spells.\n{3}{B}, {T}: Each opponent discards a card. Activate only as a sorcery."

    defp discard_with_tinybones(card_name) do
      {s, first, second} = start()
      {tiny, s} = put_card(s, first, card(@tinybones))
      s = State.update_player(s, second, &%{&1 | hand: []})
      {_, s} = give(s, second, card_name)
      s = lands(s, first, "Swamp", 5)
      s = main(s)
      s = act!(s, {:activate, tiny, 0}) |> pay() |> resolve()
      s = if decision(s).kind == :discard, do: act!(s, hd(options(s))), else: s
      s = resolve(s)
      {s, first, second}
    end

    test "the discarded card is exiled with a stash counter" do
      {s, _, second} = discard_with_tinybones("Shock")
      assert [exiled] = State.player(s, second).exile
      assert exiled.card.name == "Shock"
      assert exiled.counters == %{stash: 1}
      assert State.player(s, second).graveyard == []
    end

    test "it's cast with mana of any type, only on its controller's turn" do
      {s, first, second} = discard_with_tinybones("Shock")
      [exiled] = State.player(s, second).exile
      assert {:cast_with, exiled.id, :exile_permission} in options(s)

      cast_now = act!(s, {:cast_with, exiled.id, :exile_permission})
      cast_now = cast_now |> act!({:target, {:player, second}}) |> pay() |> resolve()
      assert life(cast_now, second) == 18
      assert State.player(cast_now, second).exile == []

      s = s |> pass_until(&(&1.active == second and &1.step == :main1 and &1.priority != nil))
      refute {:cast_with, exiled.id, :exile_permission} in options(s)
      assert first != second
    end

    test "a land is played from exile" do
      {s, first, second} = discard_with_tinybones("Mountain")
      [exiled] = State.player(s, second).exile
      assert {:play_exiled_land, exiled.id} in options(s)
      s = act!(s, {:play_exiled_land, exiled.id})
      assert Enum.any?(s.battlefield, &(&1.card.name == "Mountain" and &1.controller == first))
    end
  end

  describe "cast from the graveyard by removing counters from among creatures" do
    @wurm "Savannah Lions {4}{G}{G}\nCreature — Wurm 7/7\nTrample\nYou may cast this card from your graveyard by removing six counters from among creatures you control in addition to paying its other costs."

    test "needs six counters among creatures, and removes them as it's cast" do
      {s, first, _} = start()
      {wurm, s} = in_graveyard(s, first, card(@wurm))
      {a, s} = put_card(s, first, card(@bear), counters: %{p1p1: 2})
      {b, s} = put_card(s, first, card(@bear), counters: %{p1p1: 1})
      s = lands(s, first, "Forest", 6)
      s = main(s)
      refute {:cast_with, wurm, :from_graveyard} in options(s)

      {c, s} = put_card(s, first, card(@bear), counters: %{p1p1: 5})
      assert {:cast_with, wurm, :from_graveyard} in options(s)

      s = act!(s, {:cast_with, wurm, :from_graveyard})
      s = pay_with_counters(s)
      s = s |> pay() |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.subtypes == [:wurm]))

      remaining =
        for id <- [a, b, c], do: Enum.sum(Map.values(State.permanent(s, id).counters))

      assert Enum.sum(remaining) == 2
    end

    defp pay_with_counters(s) do
      case decision(s) do
        %{kind: :remove_counter_cost, options: [option | _]} ->
          s |> act!(option) |> pay_with_counters()

        _ ->
          s
      end
    end
  end
end
