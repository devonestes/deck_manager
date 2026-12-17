defmodule Doppelgang.OnAStickAdventuresTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  test "Chop Down: only a creature with power 4 or greater can be targeted" do
    {s, first, second} = start()
    {bears, s} = put(s, second, "Grizzly Bears")
    {dreadmaw, s} = put(s, second, "Colossal Dreadmaw")
    {killer, s} = give(s, first, "Giant Killer")
    s = s |> lands(first, "Plains", 3) |> main(first)
    s = act!(s, {:cast_with, killer, :adventure})
    assert {:target, {:permanent, dreadmaw}} in options(s)
    refute {:target, {:permanent, bears}} in options(s)
    s = s |> act!({:target, {:permanent, dreadmaw}}) |> pay() |> resolve()
    refute on_battlefield?(s, dreadmaw)
  end

  test "Cast Off destroys every creature that isn't a Giant (701.8a)" do
    {s, first, second} = start()
    {bears, s} = put(s, second, "Grizzly Bears")
    {mine, s} = put(s, first, "Grizzly Bears")
    {giant, s} = put(s, first, "Realm-Cloaked Giant")
    {card, s} = give(s, first, "Realm-Cloaked Giant")
    s = s |> lands(first, "Plains", 5) |> main(first)
    s = s |> act!({:cast_with, card, :adventure}) |> pay() |> resolve()
    refute on_battlefield?(s, bears)
    refute on_battlefield?(s, mine)
    assert on_battlefield?(s, giant)
  end

  test "Murderous Rider: when it dies it's put on the bottom of its owner's library" do
    {s, first, _} = start()
    {rider, s} = put(s, first, "Murderous Rider")
    s = State.destroy(s, State.permanent(s, rider))
    s = s |> pass_until(&(&1.stack != [] or &1.pending != nil)) |> resolve()
    refute "Murderous Rider" in graveyard(s, first)
    assert List.last(State.player(s, first).library).card.name == "Murderous Rider"
  end

  test "Disruptive Stormbrood destroys up to one target artifact or enchantment" do
    {s, first, second} = start()
    {stone, s} = put(s, second, "Mind Stone")
    {card, s} = give(s, first, "Disruptive Stormbrood")
    s = s |> lands(first, "Forest", 5) |> main(first)
    s = s |> act!({:cast, card}) |> pay() |> resolve()
    assert {:target, {:permanent, stone}} in options(s)
    s = s |> act!({:target, {:permanent, stone}}) |> resolve()
    refute on_battlefield?(s, stone)
  end

  test "Brazen Borrower can block only creatures with flying (509.1b)" do
    {s, first, second} = start()
    {borrower, s} = put(s, first, "Brazen Borrower")
    {bears, s} = put(s, second, "Grizzly Bears")
    {seer, s} = put(s, second, "Cloudkin Seer")
    me = State.permanent(s, borrower)
    assert Doppelgang.Combat.can_block?(s, me, State.permanent(s, seer))
    refute Doppelgang.Combat.can_block?(s, me, State.permanent(s, bears))
  end

  describe "Bloomvine Regent" do
    test "you gain 3 life when it or another Dragon you control enters" do
      {s, first, _} = start()
      {regent, s} = give(s, first, "Bloomvine Regent")
      {dragon, s} = give(s, first, "Disruptive Stormbrood")
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> lands(first, "Forest", 12) |> main(first)
      s = s |> act!({:cast, regent}) |> pay() |> resolve()
      assert life(s, first) == 23
      s = s |> act!({:cast, bears}) |> pay() |> resolve()
      assert life(s, first) == 23
      s = s |> act!({:cast, dragon}) |> pay() |> resolve()
      # Both triggered: which goes on the stack first, then no artifact to destroy.
      assert decision(s).kind == :order_triggers
      s = s |> act!(hd(options(s))) |> resolve()
      assert life(s, first) == 26
    end

    test "Claim Territory puts one basic Forest onto the battlefield tapped, one into the hand" do
      decks = List.duplicate(List.duplicate("Forest", 60), 2)
      {s, first, _} = start(decks)
      {card, s} = give(s, first, "Bloomvine Regent")
      s = s |> lands(first, "Forest", 3) |> main(first)
      forests = Enum.count(s.battlefield, &(&1.card.name == "Forest"))
      hand = length(State.hand(s, first))
      s = s |> act!({:cast_with, card, :omen}) |> pay() |> resolve()
      assert %{kind: :search, context: %{found: [found | _]}} = decision(s)
      s = act!(s, {:search, found.id})
      assert %{kind: :search, context: %{found: [found | _]}} = decision(s)
      s = s |> act!({:search, found.id}) |> resolve()
      # The three that paid for it, and the one found.
      assert Enum.count(s.battlefield, &(&1.card.name == "Forest" and &1.tapped)) == 4
      assert Enum.count(s.battlefield, &(&1.card.name == "Forest")) == forests + 1
      # The Omen was shuffled into the library, a Forest came into the hand.
      assert length(State.hand(s, first)) == hand
      assert Enum.any?(State.hand(s, first), &(&1.card.name == "Forest"))
    end
  end

  test "Whirlwing Stormbrood: sorcery and Dragon spells may be cast as though they had flash" do
    {s, first, second} = start()
    {_, s} = put(s, first, "Whirlwing Stormbrood")
    s = s |> lands(first, "Island", 3) |> lands(first, "Forest", 3)
    # In the opponent's turn.
    s = pass_until(s, &(&1.active == second and &1.step == :upkeep and &1.priority == first))
    {divination, s} = give(s, first, "Divination")
    {dragon, s} = give(s, first, "Bloomvine Regent")
    {bears, s} = give(s, first, "Grizzly Bears")
    assert {:cast, divination} in options(s)
    assert {:cast, dragon} in options(s)
    refute {:cast, bears} in options(s)
  end

  describe "Horned Loch-Whale" do
    test "it enters tapped unless it's your turn" do
      {s, first, second} = start()
      s = s |> lands(first, "Island", 12) |> main(first)
      {whale, s} = give(s, first, "Horned Loch-Whale")
      s = s |> act!({:cast, whale}) |> pay() |> resolve()
      refute Enum.find(s.battlefield, &(&1.card.name == "Horned Loch-Whale")).tapped

      s = pass_until(s, &(&1.active == second and &1.step == :upkeep and &1.priority == first))
      {whale, s} = give(s, first, "Horned Loch-Whale")
      s = s |> act!({:cast, whale}) |> pay() |> resolve()
      assert Enum.count(s.battlefield, &(&1.card.name == "Horned Loch-Whale" and &1.tapped)) == 1
    end

    test "Lagoon Breach: the attacker's owner puts it on the top or bottom of their library" do
      {s, first, second} = start()
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> lands(first, "Island", 2)
      s = pass_until(s, &(&1.active == second and &1.step == :declare_attackers))
      s = attack(s, [bears])
      s = pass_until(s, &(&1.priority == first))
      {whale, s} = give(s, first, "Horned Loch-Whale")
      s = s |> act!({:cast_with, whale, :adventure}) |> act!({:target, {:permanent, bears}})
      s = s |> pay() |> resolve()
      assert %{kind: :top_or_bottom, player: ^second, options: [:top, :bottom]} = decision(s)
      s = s |> act!(:bottom) |> resolve()
      refute on_battlefield?(s, bears)
      assert List.last(State.player(s, second).library).card.name == "Grizzly Bears"
    end
  end

  test "a token put into a library ceases to exist (704.5d)" do
    {s, first, second} = start()
    s = s |> lands(first, "Island", 3) |> main(first)
    {channeler, s} = give(s, first, "Aether Channeler")
    s = s |> act!({:cast, channeler}) |> pay() |> resolve() |> act!({:modes, [0]}) |> resolve()
    [bird] = for o <- s.battlefield, o.card.name == "Bird", do: o.id
    s = s |> lands(second, "Island", 2)
    s = pass_until(s, &(&1.active == second))
    s = s |> to_attacks() |> attack([bird]) |> pass_until(&(&1.priority == second))
    {whale, s} = give(s, second, "Horned Loch-Whale")
    s = s |> act!({:cast_with, whale, :adventure}) |> act!({:target, {:permanent, bird}})
    s = s |> pay() |> resolve() |> act!(:top) |> resolve()
    refute on_battlefield?(s, bird)
    refute Enum.any?(State.player(s, first).library, & &1.token)
  end

  describe "Swift Spiral" do
    test "exiles a nontoken creature and returns it at the beginning of the next end step" do
      {s, first, second} = start()
      {bears, s} = put(s, second, "Grizzly Bears")
      {twins, s} = give(s, first, "Twining Twins")
      s = s |> lands(first, "Plains", 2) |> main(first)
      s = s |> act!({:cast_with, twins, :adventure}) |> act!({:target, {:permanent, bears}})
      s = s |> pay() |> resolve()
      refute on_battlefield?(s, bears)
      assert [%{card: %{name: "Grizzly Bears"}}] = State.player(s, second).exile
      s = pass_until(s, &(&1.step == :end and &1.stack == [] and &1.pending == nil))
      s = pass_until(s, &(&1.step == :cleanup or &1.turn == 2))

      assert [%{controller: ^second}] =
               Enum.filter(s.battlefield, &(&1.card.name == "Grizzly Bears"))

      assert State.player(s, second).exile == []
    end

    test "can't target a token" do
      {s, first, _} = start()
      s = s |> lands(first, "Island", 3) |> main(first)
      {channeler, s} = give(s, first, "Aether Channeler")
      s = s |> act!({:cast, channeler}) |> pay() |> resolve() |> act!({:modes, [0]}) |> resolve()
      [bird] = for o <- s.battlefield, o.card.name == "Bird", do: o.id
      {twins, s} = give(s, first, "Twining Twins")
      s = lands(s, first, "Plains", 2)
      s = act!(s, {:cast_with, twins, :adventure})
      refute {:target, {:permanent, bird}} in options(s)
    end
  end

  test "a keyword line ending in ward: \"Flying, vigilance, ward {1}\"" do
    card = Doppelgang.Card.get("Twining Twins")
    assert :flying in card.keywords and :vigilance in card.keywords
    assert card.ward == [1]
  end
end
