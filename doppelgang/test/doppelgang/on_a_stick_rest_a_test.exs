defmodule Doppelgang.OnAStickRestATest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Combat, Object, State}

  defp pt(s, id), do: Characteristics.power_toughness(s, State.permanent(s, id))
  defp hand_size(s, p), do: length(State.hand(s, p))

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp bury(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  defp put_text(s, p, text) do
    {:ok, attrs, _} = Doppelgang.Oracle.parse(text)
    object = %Object{id: s.next_id, card: struct!(Card, attrs), owner: p, controller: p}
    {object.id, %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}}
  end

  describe "Iron Man, Master of Machines" do
    test "gets +1/+0 for each other artifact you control, not the opponent's" do
      {s, first, second} = start()
      {iron, s} = put(s, first, "Iron Man, Master of Machines")
      assert pt(s, iron) == {1, 4}
      {_myr, s} = put(s, first, "Perilous Myr")
      {_other, s} = put(s, first, "Perilous Myr")
      {_theirs, s} = put(s, second, "Perilous Myr")
      assert pt(s, iron) == {3, 4}
    end

    test "draws as it attacks only if an artifact entered under your control this turn" do
      {s, first, _second} = start()
      {iron, s} = put(s, first, "Iron Man, Master of Machines")
      s = to_attacks(s)
      before = hand_size(s, first)
      s = s |> attack([iron]) |> resolve()
      assert hand_size(s, first) == before

      {s, first, _second} = start()
      s = lands(s, first, "Plains", 2)
      {iron, s} = put(s, first, "Iron Man, Master of Machines")
      s = pass_until(s, at(3, :main1))
      {myr, s} = give(s, first, "Perilous Myr")
      s = s |> cast(myr) |> resolve()
      s = pass_until(s, &(&1.step == :declare_attackers))
      before = hand_size(s, first)
      s = s |> attack([iron]) |> resolve()
      assert hand_size(s, first) == before + 1
    end
  end

  test "can't be blocked by creatures with power 2 or greater" do
    {s, first, second} = start()

    {binder, s} =
      put_text(s, first, """
      Evasion Test {1}{U}
      Creature — Rat Rogue 1/3
      This creature can't be blocked by creatures with power 2 or greater.
      """)

    {elves, s} = put(s, second, "Llanowar Elves")
    {bears, s} = put(s, second, "Grizzly Bears")
    attacker = State.permanent(s, binder)
    assert Combat.can_block?(s, State.permanent(s, elves), attacker)
    refute Combat.can_block?(s, State.permanent(s, bears), attacker)
  end

  test "Cruel Celebrant: it or another creature you control dies, not the opponent's" do
    {s, first, second} = start()
    s = lands(s, first, "Mountain", 2)
    {_celebrant, s} = put(s, first, "Cruel Celebrant")
    {bears, s} = put(s, first, "Grizzly Bears")
    {elves, s} = put(s, second, "Llanowar Elves")
    {bolt, s} = give(s, first, "Lightning Bolt")
    {other, s} = give(s, first, "Lightning Bolt")
    s = main(s, first)
    s = s |> cast(bolt, [{:permanent, bears}]) |> resolve()
    assert life(s, first) == 21 and life(s, second) == 19
    s = s |> cast(other, [{:permanent, elves}]) |> resolve()
    assert life(s, first) == 21 and life(s, second) == 19
  end

  test "Kessig Cagebreakers: an attacking Wolf for each creature card in your graveyard" do
    {s, first, second} = start()
    {cagebreakers, s} = put(s, first, "Kessig Cagebreakers")
    {_, s} = bury(s, first, "Grizzly Bears")
    {_, s} = bury(s, first, "Llanowar Elves")
    {_, s} = bury(s, first, "Lightning Bolt")
    {_, s} = bury(s, second, "Grizzly Bears")
    s = s |> to_attacks() |> attack([cagebreakers]) |> resolve()
    wolves = for o <- s.battlefield, o.card.name == "Wolf", do: o
    assert length(wolves) == 2
    assert Enum.all?(wolves, & &1.tapped)
    assert Enum.all?(wolves, &(&1.id in s.attackers))
  end

  test "Magmakin Artillerist: once for cards discarded at once, that much damage" do
    {s, first, second} = start()
    {_artillerist, s} = put(s, first, "Magmakin Artillerist")
    {_, s} = give(s, first, "Grizzly Bears")
    {_, s} = give(s, first, "Lightning Bolt")
    # Nine cards in hand: two discarded at once in the cleanup step (514.1).
    s = pass_until(s, &(&1.turn == 2))
    assert life(s, second) == 18
  end

  test "Grim Lavamancer: exile two cards from your graveyard as a cost" do
    {s, first, second} = start()
    s = lands(s, first, "Mountain", 1)
    {lavamancer, s} = put(s, first, "Grim Lavamancer")
    {_, s} = bury(s, first, "Grizzly Bears")
    s = main(s, first)
    refute {:activate, lavamancer, 0} in options(s)
    {_, s} = bury(s, first, "Lightning Bolt")
    s = s |> act!({:activate, lavamancer, 0}) |> act!({:target, {:player, second}})
    s = act!(s, hd(options(s)))
    s = s |> act!(hd(options(s))) |> pay() |> resolve()
    assert life(s, second) == 18
    assert graveyard(s, first) == []
  end

  describe "Diamond Weapon" do
    test "costs {1} less for each permanent card in your graveyard" do
      {s, first, _second} = start()
      s = lands(s, first, "Forest", 7)
      {weapon, s} = give(s, first, "Diamond Weapon")
      {_, s} = bury(s, first, "Grizzly Bears")
      {_, s} = bury(s, first, "Lightning Bolt")
      {_, s} = bury(s, first, "Perilous Myr")
      s = main(s, first)
      s = s |> cast(weapon) |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.name == "Diamond Weapon"))
      assert Enum.count(s.battlefield, & &1.tapped) == 7
    end

    test "combat damage that would be dealt to it is prevented, not what it deals" do
      {s, first, second} = start()
      {weapon, s} = put(s, first, "Diamond Weapon")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> to_attacks() |> attack([weapon]) |> block([{bears, weapon}]) |> finish_combat()
      assert State.permanent(s, weapon).damage == 0
      refute on_battlefield?(s, bears)
    end
  end

  describe "characteristic-defining abilities (604.3)" do
    test "Master of Etherium: the number of artifacts you control, then +1/+1 to the others" do
      {s, first, second} = start()
      {master, s} = put(s, first, "Master of Etherium")
      assert pt(s, master) == {1, 1}
      {myr, s} = put(s, first, "Perilous Myr")
      {_theirs, s} = put(s, second, "Perilous Myr")
      assert pt(s, master) == {2, 2}
      assert pt(s, myr) == {2, 2}
    end

    test "a power equal to your devotion, with the printed toughness" do
      {s, first, second} = start()

      {demigod, s} =
        put_text(s, first, """
        Devotion Test {1}{R}{R}
        Enchantment Creature — Demigod */3
        ~'s power is equal to your devotion to red.
        """)

      assert pt(s, demigod) == {2, 3}
      {_, s} = put(s, first, "Lightning Bolt")
      {_, s} = put(s, second, "Grim Lavamancer")
      assert pt(s, demigod) == {3, 3}
    end

    test "a * with no ability to define it isn't read" do
      assert {:error, _, "*"} = Doppelgang.Oracle.parse("Star Test {1}\nCreature — Golem */*")

      assert {:error, _, _} =
               Doppelgang.Oracle.parse("""
               Star Test {1}
               Creature — Golem */*
               ~'s power and toughness are each equal to the number of cards in your hand.
               """)
    end
  end
end
