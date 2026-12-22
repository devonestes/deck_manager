defmodule Doppelgang.CardAuditP3EnchantmentsTest do
  # The Pauper Cube's enchantments, against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.State

  defp exile(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp activations(s, id), do: for({:activate, ^id, i} <- options(s), do: i)
  defp on(s, aura, host), do: State.set_attached(s, aura, host)
  defp target(s, id), do: if(s.pending, do: act!(s, permanent(id)), else: s)

  describe "Oblivion Ring" do
    setup do
      {s, a, b} = table()
      {ring, s} = give(s, a, "Oblivion Ring")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Plains", 3) |> lands(b, "Forest", 1) |> cast(ring) |> both_pass()
      {:ok, s: s, a: a, b: b, bears: bears}
    end

    test "back when the Ring leaves; its own kind never a choice, nor a land", c do
      %{s: s, a: a, b: b, bears: bears} = c
      [%{id: ring}] = mine(s, a, "Oblivion Ring")
      refute s.pending != nil and Enum.any?(["Oblivion Ring", "Plains"], &(&1 in offered(s)))
      s = s |> target(bears) |> both_pass()
      assert exile(s, b) == ["Grizzly Bears"]
      s = s |> buried(ring) |> act!(:pass)
      assert length(s.stack) == 1
      s = both_pass(s)
      assert [_] = mine(s, b, "Grizzly Bears")
      assert exile(s, b) == []
    end

    test "gone before it resolves: exiled for good", %{s: s, a: a, b: b, bears: bears} do
      [%{id: ring}] = mine(s, a, "Oblivion Ring")
      s = s |> target(bears) |> buried(ring) |> act!(:pass)
      s = resolve(s)
      assert exile(s, b) == ["Grizzly Bears"] and mine(s, b, "Grizzly Bears") == []
    end

    test "an Aura comes back on what its owner chooses", %{s: s, a: a, b: b, bears: bears} do
      s = s |> target(bears) |> both_pass()
      {host, s} = put(s, a, "Serra Angel")
      {elves, s} = put(s, a, "Llanowar Elves")
      {aura, s} = put(s, b, "Pillory of the Sleepless")
      s = on(s, aura, host)
      {ring, s} = give(s, a, "Oblivion Ring")
      s = s |> lands(a, "Plains", 3) |> cast(ring) |> both_pass()
      s = s |> target(aura) |> both_pass()
      assert "Pillory of the Sleepless" in exile(s, b)
      ring = s |> mine(a, "Oblivion Ring") |> Enum.map(& &1.id) |> Enum.max()
      s = s |> buried(ring) |> act!(:pass) |> both_pass()
      assert decision(s).kind == :choose_host and decision(s).player == b
      s = act!(s, {:host, {:permanent, elves}})
      [aura] = mine(s, b, "Pillory of the Sleepless")
      assert aura.attached_to == elves
    end
  end

  describe "Trapped in the Screen" do
    test "an opponent's artifact, creature or enchantment, until it leaves; ward {2}" do
      {s, a, b} = table()
      {id, s} = give(s, a, "Trapped in the Screen")
      {own, s} = put(s, a, "Grizzly Bears")
      {bola, s} = put(s, b, "Leonin Bola")
      {ench, s} = put(s, b, "Oblivion Ring")
      {land, s} = put(s, b, "Forest")
      s = s |> lands(a, "Plains", 3) |> cast(id) |> both_pass()
      assert about?(s, bola) and about?(s, ench)
      refute about?(s, own) or about?(s, land)
      s = s |> act!(permanent(bola)) |> both_pass()
      assert exile(s, b) == ["Leonin Bola"]
      [%{id: screen}] = mine(s, a, "Trapped in the Screen")
      # Your own spell isn't an opponent's.
      {own, s} = give(s, a, "Capsize")
      t = s |> lands(a, "Island", 3) |> cast(own, [{:permanent, screen}])
      assert length(t.stack) == 1
      {theirs, s} = give(s, b, "Capsize")
      s = s |> lands(b, "Island", 3) |> act!(:pass) |> cast(theirs, [{:permanent, screen}])
      assert length(s.stack) == 2
      s = both_pass(s)
      s = if s.pending, do: act!(s, :decline), else: s
      assert s.stack == [] and graveyard(s, b) == ["Capsize"]
      s = s |> buried(screen) |> act!(:pass)
      assert [_] = mine(s, b, "Leonin Bola")
    end
  end

  describe "Clawing Torment" do
    test "a creature: -1/-1, can't block; its controller loses 1 life" do
      {s, a, b} = table()
      {aura, s} = give(s, a, "Clawing Torment")
      {angel, s} = put(s, b, "Serra Angel")
      s = s |> lands(a, "Swamp", 1) |> cast(aura, [{:permanent, angel}]) |> both_pass()
      assert size(s, angel) == {3, 3} and has?(s, angel, :cant_block)
      s = play_until(s, at(2, :draw))
      assert {life(s, a), life(s, b)} == {20, 19}
      s = play_until(s, at(3, :draw))
      assert {life(s, a), life(s, b)} == {20, 19}
    end

    test "an artifact that isn't a creature, a Vehicle while it is one" do
      {s, a, b} = table()
      {freighter, s} = put(s, b, "Renegade Freighter")
      {aura, s} = put(s, a, "Clawing Torment")
      {_, s} = put(s, b, "Grizzly Bears")
      s = on(s, aura, freighter)
      assert State.permanent(s, freighter).attached_to == nil
      s = play_until(s, at(2, :main1))
      assert life(s, b) == 19 and on_battlefield?(s, aura)
      s = act!(s, {:activate, freighter, 0})
      s = play_until(s, &(&1.pending == nil and &1.stack == []))
      assert size(s, freighter) == {3, 2}
    end
  end

  describe "Ferocity of the Hunt" do
    test "at instant speed; the creature comes back tapped, to its owner" do
      {s, a, b} = table()
      {aura, s} = give(s, b, "Ferocity of the Hunt")
      {bears, s} = put(s, b, "Grizzly Bears", owner: a)
      s = s |> lands(b, "Forest", 2) |> act!(:pass)
      s = s |> cast(aura, [{:permanent, bears}]) |> both_pass()
      assert size(s, bears) == {3, 2} and has?(s, bears, :deathtouch)
      s = s |> buried(bears) |> act!(:pass)
      assert graveyard(s, b) == ["Ferocity of the Hunt"] and length(s.stack) == 1
      s = both_pass(s)
      assert [%{tapped: true}] = mine(s, a, "Grizzly Bears")
      assert mine(s, b, "Grizzly Bears") == []
    end

    test "a token doesn't come back" do
      {s, a, _} = table()
      {aura, s} = put(s, a, "Ferocity of the Hunt")
      {token, s} = put(s, a, "Llanowar Elves", token: true)
      s = s |> on(aura, token) |> buried(token) |> act!(:pass)
      s = resolve(s)
      assert mine(s, a, "Llanowar Elves") == []
    end
  end

  describe "Pillory of the Sleepless" do
    test "no attack or block; abilities still work; the creature's controller loses the life" do
      {s, a, b} = table()
      {[pillory], s} = put_all(s, a, ["Pillory of the Sleepless"])
      {keeper, s} = put(s, b, "Gideon's Lawkeeper")
      {_, s} = put(s, b, "Plains")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = on(s, pillory, keeper)
      s = play_until(s, at(2, :main1))
      assert {life(s, a), life(s, b)} == {20, 19}
      assert activations(s, keeper) == [0]
      s = play_until(s, at(2, :declare_attackers))
      refute {:attack, keeper} in options(s)
      s = play_until(s, at(3, :declare_attackers)) |> attack([bears])
      refute s.pending != nil and Enum.any?(options(s), &match?({:block, ^keeper, _}, &1))
    end
  end

  describe "Weakstone's Subjugation" do
    test "pay {3} to tap it; either way it doesn't untap, whoever's untap step" do
      {s, a, b} = table()
      {aura, s} = give(s, a, "Weakstone's Subjugation")
      {angel, s} = put(s, b, "Serra Angel")
      s = lands(s, a, "Island", 4)
      s = s |> cast(aura, [{:permanent, angel}]) |> both_pass() |> both_pass()
      assert decision(s).kind == :may
      no = act!(s, :no)
      refute State.permanent(no, angel).tapped
      s = s |> act!(:yes) |> pay()
      assert State.permanent(s, angel).tapped
      s = play_until(s, at(2, :main1))
      assert State.permanent(s, angel).tapped
      [%{id: aura}] = mine(s, a, "Weakstone's Subjugation")
      s = s |> buried(aura) |> play_until(at(4, :main1))
      refute State.permanent(s, angel).tapped
    end

    test "with nothing to pay, nothing asked; an artifact too" do
      {s, a, b} = table()
      {aura, s} = give(s, a, "Weakstone's Subjugation")
      {bola, s} = put(s, b, "Leonin Bola")
      s = s |> lands(a, "Island", 1) |> cast(aura, [{:permanent, bola}]) |> both_pass()
      s = both_pass(s)
      assert s.pending == nil and s.stack == []
    end
  end
end
