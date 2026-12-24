defmodule Doppelgang.NextSharedStaticsTest do
  # What permanents make spells cost (601.2f), and what they give other permanents: abilities
  # "during your turn", to itself and others, keywords that are triggered abilities, base
  # power and toughness that's an amount.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp cost(s), do: Enum.sort(decision(s).context.cost)

  # What `p` would have to pay for the card, once it's being cast.
  defp cost_of(s, id, targets \\ []) do
    s = act!(s, {:cast, id})
    targets |> Enum.reduce(s, &act!(&2, &1)) |> cost()
  end

  defp adds(s, id) do
    for %{add: add} <- Characteristics.abilities(s, State.permanent(s, id)), do: add
  end

  describe "what spells cost (601.2f)" do
    test "Eye of Ugin: colorless Eldrazi spells you cast cost {2} less" do
      {s, a, _} = table()
      s = lands(s, a, "Forest", 8)
      {_, s} = put(s, a, "Eye of Ugin")
      {crusher, s} = give(s, a, "Ulamog's Crusher")
      {maw, s} = give(s, a, "Colossal Dreadmaw")
      assert cost_of(s, crusher) == [6]
      assert cost_of(s, maw) == [4, :G, :G]
    end

    test "Temur Battlecrier: {1} less for each creature with power 4 or greater, in your turn" do
      {s, a, b} = table()
      s = s |> lands(a, "Island", 3) |> lands(b, "Swamp", 2)
      {_, s} = put_all(s, a, ["Temur Battlecrier", "Colossal Dreadmaw", "Grizzly Bears"])
      {x, s} = put(s, b, "Temur Battlecrier")
      {div, s} = give(s, a, "Divination")
      {blade, s} = give(s, b, "Doom Blade")
      assert cost_of(s, div) == [:U]
      # The opponent's Battlecrier does nothing for them in this turn.
      s = act!(s, :pass)
      assert cost_of(s, blade, [perm(x)]) == [1, :B]
    end

    test "Goblin Anarchomancer: each spell you cast that's red or green, once" do
      {s, a, _} = table()
      s = rich(s, a, 2)
      {_, s} = put(s, a, "Goblin Anarchomancer")
      {red, s} = give(s, a, "Molten Gatekeeper")
      {blue, s} = give(s, a, "Divination")
      {both, s} = give(s, a, "General Marhault Elsdragon")
      assert cost_of(s, red) == [1, :R]
      assert cost_of(s, blue) == [2, :U]
      assert cost_of(s, both) == [1, :G, :R]
    end

    test "Thalia, the Survivor: noncreature spells your opponents cast cost {1} more" do
      {s, a, b} = table()
      s = rich(s, a, 2)
      {_, s} = put(s, b, "Thalia, the Survivor")
      {div, s} = give(s, a, "Divination")
      {bears, s} = give(s, a, "Grizzly Bears")
      assert cost_of(s, div) == [3, :U]
      assert cost_of(s, bears) == [1, :G]

      # Her controller's own aren't.
      {s, a, _} = table()
      s = rich(s, a, 2)
      {_, s} = put(s, a, "Thalia, the Survivor")
      {div, s} = give(s, a, "Divination")
      assert cost_of(s, div) == [2, :U]
    end

    test "Thryx: your spells with mana value 5 or greater cost {1} less and can't be countered" do
      {s, a, b} = table()
      s = s |> rich(a, 2) |> lands(b, "Island", 4)
      {_, s} = put(s, a, "Thryx, the Sudden Storm")
      {maw, s} = give(s, a, "Colossal Dreadmaw")
      {div, s} = give(s, a, "Divination")
      {[c1, c2], s} = Enum.map_reduce(1..2, s, fn _, s -> give(s, b, "Counterspell") end)
      assert cost_of(s, div) == [2, :U]
      assert cost_of(s, maw) == [3, :G, :G]

      s = s |> cast(maw) |> act!(:pass)
      s = s |> act!({:cast, c1}) |> then(&act!(&1, hd(options(&1)))) |> pay() |> resolve()
      assert [_] = mine(s, a, "Colossal Dreadmaw")

      s = s |> cast(div) |> act!(:pass)
      s = s |> act!({:cast, c2}) |> then(&act!(&1, hd(options(&1)))) |> pay() |> resolve()
      assert "Divination" in graveyard(s, a)
      assert hand(s, a) |> Enum.count(&(&1 == "Plains")) == 7
    end

    test "Serah Farron: the first legendary creature spell you cast each turn costs {2} less" do
      {s, a, _} = table()
      s = rich(s, a, 3)
      {_, s} = put(s, a, "Serah Farron")
      {one, s} = give(s, a, "Thalia, the Survivor")
      {two, s} = give(s, a, "Thalia, the Survivor")
      {bears, s} = give(s, a, "Grizzly Bears")
      assert cost_of(s, bears) == [1, :G]
      assert cost_of(s, one) == [1, :W]
      s = s |> cast(one) |> resolve()
      assert cost_of(s, two) == [3, :W]
      # The next turn of theirs, the first again.
      s = pass_until(s, at(3, :main1))
      {three, s} = give(s, a, "Thalia, the Survivor")
      assert cost_of(s, three) == [1, :W]
    end
  end

  describe "abilities given" do
    test "Yuna and your enchantment creatures have trample, lifelink and ward in your turn" do
      {s, a, _} = table()

      {[yuna, tanuki, bears], s} =
        put_all(s, a, ["Yuna, Hope of Spira", "Greater Tanuki", "Grizzly Bears"])

      for id <- [yuna, tanuki] do
        assert has?(s, id, :trample) and has?(s, id, :lifelink)
        assert has?(s, id, {:ward, [2]})
      end

      refute has?(s, bears, :lifelink)
      s = pass_until(s, at(2, :main1))
      refute has?(s, yuna, :lifelink)
      refute has?(s, yuna, {:ward, [2]})
    end

    test "Dion and your other Knights fly during your turn" do
      {s, a, b} = table()

      {[dion, knight, bears], s} =
        put_all(s, a, ["Dion, Bahamut's Dominant", "Accorder Paladin", "Grizzly Bears"])

      {theirs, s} = put(s, b, "Accorder Paladin")
      assert has?(s, dion, :flying) and has?(s, knight, :flying)
      refute has?(s, bears, :flying) or has?(s, theirs, :flying)
      s = pass_until(s, at(2, :main1))
      refute has?(s, dion, :flying) or has?(s, knight, :flying)
    end

    test "Fresh Start: -5/-0 and no abilities" do
      {s, a, b} = table()
      s = lands(s, a, "Island", 2)
      {angel, s} = put(s, b, "Serra Angel")
      {aura, s} = give(s, a, "Fresh Start")
      s = s |> cast(aura, [{:permanent, angel}]) |> resolve()
      assert size(s, angel) == {-1, 4}
      refute has?(s, angel, :flying) or has?(s, angel, :vigilance)
    end

    test "Aettir and Priwen: base power and toughness are your life total" do
      {s, a, _} = table()
      {bears, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 1})
      {_, s} = put(s, a, "Aettir and Priwen", attached_to: bears)
      assert size(s, bears) == {21, 21}
      s = State.update_player(s, a, &%{&1 | life: 7})
      assert size(s, bears) == {8, 8}
    end

    test "Bria: other creatures you control have prowess" do
      {s, a, b} = table()
      s = lands(s, a, "Island", 3)
      {[bria, bears], s} = put_all(s, a, ["Bria, Riptide Rogue", "Grizzly Bears"])
      {theirs, s} = put(s, b, "Grizzly Bears")
      {div, s} = give(s, a, "Divination")
      # Bria's own ability targets; the two prowess abilities don't.
      s =
        s
        |> cast(div)
        |> finish(&if(perm(bears) in &1.options, do: perm(bears), else: hd(&1.options)))

      assert size(s, bears) == {3, 3}
      assert size(s, bria) == {4, 4}
      assert size(s, theirs) == {2, 2}
      assert has?(s, bears, :unblockable)
    end

    test "Joraga Treespeaker at level 5: Elves you control tap for {G}{G}" do
      {s, a, _} = table()
      {joraga, s} = put(s, a, "Joraga Treespeaker", counters: %{level: 1})
      {elf, s} = put(s, a, "Elvish Mystic")
      {bears, s} = put(s, a, "Grizzly Bears")
      assert size(s, joraga) == {1, 2}
      assert %{G: 2} in adds(s, joraga)
      refute %{G: 2} in adds(s, elf)

      s = State.update_permanent(s, joraga, &%{&1 | counters: %{level: 5}})
      assert size(s, joraga) == {1, 4}
      assert %{G: 2} in adds(s, elf) and %{G: 2} in adds(s, joraga)
      assert adds(s, bears) == []
    end

    test "Rishkar: counters on up to two, and each of yours with a counter taps for {G}" do
      {s, a, _} = table()
      s = lands(s, a, "Forest", 3)

      {[bears, other, third], s} =
        put_all(s, a, ["Grizzly Bears", "Elite Vanguard", "Elite Vanguard"])

      {rishkar, s} = give(s, a, "Rishkar, Peema Renegade")
      s = s |> cast(rishkar) |> resolve()
      s = s |> act!(perm(bears)) |> act!(perm(other)) |> finish()
      assert counters(s, bears, :p1p1) == 1 and counters(s, other, :p1p1) == 1
      assert adds(s, bears) == [%{G: 1}]
      assert adds(s, third) == []
    end
  end
end
