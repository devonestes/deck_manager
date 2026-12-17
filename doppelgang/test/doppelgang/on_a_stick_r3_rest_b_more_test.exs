defmodule Doppelgang.OnAStickR3RestBMoreTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp counters(s, id), do: State.permanent(s, id).counters

  # "Up to" targets left unchosen.
  defp no_more_targets(s),
    do: if(decision(s).kind == :target, do: s |> act!(:no_target) |> no_more_targets(), else: s)

  defp graveyard!(s, p, names) do
    cards =
      for {name, i} <- Enum.with_index(names),
          do: %Doppelgang.Object{
            id: 900 + i,
            card: Doppelgang.Card.get(name),
            owner: p,
            controller: p
          }

    State.update_player(s, p, &%{&1 | graveyard: cards})
  end

  describe "distributing counters among targets (601.2d, 603.3d)" do
    test "Verdurous Gearhulk divides four counters among the creatures chosen" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 5)
      {a, s} = put(s, first, "Grizzly Bears")
      {b, s} = put(s, first, "Llanowar Elves")
      {gearhulk, s} = give(s, first, "Verdurous Gearhulk")
      s = s |> main(first) |> cast(gearhulk) |> resolve()
      s = s |> act!({:target, {:permanent, a}}) |> act!({:target, {:permanent, b}})
      s = no_more_targets(s)
      assert decision(s).kind == :divide
      assert options(s) == [{:divide, 1}, {:divide, 2}, {:divide, 3}]
      s = s |> act!({:divide, 3}) |> resolve()
      assert counters(s, a) == %{p1p1: 3}
      assert counters(s, b) == %{p1p1: 1}
    end

    test "with one target it gets them all" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 5)
      {a, s} = put(s, first, "Grizzly Bears")
      {gearhulk, s} = give(s, first, "Verdurous Gearhulk")
      s = s |> main(first) |> cast(gearhulk) |> resolve()
      s = s |> act!({:target, {:permanent, a}}) |> no_more_targets() |> resolve()
      assert counters(s, a) == %{p1p1: 4}
    end

    test "Omnivorous Flytrap doubles the counters with six card types in the graveyard" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 3)
      {a, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
      {flytrap, s} = give(s, first, "Omnivorous Flytrap")

      s =
        graveyard!(s, first, [
          "Forest",
          "Mind Stone",
          "Llanowar Elves",
          "Lightning Bolt",
          "Divination",
          "Phyrexian Arena"
        ])

      s = s |> main(first) |> cast(flytrap) |> resolve()
      s = s |> act!({:target, {:permanent, a}}) |> no_more_targets() |> resolve()
      assert counters(s, a) == %{p1p1: 6}
    end
  end

  describe "if a creature is destroyed this way (701.8)" do
    test "Noxious Gearhulk gains life equal to the destroyed creature's toughness" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 6)
      {bears, s} = put(s, second, "Grizzly Bears")
      {gearhulk, s} = give(s, first, "Noxious Gearhulk")
      s = s |> main(first) |> cast(gearhulk) |> resolve()
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      assert %{kind: :may} = decision(s)
      s = act!(s, :yes)
      refute on_battlefield?(s, bears)
      assert life(s, first) == 22
    end

    test "no life for a creature that wasn't destroyed" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 6)
      {bears, s} = put(s, second, "Darksteel Myr")
      {gearhulk, s} = give(s, first, "Noxious Gearhulk")
      s = s |> main(first) |> cast(gearhulk) |> resolve()
      s = s |> act!({:target, {:permanent, bears}}) |> resolve() |> act!(:yes)
      assert on_battlefield?(s, bears)
      assert life(s, first) == 20
    end
  end

  describe "putting counters (122.6)" do
    defp hand_size(s, p), do: length(State.player(s, p).hand)

    test "Mikey & Leo draws once when you put counters on creatures you control" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 5)
      {_mikey, s} = put(s, first, "Mikey & Leo, Chaos & Order")
      {a, s} = put(s, first, "Grizzly Bears")
      {gearhulk, s} = give(s, first, "Verdurous Gearhulk")
      s = main(s, first)
      before = hand_size(s, first)
      s = s |> cast(gearhulk) |> resolve()
      s = s |> act!({:target, {:permanent, a}}) |> no_more_targets() |> resolve()
      s = resolve(s)
      assert hand_size(s, first) == before - 1 + 1
    end

    test "a creature entering with counters has them put on it by its controller" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 2)
      {_mikey, s} = put(s, first, "Mikey & Leo, Chaos & Order")
      {_renata, s} = put(s, first, "Renata, Called to the Hunt")
      {bears, s} = give(s, first, "Grizzly Bears")
      s = main(s, first)
      before = hand_size(s, first)
      s = s |> cast(bears) |> resolve() |> resolve()
      assert hand_size(s, first) == before
    end
  end

  describe "descend (701.58b) and -X/-X" do
    test "Stalactite Stalker doesn't grow if you didn't descend" do
      {s, first, _} = start()
      {stalker, s} = put(s, first, "Stalactite Stalker")
      s = s |> State.update_player(first, &%{&1 | lands_played: 1}) |> pass_until(at(1, :end))
      assert counters(s, stalker) == %{}
      assert decision(s).kind == :priority
    end

    test "its sacrifice gives -X/-X, X its power as it last existed" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 3)
      {stalker, s} = put(s, first, "Stalactite Stalker", counters: %{p1p1: 1})
      {bears, s} = put(s, second, "Grizzly Bears")
      s = main(s, first)
      s = s |> act!({:activate, stalker, 0}) |> act!({:target, {:permanent, bears}}) |> pay()
      s = resolve(s)
      refute on_battlefield?(s, bears)
    end

    test "a permanent card put into your graveyard means you descended" do
      {s, first, _} = start()
      s = lands(s, first, "Swamp", 2)
      {stalker, s} = put(s, first, "Stalactite Stalker")
      {elves, s} = put(s, first, "Llanowar Elves")
      {_, s} = State.leave_battlefield(s, State.permanent(s, elves), :graveyard)
      s = s |> State.update_player(first, &%{&1 | lands_played: 1}) |> pass_until(at(1, :end))
      s = resolve(s)
      assert counters(s, stalker) == %{p1p1: 1}
    end
  end

  describe "modes chosen at random (706.2)" do
    test "Typhoid Mary's mode is random unless you discarded a card this turn" do
      {s, first, _} = start()
      {mary, s} = put(s, first, "Typhoid Mary, Fractured")
      s = s |> to_attacks() |> act!({:attack, mary}) |> act!(:done)
      refute decision(s).kind == :choose_modes
      assert [%{modes: [_]}] = s.stack

      {s, first, _} = start()
      {mary, s} = put(s, first, "Typhoid Mary, Fractured")
      s = to_attacks(s)
      s = State.event(s, {:discard, first, "Plains", nil})
      s = s |> act!({:attack, mary}) |> act!(:done)

      assert %{kind: :choose_modes, options: [{:modes, [0]}, {:modes, [1]}, {:modes, [2]}]} =
               decision(s)
    end
  end

  describe "Thalia and The Gitrog Monster" do
    defp enter(s, p, name) do
      {id, s} = give(s, p, name)
      {object, s} = State.move(s, p, :hand, id, :battlefield)
      {object.tapped, s}
    end

    test "creatures and nonbasic lands opponents control enter tapped" do
      {s, first, second} = start()
      {_thalia, s} = put(s, first, "Thalia and The Gitrog Monster")
      {tapped, s} = enter(s, second, "Grizzly Bears")
      assert tapped
      {tapped, s} = enter(s, second, "Forest")
      refute tapped
      {tapped, s} = enter(s, first, "Grizzly Bears")
      refute tapped
      {tapped, _} = enter(s, second, "Arid Mesa")
      assert tapped
    end

    test "attacking sacrifices a creature or land, then draws" do
      {s, first, _} = start()
      {thalia, s} = put(s, first, "Thalia and The Gitrog Monster")
      {forest, s} = put(s, first, "Forest")
      s = s |> to_attacks() |> act!({:attack, thalia}) |> act!(:done)
      s = pass_until(s, &(&1.pending != nil))
      assert {:sacrifice, forest} in options(s)
      refute Enum.any?(options(s), &match?({:sacrifice, id} when id not in [forest, thalia], &1))
    end
  end

  describe "the exiled card (607.2a)" do
    test "Skyclave Apparition's leaving gives the exiled card's owner an X/X Illusion" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 3)
      {bears, s} = put(s, second, "Grizzly Bears")
      {apparition, s} = give(s, first, "Skyclave Apparition")
      s = s |> main(first) |> cast(apparition) |> resolve()
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      refute on_battlefield?(s, bears)
      [skyclave] = Enum.filter(s.battlefield, &(&1.card.name == "Skyclave Apparition"))
      {_, s} = State.leave_battlefield(s, skyclave, :graveyard)
      s = pass_until(s, &(&1.stack != [])) |> resolve()
      assert [token] = Enum.filter(s.battlefield, & &1.token)
      assert token.controller == second
      assert {token.card.power, token.card.toughness} == {2, 2}
    end
  end

  describe "becoming a type for good (611.2a)" do
    test "Olivia makes the entering creature a Vampire with a counter and haste" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 2)
      {_olivia, s} = put(s, first, "Olivia, Mobilized for War")
      {_card, s} = give(s, first, "Lightning Bolt")
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> main(first) |> cast(bears) |> resolve()
      s = resolve(s)
      assert %{kind: :may} = decision(s)
      s = act!(s, :yes)
      s = if decision(s).kind == :discard, do: act!(s, hd(options(s))), else: s
      [b] = Enum.filter(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      assert b.counters == %{p1p1: 1}
      assert :vampire in Doppelgang.Characteristics.subtypes(s, b)
      assert :bear in Doppelgang.Characteristics.subtypes(s, b)
      s = pass_until(s, at(2, :upkeep))
      assert :vampire in Doppelgang.Characteristics.subtypes(s, State.permanent(s, b.id))
    end
  end

  describe "attacking the player with the most life" do
    defp attack_with_preacher(life_first, life_second) do
      {s, first, second} = start()
      {preacher, s} = put(s, first, "Preacher of the Schism")
      s = State.update_player(s, first, &%{&1 | life: life_first})
      s = State.update_player(s, second, &%{&1 | life: life_second})
      s |> to_attacks() |> act!({:attack, preacher}) |> act!(:done)
    end

    test "tied: both of Preacher's abilities trigger" do
      assert %{kind: :order_triggers} = decision(attack_with_preacher(20, 20))
    end

    test "only the one whose player has the most life" do
      s = attack_with_preacher(20, 10)
      assert [%{ability: %{effects: [{:draw, 1, :you}, _]}}] = s.stack
      s = attack_with_preacher(10, 20)
      assert [%{ability: %{effects: [{:create_tokens, 1, "Vampire"}]}}] = s.stack
    end
  end

  describe "base power (208.4)" do
    test "Sovereign Okinec Ahau adds counters equal to power above base power" do
      {s, first, _} = start()
      {sovereign, s} = put(s, first, "Sovereign Okinec Ahau")
      {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 2})
      {elves, s} = put(s, first, "Llanowar Elves")
      s = s |> to_attacks() |> act!({:attack, sovereign}) |> act!(:done) |> resolve()
      assert counters(s, bears) == %{p1p1: 4}
      assert counters(s, elves) == %{}
    end
  end

  describe "Surge Engine" do
    alias Doppelgang.Characteristics, as: C

    test "loses defender for good, then becomes a blue 5/4 and draws three once" do
      {s, first, _} = start()
      s = lands(s, first, "Island", 10)
      {engine, s} = put(s, first, "Surge Engine")
      s = main(s, first)
      refute {:activate, engine, 1} in options(s)
      s = s |> act!({:activate, engine, 0}) |> pay() |> resolve()
      e = State.permanent(s, engine)
      refute C.has?(s, e, :defender)
      assert C.has?(s, e, :unblockable)
      refute {:activate, engine, 2} in options(s)
      s = s |> act!({:activate, engine, 1}) |> pay() |> resolve()
      e = State.permanent(s, engine)
      assert C.colours(s, e) == [:U]
      assert C.power_toughness(s, e) == {5, 4}
      s = s |> act!({:activate, engine, 2}) |> pay() |> resolve()
      refute {:activate, engine, 2} in options(s)
      s = pass_until(s, at(3, :upkeep))
      e = State.permanent(s, engine)
      assert C.power_toughness(s, e) == {5, 4}
      refute C.has?(s, e, :defender)
    end
  end

  describe "a spell or ability that targets you or a creature you control" do
    test "Siren Stormtamer counters a spell targeting your creature" do
      {s, first, _} = start()
      s = s |> lands(first, "Island", 1) |> lands(first, "Mountain", 1)
      {siren, s} = put(s, first, "Siren Stormtamer")
      {bears, s} = put(s, first, "Grizzly Bears")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> main(first) |> cast(bolt, [{:permanent, bears}])
      [%{id: spell}] = s.stack
      s = s |> act!({:activate, siren, 0}) |> act!({:target, {:spell, spell}}) |> pay()
      s = s |> resolve()
      assert s.stack == []
      assert on_battlefield?(s, bears)
    end

    test "not one targeting another player" do
      {s, first, second} = start()
      s = s |> lands(first, "Island", 1) |> lands(first, "Mountain", 1)
      {siren, s} = put(s, first, "Siren Stormtamer")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> main(first) |> cast(bolt, [{:player, second}])
      refute {:activate, siren, 0} in options(s)
    end
  end

  describe "discover (701.57a)" do
    defp library!(s, p, names) do
      cards =
        for {name, i} <- Enum.with_index(names),
            do: %Doppelgang.Object{
              id: 800 + i,
              card: Doppelgang.Card.get(name),
              owner: p,
              controller: p
            }

      State.update_player(s, p, &%{&1 | library: cards})
    end

    defp carnosaur_enters(s, first) do
      s = lands(s, first, "Mountain", 6)
      {carnosaur, s} = give(s, first, "Trumpeting Carnosaur")
      s |> main(first) |> cast(carnosaur) |> resolve() |> resolve()
    end

    test "Trumpeting Carnosaur casts the first nonland card with mana value 5 or less free" do
      {s, first, _} = start()
      s = library!(s, first, ["Forest", "Trumpeting Carnosaur", "Llanowar Elves", "Plains"])
      s = carnosaur_enters(s, first)
      assert %{kind: :may} = decision(s)
      s = s |> act!(:yes) |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.name == "Llanowar Elves"))
      library = for o <- State.player(s, first).library, do: o.card.name
      assert ["Plains" | rest] = library
      assert Enum.sort(rest) == ["Forest", "Trumpeting Carnosaur"]
    end

    test "or puts it into your hand" do
      {s, first, _} = start()
      s = library!(s, first, ["Llanowar Elves"])
      s = carnosaur_enters(s, first)
      s = act!(s, :no)
      assert Enum.any?(State.player(s, first).hand, &(&1.card.name == "Llanowar Elves"))
    end
  end

  describe "if the sneak cost was paid, instead" do
    defp kunoichi(sneak?) do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 3)
      {bears, s} = put(s, second, "Grizzly Bears")
      {kunoichi, s} = give(s, first, "Turncoat Kunoichi")
      s = s |> main(first) |> cast(kunoichi)

      s =
        if sneak?,
          do: State.update_spell(s, hd(s.stack).id, &%{&1 | cast_with: :sneak}),
          else: s

      s = s |> resolve() |> act!({:target, {:permanent, bears}}) |> resolve()
      [k] = Enum.filter(s.battlefield, &(&1.card.name == "Turncoat Kunoichi"))
      {_, s} = State.leave_battlefield(s, k, :graveyard)
      {s, second}
    end

    test "cast normally, the creature comes back when Kunoichi leaves" do
      {s, second} = kunoichi(false)

      assert Enum.any?(
               s.battlefield,
               &(&1.card.name == "Grizzly Bears" and &1.controller == second)
             )
    end

    test "sneaked, it stays exiled" do
      {s, second} = kunoichi(true)
      refute Enum.any?(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      assert Enum.any?(State.player(s, second).exile, &(&1.card.name == "Grizzly Bears"))
    end
  end

  describe "an additional end step (500.8)" do
    test "Y'shtola blinks a creature and adds one more end step, once" do
      {s, first, _} = start()
      {_yshtola, s} = put(s, first, "Y'shtola Rhul")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> State.update_player(first, &%{&1 | lands_played: 1}) |> pass_until(at(1, :end))
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      refute on_battlefield?(s, bears)

      s =
        pass_until(s, &(&1.pending != nil and match?({:trigger_targets, _, _, _, _}, &1.pending)))

      assert s.step == :end
      [new_bears] = Enum.filter(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      s = s |> act!({:target, {:permanent, new_bears.id}}) |> resolve()
      assert Enum.count(State.this_turn(s), &(&1 == {:step, :end})) == 2
      # No third end step, so no third trigger to target.
      assert pass_until(s, &(&1.turn == 2)).turn == 2
    end
  end
end
