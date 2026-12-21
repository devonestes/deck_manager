defmodule Doppelgang.OrnithoptersW3cTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  # Orders simultaneous triggers and declines optional choices until the stack is empty.
  defp settle(s) do
    cond do
      s.stack == [] and s.pending == nil -> s
      decision(s).kind == :order_triggers -> s |> act!(hd(options(s))) |> settle()
      decision(s).kind == :pay -> s |> pay() |> settle()
      s.pending != nil -> s |> act!(hd(options(s))) |> settle()
      true -> s |> act!(:pass) |> settle()
    end
  end

  defp pt(s, id), do: Characteristics.power_toughness(s, State.permanent(s, id))

  describe "a counter on a creature chosen as the spell resolves" do
    test "Humiliate discards the chosen card and puts a counter on a creature of its caster" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 1) |> lands(first, "Swamp", 1)
      {bears, s} = put(s, first, "Grizzly Bears")
      {_, s} = give(s, second, "Lightning Bolt")
      {humiliate, s} = give(s, first, "Humiliate")
      s = s |> main(first) |> cast(humiliate, [{:player, second}]) |> resolve()
      s = if decision(s).kind == :choose_from_hand, do: act!(s, hd(options(s))), else: s
      s = if decision(s).kind == :choose_each, do: act!(s, hd(options(s))), else: s
      assert "Lightning Bolt" in graveyard(s, second)
      assert pt(s, bears) == {3, 3}
    end
  end

  describe "untapping the creatures a group effect just affected" do
    test "Jeskai Ascendancy pumps and untaps the creatures of its controller when a noncreature spell is cast" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 1)
      {_, s} = put(s, first, "Jeskai Ascendancy")
      {bears, s} = put(s, first, "Grizzly Bears", tapped: true)
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> main(first) |> cast(bolt, [{:player, first + 1 - 2 * first}])
      s = settle(s)
      refute State.permanent(s, bears).tapped
      assert pt(s, bears) == {3, 3}
    end
  end

  describe "drawing as many cards as counters were put, once each turn" do
    test "Terrasymbiosis draws for the counters put on a creature, the first time each turn only" do
      {s, first, _} = start()
      s = s |> lands(first, "Plains", 2) |> lands(first, "Swamp", 2)
      {_, s} = put(s, first, "Terrasymbiosis")
      {bears, s} = put(s, first, "Grizzly Bears")
      {one, s} = give(s, first, "Humiliate")
      {two, s} = give(s, first, "Humiliate")
      s = main(s, first)
      hand = length(State.player(s, first).hand)
      s = s |> cast(one, [{:player, first - 1}]) |> settle() |> choose_creature()
      assert pt(s, bears) == {3, 3}
      assert length(State.player(s, first).hand) == hand - 1 + 1
      hand = length(State.player(s, first).hand)
      s = s |> cast(two, [{:player, first - 1}]) |> settle() |> choose_creature()
      assert pt(s, bears) == {4, 4}
      assert length(State.player(s, first).hand) == hand - 1
    end
  end

  defp choose_creature(s) do
    if s.pending != nil and decision(s).kind == :choose_each,
      do: s |> act!(hd(options(s))) |> settle(),
      else: s
  end

  describe "up to X targets and a group of mixed kinds" do
    test "Silkguard puts a counter on each of X chosen creatures and hexproof on Auras and modified creatures" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 3)
      {one, s} = put(s, first, "Grizzly Bears")
      {two, s} = put(s, first, "Grizzly Bears")
      {three, s} = put(s, first, "Grizzly Bears")
      {aura, s} = put(s, first, "All That Glitters", attached_to: three)
      {plain, s} = put(s, first, "Grizzly Bears")
      {guard, s} = give(s, first, "Silkguard")
      s = main(s, first) |> act!({:cast, guard}) |> act!({:x, 2})
      s = s |> act!({:target, {:permanent, one}}) |> act!({:target, {:permanent, two}})
      s = s |> then(&if(decision(&1).kind == :pay, do: pay(&1), else: &1)) |> settle()
      assert pt(s, one) == {3, 3}
      assert pt(s, two) == {3, 3}
      assert :hexproof in Characteristics.keywords(s, State.permanent(s, one))
      assert :hexproof in Characteristics.keywords(s, State.permanent(s, aura))
      assert :hexproof in Characteristics.keywords(s, State.permanent(s, three))
      refute :hexproof in Characteristics.keywords(s, State.permanent(s, plain))
    end
  end

  describe "an amount from the permanent a spell exiled" do
    test "Ruinous Intrusion puts counters equal to the mana value of the artifact it exiled" do
      {s, first, second} = start()
      s = lands(s, first, "Forest", 4)
      {bears, s} = put(s, first, "Grizzly Bears")
      {stone, s} = put(s, second, "Mind Stone")
      {spell, s} = give(s, first, "Ruinous Intrusion")
      s = s |> main(first) |> cast(spell, [{:permanent, stone}, {:permanent, bears}]) |> settle()
      refute on_battlefield?(s, stone)
      assert pt(s, bears) == {4, 4}
    end
  end

  describe "an amount from the greatest power among a group" do
    setup do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 5)
      {human, s} = put(s, first, "Accorder Paladin")
      {bears, s} = put(s, first, "Grizzly Bears")
      {spell, s} = give(s, first, "Return of the Wildspeaker")
      {:ok, s: main(s, first), first: first, human: human, bears: bears, spell: spell}
    end

    test "Return of the Wildspeaker draws cards equal to the greatest power among non-Humans",
         c do
      hand = length(State.player(c.s, c.first).hand)
      s = c.s |> act!({:cast, c.spell}) |> act!({:modes, [0]}) |> pay() |> settle()
      assert length(State.player(s, c.first).hand) == hand - 1 + 2
    end

    test "Return of the Wildspeaker gives only the non-Humans +3/+3", c do
      s = c.s |> act!({:cast, c.spell}) |> act!({:modes, [1]}) |> pay() |> settle()
      assert pt(s, c.bears) == {5, 5}
      assert pt(s, c.human) == {3, 1}
    end
  end

  describe "an amount from the attackers sharing a creature type" do
    test "Shared Animosity gives each attacker +1/+0 per other attacker it shares a type with" do
      {s, first, _} = start()
      {_, s} = put(s, first, "Shared Animosity")
      {one, s} = put(s, first, "Grizzly Bears")
      {two, s} = put(s, first, "Grizzly Bears")
      {cat, s} = put(s, first, "Savannah Lions")
      s = s |> to_attacks() |> attack([one, two, cat])
      s = settle(s)
      assert pt(s, one) == {3, 2}
      assert pt(s, two) == {3, 2}
      assert pt(s, cat) == {2, 1}
    end
  end

  describe "a spell cast only before the combat damage step" do
    test "Berserk can't be cast after combat damage" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 1)
      {berserk, s} = give(s, first, "Berserk")
      {_, s} = put(s, first, "Grizzly Bears")
      s = pass_until(s, at(1, :main1))
      assert {:cast, berserk} in options(s)
      s = pass_until(s, at(1, :main2))
      refute {:cast, berserk} in options(s)
    end

    test "Berserk doubles the power, and destroys the creature at the end of turn if it attacked" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 1)
      {bears, s} = put(s, first, "Grizzly Bears")
      s = pass_until(s, at(3, :main1))
      {berserk, s} = give(s, first, "Berserk")
      s = s |> cast(berserk, [{:permanent, bears}]) |> settle()
      assert pt(s, bears) == {4, 2}
      assert :trample in Characteristics.keywords(s, State.permanent(s, bears))
      s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([bears]) |> settle()
      s = s |> pass_until(&(&1.step == :end and &1.turn == 3))
      s = settle(s)
      refute on_battlefield?(s, bears)
    end

    test "Berserk leaves a creature that didn't attack" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 1)
      {bears, s} = put(s, first, "Grizzly Bears")
      s = pass_until(s, at(3, :main1))
      {berserk, s} = give(s, first, "Berserk")
      s = s |> cast(berserk, [{:permanent, bears}]) |> settle()
      s = s |> pass_until(&(&1.turn == 4)) |> settle()
      assert on_battlefield?(s, bears)
    end
  end

  describe "combat damage by toughness, and attacking despite defender" do
    test "Assault Formation lets a defender attack, and it deals damage equal to its toughness" do
      {s, first, second} = start()
      s = lands(s, first, "Forest", 1)
      {formation, s} = put(s, first, "Assault Formation")
      {wall, s} = put(s, first, "Wall of Wood")
      s = pass_until(s, at(3, :main1))
      s = act!(s, {:activate, formation, 0})
      s = if decision(s).kind == :target, do: act!(s, {:target, {:permanent, wall}}), else: s
      s = s |> pay() |> settle()
      s = pass_until(s, &(&1.step == :declare_attackers))
      assert {:attack, wall} in options(s)
      life = life(s, second)
      s = s |> attack([wall]) |> finish_combat()
      assert life(s, second) == life - 3
    end
  end

  describe "shuffling permanents and graveyard cards into libraries" do
    test "Cathartic Parting shuffles an opponent's artifact into its owner's library and a graveyard card into mine" do
      {s, first, second} = start()
      s = lands(s, first, "Forest", 2)
      {stone, s} = put(s, second, "Mind Stone")
      {parting, s} = give(s, first, "Cathartic Parting")
      {bolt, s} = give(s, first, "Lightning Bolt")
      {_, s} = State.discard(s, first, bolt)
      library = length(State.player(s, second).library)
      mine = length(State.player(s, first).library)
      s = s |> main(first) |> act!({:cast, parting}) |> act!({:target, {:permanent, stone}})
      s = act!(s, hd(options(s)))
      s = if decision(s).kind == :target, do: act!(s, :no_target), else: s
      s = s |> pay() |> settle()
      refute on_battlefield?(s, stone)
      assert length(State.player(s, second).library) == library + 1
      assert length(State.player(s, first).library) == mine + 1
    end
  end

  describe "abilities gained by a group until your next turn" do
    test "Song of Freyalise lets creatures you control tap for mana until your next turn" do
      {s, first, second} = start()
      s = lands(s, first, "Forest", 2)
      {bears, s} = put(s, first, "Grizzly Bears")
      {foe, s} = put(s, second, "Grizzly Bears")
      {song, s} = give(s, first, "Song of Freyalise")
      s = s |> main(first) |> cast(song) |> settle()
      assert bears in for({id, _, _} <- Doppelgang.Mana.sources(s, first), do: id)
      refute foe in for({id, _, _} <- Doppelgang.Mana.sources(s, second), do: id)
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep))
      refute bears in for({id, _, _} <- Doppelgang.Mana.sources(s, first), do: id)
    end

    test "Song of Freyalise's last chapter puts a counter on each creature you control and gives them keywords" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Song of Freyalise", counters: %{lore: 2})
      s = s |> pass_until(at(1, :main1)) |> settle()
      assert pt(s, bears) == {3, 3}
      assert :trample in Characteristics.keywords(s, State.permanent(s, bears))
      assert :indestructible in Characteristics.keywords(s, State.permanent(s, bears))
    end
  end
end
