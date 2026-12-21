defmodule Doppelgang.OrnithoptersW1cTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp ready do
    {s, first, second} = start()
    s = s |> pass_until(at(1, :main1)) |> State.update_player(first, &%{&1 | lands_played: 1})
    {s, first, second}
  end

  test "Harmonized Crescendo draws for each permanent of the chosen type" do
    {s, first, _} = ready()
    {_a, s} = put(s, first, "Grizzly Bears")
    {_b, s} = put(s, first, "Grizzly Bears")
    {_c, s} = put(s, first, "Llanowar Elves")
    s = lands(s, first, "Island", 6)
    {spell, s} = give(s, first, "Harmonized Crescendo")
    hand = length(State.hand(s, first))
    s = s |> cast(spell) |> resolve()
    assert Enum.any?(options(s), &match?({:choose, :bear}, &1))
    s = act!(s, {:choose, :bear})
    s = resolve(s)
    assert length(State.hand(s, first)) == hand - 1 + 2
  end

  test "Orcrist makes a Treasure for each creature of the type chosen when its bearer hits a player" do
    {s, first, second} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    {_b2, s} = put(s, first, "Grizzly Bears")
    {_elf, s} = put(s, first, "Llanowar Elves")
    {_orcrist, s} = put(s, first, "Orcrist, Goblin-cleaver", attached_to: bears)
    s = to_attacks(s)
    life = life(s, second)
    s = attack(s, [bears]) |> pass_until(&(&1.pending != nil or &1.step == :main2))
    assert life(s, second) == life - 4
    s = act!(s, {:choose, :bear}) |> resolve()

    treasures =
      Enum.count(s.battlefield, &(&1.card.name == "Treasure" and &1.controller == first))

    assert treasures == 2
  end

  test "Fomori Vault looks at as many cards as artifacts you control and keeps one" do
    {s, first, _} = ready()
    {vault, s} = put(s, first, "Fomori Vault")
    {_h1, s} = put(s, first, "Colossus Hammer")
    {_h2, s} = put(s, first, "Colossus Hammer")
    s = lands(s, first, "Plains", 3)
    {junk, s} = give(s, first, "Grizzly Bears")
    s = act!(s, {:activate, vault, 1})
    s = act!(s, {:discard, junk}) |> pay() |> resolve()
    assert %{kind: :dig, options: options} = decision(s)
    assert length(decision(s).context.cards) == 2
    {:take, [card]} = hd(options)
    library = length(State.player(s, first).library)
    hand = length(State.hand(s, first))
    s = act!(s, {:take, [card]})
    assert length(State.hand(s, first)) == hand + 1
    assert length(State.player(s, first).library) == library - 1
    assert List.last(State.player(s, first).library).id != card
  end

  test "Spymaster's Vault connives for the creatures that died this turn" do
    {s, first, second} = ready()
    {mine, s} = put(s, first, "Grizzly Bears")
    {theirs, s} = put(s, second, "Grizzly Bears")
    s = lands(s, first, "Mountain", 1)
    {bolt, s} = give(s, first, "Lightning Bolt")
    {junk, s} = give(s, first, "Grizzly Bears")
    s = s |> cast(bolt, [{:permanent, theirs}]) |> resolve()
    refute on_battlefield?(s, theirs)
    {vault, s} = put(s, first, "Spymaster's Vault")
    s = lands(s, first, "Swamp", 1)
    s = act!(s, {:activate, vault, 1})
    s = s |> act!({:target, {:permanent, mine}}) |> pay() |> resolve()
    assert %{kind: :discard, context: %{connive: ^mine}} = decision(s)
    s = act!(s, {:discard, junk})
    assert State.permanent(s, mine).counters == %{p1p1: 1}
  end

  test "Sunforger unattaches to cast a red or white instant from the library for free" do
    {s, first, second} = ready()
    {bears, s} = put(s, first, "Grizzly Bears")
    {forger, s} = put(s, first, "Sunforger", attached_to: bears)
    s = lands(s, first, "Mountain", 1) |> lands(first, "Plains", 1)
    {bolt, s} = give(s, first, "Lightning Bolt")

    s =
      State.update_player(s, first, fn p ->
        {card, hand} = Enum.split_with(p.hand, &(&1.id == bolt))
        %{p | hand: hand, library: card ++ p.library}
      end)

    s = act!(s, {:activate, forger, 0}) |> pay() |> resolve()
    assert State.permanent(s, forger).attached_to == nil
    s = act!(s, {:search, bolt})
    s = s |> act!({:target, {:player, second}}) |> resolve()
    assert life(s, second) == 17
    assert "Lightning Bolt" in graveyard(s, first)
  end

  test "Heirloom Blade fetches a creature sharing a type with the equipped creature that died" do
    {s, first, _} = ready()
    {bears, s} = put(s, first, "Grizzly Bears")
    {_blade, s} = put(s, first, "Heirloom Blade", attached_to: bears)
    s = lands(s, first, "Mountain", 1)
    {bolt, s} = give(s, first, "Lightning Bolt")
    {elf, s} = give(s, first, "Llanowar Elves")
    {bear2, s} = give(s, first, "Grizzly Bears")

    s =
      State.update_player(s, first, fn p ->
        {cards, hand} = Enum.split_with(p.hand, &(&1.id in [elf, bear2]))
        elf_card = Enum.find(cards, &(&1.id == elf))
        bear_card = Enum.find(cards, &(&1.id == bear2))
        %{p | hand: hand, library: [elf_card, bear_card | p.library]}
      end)

    s = s |> cast(bolt, [{:permanent, bears}]) |> resolve()
    refute on_battlefield?(s, bears)
    assert decision(s).kind == :may
    s = act!(s, :yes) |> resolve()
    names = for o <- State.hand(s, first), do: o.card.name
    assert "Grizzly Bears" in names
    refute "Llanowar Elves" in names
    assert Enum.any?(State.player(s, first).library, &(&1.id == elf))
  end

  test "Engineered Explosives gets a charge counter per colour spent and destroys that mana value" do
    {s, first, second} = ready()
    {_a, s} = put(s, first, "Grizzly Bears")
    {_b, s} = put(s, second, "Grizzly Bears")
    {_c, s} = put(s, second, "Llanowar Elves")
    s = lands(s, first, "Mountain", 1) |> lands(first, "Plains", 1)
    {ee, s} = give(s, first, "Engineered Explosives")
    s = act!(s, {:cast, ee})
    assert %{kind: :choose_x} = decision(s)
    s = act!(s, {:x, 2}) |> pay() |> resolve()
    explosives = Enum.find(s.battlefield, &(&1.card.name == "Engineered Explosives"))
    assert explosives.counters[:charge] == 2
    s = lands(s, first, "Mountain", 2)
    s = act!(s, {:activate, explosives.id, 0}) |> pay() |> resolve()
    refute Enum.any?(s.battlefield, &(&1.card.name == "Grizzly Bears"))
    assert Enum.any?(s.battlefield, &(&1.card.name == "Llanowar Elves"))
    refute Enum.any?(s.battlefield, &(&1.card.name == "Engineered Explosives"))
  end

  defp on_top(s, p, name) do
    {id, s} = give(s, p, name)

    s =
      State.update_player(s, p, fn player ->
        {[card], hand} = Enum.split_with(player.hand, &(&1.id == id))
        %{player | hand: hand, library: [card | player.library]}
      end)

    {id, s}
  end

  test "Mystic Forge casts artifact and colorless spells, not others, from the top of the library" do
    {s, first, _} = ready()
    {_forge, s} = put(s, first, "Mystic Forge")
    s = lands(s, first, "Mountain", 3)
    {_bears, s} = on_top(s, first, "Grizzly Bears")
    refute Enum.any?(options(s), &match?({:cast_with, _, :library_top}, &1))
    {hammer, s} = on_top(s, first, "Colossus Hammer")
    assert {:cast_with, hammer, :library_top} in options(s)
    s = s |> act!({:cast_with, hammer, :library_top}) |> pay() |> resolve()
    assert Enum.any?(s.battlefield, &(&1.card.name == "Colossus Hammer"))
  end

  test "Mystic Forge exiles the top card for life" do
    {s, first, _} = ready()
    {forge, s} = put(s, first, "Mystic Forge")
    {_top, s} = on_top(s, first, "Grizzly Bears")
    s = s |> act!({:activate, forge, 0}) |> resolve()
    assert life(s, first) == 19
    assert Enum.any?(State.player(s, first).exile, &(&1.card.name == "Grizzly Bears"))
  end
end
