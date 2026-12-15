defmodule Doppelgang.DamageTriggersTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp o(s, id), do: State.permanent(s, id)
  defp pt(s, id), do: Characteristics.power_toughness(s, o(s, id))
  defp triggered(s), do: for(%{ability: %{}} = a <- s.stack, do: a)

  # Passes to the defending player's block declaration (or past it).
  defp to_combat(s, attackers), do: s |> to_attacks() |> attack(attackers)

  describe "\"that much\": the damage that triggered the ability" do
    test "Jackal Pup deals its controller the damage it was dealt, even as it dies" do
      {s, first, second} = start()
      {pup, s} = put(s, second, "Jackal Pup")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> lands(first, "Mountain", 1) |> main(first)
      s = s |> cast(bolt, [{:permanent, pup}]) |> resolve()
      refute on_battlefield?(s, pup)
      assert life(s, second) == 17
    end

    test "Jackal Pup blocked by two creatures triggers once for all the combat damage (510.2)" do
      {s, first, second} = start()
      {pup, s} = put(s, first, "Jackal Pup")
      {a, s} = put(s, second, "Grizzly Bears")
      {b, s} = put(s, second, "Savannah Lions")
      s = s |> to_combat([pup]) |> block([{a, pup}, {b, pup}])
      s = pass_until(s, &(decision(&1).kind == :assign_damage))
      s = s |> act!(hd(options(s))) |> pass_until(&(&1.stack != []))
      assert [%{ability: %{amount: 4}}] = triggered(s)
      s = resolve(s)
      assert life(s, first) == 16
    end

    test "Armadillo Cloak: trample damage to a blocker and the player gains life once, in total" do
      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {_cloak, s} = put(s, first, "Armadillo Cloak", attached_to: bears)
      {lions, s} = put(s, second, "Savannah Lions")
      assert pt(s, bears) == {4, 4}
      s = s |> to_combat([bears]) |> block([{lions, bears}])
      # 1 to the Lions (lethal), 3 to the player.
      s =
        finish_combat(s, fn options -> Enum.find(options, &match?({:assign, [{_, 1}, _]}, &1)) end)

      assert life(s, second) == 17
      assert life(s, first) == 24
    end
  end

  describe "damage dealt at once is one event (120.3)" do
    test "Crypt Rats wearing Armadillo Cloak: one trigger for all it deals, though it dies" do
      {s, first, second} = start()
      {rats, s} = put(s, first, "Crypt Rats")
      {_cloak, s} = put(s, first, "Armadillo Cloak", attached_to: rats)
      s = s |> lands(first, "Swamp", 3) |> main(first)
      s = act!(s, Enum.find(options(s), &match?({:activate, ^rats, _}, &1)))
      s = s |> act!({:x, 3}) |> pay() |> resolve()
      # 3 to the Rats (a 3/3 with the Cloak) and to each player, all at once: the Rats and
      # the Cloak are gone, but the Cloak's ability triggered as the damage was dealt
      # (603.2), once, for 9.
      refute on_battlefield?(s, rats)

      assert [{:trigger, ^first, "Armadillo Cloak", _}] =
               for({:trigger, _, _, _} = e <- s.events, do: e)

      assert life(s, first) == 20 - 3 + 9
      assert life(s, second) == 17
    end
  end

  describe "an ability's damage comes from its source (113.7, 609.7)" do
    test "Prodigal Sorcerer given lifelink gains its controller life" do
      {s, first, second} = start()
      {sorcerer, s} = put(s, first, "Prodigal Sorcerer")
      s = State.add_effect(s, sorcerer, %{keywords: [:lifelink]})
      s = main(s, first)
      s = act!(s, {:activate, sorcerer, 0}) |> act!({:target, {:player, second}}) |> resolve()
      assert life(s, second) == 19
      assert life(s, first) == 21
    end

    test "with deathtouch given to it, the ping destroys a creature" do
      {s, first, second} = start()
      {sorcerer, s} = put(s, first, "Prodigal Sorcerer")
      {lions, s} = put(s, second, "Savannah Lions", counters: %{p1p1: 2})
      s = State.add_effect(s, sorcerer, %{keywords: [:deathtouch]})
      s = main(s, first)
      s = act!(s, {:activate, sorcerer, 0}) |> act!({:target, {:permanent, lions}}) |> resolve()
      refute on_battlefield?(s, lions)
    end
  end

  describe "an Aura's triggers on what it enchants" do
    test "Cryoshatter destroys the creature when it becomes tapped by attacking" do
      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {_aura, s} = put(s, second, "Cryoshatter", attached_to: bears)
      assert pt(s, bears) == {-3, 2}
      s = s |> to_combat([bears]) |> resolve()
      refute on_battlefield?(s, bears)
    end

    test "Cryoshatter destroys the creature when it's dealt damage" do
      {s, first, second} = start()
      {bears, s} = put(s, second, "Grizzly Bears", counters: %{p1p1: 3})
      {_aura, s} = put(s, first, "Cryoshatter", attached_to: bears)
      {shock, s} = give(s, first, "Shock")
      s = s |> lands(first, "Mountain", 1) |> main(first)
      s = s |> cast(shock, [{:permanent, bears}]) |> resolve()
      refute on_battlefield?(s, bears)
    end
  end

  describe "other damage and attack triggers" do
    test "Wildfire Elemental: an opponent dealt noncombat damage pumps your creatures" do
      {s, first, second} = start()
      {elemental, s} = put(s, first, "Wildfire Elemental")
      {shock, s} = give(s, first, "Shock")
      s = s |> lands(first, "Mountain", 1) |> main(first)
      s = s |> cast(shock, [{:player, second}]) |> resolve()
      assert pt(s, elemental) == {4, 3}
    end

    test "Raid Bombardment: an attacker with power 2 or less deals 1 damage to the defender" do
      {s, first, second} = start()
      {_raid, s} = put(s, first, "Raid Bombardment")
      {lions, s} = put(s, first, "Savannah Lions")
      {big, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
      s = s |> to_combat([lions, big]) |> resolve()
      assert life(s, second) == 19
    end

    test "Hissing Iguanar may deal 1 damage to a player when another creature dies" do
      {s, first, second} = start()
      {_iguanar, s} = put(s, first, "Hissing Iguanar")
      {lions, s} = put(s, second, "Savannah Lions")
      {shock, s} = give(s, first, "Shock")
      s = s |> lands(first, "Mountain", 1) |> main(first)
      s = s |> cast(shock, [{:permanent, lions}]) |> resolve()
      s = s |> act!({:target, {:player, second}}) |> resolve() |> act!(:yes)
      assert life(s, second) == 19
    end

    test "Voracious Vermin makes a Rat that can't block and grows when another creature of yours dies" do
      {s, first, _} = start()
      {vermin, s} = give(s, first, "Voracious Vermin")
      s = s |> lands(first, "Swamp", 3) |> main(first)
      s = s |> cast(vermin) |> resolve() |> resolve()
      [rat] = for o <- s.battlefield, o.token, do: o
      assert Characteristics.has?(s, rat, :cant_block)
      vermin = Enum.find(s.battlefield, &(&1.card.name == "Voracious Vermin")).id
      {shock, s} = give(s, first, "Shock")
      s = s |> lands(first, "Mountain", 1)
      s = s |> cast(shock, [{:permanent, rat.id}]) |> resolve() |> resolve()
      assert pt(s, vermin) == {3, 2}
    end
  end

  describe "one creature dealing damage equal to its power to another" do
    test "Ram Through: a trampler's excess damage goes to the creature's controller" do
      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 3}, card: trampler())
      {lions, s} = put(s, second, "Savannah Lions")
      {ram, s} = give(s, first, "Ram Through")
      s = s |> lands(first, "Forest", 2) |> main(first)
      s = s |> cast(ram, [{:permanent, bears}, {:permanent, lions}]) |> resolve()
      refute on_battlefield?(s, lions)
      assert life(s, second) == 16
      assert o(s, bears).damage == 0
    end

    test "Ram Through without trample: all the damage to the creature" do
      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 3})
      {lions, s} = put(s, second, "Savannah Lions")
      {ram, s} = give(s, first, "Ram Through")
      s = s |> lands(first, "Forest", 2) |> main(first)
      s = s |> cast(ram, [{:permanent, bears}, {:permanent, lions}]) |> resolve()
      refute on_battlefield?(s, lions)
      assert life(s, second) == 20
    end

    test "Horrific Assault gains no life without an Eldrazi" do
      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {lions, s} = put(s, second, "Savannah Lions")
      {assault, s} = give(s, first, "Horrific Assault")
      s = s |> lands(first, "Forest", 1) |> main(first)
      s = s |> cast(assault, [{:permanent, bears}, {:permanent, lions}]) |> resolve()
      refute on_battlefield?(s, lions)
      assert life(s, first) == 20
    end
  end

  describe "spells" do
    test "Gnawing Crescendo: +2/+0, and a Rat whenever a nontoken creature of yours dies this turn" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {crescendo, s} = give(s, first, "Gnawing Crescendo")
      s = s |> lands(first, "Mountain", 5) |> main(first)
      s = s |> cast(crescendo) |> resolve()
      assert pt(s, bears) == {4, 2}
      {shock, s} = give(s, first, "Shock")
      s = s |> cast(shock, [{:permanent, bears}]) |> resolve() |> resolve()
      assert [rat] = for(o <- s.battlefield, o.token, do: o)
      # A token dying doesn't make another.
      {shock, s} = give(s, first, "Shock")
      s = s |> cast(shock, [{:permanent, rat.id}]) |> resolve() |> resolve()
      assert [] = for(o <- s.battlefield, o.token, do: o)
    end

    test "Rally at the Hornburg: two Human Soldiers, and Humans gain haste" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {vanguard, s} = put(s, first, "Elite Vanguard")
      {rally, s} = give(s, first, "Rally at the Hornburg")
      s = s |> lands(first, "Mountain", 2) |> main(first)
      s = s |> cast(rally) |> resolve()
      tokens = for o <- s.battlefield, o.token, do: o
      assert length(tokens) == 2
      assert Enum.all?(tokens, &Characteristics.has?(s, &1, :haste))
      assert Characteristics.has?(s, o(s, vanguard), :haste)
      refute Characteristics.has?(s, o(s, bears), :haste)
    end

    test "Apostle's Blessing can be paid with 2 life for its Phyrexian symbol (107.4f)" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {blessing, s} = give(s, first, "Apostle's Blessing")
      s = s |> lands(first, "Mountain", 1) |> main(first)
      s = s |> act!({:cast, blessing}) |> act!({:target, {:permanent, bears}})
      s = s |> act!({:phyrexian, :W}) |> pay() |> resolve()
      s = act!(s, {:choose, {:colour, :R}})
      assert life(s, first) == 18
      assert Characteristics.protected_from?(s, o(s, bears), Doppelgang.Card.get("Shock"))
    end
  end

  defp trampler do
    card = Doppelgang.Card.get("Grizzly Bears")
    %{card | keywords: [:trample]}
  end
end
