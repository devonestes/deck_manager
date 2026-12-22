defmodule Doppelgang.VintageAuditR2GraveyardTest do
  @moduledoc "Vintage Cube cards checked against their rulings: casting from graveyards and exile."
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
  defp ways(s, id), do: for({:cast_with, ^id, way} <- options(s), do: way)
  defp size(s, id), do: Characteristics.power_toughness(s, State.permanent(s, id))

  defp fill(s, p, name, n),
    do: Enum.reduce(1..n//1, s, fn _, s -> s |> in_graveyard(p, name) |> elem(1) end)

  defp mana(s, p, mana), do: State.update_player(s, p, &%{&1 | mana: mana})

  defp destroy(s, id, to \\ :graveyard),
    do: s |> State.leave_battlefield(State.permanent(s, id), to) |> elem(1)

  defp costs(s) do
    if s.pending && decision(s).kind in [:exile_cost, :discard_cost],
      do: s |> act!(hd(options(s))) |> costs(),
      else: s
  end

  describe "flashback given by Snapcaster Mage, Stingcaster Mage and Flashback" do
    test "only until end of turn, and only an own instant or sorcery", %{s: s, p: p, q: q} do
      s = lands(s, p, "Volcanic Island", 2)
      {ritual, s} = in_graveyard(s, p, "Dark Ritual")
      {_, s} = in_graveyard(s, p, "Griselbrand")
      {_, s} = in_graveyard(s, q, "Dark Ritual")
      {mage, s} = give(s, p, "Stingcaster Mage")
      s = s |> cast(mage) |> act!(:pass) |> act!(:pass)
      assert options(s) == [{:target, {:card, ritual}}]
      s = finish(s)
      [m] = mine(s, p, "Stingcaster Mage")
      assert Characteristics.has?(s, m, :haste)
      with_mana = mana(s, p, %{B: 1})
      assert {:flashback, ritual} in options(with_mana)
      later = s |> pass_until(at(3, :main1)) |> mana(p, %{B: 1})
      refute {:flashback, ritual} in options(later)
    end

    test "a sorcery still only as a sorcery; Time Walk is exiled", %{s: s, p: p} do
      {walk, s} = in_graveyard(s, p, "Time Walk")
      {flash, s} = give(s, p, "Flashback")
      s = s |> mana(p, %{R: 1}) |> cast(flash, [{:card, walk}]) |> finish() |> mana(p, %{U: 2})
      assert {:flashback, walk} in options(s)
      {brainstorm, held} = give(s, p, "Brainstorm")
      held = held |> mana(p, %{U: 3}) |> cast(brainstorm)
      refute {:flashback, walk} in options(held)
      s = s |> act!({:flashback, walk}) |> pay() |> finish()
      assert exiled(s, p) == ["Time Walk"]
      s = pass_until(s, at(2, :main1))
      assert s.active == p
    end

    test "countered, it's exiled all the same", %{s: s, p: p, q: q} do
      {ritual, s} = in_graveyard(s, p, "Dark Ritual")
      {flash, s} = give(s, p, "Flashback")
      {counter, s} = give(s, q, "Counterspell")
      s = s |> mana(p, %{R: 1}) |> cast(flash, [{:card, ritual}]) |> finish()
      s = s |> mana(p, %{B: 1}) |> act!({:flashback, ritual}) |> pay()
      s = s |> act!(:pass) |> mana(q, %{U: 2})
      s = s |> cast(counter, [{:spell, hd(s.stack).id}]) |> finish()
      assert exiled(s, p) == ["Dark Ritual"]
      assert graveyard(s, p) == ["Flashback"]
    end

    test "returned to the hand or put on the library as it's countered, it's exiled too; Bilbo's isn't",
         %{s: s, p: p, q: q} do
      for name <- ["Remand", "Memory Lapse", "Sink into Stupor"] do
        {ritual, s} = in_graveyard(s, p, "Dark Ritual")
        {flash, s} = give(s, p, "Flashback")
        {counter, s} = give(s, q, name)
        s = s |> mana(p, %{R: 1}) |> cast(flash, [{:card, ritual}]) |> finish()
        s = s |> mana(p, %{B: 1}) |> act!({:flashback, ritual}) |> pay()
        s = s |> act!(:pass) |> mana(q, %{U: 3})
        spell = hd(s.stack).id
        t = s |> cast(counter, [{:spell, spell}]) |> finish()
        assert exiled(t, p) == ["Dark Ritual"]

        bilbo = State.update_spell(s, spell, &%{&1 | flashback: false, then_exile: true})
        t = bilbo |> cast(counter, [{:spell, spell}]) |> finish()
        assert exiled(t, p) == []
      end
    end

    test "a card with no mana cost has no flashback cost", %{s: s, p: p} do
      {vision, s} =
        MadeUp.into(s, p, :graveyard, MadeUp.card("Test Vision\nSorcery\nDraw three cards."))

      {flash, s} = give(s, p, "Flashback")
      s = s |> mana(p, %{R: 1}) |> cast(flash, [{:card, vision}]) |> finish() |> mana(p, %{U: 5})
      refute {:flashback, vision} in options(s)
    end

    test "a card with flashback may be cast for either cost", %{s: s, p: p} do
      {past, s} =
        MadeUp.into(
          s,
          p,
          :graveyard,
          MadeUp.card("Test Past {U}\nInstant\nDraw a card.\nFlashback {5}{U}")
        )

      {flash, s} = give(s, p, "Flashback")
      s = s |> mana(p, %{R: 1}) |> cast(flash, [{:card, past}]) |> finish()
      s = mana(s, p, %{U: 1})
      assert Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == past))
      way = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == past))
      s = s |> act!(way) |> pay() |> finish()
      assert exiled(s, p) == ["Test Past"]
    end

    test "X is chosen and paid; the alternative cost of Force of Will can't be", %{
      s: s,
      p: p,
      q: q
    } do
      {ending, s} = in_graveyard(s, p, "Prismatic Ending")
      {force, s} = in_graveyard(s, p, "Force of Will")
      {_, s} = give(s, p, "Brainstorm")
      {crypt, s} = put(s, q, "Mana Crypt")
      {f1, s} = give(s, p, "Flashback")
      {f2, s} = give(s, p, "Flashback")
      s = s |> mana(p, %{R: 2}) |> cast(f1, [{:card, ending}]) |> finish()
      s = s |> cast(f2, [{:card, force}]) |> finish()
      s = mana(s, p, %{W: 1, U: 2})
      t = act!(s, {:flashback, ending})
      assert {:x, 2} in options(t)
      t = t |> act!({:x, 1}) |> act!({:target, {:permanent, crypt}}) |> pay() |> finish()
      assert exiled(t, q) == ["Mana Crypt"]
      {ritual, s} = give(s, p, "Dark Ritual")
      s = s |> mana(p, %{B: 1}) |> cast(ritual)
      assert ways(s, force) == []
    end
  end

  test "a split card given flashback: either half for its own cost", %{s: s, p: p} do
    {card, s} = in_graveyard(s, p, "Life")
    {_, s} = in_graveyard(s, p, "Griselbrand")
    {flash, s} = give(s, p, "Flashback")
    s = s |> mana(p, %{R: 1}) |> cast(flash, [{:card, card}]) |> finish()
    assert {:flashback, card} in options(mana(s, p, %{G: 1}))
    s = mana(s, p, %{B: 1, C: 1})
    refute {:flashback, card} in options(s)
    assert ways(s, card) == [{:flashback, :split}]

    s =
      s
      |> act!({:cast_with, card, {:flashback, :split}})
      |> act!(hd(options(act!(s, {:cast_with, card, {:flashback, :split}}))))

    s = s |> pay() |> finish()
    assert [_] = mine(s, p, "Griselbrand")
    assert exiled(s, p) == ["Life"]
    assert life(s, p) == 12
  end

  describe "Phlage and Uro" do
    test "from the hand the triggers may be put on the stack so that he strikes first", %{
      s: s,
      p: p,
      q: q
    } do
      s = mana(s, p, %{R: 1, W: 1, C: 1})
      {phlage, s} = give(s, p, "Phlage, Titan of Fire's Fury")
      s = s |> cast(phlage) |> finish(choices(target: {:target, {:player, q}}))
      assert {life(s, p), life(s, q)} == {23, 17}
      assert graveyard(s, p) == ["Phlage, Titan of Fire's Fury"]
      # Escape: not with four other cards.
      [%{id: id}] = State.player(s, p).graveyard
      s = s |> fill(p, "Forest", 4) |> mana(p, %{R: 2, W: 2})
      assert ways(s, id) == []
      s = fill(s, p, "Forest", 1)
      s = s |> act!({:cast_with, id, :escape}) |> costs() |> pay()
      s = finish(s, choices(target: {:target, {:player, q}}))
      [titan] = mine(s, p, "Phlage, Titan of Fire's Fury")
      assert {life(s, p), life(s, q)} == {26, 14}
      assert count(s, p, :exile) == 5

      s =
        s
        |> pass_until(&(&1.turn == 3 and &1.step == :declare_attackers))
        |> act!({:attack, titan.id})

      s = s |> act!(:done) |> finish(choices(target: {:target, {:player, q}}))
      assert {life(s, p), life(s, q)} == {29, 11}
      # Dies, and may escape again.
      s = destroy(s, titan.id)
      assert "Phlage, Titan of Fire's Fury" in graveyard(s, p)
    end

    test "put onto the battlefield without being cast, he's sacrificed", %{s: s, p: p} do
      {uro, s} = in_graveyard(s, p, "Uro, Titan of Nature's Wrath")
      {_, s} = State.put_onto_battlefield(s, p, :graveyard, uro)
      {forest, s} = give(s, p, "Forest")
      s = s |> act!(:pass) |> finish(&Enum.find(&1.options, fn o -> o not in [:no, :decline] end))
      assert life(s, p) == 23
      assert mine(s, p, "Uro, Titan of Nature's Wrath") == []
      assert [_ | _] = s.battlefield
      _ = forest
    end
  end

  describe "Underworld Breach" do
    setup %{s: s, p: p} do
      {breach, s} = put(s, p, "Underworld Breach")
      %{s: s, breach: breach}
    end

    test "three OTHER cards; what escapes and resolves goes back, and may escape again",
         %{s: s, p: p, q: q} do
      {freeze, s} = in_graveyard(s, p, "Brain Freeze")
      s = s |> fill(p, "Forest", 2) |> mana(p, %{U: 4})
      assert ways(s, freeze) == []
      s = fill(s, p, "Forest", 1)
      assert ways(s, freeze) == [:granted_escape]
      s = act!(s, {:cast_with, freeze, :granted_escape})
      s = s |> finish_targets({:player, p}) |> costs() |> pay() |> finish()
      # Milled three of its own cards.
      assert Enum.sort(graveyard(s, p)) == ["Brain Freeze", "Plains", "Plains", "Plains"]
      assert count(s, p, :exile) == 3
      [%{id: again}] = for o <- State.player(s, p).graveyard, o.card.name == "Brain Freeze", do: o
      assert ways(s, again) == [:granted_escape]
      # Storm: the first Brain Freeze is counted, its copies wouldn't be.
      s = act!(s, {:cast_with, again, :granted_escape})
      s = s |> finish_targets({:player, q}) |> costs() |> pay() |> finish()
      assert count(s, q, :graveyard) == 6
    end

    defp finish_targets(s, target) do
      case decision(s) do
        %{kind: :target} -> s |> act!({:target, target}) |> finish_targets(target)
        _ -> s
      end
    end

    test "not a land, not an opponent's card, not a card with no mana cost, not at another time",
         %{s: s, p: p, q: q} do
      {land, s} = in_graveyard(s, p, "Badlands")
      {theirs, s} = in_graveyard(s, q, "Dark Ritual")

      {vision, s} =
        MadeUp.into(s, p, :graveyard, MadeUp.card("Test Vision\nSorcery\nDraw three cards."))

      {walk, s} = in_graveyard(s, p, "Time Walk")
      {ritual, s} = in_graveyard(s, p, "Dark Ritual")
      s = s |> fill(p, "Forest", 3) |> fill(q, "Forest", 3) |> mana(p, %{U: 5, B: 1})
      assert Enum.map([land, theirs, vision], &ways(s, &1)) == [[], [], []]
      assert ways(s, walk) == [:granted_escape]
      s = s |> act!({:cast_with, ritual, :granted_escape}) |> costs() |> pay()
      assert ways(s, walk) == []
      assert ways(act!(s, :pass), theirs) == []
    end

    test "Lion's Eye Diamond comes back again and again", %{s: s, p: p} do
      {led, s} = give(s, p, "Lion's Eye Diamond")
      {_, s} = give(s, p, "Griselbrand")
      s = s |> fill(p, "Forest", 3) |> cast(led) |> finish()
      [l] = mine(s, p, "Lion's Eye Diamond")

      action =
        Enum.find(
          options(s),
          &(is_tuple(&1) and elem(&1, 0) == :activate and elem(&1, 1) == l.id)
        )

      s = act!(s, action)
      assert State.player(s, p).mana |> Map.values() == [3]
      assert "Griselbrand" in graveyard(s, p)

      [%{id: id}] =
        for o <- State.player(s, p).graveyard, o.card.name == "Lion's Eye Diamond", do: o

      s = s |> act!({:cast_with, id, :granted_escape}) |> costs() |> pay() |> finish()
      assert [_] = mine(s, p, "Lion's Eye Diamond")
      assert count(s, p, :exile) == 3
      # An empty hand is no obstacle.
      assert Enum.any?(options(s), &match?({:activate, _, _, _}, &1)) or
               Enum.any?(options(s), &match?({:activate, _, _}, &1))
    end

    test "a titan offers both escapes, and Uro stays with either", %{s: s, p: p} do
      {uro, s} = in_graveyard(s, p, "Uro, Titan of Nature's Wrath")
      s = s |> fill(p, "Forest", 5) |> mana(p, %{G: 2, U: 2})
      assert Enum.sort(ways(s, uro)) == [:escape, :granted_escape]
      s = s |> act!({:cast_with, uro, :granted_escape}) |> costs() |> pay()
      assert State.player(s, p).mana |> Map.values() |> Enum.sum() == 1
      s = finish(s)
      assert [_] = mine(s, p, "Uro, Titan of Nature's Wrath")
      assert count(s, p, :exile) == 3
    end

    test "additional costs are paid too: a card discarded for one may be exiled for the other",
         %{s: s, p: p, q: q} do
      {triumph, s} = in_graveyard(s, p, "Bitter Triumph")
      {_bear, s} = put(s, q, "Dark Confidant")
      s = s |> fill(p, "Forest", 2) |> mana(p, %{B: 2})
      {card, s} = give(s, p, "Forest")
      assert ways(s, triumph) == [:granted_escape]
      s = act!(s, {:cast_with, triumph, :granted_escape})
      assert length(options(s)) == 1
      s = s |> act!(hd(options(s))) |> act!(hd(options(act!(s, hd(options(s))))))
      s = act!(s, {:discard, card})
      s = s |> costs() |> pay() |> finish()
      assert mine(s, q, "Dark Confidant") == []
      assert count(s, p, :exile) == 3
    end

    test "Oculus: six for itself and three more", %{s: s, p: p} do
      {eye, s} = in_graveyard(s, p, "Abhorrent Oculus")
      s = s |> fill(p, "Forest", 8) |> mana(p, %{U: 3})
      assert ways(s, eye) == []
      s = fill(s, p, "Forest", 1)
      s = s |> act!({:cast_with, eye, :granted_escape}) |> costs() |> pay() |> finish()
      assert [_] = mine(s, p, "Abhorrent Oculus")
      assert count(s, p, :exile) == 9
    end

    test "an Adventure may be what escapes", %{s: s, p: p, q: q} do
      {borrower, s} = in_graveyard(s, p, "Brazen Borrower")
      {crypt, s} = put(s, q, "Mana Crypt")
      s = s |> fill(p, "Forest", 3) |> mana(p, %{U: 1, C: 1})
      assert [_] = ways(s, borrower)
      s = act!(s, {:cast_with, borrower, hd(ways(s, borrower))})
      s = s |> finish_targets({:permanent, crypt}) |> costs() |> pay() |> finish()
      assert names(s, q, :hand) == ["Mana Crypt"]
      assert "Brazen Borrower" in exiled(s, p)
      s = mana(s, p, %{U: 3})
      [%{id: id}] = for o <- State.player(s, p).exile, o.card.name == "Brazen Borrower", do: o
      assert [_] = ways(s, id)
    end

    test "sacrificed at the next end step, whoever's", %{s: s, p: p, breach: breach} do
      s = pass_until(s, at(2, :upkeep))
      refute on_battlefield?(s, breach)
      assert graveyard(s, p) == ["Underworld Breach"]
    end
  end

  describe "Serra Paragon" do
    setup %{s: s, p: p} do
      {paragon, s} = put(s, p, "Serra Paragon")
      %{s: s, paragon: paragon}
    end

    test "X counts: the spell may have mana value 3 at most", %{s: s, p: p} do
      {hydra, s} =
        MadeUp.into(s, p, :graveyard, MadeUp.card("Test Hydra {X}{G}\nCreature — Hydra 1/1"))

      s = mana(s, p, %{G: 8})
      s = act!(s, {:cast_with, hydra, :permitted})
      assert for({:x, n} <- options(s), do: n) |> Enum.sort() == [0, 1, 2]
    end

    test "a permanent spell only, of 3 or less, on its controller's turn, one of all",
         %{s: s, p: p, q: q} do
      {ritual, s} = in_graveyard(s, p, "Dark Ritual")
      {relic, s} = in_graveyard(s, p, "Relic of Sauron")
      {prism, s} = in_graveyard(s, p, "Pentad Prism")
      {forest, s} = in_graveyard(s, p, "Forest")
      {theirs, s} = in_graveyard(s, q, "Mana Crypt")
      {flash, s} = in_graveyard(s, p, "Snapcaster Mage")
      s = mana(s, p, %{U: 6, B: 1})
      assert Enum.map([ritual, relic, theirs], &ways(s, &1)) == [[], [], []]
      assert {:play_graveyard_land, forest} in options(s)
      s = s |> act!({:cast_with, prism, :permitted}) |> pay()
      refute {:play_graveyard_land, forest} in options(s)
      s = finish(s)
      refute {:play_graveyard_land, forest} in options(s)
      s = mana(s, p, %{U: 6})
      assert ways(s, flash) == []
      # Not on the opponent's turn, though it has flash.
      s = s |> pass_until(at(2, :main1)) |> act!(:pass) |> mana(p, %{U: 6})
      assert decision(s).player == p
      assert ways(s, flash) == []
      # A new turn, a new use; the land uses up the turn's land.
      s = pass_until(s, at(3, :main1))
      s = act!(s, {:play_graveyard_land, forest})
      refute Enum.any?(options(s), &match?({:play_land, _}, &1))
      assert ways(mana(s, p, %{U: 6}), flash) == []
    end

    test "what it gave lasts without it: exiled instead of a second go, 2 life each",
         %{s: s, p: p, paragon: paragon} do
      {crypt, s} = in_graveyard(s, p, "Mana Crypt")
      s = s |> act!({:cast_with, crypt, :permitted}) |> pay() |> finish()
      [c] = mine(s, p, "Mana Crypt")
      s = destroy(s, paragon)
      # Gone to the hand, nothing happens.
      hand = s |> destroy(c.id, :hand) |> act!(:pass) |> finish()
      assert life(hand, p) == 20
      s = s |> destroy(c.id) |> act!(:pass) |> finish()
      assert life(s, p) == 22
      assert exiled(s, p) == ["Mana Crypt"]
      assert graveyard(s, p) == ["Serra Paragon"]
    end

    test "a second Paragon gives a second use", %{s: s, p: p} do
      {_, s} = put(s, p, "Serra Paragon")
      {a, s} = in_graveyard(s, p, "Mana Crypt")
      {b, s} = in_graveyard(s, p, "Lion's Eye Diamond")
      {c, s} = in_graveyard(s, p, "Chrome Mox")
      s = s |> act!({:cast_with, a, :permitted}) |> finish()
      s = s |> act!({:cast_with, b, :permitted}) |> finish()
      assert ways(s, c) == []
    end

    test "kicked, or as a creature card with an Adventure, only its permanent side",
         %{s: s, p: p} do
      {chalice, s} = in_graveyard(s, p, "Everflowing Chalice")
      {borrower, s} = in_graveyard(s, p, "Brazen Borrower")
      s = mana(s, p, %{U: 4})
      assert ways(s, borrower) == [:permitted]
      s = act!(s, {:cast_with, chalice, :permitted})
      s = s |> act!({:multikicker, 2}) |> pay() |> finish()
      assert [%{counters: %{charge: 2}}] = mine(s, p, "Everflowing Chalice")
    end
  end

  describe "Bilbo, Thief in the Night" do
    test "pays for what he casts, less {1}; a sorcery outside its time; may be declined",
         %{s: s, p: p, q: q} do
      {bilbo, s} = put(s, p, "Bilbo, Thief in the Night")
      {deluge, s} = in_graveyard(s, p, "Toxic Deluge")
      {_, s} = in_graveyard(s, p, "Griselbrand")
      {_, s} = in_graveyard(s, q, "Dark Ritual")
      s = to_attacks(s)
      s = s |> lands(p, "Swamp", 2) |> act!({:attack, bilbo}) |> act!(:done)
      declined = finish(s, &if(:no in &1.options, do: :no, else: List.last(&1.options)))
      assert exiled(declined, p) == []
      s = s |> act!(:pass) |> act!(:pass)
      s = walk(s, deluge)
      assert life(s, p) == 19
      assert exiled(s, p) == ["Toxic Deluge"]
      assert size(s, bilbo) == {1, 1}
      assert Enum.all?(mine(s, p, "Swamp"), & &1.tapped)
    end

    defp walk(s, card) do
      cond do
        s.pending == nil and s.stack == [] ->
          s

        s.pending == nil ->
          s |> act!(:pass) |> walk(card)

        true ->
          pick =
            Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == card)) ||
              Enum.find(options(s), &(&1 in [:yes, :do, {:x, 1}])) || hd(options(s))

          s |> act!(pick) |> walk(card)
      end
    end

    test "casts an Adventure, an instant spell though its card isn't one", %{s: s, p: p, q: q} do
      {bilbo, s} = put(s, p, "Bilbo, Thief in the Night")
      {borrower, s} = in_graveyard(s, p, "Brazen Borrower")
      {crypt, s} = put(s, q, "Mana Crypt")
      s = s |> to_attacks() |> lands(p, "Island", 1) |> act!({:attack, bilbo}) |> act!(:done)
      s = s |> act!(:pass) |> act!(:pass)

      s =
        finish(s, fn d ->
          Enum.find(d.options, &(&1 == {:cast_with, borrower, {:by_effect, :adventure}})) ||
            Enum.find(d.options, &(is_atom(&1) and &1 not in [:no, :decline])) ||
            Enum.find(d.options, &match?({:pay, _}, &1)) || hd(d.options)
        end)

      refute on_battlefield?(s, crypt)
      # It resolved: on an adventure, not exiled for good.
      [%{id: id}] = State.player(s, p).exile
      s = s |> pass_until(at(3, :main2)) |> mana(p, %{U: 2})
      assert ways(s, id) == [:on_adventure]
    end

    test "with nothing to pay with, nothing is cast", %{s: s, p: p} do
      {bilbo, s} = put(s, p, "Bilbo, Thief in the Night")
      {deluge, s} = in_graveyard(s, p, "Toxic Deluge")
      s = s |> to_attacks() |> act!({:attack, bilbo}) |> act!(:done) |> act!(:pass) |> act!(:pass)
      s = walk(s, deluge)
      assert graveyard(s, p) == ["Toxic Deluge"]
      assert life(s, p) == 20
    end
  end

  describe "Detective's Phoenix" do
    test "from the graveyard only bestowed; from the hand as a creature too", %{s: s, p: p, q: q} do
      {held, s} = give(s, p, "Detective's Phoenix")
      {bird, s} = in_graveyard(s, p, "Detective's Phoenix")
      {bear, s} = put(s, p, "Dark Confidant")
      {_, s} = in_graveyard(s, p, "Gush")
      s = mana(s, p, %{R: 3})
      # 5 and 3 of the cards there but itself.
      assert ways(s, bird) == []
      {_, s} = in_graveyard(s, p, "Dark Ritual")
      assert ways(s, bird) == [:bestow]
      assert {:cast, held} in options(s) and :bestow in ways(s, held)
      s = act!(s, {:cast_with, bird, :bestow})
      s = s |> finish_targets({:permanent, bear}) |> costs() |> pay()
      refute "Detective's Phoenix" in graveyard(s, p)
      s = finish(s)
      assert size(s, bear) == {4, 3}
      assert Characteristics.has?(s, State.permanent(s, bear), :flying)
      assert Characteristics.has?(s, State.permanent(s, bear), :haste)
      [aura] = mine(s, p, "Detective's Phoenix")
      refute Characteristics.creature?(s, aura)
      s = s |> destroy(bear) |> act!(:pass) |> finish()
      [bird] = mine(s, p, "Detective's Phoenix")
      assert Characteristics.creature?(s, bird)
      assert size(s, bird.id) == {2, 2}
      _ = q
    end

    test "its target gone, it enters as a creature", %{s: s, p: p} do
      {bird, s} = in_graveyard(s, p, "Detective's Phoenix")
      {bear, s} = put(s, p, "Dark Confidant")
      s = s |> fill(p, "Griselbrand", 1) |> mana(p, %{R: 1})

      s =
        s
        |> act!({:cast_with, bird, :bestow})
        |> finish_targets({:permanent, bear})
        |> costs()
        |> pay()

      s = %{s | battlefield: Enum.reject(s.battlefield, &(&1.id == bear))} |> finish()
      [bird] = mine(s, p, "Detective's Phoenix")
      assert Characteristics.creature?(s, bird)
    end
  end

  test "Wrenn and Six: a land or none from the graveyard; retrace needs a land card to discard",
       %{s: s, p: p, q: q} do
    {wrenn, s} = put(s, p, "Wrenn and Six", counters: %{loyalty: 7})
    {forest, s} = in_graveyard(s, p, "Badlands")
    {ritual, s} = in_graveyard(s, p, "Dark Ritual")
    plus = act!(s, {:activate, wrenn, 0})
    assert Enum.sort(options(plus)) == Enum.sort([:no_target, {:target, {:card, forest}}])
    plus = plus |> act!({:target, {:card, forest}}) |> finish()
    assert names(plus, p, :hand) == ["Badlands"]
    assert State.permanent(plus, wrenn).counters == %{loyalty: 8}
    minus = s |> act!({:activate, wrenn, 1}) |> act!({:target, {:player, q}}) |> finish()
    assert life(minus, q) == 19
    s = s |> act!({:activate, wrenn, 2}) |> finish()
    refute on_battlefield?(s, wrenn)
    s = mana(s, p, %{B: 1})
    {_, s} = give(s, p, "Dark Confidant")
    assert ways(s, ritual) == []
    {land, s} = give(s, p, "Badlands")
    s = s |> act!({:cast_with, ritual, :retrace})
    assert options(s) == [{:discard, land}]
    s = s |> act!({:discard, land}) |> pay() |> finish()
    assert State.player(s, p).mana == %{B: 3}
    assert "Dark Ritual" in graveyard(s, p)
  end

  describe "Fanatic of Rhonas" do
    test "eternalized as a sorcery: the card is exiled at once, the token a black 4/4 Zombie",
         %{s: s, p: p} do
      {fan, s} = in_graveyard(s, p, "Fanatic of Rhonas")
      s = mana(s, p, %{G: 4})
      s = s |> act!({:activate_in_graveyard, fan, 0}) |> pay()
      assert exiled(s, p) == ["Fanatic of Rhonas"]
      s = finish(s)
      [token] = mine(s, p, "Fanatic of Rhonas")
      assert token.token and size(s, token.id) == {4, 4}
      assert Characteristics.colours(s, token) == [:B]
      assert Enum.sort(Characteristics.subtypes(s, token)) == [:druid, :snake, :zombie]
      assert Doppelgang.Target.mana_value(s, token) == 0
      s = pass_until(s, at(3, :main1))
      # Its own power is 4.
      s = act!(s, {:activate, token.id, 1})
      assert State.player(s, p).mana == %{G: 4}
    end

    test "without 4 power, one {G}, and nothing at instant speed from the graveyard", %{
      s: s,
      p: p
    } do
      {fan, s} = put(s, p, "Fanatic of Rhonas")
      {dead, s} = in_graveyard(s, p, "Fanatic of Rhonas")
      assert {:activate, fan, 0} in options(s)
      refute {:activate, fan, 1} in options(s)
      {brainstorm, s} = give(s, p, "Brainstorm")
      s = s |> mana(p, %{G: 4, U: 1}) |> cast(brainstorm) |> mana(p, %{G: 4})
      refute {:activate_in_graveyard, dead, 0} in options(s)
    end
  end

  describe "Delayed Blast Fireball" do
    test "foretold for {2} on its owner's turn, cast on a later one for {4}{R}{R}: 5 damage",
         %{s: s, p: p, q: q} do
      {ball, s} = give(s, p, "Delayed Blast Fireball")
      {griselbrand, s} = put(s, q, "Vivi Ornitier")
      {own, s} = put(s, p, "Dark Confidant")
      s = mana(s, p, %{C: 2})
      s = act!(s, {:foretell, ball}) |> pay()
      assert [%{id: id}] = State.player(s, p).exile
      assert ways(mana(s, p, %{R: 9}), id) == []
      s = s |> pass_until(at(2, :main1)) |> act!(:pass) |> mana(p, %{R: 6})
      s = s |> act!({:cast_with, id, :foretold})
      assert decision(s).context.cost == [4, :R, :R]
      s = s |> pay() |> finish()
      assert life(s, q) == 15 and life(s, p) == 20
      refute on_battlefield?(s, griselbrand)
      assert on_battlefield?(s, own)
      assert graveyard(s, p) == ["Delayed Blast Fireball"]
    end
  end

  test "Lórien Revealed finds any Island card, basic or not", %{s: s, p: p} do
    {ids, s} = library(s, p, ["Forest", "Underground Sea", "Island", "Brainstorm"])
    [forest, sea, _, _] = ids
    {lorien, s} = give(s, p, "Lórien Revealed")
    s = mana(s, p, %{C: 1})
    s = s |> act!({:activate_in_hand, lorien, 0}) |> pay()
    assert graveyard(s, p) == ["Lórien Revealed"]
    s = s |> act!(:pass) |> act!(:pass)
    refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == forest))
    s = act!(s, Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == sea)))
    assert names(finish(s), p, :hand) == ["Underground Sea"]
  end
end
