defmodule Doppelgang.NeoW4NinjutsuTest do
  # Ninjutsu (702.49) and the Ninjas of Kamigawa: Neon Dynasty, against their text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:permanent, id}
  defp targets(s), do: for({:target, t} <- options(s), do: t)

  # The first player's second turn, with nothing in hand.
  defp later do
    {s, a, b} = start()
    s = pass_until(s, at(3, :main1))
    {State.update_player(s, a, &%{&1 | hand: []}), a, b}
  end

  # `a` attacks with these and nothing blocks; `a` has priority in the declare blockers step.
  defp unblocked(s, a, attackers) do
    s = s |> to_attacks() |> attack(attackers)
    s = if s.pending, do: block(s, []), else: s
    pass_until(s, &(&1.priority == a))
  end

  defp ninjas(s), do: for({:activate_in_hand, _, _} = o <- options(s), do: o)

  # Activates a hand ability, returning `attacker`.
  defp ninjutsu(s, card, index, attacker),
    do: s |> act!({:activate_in_hand, card, index}) |> act!({:return, attacker}) |> pay()

  test "Coiling Stalker and Covert Technician have ninjutsu and enter tapped and attacking" do
    for name <- ["Coiling Stalker", "Covert Technician"] do
      {s, a, b} = later()
      s = rich(s, a)
      {bears, s} = put(s, a, "Grizzly Bears")
      {card, s} = give(s, a, name)
      s = unblocked(s, a, [bears])
      s = s |> ninjutsu(card, 0, bears) |> resolve()
      assert "Grizzly Bears" in hand(s, a)
      [ninja] = mine(s, a, name)
      assert ninja.tapped and ninja.id in s.attackers
      life = life(s, b)
      s = pass_until(s, &(&1.pending != nil or &1.step == :end_of_combat))
      assert life(s, b) == life - 2
    end
  end

  describe "Covert Technician" do
    setup do
      {s, a, b} = later()
      {tech, s} = put(s, a, "Covert Technician")
      {two, s} = give(s, a, "Mind Stone")
      {_three, s} = give(s, a, "Circuit Mender")
      {_bears, s} = give(s, a, "Grizzly Bears")
      %{s: s, a: a, b: b, tech: tech, two: two}
    end

    test "puts an artifact card with mana value up to the damage onto the battlefield", c do
      s = c.s |> unblocked(c.a, [c.tech]) |> pass_until(&(&1.pending != nil))
      assert decision(s).kind == :may
      s = act!(s, :yes)
      assert options(s) == [{:put, c.two}]
      s = act!(s, {:put, c.two})
      assert [_] = mine(s, c.a, "Mind Stone")
    end

    test "more damage, dearer artifacts; or none at all", c do
      s = State.update_permanent(c.s, c.tech, &%{&1 | counters: %{p1p1: 1}})
      s = s |> unblocked(c.a, [c.tech]) |> pass_until(&(&1.pending != nil))
      assert s |> act!(:yes) |> options() |> length() == 2
      s = act!(s, :no)
      assert mine(s, c.a, "Mind Stone") == []
    end
  end

  describe "Futurist Operative" do
    test "tapped, it's a 1/1 Human Citizen that can't be blocked; untapped, a 3/4 Ninja" do
      {s, a, _} = later()
      s = rich(s, a)
      {op, s} = put(s, a, "Futurist Operative", counters: %{p1p1: 1})
      assert size(s, op) == {4, 5}
      assert Enum.sort(Characteristics.subtypes(s, State.permanent(s, op))) == [:human, :ninja]
      s = s |> to_attacks() |> act!({:attack, op}) |> act!(:done)
      # The counter still counts (613.4c).
      assert size(s, op) == {2, 2}
      assert Characteristics.subtypes(s, State.permanent(s, op)) == [:human, :citizen]
      assert has?(s, op, :unblockable)
      s = s |> activate(op, 0) |> resolve()
      assert size(s, op) == {4, 5}
      # Untapped after it's declared, it goes on attacking.
      assert op in s.attackers
    end

    test "the defender can't block it" do
      {s, a, b} = later()
      {op, s} = put(s, a, "Futurist Operative")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> to_attacks() |> attack([op])
      refute s.pending != nil and {:block, bears, op} in options(s)
      s = finish_combat(s)
      assert life(s, b) == 19
    end
  end

  describe "Satoru Umezawa" do
    test "every creature card in hand has ninjutsu {2}{U}{B}, its own besides" do
      {s, a, b} = later()
      s = rich(s, a)
      {_, s} = put(s, a, "Satoru Umezawa")
      {bears, s} = put(s, a, "Grizzly Bears")
      {dreadmaw, s} = give(s, a, "Colossal Dreadmaw")
      {stalker, s} = give(s, a, "Coiling Stalker")
      {bolt, s} = give(s, a, "Lightning Bolt")
      {theirs, s} = give(s, b, "Colossal Dreadmaw")
      # Before blocks no attacker is unblocked.
      attacking = s |> to_attacks() |> act!({:attack, bears}) |> act!(:done)
      assert ninjas(attacking) == []

      s = unblocked(s, a, [bears])
      in_hand = ninjas(s)
      assert {:activate_in_hand, dreadmaw, 0} in in_hand
      assert {:activate_in_hand, stalker, 0} in in_hand
      assert {:activate_in_hand, stalker, 1} in in_hand
      refute Enum.any?(in_hand, &(elem(&1, 1) in [bolt, theirs]))

      library = length(State.player(s, a).library)
      s = ninjutsu(s, dreadmaw, 0, bears)
      # Satoru's own ability is above the ninjutsu ability, and resolves first.
      assert [%{card: %{name: "Satoru Umezawa"}}, %{card: %{name: "Colossal Dreadmaw"}}] = s.stack
      s = s |> act!(:pass) |> act!(:pass)
      assert decision(s).kind == :dig
      s = finish(s)
      assert length(State.player(s, a).library) == library - 1
      [big] = mine(s, a, "Colossal Dreadmaw")
      assert big.tapped and big.id in s.attackers
      s = finish_combat(s)
      assert life(s, b) == 14
    end

    test "triggers once each turn, and not if he's what's returned" do
      {s, a, _} = later()
      s = rich(s, a, 5)
      {satoru, s} = put(s, a, "Satoru Umezawa")
      {bears, s} = put(s, a, "Grizzly Bears")
      {one, s} = give(s, a, "Colossal Dreadmaw")
      {two, s} = give(s, a, "Colossal Dreadmaw")
      s = unblocked(s, a, [satoru, bears])

      alone = ninjutsu(s, one, 0, satoru)
      assert length(alone.stack) == 1
      # Once it's activated it resolves, with Satoru gone or not.
      assert [_] = alone |> resolve() |> mine(a, "Colossal Dreadmaw")

      s = s |> ninjutsu(one, 0, bears) |> finish()
      [big] = mine(s, a, "Colossal Dreadmaw")
      s = s |> pass_until(&(&1.priority == a)) |> ninjutsu(two, 0, big.id)
      assert length(s.stack) == 1
    end

    test "the card stays in hand until it resolves: gone from there, nothing enters" do
      {s, a, _} = later()
      s = rich(s, a)
      {_, s} = put(s, a, "Satoru Umezawa")
      {bears, s} = put(s, a, "Grizzly Bears")
      {big, s} = give(s, a, "Colossal Dreadmaw")
      s = s |> unblocked(a, [bears]) |> ninjutsu(big, 0, bears)
      assert "Colossal Dreadmaw" in hand(s, a)
      {_, s} = State.discard(s, a, big)
      s = finish(s)
      assert mine(s, a, "Colossal Dreadmaw") == []
    end

    test "the Rules agent answers with his abilities on offer" do
      {s, a, _} = later()
      s = rich(s, a)
      {_, s} = put(s, a, "Satoru Umezawa")
      {bears, s} = put(s, a, "Grizzly Bears")
      {_, s} = give(s, a, "Colossal Dreadmaw")
      s = unblocked(s, a, [bears])
      agent = Doppelgang.Agents.Rules.init(a, deck: List.duplicate("Plains", 60))
      {choice, _} = Doppelgang.Agents.Rules.choose(Doppelgang.view(s, a), decision(s), agent)
      assert choice in options(s)
    end
  end

  describe "Silver-Fur Master" do
    test "ninjutsu costs {1} less for you, never less than its coloured mana" do
      {s, a, b} = later()
      s = s |> lands(a, "Island", 3) |> lands(b, "Island", 3)
      {bears, s} = put(s, a, "Grizzly Bears")
      {shadow, s} = give(s, a, "Thousand-Faced Shadow")
      assert s |> unblocked(a, [bears]) |> ninjas() == []
      {_, s} = put(s, a, "Silver-Fur Master")
      s = unblocked(s, a, [bears])
      assert ninjas(s) == [{:activate_in_hand, shadow, 0}]
      s = ninjutsu(s, shadow, 0, bears)
      assert Enum.count(s.battlefield, &(&1.card.name == "Island" and &1.tapped)) == 3

      # {U}{B} has no generic mana to take off.
      {s, a, _} = later()
      s = lands(s, a, "Swamp", 1)
      {_, s} = put(s, a, "Silver-Fur Master")
      {bears, s} = put(s, a, "Grizzly Bears")
      {_, s} = give(s, a, "Silver-Fur Master")
      assert s |> unblocked(a, [bears]) |> ninjas() == []
    end

    test "other Ninjas and Rogues get +1/+1" do
      {s, a, b} = table()
      {master, s} = put(s, a, "Silver-Fur Master")
      {ninja, s} = put(s, a, "Coiling Stalker")
      {bears, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Coiling Stalker")

      assert Enum.map([master, ninja, bears, theirs], &size(s, &1)) ==
               [{2, 2}, {3, 2}, {2, 2}, {2, 1}]
    end
  end

  describe "Thousand-Faced Shadow" do
    test "entering from hand attacking, it copies another attacker, tapped and attacking" do
      {s, a, b} = later()
      s = rich(s, a)
      {bears, s} = put(s, a, "Grizzly Bears")
      {big, s} = put(s, a, "Colossal Dreadmaw")
      {shadow, s} = give(s, a, "Thousand-Faced Shadow")
      s = s |> unblocked(a, [bears, big]) |> ninjutsu(shadow, 0, bears)
      s = s |> act!(:pass) |> act!(:pass)
      assert targets(s) == [perm(big)]
      s = s |> act!({:target, perm(big)}) |> finish()
      [token] = for o <- s.battlefield, o.token, do: o
      assert token.card.name == "Colossal Dreadmaw"
      assert token.tapped and token.id in s.attackers
      s = finish_combat(s)
      assert life(s, b) == 20 - 6 - 6 - 1
    end

    test "cast, it enters from the stack, so nothing triggers" do
      {s, a, _} = table()
      {shadow, s} = give(s, a, "Thousand-Faced Shadow")
      s = s |> rich(a) |> cast(shadow)
      s = s |> act!(:pass) |> act!(:pass)
      assert s.stack == [] and s.pending == nil
      assert [_] = mine(s, a, "Thousand-Faced Shadow")
    end
  end

  describe "Kotose, the Silent Spider" do
    setup do
      {s, a, b} = table()
      s = rich(s, a)
      {bolt, s} = in_graveyard(s, b, "Lightning Bolt")
      {plains, s} = in_graveyard(s, b, "Plains")
      {_, s} = in_graveyard(s, b, "Lightning Bolt")
      {_, s} = give(s, b, "Lightning Bolt")
      {_, s} = give(s, b, "Lightning Bolt")
      {_, s} = give(s, b, "Unsummon")
      {_, s} = on_top(s, b, "Lightning Bolt")
      {kotose, s} = give(s, a, "Kotose, the Silent Spider")
      s = s |> cast(kotose) |> act!(:pass) |> act!(:pass)
      %{s: s, a: a, b: b, bolt: bolt, plains: plains}
    end

    defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)

    defp playable(s),
      do:
        for(
          o <- options(s),
          match?({:cast_with, _, _}, o),
          do: elem(o, 1)
        )

    test "exiles every copy from the graveyard, hand and library; one may be played", c do
      # Never a basic land card.
      assert {:card, c.bolt} in targets(c.s) and {:card, c.plains} not in targets(c.s)
      s = c.s |> act!({:target, {:card, c.bolt}}) |> finish(&hd(&1.options))
      assert exiled(s, c.b) == List.duplicate("Lightning Bolt", 5)
      assert hand(s, c.b) |> Enum.reject(&(&1 == "Plains")) == ["Unsummon"]
      assert length(playable(s)) == 5

      # Mana of any colour casts it.
      s = %{s | battlefield: Enum.reject(s.battlefield, &(&1.card.name == "Mountain"))}
      s = State.put_battlefield(s, s.battlefield)
      option = Enum.find(options(s), &match?({:cast_with, _, _}, &1))
      s = s |> act!(option) |> act!({:target, {:player, c.b}}) |> pay() |> finish()
      assert life(s, c.b) == 17
      # Its owner's graveyard; the others stay in exile, no longer playable.
      assert "Lightning Bolt" in graveyard(s, c.b)
      assert length(exiled(s, c.b)) == 4
      assert playable(s) == []
    end

    test "some may be left where they are", c do
      s = c.s |> act!({:target, {:card, c.bolt}}) |> act!(:pass) |> act!(:pass)
      assert decision(s).kind == :search
      assert Map.values(decision(s).context.zones) |> Enum.sort() == [:graveyard, :hand, :library]
      s = s |> act!(:fail_to_find) |> finish()
      assert exiled(s, c.b) == ["Lightning Bolt"]
    end

    test "not once Kotose is someone else's, even if she comes back", c do
      s = c.s |> act!({:target, {:card, c.bolt}}) |> finish()
      [kotose] = mine(s, c.a, "Kotose, the Silent Spider")
      s = State.update_permanent(s, kotose.id, &Doppelgang.Object.controlled_by(&1, c.b))
      assert playable(s) == []
      s = State.update_permanent(s, kotose.id, &Doppelgang.Object.controlled_by(&1, c.a))
      assert playable(s) == []
    end

    test "a land among them is played as the turn's land" do
      {s, a, b} = table()
      s = rich(s, a)
      {land, s} = in_graveyard(s, b, "Sokenzan, Crucible of Defiance")
      {kotose, s} = give(s, a, "Kotose, the Silent Spider")
      s = s |> cast(kotose) |> act!(:pass) |> act!(:pass)
      s = s |> act!({:target, {:card, land}}) |> finish()
      play = Enum.find(options(s), &match?({:play_exiled_land, _}, &1))
      s = act!(s, play)
      assert [%{owner: ^b}] = mine(s, a, "Sokenzan, Crucible of Defiance")
    end
  end
end
