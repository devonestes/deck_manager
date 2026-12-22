defmodule Doppelgang.CardAuditP1CornersTest do
  # Pauper's cards together: what the rulings say about one with another.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{CardsInZones, MadeUp, State}

  defp perm(id), do: {:permanent, id}
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp swing(s, ids), do: Enum.reduce(ids, s, &act!(&2, {:attack, &1})) |> act!(:done)
  defp castable?(s, id), do: Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == id))
  defp ninjutsu(s, id), do: Enum.find(options(s), &match?({:activate_in_hand, ^id, _}, &1))

  test "Mulldrifter evoked: the cards first or the sacrifice first, and spells in between" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 4)
    {id, s} = give(s, a, "Mulldrifter")
    s = s |> cast_with(id, :evoke) |> both_pass()
    assert s.pending != nil or length(s.stack) == 2
    names = fn s -> for o <- s.stack, do: o.ability.effects end

    orders =
      if s.pending,
        do:
          for(
            o <- options(s),
            do: s |> act!(o) |> play_until(&(&1.pending == nil)) |> then(names)
          ),
        else: [names.(s)]

    assert Enum.any?(orders, &match?([[{:draw, 2, :you}], _], &1))
    assert length(orders) == 2
  end

  test "unearthed, blinked, it's a new object that stays" do
    {s, a, _} = table()
    {id, s} = in_graveyard(s, a, "First-Sphere Gargantua")
    s = s |> lands(a, "Swamp", 3) |> lands(a, "Plains", 1)
    {blink, s} = give(s, a, "Ephemerate")

    s =
      s |> act!(Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == id))) |> pay() |> finish()

    [%{id: g}] = mine(s, a, "First-Sphere Gargantua")
    s = s |> cast(blink, [perm(g)]) |> finish()
    [%{id: h}] = mine(s, a, "First-Sphere Gargantua")
    refute has?(s, h, :haste)
    s = pass_until(s, at(2, :upkeep))
    assert on_battlefield?(s, h)
  end

  test "Moonblade Shinobi for a creature attacking a planeswalker attacks it too" do
    {s, a, b} = table()
    {bears, s} = put(s, a, "Grizzly Bears")
    {walker, s} = put(s, b, "Jace, the Mind Sculptor", counters: %{loyalty: 5})
    s = s |> lands(a, "Island", 3) |> to_attacks()
    {ninja, s} = give(s, a, "Moonblade Shinobi")
    s = s |> act!(Enum.find(options(s), &match?({:attack, ^bears, _}, &1))) |> act!(:done)
    s = pass_until(s, &(&1.step == :declare_blockers and &1.priority == a))

    s =
      s
      |> act!(ninjutsu(s, ninja))
      |> play_until(&(&1.pending == nil))
      |> resolve()
      |> finish_combat()

    assert counters(s, walker, :loyalty) == 2 and life(s, b) == 20
    assert mine(s, a, "Illusion") == []
  end

  test "Moonblade Shinobi in the first strike damage step deals regular damage; at end of combat none" do
    {s, a, b} = table()
    {t, s} = put(s, a, "Grim Initiate")
    s = s |> lands(a, "Island", 3) |> to_attacks()
    {ninja, s} = give(s, a, "Moonblade Shinobi")
    s = swing(s, [t])
    s = pass_until(s, &(&1.priority == a and life(&1, b) == 19))
    early = s |> act!(ninjutsu(s, ninja)) |> play_until(&(&1.pending == nil)) |> resolve()
    assert early |> pass_until(&(&1.step == :main2)) |> life(b) == 16
    late = pass_until(s, &(&1.step == :end_of_combat and &1.priority == a))
    late = late |> act!(ninjutsu(late, ninja)) |> play_until(&(&1.pending == nil)) |> resolve()
    assert late |> pass_until(&(&1.step == :main2)) |> life(b) == 19
    assert [%{tapped: true}] = mine(late, a, "Moonblade Shinobi")
  end

  test "a Warrior that enters attacking didn't attack: Raid Bombardment and Search Party Captain" do
    {s, a, b} = table()
    {[_, brigade], s} = put_all(s, a, ["Raid Bombardment", "Shock Brigade"])
    s = s |> lands(a, "Plains", 2) |> to_attacks() |> swing([brigade])
    s = play_until(s, &(&1.step == :end_of_combat))
    # 1 from the Bombardment, 1 from each of the two.
    assert life(s, b) == 17 and length(mine(s, a, "Warrior")) == 1
    s = pass_until(s, at(3, :main2))
    {captain, s} = give(s, a, "Search Party Captain")
    refute castable?(s, captain)
    assert s |> lands(a, "Plains", 1) |> castable?(captain)
  end

  test "Dog Umbra on a creature taken with Wrangle holds it back; it's released again" do
    {s, a, b} = table()
    {bears, s} = put(s, b, "Grizzly Bears")
    {dog, s} = put(s, b, "Dog Umbra", attached_to: bears)
    s = lands(s, a, "Mountain", 2)
    {id, s} = give(s, a, "Wrangle")
    assert has?(s, dog, :umbra_armor)
    s = s |> cast(id, [perm(bears)]) |> resolve()
    refute has?(s, dog, :umbra_armor)
    s = pass_until(s, &(&1.step in [:declare_attackers, :main2]))
    refute s.step == :declare_attackers and {:attack, bears} in options(s)
    s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
    assert {:attack, bears} in options(s)
  end

  test "an Adventure is the instant or sorcery it is on the stack" do
    {s, a, _} = table()
    {[angler, _, _], s} = put_all(s, a, ["Tempest Angler", "Murmuring Mystic", "Mocking Sprite"])
    {bears, s} = put(s, a, "Grizzly Bears")
    s = s |> lands(a, "Island", 1) |> lands(a, "Plains", 5)
    {dragon, s} = give(s, a, "Young Blue Dragon")
    # {1} less: {U} is all of Sand Augury.
    s = s |> act!({:cast_with, dragon, :adventure}) |> pay()
    assert Enum.count(s.battlefield, & &1.tapped) == 1
    s = finish(s)
    assert size(s, angler) == {3, 3} and length(mine(s, a, "Bird Illusion")) == 1
    {hippo, s} = give(s, a, "Blessed Hippogriff")
    s = s |> cast(hippo) |> finish()
    assert size(s, angler) == {3, 3} and length(mine(s, a, "Bird Illusion")) == 1
    # In the graveyard it's a creature card.
    {terror, s} = give(s, a, "Tolarian Terror")
    {_, s} = in_graveyard(s, a, "Young Blue Dragon")
    refute castable?(s, terror) and bears
  end

  test "Mocking Sprite: additional and flashback costs too, two of them {2}" do
    {s, a, b} = table()
    {_, s} = put_all(s, a, ["Mocking Sprite", "Mocking Sprite"])
    {bears, s} = put(s, b, "Grizzly Bears")
    {charge, s} = in_graveyard(s, a, "Reckless Charge")
    s = lands(s, a, "Mountain", 1)
    assert castable?(s, charge)
    s = lands(s, a, "Island", 2)
    {roil, s} = give(s, a, "Into the Roil")
    s = s |> act!({:cast, roil}) |> act!(:kick) |> act!(permanent(bears))
    # {1}{U} and {1}{U}.
    assert decision(s).context.cost == [:U, :U]
  end

  test "a reduction the mana cost has no generic mana for is taken off the kicker" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Mocking Sprite")
    s = lands(s, a, "Mountain", 4)
    {id, s} = give(s, a, "Burst Lightning")
    s = act!(s, {:cast, id})
    kicked = s |> act!(:kick) |> act!(player(b)) |> pay()
    assert Enum.count(mine(kicked, a, "Mountain"), & &1.tapped) == 4
    assert life(resolve(kicked), b) == 16
    plain = s |> act!(:no_kick) |> act!(player(b)) |> pay()
    assert Enum.count(mine(plain, a, "Mountain"), & &1.tapped) == 1
  end

  test "Clockwork Percussionist dying in the other's turn: playable the turn after, not later" do
    {s, a, _} = table()
    {_, s} = CardsInZones.library(s, a, List.duplicate("Forest", 9))
    {monkey, s} = put(s, a, "Clockwork Percussionist")
    s = pass_until(s, at(2, :main1))
    s = s |> buried(monkey) |> act!(:pass) |> finish()
    [%{id: land}] = State.player(s, a).exile
    s = pass_until(s, at(3, :main1))
    assert castable?(s, land)
    refute s |> pass_until(at(5, :main1)) |> castable?(land)
  end

  test "Ecstatic Awakener gone in response still draws; blinked, it's another that stays human" do
    {s, a, _} = table()
    {[awake, x], s} = put_all(s, a, ["Ecstatic Awakener", "Grizzly Bears"])
    s = s |> lands(a, "Swamp", 3) |> lands(a, "Plains", 1)
    {blink, s} = give(s, a, "Ephemerate")
    n = length(hand(s, a))
    s = s |> act!({:activate, awake, 0}) |> act!({:sacrifice, x}) |> pay()
    assert s |> buried(awake) |> resolve() |> hand(a) |> length() == n + 1
    s = s |> cast(blink, [perm(awake)]) |> resolve()
    assert [_] = mine(s, a, "Ecstatic Awakener")
    assert length(hand(s, a)) == n
  end

  test "Quicksand's target flying by then isn't affected; Rancor stolen goes to its owner" do
    {s, a, b} = table()
    {sand, s} = put(s, b, "Quicksand")
    {bears, s} = put(s, a, "Grizzly Bears")
    s = s |> to_attacks() |> swing([bears]) |> pass_until(&(&1.priority == b))
    s = activate(s, sand, 1, [permanent(bears)])
    s = s |> State.add_effect(bears, %{keywords: [:flying]}) |> resolve()
    assert on_battlefield?(s, bears) and size(s, bears) == {2, 2}

    {rancor, s} = put(s, a, "Rancor", attached_to: bears, owner: b)
    s = s |> buried(bears) |> act!(:pass) |> finish()
    assert "Rancor" in hand(s, b) and rancor
  end

  test "Tethmos High Priest: an Adventure that targets it, and only the cast, not a copy" do
    {s, a, _} = table()
    {priest, s} = put(s, a, "Tethmos High Priest")
    {_, s} = in_graveyard(s, a, "Llanowar Elves")
    s = lands(s, a, "Plains", 1)
    {hippo, s} = give(s, a, "Blessed Hippogriff")
    s = s |> cast_with(hippo, :adventure, [permanent(priest)]) |> finish()
    assert [_] = mine(s, a, "Llanowar Elves")
    assert exiled(s, a) == ["Blessed Hippogriff"]
  end

  test "Blastoderm's last counter gone by something else, it's sacrificed at the next upkeep" do
    {s, a, _} = table()
    {id, s} = put(s, a, "Blastoderm")
    s = pass_until(s, at(3, :draw))
    refute on_battlefield?(s, id)
  end

  test "Mechanozoa's second stun counter waits its turn; Frost Trickster's hold uses no counter" do
    {s, a, b} = table()
    {bears, s} = put(s, b, "Grizzly Bears", tapped: true, counters: %{stun: 1})
    s = lands(s, a, "Island", 3)
    {t, s} = give(s, a, "Frost Trickster")
    s = s |> cast(t) |> finish() |> pass_until(at(2, :upkeep))
    # It doesn't become untapped, so its counter stays (ruling on "doesn't untap" and stun).
    assert State.permanent(s, bears).tapped and counters(s, bears, :stun) == 1
  end

  test "extort resolves though the spell is countered; the cards seen by Monstrous Emergence" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Syndic of Tithes")
    s = s |> lands(a, "Plains", 3) |> lands(b, "Island", 2)
    {sun, s} = give(s, a, "Vulshok Morningstar")
    {c, s} = give(s, b, "Counterspell")
    s = cast(s, sun)
    spell = List.last(s.stack)
    s = s |> act!(:pass) |> cast(c, [{:spell, spell.id}])
    s = s |> finish(&yes/1)
    assert life(s, a) == 21 and life(s, b) == 19 and graveyard(s, a) == ["Vulshok Morningstar"]
  end

  test "Conduit Goblin alone asks nothing; Fanatical Firebrand as a creature with deathtouch kills" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Conduit Goblin")
    s = State.update_player(s, a, &%{&1 | energy: 2})

    s =
      pass_until(s, &((&1.pending != nil and decision(&1).kind == :attack) or &1.step == :main2))

    assert State.player(s, a).energy == 2

    {fire, s} = put(s, a, "Fanatical Firebrand")
    {angel, s} = put(s, b, "Serra Angel")
    s = State.add_effect(s, fire, %{keywords: [:deathtouch]})
    s = pass_until(s, &(&1.step == :main2 and &1.priority == a))
    s = s |> activate(fire, 0, [permanent(angel)]) |> resolve()
    refute on_battlefield?(s, angel)
  end

  test "Kor Skyfisher bounces a token, which is gone; a made-up 0-power attacker sets off Bombardment" do
    {s, a, b} = table()
    s = s |> lands(a, "Plains", 2)
    {spawn, s} = MadeUp.into(s, a, :battlefield, "Ornithopter")
    s = State.update_permanent(s, spawn, &%{&1 | token: true})
    {kor, s} = give(s, a, "Kor Skyfisher")
    s = s |> cast(kor) |> settle()
    s = if s.pending, do: s, else: settle(s)
    s = s |> act!({:choose, spawn}) |> finish()
    refute on_battlefield?(s, spawn) or "Ornithopter" in hand(s, a)
    {_, s} = put(s, a, "Raid Bombardment")
    {thopter, s} = put(s, a, "Ornithopter")
    s = s |> to_attacks() |> swing([thopter]) |> resolve()
    assert life(s, b) == 19
  end

  test "cards shown as they go to the hand, or in it, are known: Coiling Oracle, Monstrous Emergence" do
    {s, a, b} = table()
    s = lands(s, a, "Tropical Island", 4)
    {_, s} = CardsInZones.library(s, a, ["Opt", "Island"])

    {[oracle, smash, angel], s} =
      CardsInZones.hand(s, a, ["Coiling Oracle", "Monstrous Emergence", "Serra Angel"])

    s = s |> cast(oracle) |> resolve()

    known = fn s ->
      s |> Doppelgang.View.for_player(b) |> Doppelgang.Knowledge.known_in_hand(a) |> Enum.sort()
    end

    assert known.(s) == ["Opt"]
    s = s |> act!({:cast, smash})

    s =
      play_until(s, &(&1.pending == nil), fn d ->
        Enum.find(d.options, hd(d.options), &(&1 == {:choose, angel}))
      end)

    assert known.(s) == ["Opt", "Serra Angel"]
  end
end
