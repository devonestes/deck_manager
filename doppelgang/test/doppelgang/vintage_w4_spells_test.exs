defmodule Doppelgang.VintageW4SpellsTest do
  # Vintage Cube spells: modes chosen more than once, overload, conditions on the target,
  # magecraft, and creatures as big as the card types in graveyards.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.State

  describe "choose three, the same mode as often as you like (700.2d)" do
    test "Mystic Confluence: two creatures returned and a card drawn" do
      {s, first, second} = table()
      s = rich(s, first)
      {[a, b], s} = put_all(s, second, ["Grizzly Bears", "Llanowar Elves"])
      {spell, s} = give(s, first, "Mystic Confluence")
      s = act!(s, {:cast, spell})
      # A counter needs a spell to target: only returns and draws.
      assert length(options(s)) == 4
      before = length(hand(s, first))

      s =
        s
        |> act!({:modes, [3, 4, 6]})
        |> act!({:target, {:permanent, a}})
        |> act!({:target, {:permanent, b}})
        |> pay()
        |> resolve()

      refute on_battlefield?(s, a) or on_battlefield?(s, b)
      assert length(hand(s, first)) == before + 1
    end

    test "Mystic Confluence: a spell countered unless its controller pays {3} three times" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {bears, s} = give(s, first, "Grizzly Bears")
      {spell, s} = give(s, second, "Mystic Confluence")
      s = s |> cast(bears) |> act!(:pass)
      target = {:spell, hd(s.stack).id}

      s =
        s
        |> act!({:cast, spell})
        |> act!({:modes, [0, 1, 2]})
        |> act!({:target, target})
        |> act!({:target, target})
        |> act!({:target, target})
        |> pay()

      s = finish(s, fn d -> if :no in d.options, do: :no, else: hd(d.options) end)
      assert mine(s, first, "Grizzly Bears") == []
      assert "Grizzly Bears" in graveyard(s, first)
    end

    test "Fiery Confluence: 6 damage, or an artifact and 1 to each creature twice" do
      {s, first, second} = table()
      s = rich(s, first)
      {[ring, bears], s} = put_all(s, second, ["Sol Ring", "Grizzly Bears"])
      {spell, s} = give(s, first, "Fiery Confluence")
      burned = s |> cast_choosing(spell, [{:modes, [3, 4, 5]}]) |> resolve()
      assert life(burned, second) == life(s, second) - 6

      s =
        s
        |> cast_choosing(spell, [{:modes, [0, 1, 6]}, {:target, {:permanent, ring}}])
        |> resolve()

      refute on_battlefield?(s, ring) or on_battlefield?(s, bears)
      assert life(s, second) == 20
    end
  end

  describe "Flame of Anor: two modes with a Wizard" do
    test "one without, one or two with" do
      {s, first, second} = table()
      s = rich(s, first)
      {[ring, bears], s} = put_all(s, second, ["Sol Ring", "Grizzly Bears"])
      {spell, s} = give(s, first, "Flame of Anor")
      assert options(act!(s, {:cast, spell})) == [{:modes, [0]}, {:modes, [1]}, {:modes, [2]}]

      {_, s} = put(s, first, "Faerie Seer")
      assert {:modes, [1, 2]} in options(act!(s, {:cast, spell}))
      refute {:modes, [0, 1, 2]} in options(act!(s, {:cast, spell}))
      targets = [{:target, {:permanent, ring}}, {:target, {:permanent, bears}}]
      s = s |> cast_choosing(spell, [{:modes, [1, 2]} | targets]) |> resolve()
      refute on_battlefield?(s, ring) or on_battlefield?(s, bears)
    end
  end

  describe "overload (702.96)" do
    test "Damn destroys its target, or every creature, regeneration or not" do
      {s, first, second} = table()
      s = rich(s, first)
      {[a, b], s} = put_all(s, second, ["Grizzly Bears", "Llanowar Elves"])
      {mine, s} = put(s, first, "Faerie Seer")
      s = %{s | effects: [%{object: a, shield: :regenerate} | s.effects]}
      {damn, s} = give(s, first, "Damn")

      one = s |> cast(damn, [{:permanent, a}]) |> resolve()
      refute on_battlefield?(one, a)
      assert on_battlefield?(one, b) and on_battlefield?(one, mine)

      all = s |> cast_with(damn, :overload) |> resolve()
      refute Enum.any?([a, b, mine], &on_battlefield?(all, &1))
      assert "Damn" in graveyard(all, first)
      # In the graveyard it's the printed card again.
      damn = Enum.find(State.player(all, first).graveyard, &(&1.card.name == "Damn"))
      assert damn.card.spell.targets == [:creature]
    end

    test "Winds of Abandon: each exiled creature's controller finds a basic land" do
      {s, first, second} = table()
      s = rich(s, first)
      {ids, s} = put_all(s, second, ["Grizzly Bears", "Llanowar Elves"])
      {own, s} = put(s, first, "Faerie Seer")
      {winds, s} = give(s, first, "Winds of Abandon")
      lands = fn s -> Enum.count(s.battlefield, &(&1.controller == second and &1.tapped)) end

      s = s |> cast_with(winds, :overload) |> resolve() |> finish()
      refute Enum.any?(ids, &on_battlefield?(s, &1))
      assert on_battlefield?(s, own)
      assert lands.(s) == 2
      assert "Winds of Abandon" in graveyard(s, first)
    end
  end

  test "a bot behind on the board, with wipes among its tactics, overloads" do
    {s, first, second} = table()
    s = lands(s, first, "Plains", 5)
    {_, s} = put_all(s, second, List.duplicate("Serra Angel", 3))
    {winds, s} = give(lands(s, first, "Plains", 1), first, "Winds of Abandon")

    s =
      State.update_player(
        s,
        first,
        &%{&1 | hand: Enum.filter(&1.hand, fn o -> o.id == winds end)}
      )

    agent = Doppelgang.Agents.Rules

    {action, _} =
      agent.choose(Doppelgang.view(s, first), decision(s), agent.init(first, enable: [:wipe]))

    assert action == {:cast_with, winds, :overload}
  end

  test "Damnation: creatures can't be regenerated" do
    {s, first, second} = table()
    s = rich(s, first)
    {bears, s} = put(s, second, "Grizzly Bears")
    s = %{s | effects: [%{object: bears, shield: :regenerate} | s.effects]}
    {spell, s} = give(s, first, "Damnation")
    refute s |> cast(spell) |> resolve() |> on_battlefield?(bears)
  end

  describe "Fatal Push" do
    test "mana value 2 or less, or 4 or less once a permanent of yours has left" do
      {s, first, second} = table()
      s = rich(s, first)

      {[two, four, six], s} =
        put_all(s, second, ["Grizzly Bears", "Hero of Bladehold", "Colossal Dreadmaw"])

      push = fn s, target ->
        {spell, s} = give(s, first, "Fatal Push")
        s |> cast(spell, [{:permanent, target}]) |> resolve()
      end

      refute s |> push.(two) |> on_battlefield?(two)
      assert s |> push.(four) |> on_battlefield?(four)

      # Revolt: the opponent's leaving doesn't count.
      {_, theirs} = State.leave_battlefield(s, State.permanent(s, two), :hand)
      assert theirs |> push.(four) |> on_battlefield?(four)

      {land, s} = put(s, first, "Tundra")
      {_, s} = State.leave_battlefield(s, State.permanent(s, land), :graveyard)
      refute s |> push.(four) |> on_battlefield?(four)
      assert s |> push.(six) |> on_battlefield?(six)
    end
  end

  test "Boomerang Basics draws a card only if you controlled the permanent" do
    {s, first, second} = table()
    s = rich(s, first)
    {theirs, s} = put(s, second, "Sol Ring")
    {ours, s} = put(s, first, "Sol Ring")
    {spell, s} = give(s, first, "Boomerang Basics")
    before = length(hand(s, first))
    a = s |> cast(spell, [{:permanent, theirs}]) |> resolve()
    assert length(hand(a, first)) == before - 1
    b = s |> cast(spell, [{:permanent, ours}]) |> resolve()
    # The spell is gone, the Ring and a card are in hand.
    assert length(hand(b, first)) == before + 1
  end

  test "Stern Scolding: a creature spell with power or toughness 2 or less" do
    {s, first, second} = table()
    s = s |> rich(first, 5) |> rich(second)
    {spell, s} = give(s, second, "Stern Scolding")

    counterable = fn name ->
      {card, s} = give(s, first, name)
      s = s |> cast(card) |> act!(:pass)
      {:cast, spell} in options(s)
    end

    assert counterable.("Hero of Bladehold") == false
    assert counterable.("Grizzly Bears")
    # A 0/1 for its star alone: nothing in any graveyard.
    assert counterable.("Pyrogoyf")
    refute counterable.("Sol Ring")
  end

  describe "magecraft: cast or copy an instant or sorcery spell" do
    test "a copy counts, a creature spell doesn't" do
      {s, first, second} = table()
      s = rich(s, first)
      {_, s} = put(s, first, "Witherbloom Apprentice")
      {_, s} = put(s, first, "Sedgemoor Witch")
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> cast(bears) |> resolve()
      assert mine(s, first, "Pest") == []

      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> cast(bolt, [{:player, second}]) |> finish()
      assert length(mine(s, first, "Pest")) == 1
      assert life(s, second) == 16 and life(s, first) == 21

      {bolt, s} = give(s, first, "Lightning Bolt")
      {lutri, s} = give(s, first, "Lutri, the Spellchaser")

      s =
        s
        |> cast(bolt, [{:player, second}])
        |> act!({:trigger_first, 0})
        |> cast(lutri)
        |> finish()

      # The second Bolt and the copy of it.
      assert length(mine(s, first, "Pest")) == 3
      assert life(s, second) == 16 - 6 - 2
    end
  end

  describe "*/1+*: card types among cards in graveyards" do
    setup do
      {s, first, second} = table()
      s = rich(s, first)
      {_, s} = in_graveyard(s, first, "Tarfire")
      {_, s} = in_graveyard(s, second, "Sol Ring")
      {_, s} = in_graveyard(s, second, "Dryad Arbor")
      %{s: s, first: first, second: second}
    end

    test "Nethergoyf counts yours, the others everyone's", %{s: s, first: first} do
      {[n, b, p], s} = put_all(s, first, ["Nethergoyf", "Barrowgoyf", "Pyrogoyf"])
      # Kindred and instant; and artifact, land and creature.
      assert size(s, n) == {2, 3}
      assert size(s, b) == {5, 6}
      assert size(s, p) == {5, 6}
    end

    test "Pyrogoyf deals its power, to a player too, even if it's gone", ctx do
      %{s: s, first: first, second: second} = ctx
      {goyf, s} = give(s, first, "Pyrogoyf")
      s = s |> cast(goyf) |> act!(:pass) |> act!(:pass) |> act!({:target, {:player, second}})
      assert s |> resolve() |> life(second) == 15
      [o] = mine(s, first, "Pyrogoyf")
      {_, s} = State.leave_battlefield(s, o, :exile)
      assert s |> resolve() |> life(second) == 15
    end

    test "Barrowgoyf mills that many and takes a creature card", ctx do
      %{s: s, first: first, second: second} = ctx
      {goyf, s} = put(s, first, "Barrowgoyf")
      s = pass_until(s, at(3, :declare_attackers))
      {_, s} = on_top(s, first, "Faerie Seer")
      s = s |> attack([goyf])
      s = if s.pending, do: act!(s, :done), else: s

      s =
        s
        |> pass_until(&(&1.stack != []))
        |> finish(fn d -> Enum.find(d.options, hd(d.options), &(&1 == :yes or &1 == :do)) end)

      assert life(s, second) == 15
      assert "Faerie Seer" in hand(s, first)
    end

    test "Nethergoyf escapes for cards with four types among them", %{s: s, first: first} do
      {goyf, s} = in_graveyard(s, first, "Nethergoyf")
      {ring, s} = in_graveyard(s, first, "Sol Ring")
      refute {:cast_with, goyf, :escape} in options(s)
      {bears, s} = in_graveyard(s, first, "Grizzly Bears")
      assert {:cast_with, goyf, :escape} in options(s)
      [tarfire] = for o <- State.player(s, first).graveyard, o.card.name == "Tarfire", do: o.id

      s =
        s |> act!({:cast_with, goyf, :escape}) |> act!({:exile, tarfire}) |> act!({:exile, ring})

      refute :done in options(s)
      s = s |> act!({:exile, bears}) |> pay() |> resolve()
      assert [_] = mine(s, first, "Nethergoyf")
      assert graveyard(s, first) == []
    end
  end
end
