defmodule Doppelgang.OrnithoptersW3dTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp tap_all(s) do
    case decision(s) do
      %{kind: :tap_cost, options: [option | _]} -> s |> act!(option) |> tap_all()
      _ -> s
    end
  end

  describe "paying life for a Phyrexian symbol" do
    test "the life is gone before the lands that cost life are tapped" do
      {s, first, _} = start()
      s = lands(s, first, "Island", 2)
      s = lands(s, first, "Nurturing Peatland", 1)
      {gambit, s} = give(s, first, "Tezzeret's Gambit")
      s = s |> main(first) |> State.update_player(first, &%{&1 | life: 2})
      refute Enum.member?(options(s), {:cast, gambit})

      s = State.update_player(s, first, &%{&1 | life: 3})
      refute Enum.member?(options(s), {:cast, gambit})

      s = lands(s, first, "Island", 1)
      assert Enum.member?(options(s), {:cast, gambit})
    end
  end

  describe "waterbend" do
    defp revival(bears, choice) do
      {s, first, _} = start()
      s = lands(s, first, "Island", 3)

      {s, ids} =
        Enum.reduce(1..bears//1, {s, []}, fn _, {s, ids} ->
          {id, s} = put(s, first, "Grizzly Bears")
          {s, [id | ids]}
        end)

      {revival, s} = give(s, first, "Spirit Water Revival")
      s = s |> main(first) |> act!({:cast, revival})
      {s, first, revival, ids, choice}
    end

    test "tapping six creatures pays the additional cost: the graveyard is shuffled in and seven are drawn" do
      {s, first, _revival, ids, _} = revival(6, nil)
      assert Enum.member?(options(s), {:waterbend, 6})
      s = act!(s, {:waterbend, 6})
      s = s |> tap_all() |> pay() |> resolve()
      assert Enum.all?(ids, &State.permanent(s, &1).tapped)
      assert length(State.player(s, first).hand) == 7 + 7
      assert State.player(s, first).graveyard == []
      assert State.player_has?(s, first, :no_max_hand_size)
      assert Enum.any?(State.player(s, first).exile, &(&1.card.name == "Spirit Water Revival"))
    end

    test "every tap decision of a waterbend has an option, whatever mana the permanents make" do
      for islands <- 2..9, jewels <- 1..3, bears <- 0..2, k <- 1..(jewels + bears) do
        {s, first, _} = start()
        s = lands(s, first, "Island", islands)
        s = Enum.reduce(1..jewels, s, fn _, s -> put(s, first, "Coveted Jewel") |> elem(1) end)
        s = Enum.reduce(1..bears//1, s, fn _, s -> put(s, first, "Grizzly Bears") |> elem(1) end)
        {revival, s} = give(s, first, "Spirit Water Revival")
        s = s |> main(first) |> act!({:cast, revival})

        if Enum.member?(options(s), {:waterbend, k}) do
          s = act!(s, {:waterbend, k})

          s =
            Stream.iterate(s, &act!(&1, hd(options(&1))))
            |> Enum.find(&(decision(&1).kind != :tap_cost))

          refute decision(s).options == [],
                 "#{islands} islands, #{jewels} jewels, #{bears} bears, #{k}"
        end
      end
    end

    test "declined, it draws two" do
      {s, first, _revival, ids, _} = revival(6, nil)
      s = s |> act!(:no_waterbend) |> pay() |> resolve()
      refute Enum.any?(ids, &State.permanent(s, &1).tapped)
      assert length(State.player(s, first).hand) == 7 + 2
      assert Enum.any?(State.player(s, first).exile, &(&1.card.name == "Spirit Water Revival"))
      refute State.player_has?(s, first, :no_max_hand_size)
    end

    test "with fewer creatures, the rest is paid with mana" do
      {s, first, _} = start()
      s = lands(s, first, "Island", 3)
      {_, s} = put(s, first, "Grizzly Bears")
      {revival, s} = give(s, first, "Spirit Water Revival")
      s = s |> main(first) |> act!({:cast, revival})
      refute Enum.any?(options(s), &match?({:waterbend, _}, &1))
    end
  end

  describe "casting from the top of the library" do
    defp on_top(s, p, name) do
      object = %Doppelgang.Object{
        id: s.next_id,
        card: Doppelgang.Card.get(name),
        owner: p,
        controller: p
      }

      s = State.update_player(s, p, &%{&1 | library: [object | &1.library]})
      {object.id, %{s | next_id: s.next_id + 1}}
    end

    defp pit(top, fodder?) do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 2)
      {_, s} = put(s, first, "Into the Pit")
      {fodder, s} = if fodder?, do: put(s, first, "Grizzly Bears"), else: {nil, s}
      {id, s} = on_top(s, first, top)
      {main(s, first), first, id, fodder}
    end

    test "a nonland card on top is cast by sacrificing a nonland permanent" do
      {s, first, id, fodder} = pit("Grizzly Bears", true)
      assert {:cast_with, id, :library_top} in options_of_cast(s)
      s = s |> act!({:cast_with, id, :library_top}) |> pay()
      assert {:sacrifice, fodder} in options(s)
      s = s |> act!({:sacrifice, fodder}) |> pay() |> resolve()
      refute on_battlefield?(s, fodder)

      assert Enum.any?(
               s.battlefield,
               &(&1.card.name == "Grizzly Bears" and &1.controller == first)
             )
    end

    test "the enchantment itself may be the sacrifice" do
      {s, _first, id, nil} = pit("Grizzly Bears", false)
      assert {:cast_with, id, :library_top} in options_of_cast(s)
    end

    test "a land on top is not cast" do
      {s, _first, id, _} = pit("Swamp", true)
      refute {:cast_with, id, :library_top} in options_of_cast(s)
    end

    test "the top card can be looked at" do
      {s, first, id, _} = pit("Grizzly Bears", true)
      assert [%{id: ^id}] = Doppelgang.View.for_player(s, first).library_top
    end

    defp options_of_cast(s), do: Doppelgang.Casting.options(s, s.priority)
  end

  describe "returning Auras and Equipment attached to the enchanted creature" do
    defp in_graveyard(s, p, name) do
      object = %Doppelgang.Object{
        id: s.next_id,
        card: Doppelgang.Card.get(name),
        owner: p,
        controller: p
      }

      s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
      {object.id, %{s | next_id: s.next_id + 1}}
    end

    test "Mantle of the Ancients returns any number of them, and counts what's attached to the creature" do
      {s, first, _} = start()
      s = s |> lands(first, "Plains", 5)
      {bears, s} = put(s, first, "Grizzly Bears")
      {gift, s} = in_graveyard(s, first, "Gift of Orzhova")
      {pole, s} = in_graveyard(s, first, "Fishing Pole")
      {mantle, s} = give(s, first, "Mantle of the Ancients")
      s = s |> main(first) |> cast(mantle, [{:permanent, bears}]) |> resolve()
      assert {:target, {:card, gift}} in options(s)
      s = act!(s, {:target, {:card, gift}})
      s = s |> act!({:target, {:card, pole}}) |> resolve()

      attached =
        for o <- s.battlefield, o.attached_to == bears, do: o.card.name

      assert Enum.sort(attached) == ["Fishing Pole", "Gift of Orzhova", "Mantle of the Ancients"]
      assert Doppelgang.Characteristics.power_toughness(s, State.permanent(s, bears)) == {6, 6}
      assert graveyard(s, first) == []
    end

    test "with none chosen, only the Mantle counts" do
      {s, first, _} = start()
      s = s |> lands(first, "Plains", 5)
      {bears, s} = put(s, first, "Grizzly Bears")
      {mantle, s} = give(s, first, "Mantle of the Ancients")
      s = s |> main(first) |> cast(mantle, [{:permanent, bears}]) |> resolve()
      s = if decision(s).kind == :target, do: act!(s, :done) |> resolve(), else: s
      assert Doppelgang.Characteristics.power_toughness(s, State.permanent(s, bears)) == {3, 3}
    end
  end

  describe "an Aura on a player" do
    defp cursed do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 1)
      {bears, s} = put(s, first, "Grizzly Bears")
      {curse, s} = give(s, first, "Curse of Opulence")
      s = s |> main(first) |> cast(curse, [{:player, second}]) |> resolve()
      {s, first, second, bears}
    end

    defp gold(s, p),
      do: Enum.count(s.battlefield, &(&1.card.name == "Gold" and &1.controller == p))

    test "it stays on the battlefield attached to the player" do
      {s, _first, second, _bears} = cursed()
      curse = Enum.find(s.battlefield, &(&1.card.name == "Curse of Opulence"))
      assert curse.attached_to == {:player, second}
    end

    test "attacking the enchanted player makes its controller a Gold token, once" do
      {s, first, second, bears} = cursed()
      s = s |> to_attacks() |> act!({:attack, bears}) |> act!(:done)
      s = if s.stack == [], do: s, else: resolve(s)
      assert gold(s, first) == 1
      assert gold(s, second) == 0
    end

    test "no attack, no Gold" do
      {s, first, _second, _bears} = cursed()
      s = pass_until(s, &(&1.turn == 3 and &1.step == :main2))
      assert gold(s, first) == 0
    end

    test "a Gold token is sacrificed for one mana of any colour" do
      {s, _first, _second, bears} = cursed()
      s = s |> to_attacks() |> act!({:attack, bears}) |> act!(:done) |> resolve()
      gold = Enum.find(s.battlefield, &(&1.card.name == "Gold"))
      assert Enum.any?(options(s), &match?({:activate, id, _} when id == gold.id, &1))
    end
  end
end
