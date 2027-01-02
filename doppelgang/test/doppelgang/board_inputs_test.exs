defmodule Doppelgang.BoardInputsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, State, Traits}
  alias Doppelgang.Agents.Student
  alias Doppelgang.Value.Position

  # The position's inputs that came with the keywords and meanings: the last hundred of each side.
  @side_count length(Position.side_names())
  @new_side Position.side_names() |> Enum.take(-109) |> Enum.take(100)

  defp position(s, p), do: Map.new(Enum.zip(Position.names(), Position.features(s, p)))
  defp new_names, do: for(who <- ["my", "their"], name <- @new_side, do: "#{who} #{name}")

  # The inputs of `names` that are not the same in both positions, with the second one's value.
  defp changed(a, b, names), do: for(n <- names, a[n] != b[n], into: %{}, do: {n, b[n]})

  defp option(s, p, choice) do
    Map.new(Enum.zip(Student.names(), Student.features(Doppelgang.view(s, p), choice, false)))
  end

  defp has(row), do: for({"option has: " <> k, 1.0} <- row, into: MapSet.new(), do: k)

  test "the names: the newer ones at the end of each side's; the keywords, what readies a permanent, and the whole of it, at the end of the option's" do
    assert @side_count == 224
    assert hd(@new_side) == "with_first_strike"

    assert List.last(@new_side) == "toxic_total"

    assert Enum.take(Position.side_names(), -9) ==
             ~w(dormant_fighters dormant_power dormant_crewable crew_power_open
                loyalty loyalty_most walkers_unused walkers_at_their_last loyalty_under_attack)

    assert Enum.at(Position.side_names(), 114) == "deck_worth_spread"

    keywords = length(Traits.keywords())
    later = length(Doppelgang.Steps.names()) + length(Doppelgang.Agents.Facts.names())
    assert Student.names() |> Enum.drop(-later) |> List.last() == "costs_nothing"

    assert Student.names()
           |> Enum.drop(-later)
           |> Enum.take(-keywords - 55)
           |> Enum.take(keywords + 10) ==
             Enum.map(Traits.keywords(), &"option has: #{&1}") ++
               ~w(readies_it ready_already ready_power ready_toughness ready_cost ready_taps_power
                  ready_taps_fighters ready_can_fight before_attackers before_blocks)

    assert length(Student.features(Doppelgang.view(elem(start(), 0), 0), :pass, true)) ==
             length(Student.names())
  end

  # A real card for each keyword there is one for, as printed: the option of casting it has that keyword.
  for {name, keywords} <- [
        {"Ardenvale Tactician", ~w(flying)},
        {"Porcelain Legionnaire", ~w(first_strike)},
        {"Blade-Blizzard Kitsune", ~w(double_strike)},
        {"Fang of Shigeki", ~w(deathtouch)},
        {"Brazen Scourge", ~w(haste)},
        {"Striped Riverwinder", ~w(hexproof)},
        {"Blightsteel Colossus", ~w(trample infect indestructible)},
        {"Adelbert Steiner", ~w(lifelink)},
        {"Gallia, Tragic Host", ~w(menace)},
        {"Sureshot Sower", ~w(reach)},
        {"Bannerhide Krushok", ~w(trample)},
        {"Faithful Watchdog", ~w(vigilance)},
        {"Crystal Barricade", ~w(defender)},
        {"Containment Priest", ~w(flash)},
        {"Cryotheory Adept", ~w(prowess)},
        {"Mirrorshell Crab", ~w(ward)},
        {"Blastoderm", ~w(shroud)},
        {"Guardian of the Guildpact", ~w(protection)},
        {"The Mindskinner", ~w(unblockable)},
        {"Glistener Elf", ~w(infect)},
        {"Tyrranax Atrocity", ~w(haste toxic)},
        {"Bloodghast", ~w(cant_block)},
        {"Traxos, Scourge of Kroog", ~w(trample doesnt_untap)},
        {"Underworld Rage-Hound", ~w(attacks_each_combat)},
        {"Harmonized Crescendo", ~w(convoke)},
        {"Dig Through Time", ~w(delve)},
        {"Brain Freeze", ~w(storm)},
        {"Dovin's Veto", ~w(cant_be_countered)},
        {"Ignoble Hierarch", ~w(exalted)},
        {"Syndic of Tithes", ~w(extort)},
        {"Metallic Rebuke", ~w(improvise)},
        {"Shriekmaw", ~w(fear)},
        {"River Boa", ~w(landwalk)},
        {"Phantom Nomad", ~w(phantom)},
        {"Grizzly Bears", []},
        {"Lightning Bolt", []}
      ] do
    test "#{name} in hand has #{inspect(keywords)}" do
      {s, p, _} = start()
      {id, s} = give(s, p, unquote(name))
      assert has(option(s, p, {:cast, id})) == MapSet.new(unquote(keywords))
    end
  end

  test "a permanent's keywords are those it has now: granted ones too, and those of a keyword counter" do
    {s, p, q} = start()
    {bears, s} = put(s, p, "Grizzly Bears")
    {theirs, s} = put(s, q, "Grizzly Bears")
    aim = &{:target, {:permanent, &1}}
    assert has(option(s, p, aim.(bears))) == MapSet.new()

    {_, with_memorial} = put(s, p, "Akroma's Memorial")
    granted = MapSet.new(~w(flying first_strike vigilance trample haste protection))
    assert has(option(with_memorial, p, aim.(bears))) == granted
    # Not the opponent's creature, and seen the same from the other side of the table.
    assert has(option(with_memorial, p, aim.(theirs))) == MapSet.new()
    assert has(option(with_memorial, q, aim.(bears))) == granted

    {marked, s} = put(s, p, "Grizzly Bears", counters: %{deathtouch: 1})
    assert has(option(s, p, aim.(marked))) == MapSet.new(~w(deathtouch))
    assert has(option(s, p, :pass)) == MapSet.new()
  end

  # A permanent put onto an empty battlefield: the new inputs of its controller's side that are no longer 0.
  for {name, attrs, expected} <- [
        {"Fang of Shigeki", [], %{"with_deathtouch" => 1, "power_with_deathtouch" => 1}},
        {"Porcelain Legionnaire", [],
         %{"with_first_strike" => 1, "power_with_first_strike" => 3}},
        {"Blade-Blizzard Kitsune", [], %{"power_with_double_strike" => 2}},
        {"Ardenvale Tactician", [], %{"power_with_flying" => 2}},
        {"Bannerhide Krushok", [], %{"with_trample" => 1, "power_with_trample" => 4}},
        {"Adelbert Steiner", [], %{"with_lifelink" => 1, "power_with_lifelink" => 2}},
        {"Striped Riverwinder", [], %{"with_hexproof" => 1, "power_with_hexproof" => 5}},
        {"Glistener Elf", [],
         %{"with_infect" => 1, "power_with_infect" => 1, "board_poisons" => 1}},
        {"Grizzly Bears", [counters: %{menace: 1}],
         %{"with_menace" => 1, "power_with_menace" => 2}},
        {"Grizzly Bears", [], %{}},
        {"Uncharted Haven", [], %{"board_chooses" => 1}},
        {"Forest", [], %{}}
      ] do
    test "#{name} #{inspect(attrs)} on the battlefield: #{inspect(Map.keys(expected))}" do
      {s, p, q} = start()
      {_, with} = put(s, p, unquote(name), unquote(Macro.escape(attrs)))
      expected = unquote(Macro.escape(expected))

      for {viewer, who} <- [{p, "my"}, {q, "their"}] do
        assert changed(position(s, viewer), position(with, viewer), new_names()) ==
                 Map.new(expected, fn {k, v} -> {"#{who} #{k}", v * 1.0} end)
      end
    end
  end

  # What a real card with a meaning adds to its side's counts (other new inputs may change with it).
  for {name, attrs, expected} <- [
        {"Thalia, the Survivor", [], %{"board_taxes" => 1, "tax_amount" => 1}},
        {"Goblin Anarchomancer", [], %{"board_cheapens" => 1, "discount_amount" => 1}},
        {"Flesh Duplicate", [], %{"board_copies" => 1}},
        {"Bolas's Citadel", [], %{"board_plays_elsewhere" => 1}},
        {"Fear of Being Hunted", [], %{"board_forces_combat" => 1}},
        {"Bamboo Grove Archer", [], %{"board_drawback" => 1}},
        {"Tyrranax Atrocity", [], %{"board_poisons" => 1, "with_toxic" => 1, "toxic_total" => 3}},
        {"Kumano Faces Kakkazan", [counters: %{lore: 2}],
         %{"board_staged" => 1, "saga_chapters" => 2}},
        {"Bard Class", [class_level: 3], %{"board_staged" => 1, "class_levels" => 2}},
        {"Hexdrinker", [counters: %{level: 4}], %{"board_staged" => 1, "level_counters" => 4}},
        {"Akroma's Memorial", [], %{"with_first_strike" => 0, "power_with_flying" => 0}}
      ] do
    test "#{name} #{inspect(attrs)}: #{inspect(expected)}" do
      {s, p, _} = start()
      {_, s} = put(s, p, unquote(name), unquote(Macro.escape(attrs)))
      row = position(s, p)
      for {k, v} <- unquote(Macro.escape(expected)), do: assert(row["my #{k}"] == v * 1.0)
      for name <- @new_side, do: assert(row["their #{name}"] == 0.0)
    end
  end

  test "granted keywords are counted with their creatures' power" do
    {s, p, _} = start()
    {_, s} = put(s, p, "Grizzly Bears")
    {_, s} = put(s, p, "Bannerhide Krushok")
    {_, s} = put(s, p, "Akroma's Memorial")
    row = position(s, p)
    assert row["my with_first_strike"] == 2.0 and row["my power_with_first_strike"] == 6.0
    assert row["my with_trample"] == 2.0 and row["my power_with_flying"] == 6.0
    assert row["my with_protection"] == 2.0 and row["my with_deathtouch"] == 0.0
  end

  describe "two positions that differ in one thing only" do
    # Every input of the position but those named is the same in both.
    defp only(a, b, p, expected) do
      assert changed(position(a, p), position(b, p), Position.names()) ==
               Map.new(expected, fn {k, v} -> {k, v * 1.0} end)
    end

    test "an ability for once each turn, used or not" do
      {s, p, q} = start()
      {id, s} = put(s, p, "Ecstatic Awakener")
      [ability] = Traits.of(Card.get("Ecstatic Awakener")).once
      used = %{s | activated: [{:once, id, ability} | s.activated]}
      assert position(s, p)["my once_unused"] == 1.0
      only(s, used, p, %{"my once_unused" => 0})
      only(s, used, q, %{"their once_unused" => 0})
    end

    test "an exhaust ability, used or not" do
      {s, p, _} = start()
      {id, s} = put(s, p, "Greasewrench Goblin")
      [line] = Traits.of(Card.get("Greasewrench Goblin")).exhaust
      assert position(s, p)["my exhaust_unused"] == 1.0
      only(s, %{s | exhausted: [{id, line}]}, p, %{"my exhaust_unused" => 0})
    end

    test "a card in exile its owner may play, or may not" do
      {s, p, q} = start()
      card = %Object{id: s.next_id, card: Card.get("Lightning Bolt"), owner: p, controller: p}
      exiled = fn o -> State.update_player(s, p, &%{&1 | exile: [o]}) end
      a = exiled.(card)
      b = exiled.(%{card | may_cast: {:may_play, 9}})
      assert position(a, p)["my exile_size"] == 1.0
      only(a, b, p, %{"my exile_playable" => 1})
      only(a, b, q, %{"their exile_playable" => 1})
      only(a, exiled.(%{card | counters: %{time: 3}}), p, %{"my exile_suspended" => 1})
    end

    test "a keyword more on a creature that has nobody to fight" do
      {s, p, _} = start()
      {id, s} = put(s, p, "Grizzly Bears")
      grant = fn kw -> %{keywords: [kw], until: :end_of_turn, timestamp: 99, object: id} end
      with = fn kw -> %{s | effects: [grant.(kw) | s.effects]} end

      if Doppelgang.Characteristics.keywords(with.(:trample), State.permanent(s, id)) == [
           :trample
         ] do
        only(s, with.(:trample), p, %{"my with_trample" => 1, "my power_with_trample" => 2})
        only(s, with.(:menace), p, %{"my with_menace" => 1, "my power_with_menace" => 2})
        # And of the option's inputs only that keyword.
        aim = {:target, {:permanent, id}}

        assert changed(option(s, p, aim), option(with.(:trample), p, aim), Student.names()) ==
                 %{"option has: trample" => 1.0}
      else
        flunk("the effect to grant a keyword is not shaped as this test thinks")
      end
    end
  end

  test "the opponent's hand and the order of both libraries are not read" do
    deck = fn extra -> extra ++ List.duplicate("Forest", 30) end

    decks = [
      deck.([
        "Fang of Shigeki",
        "Thalia, the Survivor",
        "Bard Class",
        "Glistener Elf",
        "Bolas's Citadel"
      ]),
      deck.([
        "Tyrranax Atrocity",
        "Flesh Duplicate",
        "Greasewrench Goblin",
        "Grizzly Bears",
        "Blastoderm"
      ])
    ]

    {s, p, q} = start(decks ++ [])
    {_, s} = put(s, q, "Bannerhide Krushok")

    hidden =
      s
      |> State.update_player(p, &%{&1 | library: Enum.reverse(&1.library)})
      |> State.update_player(q, fn player ->
        # Their hand becomes other cards of their deck, their library another order.
        {top, rest} = Enum.split(Enum.reverse(player.library), length(player.hand))
        %{player | hand: top, library: rest ++ player.hand}
      end)

    assert State.player(hidden, q).hand != State.player(s, q).hand
    assert changed(position(s, p), position(hidden, p), new_names()) == %{}
  end
end
