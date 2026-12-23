defmodule Doppelgang.Agents.NeoPlayTest do
  # Spells the rules agent used to hold for ever, and the positions in which it still should.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Object, State}
  alias Doppelgang.Agents.Rules

  defp answer(s, opts \\ []) do
    d = decision(s)
    view = Doppelgang.view(s, d.player)
    {choice, _} = Rules.choose(view, d, Rules.init(d.player, opts))
    assert choice in d.options
    choice
  end

  # The agent makes every choice until the stack is empty.
  defp play_out(s, opts \\ []) do
    if s.stack == [] and s.pending == nil,
      do: s,
      else: s |> act!(answer(s, opts)) |> play_out(opts)
  end

  # `a` with only this card in hand and `n` lands, at a main phase of its first turn.
  defp holding(name, land, n) do
    {s, a, b} = table()
    {id, s} = s |> State.update_player(a, &%{&1 | hand: []}) |> give(a, name)
    {id, lands(s, a, land, n), a, b}
  end

  defp main2(s), do: pass_until(s, at(1, :main2))

  # The end of `b`'s turn, `a` to act: their first turn after `a`'s.
  defp their_end(s, a),
    do: pass_until(s, &(&1.turn == 2 and &1.step == :end and &1.priority == a))

  describe "Auras for lands" do
    test "makes an untapped land a creature before attacking, and attacks with it" do
      {id, s, a, b} = holding("Crackling Emergence", "Mountain", 3)
      assert answer(s) == {:cast, id}
      s = s |> act!({:cast, id}) |> play_out()
      assert [host] = for(o <- s.battlefield, o.attached_to, do: o.attached_to)
      refute State.permanent(s, host).tapped
      assert size(s, host) == {3, 3}
      s = pass_until(s, &(&1.step == :declare_attackers))
      assert answer(s) == {:attack, host}
      assert s |> attack([host]) |> finish_combat() |> life(b) == 17
      assert a == s.active
    end

    test "waits while a creature in hand needs the mana" do
      {id, s, a, _} = holding("Harmonious Emergence", "Forest", 4)
      assert answer(s) == {:cast, id}
      {_, s} = put(s, a, "Grizzly Bears")
      {bears, s} = give(s, a, "Grizzly Bears")
      assert answer(s) == :pass
      assert s |> main2() |> answer() == {:cast, bears}
    end

    test "more mana from a land: with something to spend it on" do
      {id, s, a, _} = holding("Grafted Growth", "Forest", 3)
      assert s |> main2() |> answer() == :pass
      {_, dear} = give(s, a, "Shivan Dragon")
      assert dear |> main2() |> answer() == {:cast, id}
      # Or a creature for the counter.
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> act!(answer(s)) |> play_out()
      assert counters(s, bears, :p1p1) == 1
    end
  end

  describe "from the graveyard" do
    test "a creature worth its mana onto the battlefield, and not one that isn't" do
      {id, s, a, _} = holding("Okiba Salvage", "Swamp", 5)
      {_, small} = in_graveyard(s, a, "Ornithopter")
      assert small |> main2() |> answer() == :pass
      {_, s} = in_graveyard(small, a, "Serra Angel")
      s = main2(s)
      assert answer(s) == {:cast, id}
      s = s |> act!({:cast, id}) |> play_out()
      assert [_] = mine(s, a, "Serra Angel")
    end

    test "with counters to share, the counters on its own" do
      {id, s, a, _} = holding("Invoke Justice", "Plains", 5)
      {_, s} = in_graveyard(s, a, "Grizzly Bears")
      s = main2(s)
      assert answer(s) == {:cast, id}
      s = s |> act!({:cast, id}) |> play_out()
      assert [bears] = mine(s, a, "Grizzly Bears")
      assert counters(s, bears.id, :p1p1) == 4
    end

    test "every artifact and enchantment, once there's enough of them" do
      {id, s, a, _} = holding("Brilliant Restoration", "Plains", 7)
      {_, s} = in_graveyard(s, a, "Bonesplitter")
      assert s |> main2() |> answer() == :pass
      {_, s} = in_graveyard(s, a, "Wurmcoil Engine")
      assert s |> main2() |> answer() == {:cast, id}
    end

    test "cards back into its hand at the end of their turn" do
      {id, s, a, _} = holding("Season of Renewal", "Forest", 3)
      {_, s} = in_graveyard(s, a, "Ornithopter")
      assert s |> their_end(a) |> answer() == :pass
      {_, s} = in_graveyard(s, a, "Serra Angel")
      {_, s} = in_graveyard(s, a, "Oblivion Ring")
      s = their_end(s, a)
      assert answer(s) == {:cast, id}
      back = s |> act!({:cast, id}) |> play_out() |> hand(a)
      assert "Serra Angel" in back and "Oblivion Ring" in back
    end
  end

  describe "sacrificing" do
    test "a cheap permanent for two cards, not a big one" do
      {id, s, a, _} = holding("Reckoner's Bargain", "Swamp", 2)
      {_, big} = put(s, a, "Serra Angel")
      assert big |> their_end(a) |> answer() == :pass
      {token, s} = put(big, a, "Bonesplitter")
      s = their_end(s, a)
      assert answer(s) == {:cast, id}
      s = s |> act!({:cast, id}) |> play_out()
      refute on_battlefield?(s, token)
      assert [_] = mine(s, a, "Serra Angel")
    end

    test "a cheap permanent for the best one its deck still holds" do
      {id, s, a, _} = holding("Anchor to Reality", "Island", 4)
      {_, s} = put(s, a, "Mind Stone")
      {_, s} = on_top(s, a, "Bonesplitter")
      {_, s} = on_top(s, a, "Smuggler's Copter")
      s = main2(s)
      deck = ["Anchor to Reality", "Mind Stone"] ++ List.duplicate("Island", 38)
      assert answer(s, deck: deck) == :pass
      deck = ["Bonesplitter", "Thundersteel Colossus", "Smuggler's Copter" | deck]
      {_, s} = on_top(s, a, "Thundersteel Colossus")
      assert answer(s, deck: deck) == {:cast, id}
      s = s |> act!({:cast, id}) |> play_out(deck: deck)
      assert [_] = mine(s, a, "Thundersteel Colossus")
      # With that one found there's nothing left worth a creature and the card.
      small = ["Bonesplitter", "Anchor to Reality", "Mind Stone"]
      {_, s} = give(s, a, "Anchor to Reality")
      {_, s} = put(s, a, "Serra Angel")
      s = s |> lands(a, "Island", 4)
      refute match?({:cast, _}, answer(s, deck: small))
    end
  end

  describe "Marches" do
    test "exiles cards to play next turn with the mana left at the end of theirs" do
      {id, s, a, _} = holding("March of Reckless Joy", "Mountain", 4)
      assert answer(s) == :pass
      s = their_end(s, a)
      assert answer(s) == {:cast, id}
      s = s |> act!({:cast, id}) |> play_out()
      assert length(State.player(s, a).exile) == 3
    end

    test "not for a single card, nor out of a library that's running out" do
      {_, s, a, _} = holding("March of Reckless Joy", "Mountain", 2)
      assert s |> their_end(a) |> answer() == :pass
      s = s |> lands(a, "Mountain", 3) |> their_end(a)
      s = State.update_player(s, a, &%{&1 | library: Enum.take(&1.library, 8)})
      assert answer(s) == :pass
    end

    test "another of a creature only when its deck holds one" do
      {id, s, a, b} = holding("March of Burgeoning Life", "Forest", 7)
      {_, s} = put(s, b, "Colossal Dreadmaw")
      {bears, s} = put(s, a, "Grizzly Bears")
      {_, s} = on_top(s, a, "Grizzly Bears")
      s = their_end(s, a)
      deck = ["March of Burgeoning Life", "Grizzly Bears"]
      assert answer(s, deck: deck) == :pass
      deck = ["Grizzly Bears" | deck]
      assert answer(s, deck: deck) == {:cast, id}
      s = act!(s, {:cast, id})
      s = s |> act_until_target(deck)
      assert answer(s, deck: deck) == {:target, {:permanent, bears}}
      assert [_, _] = s |> play_out(deck: deck) |> mine(a, "Grizzly Bears")
    end
  end

  defp act_until_target(s, deck) do
    if decision(s).kind == :target,
      do: s,
      else: s |> act!(answer(s, deck: deck)) |> act_until_target(deck)
  end

  describe "exiling and returning" do
    test "saves a creature from removal, and is held for that" do
      {id, s, a, b} = holding("Planar Incision", "Island", 2)
      {angel, s} = put(s, a, "Serra Angel")
      {_, s} = put(s, b, "Colossal Dreadmaw")
      assert answer(s) == :pass
      assert s |> their_end(a) |> answer() == :pass
      {blade, s} = give(s, b, "Doom Blade")
      s = s |> lands(b, "Swamp", 2) |> act!(:pass)
      s = s |> cast(blade, [{:permanent, angel}]) |> act!(:pass)
      assert answer(s) == {:cast, id}
      s = s |> act!({:cast, id}) |> play_out()
      assert [%Object{counters: %{p1p1: 1}}] = mine(s, a, "Serra Angel")
    end

    test "again for what a creature does as it enters; never for a creature of theirs" do
      {id, s, a, b} = holding("Planar Incision", "Island", 2)
      {_, s} = put(s, b, "Serra Angel")
      assert s |> their_end(a) |> answer() == :pass
      {visionary, s} = put(s, a, "Elvish Visionary")
      s = act!(s, {:cast, id})
      assert answer(s) == {:target, {:permanent, visionary}}
    end
  end

  test "a card for its own graveyard doesn't keep removal in hand from being cast" do
    {_, s, a, b} = holding("Doom Blade", "Swamp", 6)
    {_, s} = in_graveyard(s, a, "Ornithopter")
    {_, s} = s |> lands(a, "Forest", 3) |> give(a, "Season of Renewal")
    {_, s} = put(s, b, "Colossal Dreadmaw")
    assert {:cast, id} = answer(s)
    assert Enum.find(State.hand(s, a), &(&1.id == id)).card.name == "Doom Blade"
  end
end
