defmodule Doppelgang.ManaAbilitiesTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, Mana, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 0})

  defp ready do
    {s, first, second} = start()
    {main(s, first), first, second}
  end

  defp pool(s, p), do: State.player(s, p).mana
  defp named(s, name), do: Enum.find(s.battlefield, &(&1.card.name == name))
  defp mana_options(s, id), do: for({:activate, ^id, i} <- options(s), do: i)

  describe "filters (a mana ability with a mana cost)" do
    test "Hidden Grotto: {T} for {C}, or {1}, {T} for any colour once there's mana to pay" do
      {s, first, _} = ready()
      {grotto, s} = put(s, first, "Hidden Grotto")
      # Without mana in the pool, only {C}.
      assert mana_options(s, grotto) == [0]
      s = State.update_player(s, first, &%{&1 | mana: %{G: 1}})
      assert mana_options(s, grotto) == [0, 1, 2, 3, 4, 5]
      s = act!(s, {:activate, grotto, 2})
      assert pool(s, first) == %{U: 1}
    end

    test "planning counts a filter: {U}{U} from an Island, a Forest and Hidden Grotto" do
      {s, first, _} = ready()
      s = lands(s, first, "Island", 1)
      s = lands(s, first, "Forest", 1)
      {_grotto, s} = put(s, first, "Hidden Grotto")
      assert Mana.affordable?(s, first, [:U, :U])
      refute Mana.affordable?(s, first, [:U, :U, 1])
    end

    test "Giant's Boulder is paid through while casting" do
      {s, first, _} = ready()
      s = lands(s, first, "Plains", 2)
      {boulder, s} = put(s, first, "Giant's Boulder")
      {bolt, s} = give(s, first, "Lightning Bolt")
      assert {:cast, bolt} in options(s)
      s = s |> act!({:cast, bolt}) |> act!({:target, {:player, 1 - first}}) |> pay()
      assert State.permanent(s, boulder).tapped
      assert [%{card: %{name: "Lightning Bolt"}}] = s.stack
    end
  end

  describe "other costs" do
    test "Deranged Assistant: {T}, mill a card; not a mana ability (605.1a), so on the stack" do
      {s, first, _} = ready()
      {assistant, s} = put(s, first, "Deranged Assistant")
      [top | _] = State.player(s, first).library
      s = act!(s, {:activate, assistant, 0})
      assert top.card.name in graveyard(s, first)
      assert pool(s, first) == %{}
      assert pool(resolve(s), first) == %{C: 1}
    end

    test "Wall of Roots: a -0/-1 counter, once each turn, even tapped or summoning sick" do
      {s, first, _} = ready()
      {wall, s} = put(s, first, "Wall of Roots", summoning_sick: true)
      s = act!(s, {:activate, wall, 0})
      assert pool(s, first) == %{G: 1}
      assert Characteristics.toughness(s, State.permanent(s, wall)) == 4
      assert mana_options(s, wall) == []
      s = pass_until(s, at(2, :upkeep))
      assert Mana.units(s, first) == [{wall, [:G]}]
    end

    test "Hickory Woodlot: enters tapped with two depletion counters, sacrificed after the last" do
      {s, first, _} = ready()
      {land, s} = give(s, first, "Hickory Woodlot")
      s = act!(s, {:play_land, land})
      woodlot = named(s, "Hickory Woodlot")
      assert woodlot.tapped and woodlot.counters == %{depletion: 2}
      s = pass_until(s, at(3, :main1))
      s = act!(s, {:activate, woodlot.id, 0})
      assert pool(s, first) == %{G: 2}
      s = pass_until(s, at(5, :main1))
      s = act!(s, {:activate, woodlot.id, 0})
      refute on_battlefield?(s, woodlot.id)
      assert "Hickory Woodlot" in graveyard(s, first)
    end

    test "Priest of Titania: {G} for each Elf; Pristine Talisman gains 1 life" do
      {s, first, second} = ready()
      {priest, s} = put(s, first, "Priest of Titania")
      {_elves, s} = put(s, second, "Llanowar Elves")
      {talisman, s} = put(s, first, "Pristine Talisman")
      s = act!(s, {:activate, priest, 0})
      assert pool(s, first) == %{G: 2}
      s = act!(s, {:activate, talisman, 0})
      assert pool(s, first) == %{G: 2, C: 1}
      assert life(s, first) == 21
    end
  end

  describe "a colour chosen as it enters (614.12)" do
    test "Night Market enters tapped; its mana is the chosen colour" do
      {s, first, _} = ready()
      {land, s} = give(s, first, "Night Market")
      s = act!(s, {:play_land, land})
      assert %{kind: :colour, options: [{:colour, :W} | _]} = decision(s)
      s = act!(s, {:colour, :B})
      market = named(s, "Night Market")
      assert market.tapped and market.colour == :B
      s = pass_until(s, at(3, :main1))
      assert mana_options(s, market.id) == [2]
    end
  end

  describe "Auras that add mana when the land is tapped for mana (605.1b)" do
    defp enchant(s, p, aura, land) do
      {id, s} = put(s, p, aura)
      State.update_permanent(s, id, &%{&1 | attached_to: land})
    end

    test "Wild Growth adds {G}; Utopia Sprawl the chosen colour" do
      {s, first, _} = ready()
      {forest, s} = put(s, first, "Forest")
      s = enchant(s, first, "Wild Growth", forest)
      s = enchant(s, first, "Utopia Sprawl", forest)
      sprawl = named(s, "Utopia Sprawl")
      s = State.update_permanent(s, sprawl.id, &%{&1 | colour: :U})
      s = act!(s, {:activate, forest, 0})
      assert pool(s, first) == %{G: 2, U: 1}
    end

    test "Fertile Ground: mana of any colour, chosen as it's spent" do
      {s, first, _} = ready()
      {plains, s} = put(s, first, "Plains")
      s = enchant(s, first, "Fertile Ground", plains)
      {_, s} = put(s, first, "Plains")
      {bolt, s} = give(s, first, "Lightning Bolt")
      assert Mana.affordable?(s, first, [:W, :R])
      s = s |> act!({:cast, bolt}) |> act!({:target, {:player, 1 - first}})
      s = act!(s, {:activate, plains, 0})
      assert pool(s, first) == %{W: 1, any: 1}
      assert {:pay, :any} in options(s)
      s = act!(s, {:pay, :any})
      assert pool(s, first) == %{W: 1}
    end
  end

  describe "Witch's Cottage" do
    test "enters tapped unless you control three other Swamps; untapped, it may stack a creature card" do
      {s, first, _} = ready()
      {cottage, s} = give(s, first, "Witch's Cottage")
      s = act!(s, {:play_land, cottage})
      assert named(s, "Witch's Cottage").tapped
      assert s.stack == []

      {s, first, _} = ready()
      s = lands(s, first, "Swamp", 3)
      {bears, s} = put(s, first, "Grizzly Bears")
      s = State.sacrifice(s, first, State.permanent(s, bears))
      [bear_card] = State.player(s, first).graveyard
      {cottage, s} = give(s, first, "Witch's Cottage")
      s = act!(s, {:play_land, cottage})
      refute named(s, "Witch's Cottage").tapped
      s = s |> act!({:target, {:card, bear_card.id}}) |> resolve()
      s = if decision(s).kind == :may, do: act!(s, :yes), else: s
      assert [%{card: %{name: "Grizzly Bears"}} | _] = State.player(s, first).library
    end
  end

  test "Bonder's Ornament: each player who controls one draws" do
    {s, first, second} = ready()
    s = lands(s, first, "Plains", 4)
    {ornament, s} = put(s, first, "Bonder's Ornament")
    hands = fn s -> {length(State.hand(s, first)), length(State.hand(s, second))} end
    {mine, theirs} = hands.(s)
    s = s |> act!({:activate, ornament, 5}) |> pay() |> resolve()
    assert hands.(s) == {mine + 1, theirs}
  end

  describe "a filter's {1} from the pool" do
    test "is paid with mana the rest of the cost doesn't need" do
      {s, first, _} = start()
      {grotto, s} = put(s, first, "Hidden Grotto")
      s = State.update_player(s, first, &%{&1 | mana: %{U: 2, R: 1}})
      # {G}{U}{U}: spending the R on the Grotto's {1} for {G} leaves {U}{U} to pay it all.
      options = Doppelgang.Mana.payment_options(s, first, [:G, :U, :U])
      assert Enum.any?(options, &match?({:activate, ^grotto, _}, &1))
    end
  end
end
