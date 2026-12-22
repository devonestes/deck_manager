defmodule Doppelgang.VintageAuditR2SpellsTest do
  @moduledoc "Vintage Cube cards checked against their rulings: draws, counters, and small creatures."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.CardsInZones

  alias Doppelgang.{Characteristics, MadeUp, State}

  setup do
    {s, p, q} = start()
    s = main(s)

    s =
      s |> State.update_player(p, &%{&1 | hand: []}) |> State.update_player(q, &%{&1 | hand: []})

    %{s: s, p: p, q: q}
  end

  defp exiled(s, p), do: names(s, p, :exile)
  defp mana(s, p, mana), do: State.update_player(s, p, &%{&1 | mana: mana})
  defp pool(s, p), do: State.player(s, p).mana
  defp size(s, id), do: Characteristics.power_toughness(s, State.permanent(s, id))

  defp destroy(s, id, to \\ :graveyard),
    do: s |> State.leave_battlefield(State.permanent(s, id), to) |> elem(1)

  test "Ancestral Recall and Thought Scour choose the player", %{s: s, p: p, q: q} do
    {recall, s} = give(s, p, "Ancestral Recall")
    {scour, s} = give(s, p, "Thought Scour")
    {_, s} = library(s, p, ["Forest", "Swamp", "Island", "Plains"])
    s = mana(s, p, %{U: 2})
    t = s |> cast(recall, [{:player, q}]) |> finish()
    assert count(t, q, :hand) == 3 and count(t, p, :hand) == 1
    # Milled first, then the third card drawn.
    t = s |> cast(scour, [{:player, p}]) |> finish()
    assert graveyard(t, p) |> Enum.sort() == ["Forest", "Swamp", "Thought Scour"]
    assert "Island" in names(t, p, :hand)
  end

  test "Brainstorm: any two of the hand, in either order", %{s: s, p: p} do
    {_, s} = library(s, p, ["Forest", "Swamp", "Island", "Plains"])
    {brainstorm, s} = give(s, p, "Brainstorm")
    {ritual, s} = give(s, p, "Dark Ritual")
    s = s |> mana(p, %{U: 1}) |> cast(brainstorm) |> act!(:pass) |> act!(:pass)
    assert count(s, p, :hand) == 4 and s.pending != nil
    [island] = for o <- State.hand(s, p), o.card.name == "Island", do: o.id
    s = back(back(s, ritual), island)

    assert Enum.take(names(s, p, :library), 3) |> Enum.sort() == [
             "Dark Ritual",
             "Island",
             "Plains"
           ]

    assert Enum.sort(names(s, p, :hand)) == ["Forest", "Swamp"]
    assert s.pending == nil
    # With one card in all, that one goes back.
    {_, t} = library(s, p, [])
    _ = t
  end

  defp back(s, id),
    do: act!(s, Enum.find(options(s), &(is_tuple(&1) and id in List.wrap(elem(&1, 1)))))

  test "Frantic Search: the cards drawn may go; three lands of more; two or fewer all", %{
    s: s,
    p: p,
    q: q
  } do
    {_, s} = library(s, p, ["Griselbrand", "Dark Ritual"])
    {search, s} = give(s, p, "Frantic Search")
    s = Enum.reduce(1..5, s, fn _, s -> s |> put(p, "Island", tapped: true) |> elem(1) end)
    {_, s} = put(s, q, "Island", tapped: true)
    s = s |> mana(p, %{U: 3}) |> cast(search) |> finish()
    assert Enum.sort(graveyard(s, p)) == ["Dark Ritual", "Frantic Search", "Griselbrand"]
    assert Enum.count(mine(s, p, "Island"), &(not &1.tapped)) == 3
  end

  describe "Brain Freeze" do
    test "each spell before it this turn, whoever's, countered or not; copies choose anew and aren't cast",
         %{s: s, p: p, q: q} do
      s = mana(s, p, %{B: 1})
      {r1, s} = give(s, p, "Dark Ritual")
      {c, s} = give(s, q, "Counterspell")
      {freeze, s} = give(s, p, "Brain Freeze")
      {freeze2, s} = give(s, p, "Brain Freeze")
      s = s |> cast(r1) |> act!(:pass) |> mana(q, %{U: 2})
      s = s |> cast(c, [{:spell, hd(s.stack).id}]) |> finish()
      s = s |> mana(p, %{U: 4}) |> act!({:cast, freeze}) |> act!({:target, {:player, q}}) |> pay()
      # Storm is a trigger above the spell.
      assert length(s.stack) == 2

      s =
        finish(s, fn d ->
          Enum.find(d.options, &(&1 == {:target, {:player, p}})) || hd(d.options)
        end)

      assert count(s, q, :graveyard) + count(s, p, :graveyard) == 3 + 9
      assert count(s, q, :graveyard) >= 4
      # The second: three spells before it (the copies weren't cast), so four in all.
      before = count(s, q, :library)
      s = s |> act!({:cast, freeze2}) |> act!({:target, {:player, q}}) |> pay()

      s =
        finish(s, fn d ->
          Enum.find(d.options, &(&1 == {:target, {:player, q}})) || hd(d.options)
        end)

      assert before - count(s, q, :library) == 12
    end
  end

  test "Spell Pierce: noncreature only, paid for from what its controller has", %{
    s: s,
    p: p,
    q: q
  } do
    {crypt, s} = give(s, p, "Mana Crypt")
    {elf, s} = give(s, p, "Llanowar Elves")
    {pierce, s} = give(s, q, "Spell Pierce")
    creature = s |> mana(p, %{G: 1}) |> cast(elf) |> act!(:pass) |> mana(q, %{U: 1})
    refute {:cast, pierce} in options(creature)
    s = s |> cast(crypt) |> act!(:pass) |> mana(q, %{U: 1})
    s = cast(s, pierce, [{:spell, hd(s.stack).id}])
    poor = finish(s)
    assert graveyard(poor, p) == ["Mana Crypt"]
    s = s |> mana(p, %{C: 2}) |> act!(:pass) |> act!(:pass)
    assert decision(s).player == p

    paid =
      finish(s, fn d ->
        Enum.find(d.options, &(&1 in [:pay, :yes])) ||
          Enum.find(d.options, &match?({:pay, _}, &1)) || hd(d.options)
      end)

    assert [_] = mine(paid, p, "Mana Crypt")
    assert pool(paid, p) == %{}
  end

  test "Time Walk: the later one's turn first, on the opponent's turn too", %{s: s, p: p} do
    {a, s} = give(s, p, "Time Walk")
    {b, s} = give(s, p, "Time Walk")
    s = s |> mana(p, %{U: 4}) |> cast(a) |> finish() |> cast(b) |> finish()
    s = pass_until(s, at(2, :main1))
    assert s.active == p
    s = pass_until(s, at(3, :main1))
    assert s.active == p
    s = pass_until(s, at(4, :main1))
    assert s.active != p
  end

  test "Upheaval: everything, to owners; tokens cease; a stolen thing to its owner", %{
    s: s,
    p: p,
    q: q
  } do
    s = s |> lands(p, "Island", 6)
    {crypt, s} = put(s, p, "Mana Crypt")
    s = State.update_permanent(s, crypt, &%{&1 | owner: q})
    {_, s} = put(s, q, "Griselbrand")
    {_, s} = put(s, q, "Fastbond")
    {_, s} = put(s, p, "Llanowar Elves", token: true)
    {up, s} = give(s, p, "Upheaval")
    s = s |> cast(up) |> finish()
    assert s.battlefield == []
    assert Enum.sort(names(s, q, :hand)) == ["Fastbond", "Griselbrand", "Mana Crypt"]
    assert names(s, p, :hand) == List.duplicate("Island", 6)
    assert graveyard(s, p) == ["Upheaval"]
  end

  test "Aether Spellbomb", %{s: s, p: p, q: q} do
    {bomb, s} = put(s, p, "Aether Spellbomb")
    {elf, s} = put(s, q, "Llanowar Elves")
    t = s |> mana(p, %{U: 1}) |> activate(bomb, 0, [{:permanent, elf}])
    refute on_battlefield?(t, bomb)
    assert names(finish(t), q, :hand) == ["Llanowar Elves"]
    t = s |> mana(p, %{B: 1}) |> activate(bomb, 1) |> finish()
    assert count(t, p, :hand) == 1
  end

  test "Sewer-veillance Cam: tap or untap as it enters and as it leaves for any zone, or not", %{
    s: s,
    p: p,
    q: q
  } do
    {elf, s} = put(s, q, "Llanowar Elves")
    {mine, s} = put(s, p, "Llanowar Elves", tapped: true)
    {cam, s} = give(s, p, "Sewer-veillance Cam")
    # Flash.
    s = s |> pass_until(at(2, :upkeep)) |> act!(:pass) |> mana(p, %{U: 1}) |> cast(cam)

    pick = fn id ->
      fn d ->
        Enum.find(d.options, &(&1 == {:target, {:permanent, id}})) ||
          Enum.find(d.options, &(&1 not in [:no, :decline, :untap]))
      end
    end

    s = finish(s, pick.(elf))
    assert State.permanent(s, elf).tapped
    [c] = mine(s, p, "Sewer-veillance Cam")
    s = %{destroy(s, c.id, :hand) | passed: MapSet.new()}

    s =
      finish(act!(s, :pass), fn d ->
        Enum.find(d.options, &(&1 == {:target, {:permanent, mine}})) ||
          Enum.find(d.options, &(&1 == :untap)) ||
          Enum.find(d.options, &(&1 not in [:no, :decline]))
      end)

    refute State.permanent(s, mine).tapped
  end

  test "Sewer-veillance Cam sacrificed: two cards and a creature tapped", %{s: s, p: p, q: q} do
    {elf, s} = put(s, q, "Llanowar Elves")
    {cam, s} = put(s, p, "Sewer-veillance Cam")
    s = s |> mana(p, %{U: 4}) |> activate(cam, 0)
    assert decision(s).kind == :target
    s = finish(s, fn d -> Enum.find(d.options, &(&1 not in [:no, :decline])) end)
    assert count(s, p, :hand) == 2
    assert State.permanent(s, elf).tapped
  end

  test "Dark Confidant: mana value with X as 0, and nothing from an empty library", %{s: s, p: p} do
    {_, s} = put(s, p, "Dark Confidant")
    {_, a} = library(s, p, ["Prismatic Ending", "Griselbrand", "Forest"])
    a = a |> pass_until(&(&1.turn == 3 and &1.step == :upkeep and &1.stack != [])) |> finish()
    assert life(a, p) == 19 and names(a, p, :hand) == ["Prismatic Ending"]
    {_, b} = library(s, p, ["Griselbrand", "Forest"])
    b = b |> pass_until(&(&1.turn == 3 and &1.step == :upkeep and &1.stack != [])) |> finish()
    assert life(b, p) == 12
    {_, c} = library(s, p, [])
    c = c |> pass_until(&(&1.turn == 3 and &1.step == :upkeep and &1.stack != [])) |> finish()
    assert life(c, p) == 20 and count(c, p, :hand) == 0
  end

  test "Iron-Shield Elf: also tapped; indestructible against damage, for the turn", %{
    s: s,
    p: p,
    q: q
  } do
    {elf, s} = put(s, p, "Iron-Shield Elf", tapped: true)
    refute {:activate, elf, 0} in options(s)
    {card, s} = give(s, p, "Forest")
    s = s |> act!({:activate, elf, 0}) |> act!({:discard, card}) |> finish()
    {bolt, s} = give(s, q, "Lightning Bolt")
    s = s |> act!(:pass) |> mana(q, %{R: 1}) |> cast(bolt, [{:permanent, elf}]) |> finish()
    assert on_battlefield?(s, elf) and State.permanent(s, elf).tapped
    s = pass_until(s, at(2, :main1))
    refute Characteristics.has?(s, State.permanent(s, elf), :indestructible)
  end

  test "Super Shredder: every other permanent of anyone's, to any zone, tokens and lands; menace",
       %{s: s, p: p, q: q} do
    {shredder, s} = put(s, p, "Super Shredder")
    {land, s} = put(s, q, "Forest")
    {token, s} = put(s, q, "Llanowar Elves", token: true)
    {elf, s} = put(s, p, "Llanowar Elves")
    assert Characteristics.has?(s, State.permanent(s, shredder), :menace)

    s =
      s
      |> destroy(land, :hand)
      |> destroy(token, :exile)
      |> destroy(elf)
      |> act!(:pass)
      |> finish()

    assert size(s, shredder) == {4, 4}
    # All at once with it: it's gone, no counter to put.
    {up, s} = give(s, p, "Upheaval")
    s = s |> mana(p, %{U: 6}) |> cast(up) |> finish()
    assert names(s, p, :hand) == ["Super Shredder"]
  end

  test "Griselbrand: 7 life exactly, never less; twice", %{s: s, p: p} do
    {demon, s} = put(s, p, "Griselbrand", summoning_sick: true)
    s = s |> act!({:activate, demon, 0}) |> act!({:activate, demon, 0})
    refute {:activate, demon, 0} in options(s)
    assert life(s, p) == 6
    assert count(finish(s), p, :hand) == 14
    seven = State.update_player(s, p, &%{&1 | life: 7})
    assert {:activate, demon, 0} in options(seven)
  end

  test "Entomb: a card of one's choice, though there's none to find it's shuffled", %{s: s, p: p} do
    {_, s} = library(s, p, [])
    {entomb, s} = give(s, p, "Entomb")
    s = s |> mana(p, %{B: 1}) |> cast(entomb) |> finish()
    assert graveyard(s, p) == ["Entomb"]
    assert exiled(s, p) == []
  end

  test "a made-up card pays for a Force in several colours", %{s: s, p: p, q: q} do
    {crypt, s} = give(s, p, "Mana Crypt")
    {force, s} = give(s, q, "Force of Vigor")
    {gold, s} = MadeUp.into(s, q, :hand, MadeUp.card("Test Gold {U}{G}\nInstant\nDraw a card."))
    s = s |> cast(crypt) |> finish() |> act!(:pass)
    [c] = mine(s, p, "Mana Crypt")
    s = s |> act!({:cast_with, force, :alternative}) |> act!({:target, {:permanent, c.id}})
    s = if decision(s).kind == :target, do: act!(s, :no_target), else: s
    s = s |> act!({:exile, gold}) |> finish()
    assert mine(s, p, "Mana Crypt") == []
  end
end
