defmodule Doppelgang.FdnGroupCTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, Oracle, State}

  defp card(text) do
    {:ok, card, _} = Oracle.parse(text)
    struct!(Card, card)
  end

  defp hand(s, p, card) do
    object = %Object{id: s.next_id, card: card, owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | hand: [object | &1.hand]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  # `names` on top of `p`'s library, first the topmost.
  defp on_top(s, p, names) do
    {objects, s} =
      Enum.map_reduce(names, s, fn name, s ->
        {%Object{id: s.next_id, card: Card.get(name), owner: p, controller: p},
         %{s | next_id: s.next_id + 1}}
      end)

    State.update_player(s, p, &%{&1 | library: objects ++ &1.library})
  end

  describe "revealing until a land card" do
    @aberration "Test Mill {B}\nSorcery\nEach opponent reveals cards from the top of their library until they reveal a land card, then puts those cards into their graveyard."

    test "every card revealed, the land too, goes to the graveyard" do
      {s, first, second} = start()
      s = on_top(s, second, ["Lightning Bolt", "Lightning Bolt", "Mountain"])
      {_, s} = put(s, first, "Swamp")
      {spell, s} = hand(s, first, card(@aberration))
      s = pass_until(s, at(1, :main1))
      s = cast(s, spell) |> resolve()
      assert Enum.sort(graveyard(s, second)) == ["Lightning Bolt", "Lightning Bolt", "Mountain"]
    end
  end

  describe "losing life unless a player sacrifices or discards" do
    @edict "Test Edict {B}\nSorcery\nEach opponent loses 3 life unless that player sacrifices a nonland permanent of their choice or discards a card."

    test "an opponent with only a card in hand discards it instead of losing life" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Swamp")
      {spell, s} = hand(s, first, card(@edict))
      s = pass_until(s, at(1, :main1))
      s = cast(s, spell) |> resolve()
      assert decision(s).player == second
      before = life(s, second)
      s = act!(s, :yes)
      s = act!(s, hd(options(s)))
      assert life(s, second) == before
      assert length(State.player(s, second).graveyard) == 1
    end

    test "declining loses the life" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Swamp")
      {spell, s} = hand(s, first, card(@edict))
      s = pass_until(s, at(1, :main1))
      before = life(s, second)
      s = cast(s, spell) |> resolve()
      s = act!(s, :no)
      assert life(s, second) == before - 3
    end

    test "with a nonland permanent and a card, the player chooses which" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Swamp")
      {bear, s} = put(s, second, "Grizzly Bears")
      {spell, s} = hand(s, first, card(@edict))
      s = pass_until(s, at(1, :main1))
      s = cast(s, spell) |> resolve()
      s = act!(s, :yes)
      assert decision(s).kind == :choose_quality
      s = act!(s, Enum.find(options(s), &match?({:choose, {:sacrifice_one, _}}, &1)))
      s = act!(s, {:sacrifice, bear})
      refute on_battlefield?(s, bear)
    end
  end

  describe "an additional cost of sacrificing a creature or paying mana" do
    @alive "Test Eaten {B}\nSorcery\nAs an additional cost to cast this spell, sacrifice a creature or pay {3}{B}.\nExile target creature or planeswalker."

    test "with one land and a creature, sacrificing is the only way" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Swamp")
      {mine, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Grizzly Bears")
      {spell, s} = hand(s, first, card(@alive))
      s = pass_until(s, at(1, :main1))
      s = act!(s, {:cast, spell})
      assert options(s) == [{:additional, 0}]
      s = act!(s, {:additional, 0})
      s = act!(s, {:target, {:permanent, theirs}})
      s = s |> act!({:sacrifice, mine}) |> pay() |> resolve()
      refute on_battlefield?(s, mine)
      refute on_battlefield?(s, theirs)
    end

    test "with five lands and no creature, paying {3}{B} is the only way" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 5)
      {theirs, s} = put(s, second, "Grizzly Bears")
      {spell, s} = hand(s, first, card(@alive))
      s = pass_until(s, at(1, :main1))
      s = act!(s, {:cast, spell})
      assert options(s) == [{:additional, 1}]
      s = act!(s, {:additional, 1})
      s = act!(s, {:target, {:permanent, theirs}})
      s = s |> pay() |> resolve()
      refute on_battlefield?(s, theirs)
      assert Enum.all?(s.battlefield, &(&1.card.name != "Swamp" or &1.tapped))
    end

    test "can't be cast with neither" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Swamp")
      {_, s} = put(s, second, "Grizzly Bears")
      {spell, s} = hand(s, first, card(@alive))
      s = pass_until(s, at(1, :main1))
      refute {:cast, spell} in options(s)
    end
  end

  describe "an alternative cost with a condition on the battlefield" do
    @edict_13 "Test Edict {3}{B}{B}\nSorcery\nYou may pay {B} rather than pay this spell's mana cost if there are thirteen or more creatures on the battlefield.\nEach player sacrifices thirteen creatures of their choice."

    test "with thirteen creatures it costs {B}" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Swamp")
      s = Enum.reduce(1..7, s, fn _, s -> elem(put(s, first, "Grizzly Bears"), 1) end)
      s = Enum.reduce(1..6, s, fn _, s -> elem(put(s, second, "Grizzly Bears"), 1) end)
      {spell, s} = hand(s, first, card(@edict_13))
      s = pass_until(s, at(1, :main1))
      assert {:cast_with, spell, :alternative} in options(s)
      s = act!(s, {:cast_with, spell, :alternative}) |> pay() |> resolve()
      s = if s.pending, do: resolve_sacrifices(s), else: s
      assert Enum.count(s.battlefield, &(&1.card.name == "Grizzly Bears")) == 0
    end

    test "with fewer it can't be cast for {B}" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Swamp")
      s = Enum.reduce(1..5, s, fn _, s -> elem(put(s, first, "Grizzly Bears"), 1) end)
      s = Enum.reduce(1..6, s, fn _, s -> elem(put(s, second, "Grizzly Bears"), 1) end)
      {spell, s} = hand(s, first, card(@edict_13))
      s = pass_until(s, at(1, :main1))
      refute {:cast_with, spell, :alternative} in options(s)
    end

    defp resolve_sacrifices(s) do
      if s.pending != nil and decision(s).kind == :sacrifice,
        do: s |> act!(hd(options(s))) |> resolve_sacrifices(),
        else: s
    end
  end

  describe "casting cards exiled from every library without paying" do
    @etali "Test Primal {R}\nCreature — Elder Dinosaur 2/2\nWhenever ~ attacks, exile the top card of each player's library, then you may cast any number of spells from among those cards without paying their mana costs."

    test "both exiled cards may be cast this turn for free" do
      {s, first, second} = start()
      s = on_top(s, first, ["Plains", "Grizzly Bears"])
      s = on_top(s, second, ["Plains", "Llanowar Elves"])
      object = %Object{id: s.next_id, card: card(@etali), owner: first, controller: first}
      s = %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}
      s = to_attacks(s)
      s = attack(s, [object.id]) |> pass_until(&(&1.step == :main2 and &1.stack == []))
      cast_options = for {:cast_with, _, _} = o <- options(s), do: o
      assert length(cast_options) == 2
      s = act!(s, hd(cast_options)) |> resolve()
      s = pass_until(s, &(&1.step == :main2 and &1.priority == first and &1.stack == []))
      cast_options = for {:cast_with, _, _} = o <- options(s), do: o
      assert length(cast_options) == 1
      s = act!(s, hd(cast_options)) |> resolve()
      names = for o <- s.battlefield, do: o.card.name
      assert "Grizzly Bears" in names and "Llanowar Elves" in names
    end
  end

  describe "a loyalty ability that adds mana" do
    @walker "Test Walker {5}{R}{R}\nLegendary Planeswalker — Chandra 4\n+2: Add {R}{R}{R}. Exile the top three cards of your library. Choose one. You may play that card this turn."

    test "is a loyalty ability, not a mana ability" do
      [ability] = card(@walker).abilities
      assert ability.kind == :activated
      assert ability.loyalty
    end

    test "adds the mana, exiles three cards and lets one be played" do
      {s, first, _} = start()
      s = on_top(s, first, ["Plains", "Mountain", "Mountain", "Mountain"])
      object = %Object{id: s.next_id, card: card(@walker), owner: first, controller: first}
      s = %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}

      s = %{
        s
        | battlefield:
            Enum.map(s.battlefield, &%{&1 | counters: Map.put(&1.counters, :loyalty, 4)})
      }

      s = pass_until(s, at(1, :main1))
      s = act!(s, {:activate, object.id, 0})

      s =
        if s.stack != [],
          do: act!(s, :pass) |> then(&if(&1.stack != [], do: act!(&1, :pass), else: &1)),
          else: s

      assert State.player(s, first).mana == %{R: 3}
      assert length(State.player(s, first).exile) == 3
      assert decision(s).kind == :choose_exiled
      s = act!(s, hd(options(s)))
      assert Enum.any?(State.player(s, first).exile, &match?(%{may_cast: {:may_play, _}}, &1))
    end
  end

  describe "separating cards into two piles" do
    @curator "Test Curator {U}\nSorcery\nLook at the top five cards of your library and separate them into a face-down pile and a face-up pile. An opponent chooses one of those piles. Put that pile into your hand and the other into your graveyard."

    defp curated(choice) do
      {s, first, second} = start()
      s = on_top(s, first, ["Plains", "Mountain", "Forest", "Island", "Swamp"])
      {_, s} = put(s, first, "Island")
      {spell, s} = hand(s, first, card(@curator))
      s = pass_until(s, at(1, :main1))
      hand_before = length(State.player(s, first).hand)
      library_before = length(State.player(s, first).library)
      s = cast(s, spell) |> resolve()
      assert decision(s).kind == :separate_piles
      up = Enum.filter(decision(s).context.cards, &(&1.card.name in ["Mountain", "Forest"]))
      s = act!(s, {:pile, Enum.map(up, & &1.id)})
      assert decision(s).kind == :choose_pile
      assert decision(s).player == second
      s = act!(s, choice)
      {s, first, hand_before, library_before}
    end

    test "the face-up pile chosen goes to the hand, the face-down one to the graveyard" do
      {s, first, hand_before, library_before} = curated(:face_up)
      assert length(State.player(s, first).hand) == hand_before - 1 + 2
      assert Enum.sort(graveyard(s, first)) == ["Island", "Plains", "Swamp", "Test Curator"]
      assert length(State.player(s, first).library) == library_before - 5
    end

    test "the face-down pile chosen goes to the hand" do
      {s, first, hand_before, _} = curated(:face_down)
      assert length(State.player(s, first).hand) == hand_before - 1 + 3
      assert Enum.sort(graveyard(s, first)) == ["Forest", "Mountain", "Test Curator"]
    end
  end

  describe "mana that can be spent only on some spells" do
    @giada "Test Giada {1}{W}\nLegendary Creature — Angel 2/2\n{T}: Add {W}. Spend this mana only to cast an Angel spell."
    @courtyard "Test Courtyard\nLand\nAs this land enters, choose a creature type.\n{T}: Add {C}.\n{T}: Add one mana of any color. Spend this mana only to cast a creature spell of the chosen type or activate an ability of a creature source of the chosen type."

    defp on_field(s, p, card, attrs \\ []) do
      object = struct!(Object, [id: s.next_id, card: card, owner: p, controller: p] ++ attrs)
      {object.id, %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}}
    end

    test "an Angel spell can be cast with it, another spell can't" do
      {s, first, _} = start()
      {_, s} = on_field(s, first, card(@giada))
      {angel, s} = hand(s, first, card("Test Angel {W}\nCreature — Angel 1/1"))
      {bear, s} = hand(s, first, card("Test Bear {W}\nCreature — Bear 1/1"))
      s = pass_until(s, at(1, :main1))
      assert {:cast, angel} in options(s)
      refute {:cast, bear} in options(s)
      s = act!(s, {:cast, angel}) |> pay() |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.name == "Test Angel"))
    end

    test "not usable for anything else when it is the only source" do
      {s, first, _} = start()
      {_, s} = on_field(s, first, card(@giada))
      s = pass_until(s, at(1, :main1))
      refute Enum.any?(options(s), &match?({:activate, _, _}, &1))
    end

    test "a land's mana of any colour only for creature spells of its chosen type" do
      {s, first, _} = start()
      {_, s} = on_field(s, first, card(@courtyard), chosen_type: :elf)
      {elf, s} = hand(s, first, card("Test Elf {G}\nCreature — Elf 1/1"))
      {goblin, s} = hand(s, first, card("Test Goblin {G}\nCreature — Goblin 1/1"))
      {spell, s} = hand(s, first, card("Test Spell {G}\nSorcery\nYou gain 1 life."))
      s = pass_until(s, at(1, :main1))
      assert {:cast, elf} in options(s)
      refute {:cast, goblin} in options(s)
      refute {:cast, spell} in options(s)
    end

    test "reads the spell and the ability restriction" do
      c = card(@courtyard)
      [colourless | coloured] = c.abilities
      refute Map.has_key?(colourless, :spend_only)

      assert Enum.all?(coloured, fn a ->
               a.spend_only == [
                 spell: [{:types, [:creature]}, :chosen_type],
                 ability_of: [{:types, [:creature]}, :chosen_type]
               ]
             end)
    end
  end

  describe "a counter removed on a condition, and what follows if it was" do
    @pole "Test Pole {1}\nArtifact — Equipment\nWhenever equipped creature becomes untapped, remove a bait counter from this Equipment. If you do, create a 1/1 blue Fish creature token.\nEquip {1}"

    defp pole_game(counters) do
      {s, first, _} = start()
      {bear, s} = put(s, first, "Grizzly Bears", tapped: true)
      {pole, s} = on_field(s, first, card(@pole), attached_to: bear, counters: counters)
      s = pass_until(s, &(&1.turn == 3 and &1.step == :main1 and &1.pending == nil))
      {s, pole}
    end

    test "untapping the equipped creature removes a counter and makes a Fish" do
      {s, pole} = pole_game(%{bait: 1})
      assert State.permanent(s, pole).counters |> Map.get(:bait, 0) == 0
      assert Enum.count(s.battlefield, &(&1.card.name == "Fish")) == 1
    end

    test "with no counter to remove there is no Fish" do
      {s, _pole} = pole_game(%{})
      assert Enum.count(s.battlefield, &(&1.card.name == "Fish")) == 0
    end
  end
end
