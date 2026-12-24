defmodule Doppelgang.NextSharedOpenTest do
  # Rules of the shared list that had no test of their own, and the cards that came after them.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.Characteristics
  alias Doppelgang.State

  defp until(s, kind) do
    case decision(s) do
      %{kind: ^kind} -> s
      %{kind: :priority} -> s |> act!(:pass) |> until(kind)
      %{options: [option | _]} -> s |> act!(option) |> until(kind)
    end
  end

  defp library(s, p), do: for(o <- State.player(s, p).library, do: o.card.name)

  test "Ilharg, the Raze-Boar: a creature from hand tapped and attacking, back at the end step" do
    {s, a, b} = table()
    {boar, s} = put(s, a, "Ilharg, the Raze-Boar")
    s = State.update_player(s, a, &%{&1 | hand: []})
    {_, s} = give(s, a, "Colossal Dreadmaw")
    s = s |> to_attacks() |> attack([boar])
    s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
    s = act!(s, :yes)
    assert %{kind: :put_from_hand, options: [put: maw]} = decision(s)
    s = act!(s, {:put, maw})

    s =
      pass_until(
        s,
        &(&1.step == :declare_blockers or (&1.pending != nil and decision(&1).kind == :blockers))
      )

    assert [%{tapped: true} = maw] = mine(s, a, "Colossal Dreadmaw")
    assert maw.id in s.attackers
    s = finish_combat(s)
    assert life(s, b) == 20 - 6 - 6
    s = pass_until(s, &(&1.turn == 4))
    assert mine(s, a, "Colossal Dreadmaw") == [] and "Colossal Dreadmaw" in hand(s, a)
  end

  test "Jodah, the Unifier: a legendary spell not cast from your hand doesn't cascade" do
    {s, a, _} = table()
    s = rich(s, a)
    {_, s} = put(s, a, "Jodah, the Unifier")
    {_, s} = on_top(s, a, "Emet-Selch, Unsundered")
    {uro, s} = in_graveyard(s, a, "Uro, Titan of Nature's Wrath")
    s = Enum.reduce(1..5, s, fn _, s -> s |> in_graveyard(a, "Forest") |> elem(1) end)
    s = s |> act!({:cast_with, uro, :escape}) |> until(:priority)
    assert [%{card: %{name: "Uro, Titan of Nature's Wrath"}}] = s.stack
    assert hd(library(s, a)) == "Emet-Selch, Unsundered"
  end

  test "Fblthp, Knows the Way: with X = 0 nothing is searched for" do
    {s, a, _} = table()
    s = rich(s, a, 2)
    {_, s} = on_top(s, a, "Forest")
    {fblthp, s} = give(s, a, "Fblthp, Knows the Way")
    cards = hand(s, a) -- ["Fblthp, Knows the Way"]
    s = s |> cast_choosing(fblthp, [{:x, 0}]) |> finish()
    assert [_] = mine(s, a, "Fblthp, Knows the Way")
    assert Enum.sort(hand(s, a)) == Enum.sort(cards)
  end

  test "Tekuthal, Inquiry Dominus: {U/P} paid with 2 life each when there's no blue mana (107.4f)" do
    {s, a, _} = table()
    s = lands(s, a, "Mountain", 1)
    {tekuthal, s} = put(s, a, "Tekuthal, Inquiry Dominus")
    {_, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 3})
    s = s |> act!({:activate, tekuthal, 0}) |> until(:priority) |> finish()
    assert counters(s, tekuthal, :indestructible) == 1 and life(s, a) == 16
  end

  test "Tax Collector: Arrest detains a creature until your next turn (701.35)" do
    {s, a, b} = table()
    s = rich(s, a)
    {bears, s} = put(s, b, "Grizzly Bears")
    {collector, s} = give(s, a, "Tax Collector")
    s = act!(s, {:cast, collector})
    s = pay(s)
    s = pass_until(s, &(&1.pending != nil))
    assert %{kind: :choose_modes} = decision(s)
    s = s |> act!(Enum.at(options(s), 1)) |> act!({:target, {:permanent, bears}}) |> finish()
    s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
    refute {:attack, bears} in options(s)
    s = pass_until(s, &(&1.turn == 4 and &1.step == :declare_attackers))
    assert {:attack, bears} in options(s)
  end

  describe "Bring the Ending" do
    setup do
      {s, a, b} = table()
      s = s |> rich(a) |> lands(b, "Island", 2)
      {bears, s} = give(s, a, "Grizzly Bears")
      {ending, s} = give(s, b, "Bring the Ending")
      s = s |> cast(bears) |> act!(:pass)
      %{s: s, a: a, b: b, ending: ending}
    end

    test "countered unless its controller pays {2}", %{s: s, a: a, ending: ending} do
      s = s |> act!({:cast, ending}) |> then(&act!(&1, hd(options(&1)))) |> pay()
      s = pass_until(s, &(&1.pending != nil))
      assert decision(s).player == a
      assert decision(s).kind == :pay_unless
      s = finish(s, &Enum.find(&1.options, fn o -> o != :decline end))
      assert [_] = mine(s, a, "Grizzly Bears")
    end

    test "corrupted: countered outright if its controller has three poison counters (122.1f)",
         %{s: s, a: a, ending: ending} do
      s = State.update_player(s, a, &%{&1 | poison: 3})
      s = s |> act!({:cast, ending}) |> then(&act!(&1, hd(options(&1)))) |> pay() |> resolve()
      assert s.pending == nil and mine(s, a, "Grizzly Bears") == []
      assert "Grizzly Bears" in graveyard(s, a)
    end
  end

  test "Iymrith, Desert Doom: a card, then up to three in hand; ward {4} only while untapped" do
    {s, a, b} = table()
    {iymrith, s} = put(s, a, "Iymrith, Desert Doom")
    ward? = fn s -> {:ward, [4]} in Characteristics.keywords(s, State.permanent(s, iymrith)) end
    assert ward?.(s)
    s = to_attacks(s)
    s = State.update_player(s, a, &%{&1 | hand: []})
    s = s |> attack([iymrith])
    refute ward?.(s)

    s = s |> finish_combat() |> finish()
    assert life(s, b) == 15 and length(hand(s, a)) == 3
  end

  test "Iymrith, Desert Doom: with three or more cards in hand already, only the one card" do
    {s, a, _} = table()
    {iymrith, s} = put(s, a, "Iymrith, Desert Doom")
    s = to_attacks(s)
    cards = length(hand(s, a))
    assert cards >= 3
    s = s |> attack([iymrith]) |> finish_combat() |> finish()
    assert length(hand(s, a)) == cards + 1
  end

  test "Scuttling Sentinel: a counter, and a blue Crab with hexproof until end of turn (205.1b)" do
    {s, a, _} = table()
    s = rich(s, a)
    {bears, s} = put(s, a, "Grizzly Bears")
    {sentinel, s} = give(s, a, "Scuttling Sentinel")
    s = s |> cast(sentinel) |> finish()
    it = fn s -> State.permanent(s, bears) end
    assert counters(s, bears, :p1p1) == 1 and has?(s, bears, :hexproof)
    assert Characteristics.colours(s, it.(s)) == [:U]
    assert Enum.sort(Characteristics.subtypes(s, it.(s))) == [:bear, :crab]
    s = pass_until(s, &(&1.turn == 2))
    assert counters(s, bears, :p1p1) == 1 and not has?(s, bears, :hexproof)

    assert Characteristics.colours(s, it.(s)) == [:G] and
             Characteristics.subtypes(s, it.(s)) == [:bear]
  end

  test "Evolving Adaptive: an oil counter when a creature with greater power or toughness enters" do
    {s, a, _} = table()
    s = rich(s, a)
    {adaptive, s} = give(s, a, "Evolving Adaptive")
    s = s |> cast(adaptive) |> finish()
    [%{id: adaptive}] = mine(s, a, "Evolving Adaptive")
    assert size(s, adaptive) == {1, 1}
    {bears, s} = give(s, a, "Grizzly Bears")
    s = s |> cast(bears) |> finish()
    assert counters(s, adaptive, :oil) == 2 and size(s, adaptive) == {2, 2}
    {bears, s} = give(s, a, "Grizzly Bears")
    s = s |> cast(bears) |> finish()
    assert counters(s, adaptive, :oil) == 2
  end

  test "Null Summoner: the card it exiled may be cast with seven cards in the graveyard (607.2a)" do
    {s, a, b} = table()
    s = rich(s, a)
    s = State.update_player(s, b, &%{&1 | hand: []})
    {_, s} = give(s, b, "Forest")
    {_, s} = give(s, b, "Colossal Dreadmaw")
    {summoner, s} = give(s, a, "Null Summoner")
    s = s |> cast(summoner) |> finish()
    assert [%{id: maw, card: %{name: "Colossal Dreadmaw"}}] = State.player(s, b).exile
    assert hand(s, b) == ["Forest"]
    refute {:cast_with, maw, :exile_permission} in options(s)
    s = Enum.reduce(1..7, s, fn _, s -> s |> in_graveyard(a, "Forest") |> elem(1) end)
    assert {:cast_with, maw, :exile_permission} in options(s)
    # Mana of any type: no green among what's left.
    s = s |> act!({:cast_with, maw, :exile_permission}) |> pay() |> finish()
    assert [_] = mine(s, a, "Colossal Dreadmaw")
  end

  test "Null Summoner: put onto the battlefield without being cast, it exiles nothing" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Null Summoner")
    s = finish(s)
    assert State.player(s, b).exile == []
  end

  test "Halo Forager: {X} paid, a spell with mana value X cast from a graveyard, then exiled" do
    {s, a, b} = table()
    s = rich(s, a)
    {bolt, s} = in_graveyard(s, b, "Lightning Bolt")
    {_, s} = in_graveyard(s, b, "Divination")
    {forager, s} = give(s, a, "Halo Forager")
    s = s |> cast(forager) |> until(:may) |> act!(:yes)
    assert %{kind: kind, options: options} = decision(s)
    assert {:times, 1} in options, inspect(kind)
    s = s |> act!({:times, 1}) |> pay()
    s = pass_until(s, &(&1.pending != nil))
    # Mana value 1: the Bolt, not Divination.
    assert Enum.reject(options(s), &(&1 == :done)) == [{:target, {:card, bolt}}]
    s = s |> act!({:target, {:card, bolt}}) |> until(:may) |> act!(:yes)

    s =
      finish(
        s,
        &(Enum.find(&1.options, fn o -> o == {:target, {:player, b}} end) || hd(&1.options))
      )

    assert life(s, b) == 17
    assert graveyard(s, b) == ["Divination"]
    assert [%{card: %{name: "Lightning Bolt"}}] = State.player(s, b).exile
  end
end
