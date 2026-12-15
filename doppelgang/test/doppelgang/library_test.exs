defmodule Doppelgang.LibraryTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, Object, Card, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  # Seven Plains to draw, then these on top of the library.
  defp start_with(top) do
    deck = List.duplicate("Plains", 7) ++ top ++ List.duplicate("Plains", 20)
    start([deck, deck])
  end

  defp bury(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  defp names(s, p, zone), do: for(o <- Map.fetch!(State.player(s, p), zone), do: o.card.name)

  describe "looking at the top cards" do
    test "Impulse: one of four into the hand, the rest to the bottom" do
      {s, first, _} = start_with(["Grizzly Bears", "Island", "Serra Angel", "Swamp"])
      s = lands(s, first, "Island", 2)
      {impulse, s} = give(s, first, "Impulse")
      s = s |> main(first) |> cast(impulse) |> resolve()
      assert %{kind: :dig, options: options} = decision(s)
      assert length(options) == 4
      angel = Enum.find(decision(s).context.cards, &(&1.card.name == "Serra Angel"))
      s = act!(s, {:take, [angel.id]})
      assert "Serra Angel" in names(s, first, :hand)
      # "The rest on the bottom of your library in any order": the player orders them.
      assert %{kind: :order_bottom, options: orders} = decision(s)
      assert length(orders) == 6
      {:bottom_order, order} = Enum.at(orders, 3)
      s = act!(s, {:bottom_order, order})
      bottom = for o <- Enum.take(State.player(s, first).library, -3), do: o.id
      assert bottom == order
    end

    test "Militia Bugler puts the rest on the bottom in a random order" do
      looked = ["Island", "Swamp", "Forest", "Mountain"]

      orders =
        for seed <- 1..12, into: MapSet.new() do
          {s, first, _} = start_with(looked)
          s = %{s | rng: :rand.seed_s(:exsss, seed)}
          s = lands(s, first, "Plains", 3)
          {bugler, s} = give(s, first, "Militia Bugler")
          s = s |> main(first) |> cast(bugler) |> resolve() |> resolve() |> act!({:take, []})
          names(s, first, :library) |> Enum.take(-4)
        end

      assert Enum.all?(orders, &(Enum.sort(&1) == Enum.sort(looked)))
      assert MapSet.size(orders) > 1
    end

    test "Militia Bugler offers only creatures with power 2 or less, or nothing" do
      {s, first, _} = start_with(["Grizzly Bears", "Island", "Serra Angel", "Swamp"])
      s = lands(s, first, "Plains", 3)
      {bugler, s} = give(s, first, "Militia Bugler")
      s = s |> main(first) |> cast(bugler) |> resolve() |> resolve()
      bears = Enum.find(decision(s).context.cards, &(&1.card.name == "Grizzly Bears"))
      assert options(s) == [{:take, []}, {:take, [bears.id]}]
    end
  end

  describe "connive (701.50)" do
    test "a nonland card discarded puts a +1/+1 counter on it; a land doesn't" do
      {s, first, _} = start_with(["Grizzly Bears"])
      s = lands(s, first, "Plains", 2)
      {informant, s} = give(s, first, "Raffine's Informant")
      s = s |> main(first) |> cast(informant) |> resolve() |> resolve()
      assert %{kind: :discard, context: %{connive: id}} = decision(s)
      bears = Enum.find(State.hand(s, first), &(&1.card.name == "Grizzly Bears"))
      s = act!(s, {:discard, bears.id})
      assert State.permanent(s, id).counters == %{p1p1: 1}

      {s, first, _} = start_with(["Grizzly Bears"])
      s = lands(s, first, "Plains", 2)
      {informant, s} = give(s, first, "Raffine's Informant")
      s = s |> main(first) |> cast(informant) |> resolve() |> resolve()
      plains = Enum.find(State.hand(s, first), &(&1.card.name == "Plains"))
      s = act!(s, {:discard, plains.id})
      assert Enum.find(s.battlefield, &(&1.card.name == "Raffine's Informant")).counters == %{}
    end
  end

  describe "combat" do
    test "shadow: blocks and is blocked only by shadow (702.28b)" do
      {s, first, second} = start()
      {horror, s} = put(s, first, "Dauthi Horror")
      {_bears, s} = put(s, second, "Grizzly Bears")
      {_trooper, s} = put(s, second, "Soltari Trooper")
      {looter, s} = put(s, second, "Looter il-Kor")
      s = s |> to_attacks() |> attack([horror])
      # Grizzly Bears has no shadow; Soltari Trooper is white.
      assert options(s) == [{:block, looter, horror}, :done]
    end

    test "a creature that attacks each combat if able is declared (508.1d)" do
      {s, first, _} = start()
      {slayer, s} = put(s, first, "Dauthi Slayer")
      s = to_attacks(s)
      assert %{kind: :attack, context: %{declared: [^slayer]}} = decision(s)
    end

    test "annihilator 2: the defending player sacrifices two permanents" do
      {s, first, second} = start()
      {crusher, s} = put(s, first, "Ulamog's Crusher")
      s = lands(s, second, "Plains", 3)
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :sacrifice))
      assert %{kind: :sacrifice, player: ^second} = decision(s)
      s = act!(s, hd(options(s)))
      s = act!(s, hd(options(s)))
      assert Enum.count(s.battlefield, &(&1.controller == second)) == 1
      _ = crusher
    end
  end

  describe "unearth (702.84)" do
    test "returns with haste, is exiled at the end step" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 2)
      {mutt, s} = bury(s, first, "Scrapwork Mutt")
      s = s |> main(first) |> act!({:activate_in_graveyard, mutt, 0}) |> pay() |> resolve()
      s = if decision(s).kind == :may, do: act!(s, :no), else: s
      mutt = Enum.find(s.battlefield, &(&1.card.name == "Scrapwork Mutt"))
      assert Characteristics.has?(s, mutt, :haste)
      s = pass_until(s, &(&1.step == :end and &1.stack != []))
      s = resolve(s)
      assert names(s, first, :exile) == ["Scrapwork Mutt"]
    end

    test "exiled instead of dying" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 2)
      {mutt, s} = bury(s, first, "Scrapwork Mutt")
      s = s |> main(first) |> act!({:activate_in_graveyard, mutt, 0}) |> pay() |> resolve()
      s = if decision(s).kind == :may, do: act!(s, :no), else: s
      mutt = Enum.find(s.battlefield, &(&1.card.name == "Scrapwork Mutt"))
      {_, s} = State.leave_battlefield(s, mutt, :graveyard)
      assert names(s, first, :exile) == ["Scrapwork Mutt"]
      assert names(s, first, :graveyard) == []
    end
  end

  test "each player sacrifices a nontoken creature (Accursed Marauder)" do
    {s, first, second} = start()
    {_bears, s} = put(s, first, "Grizzly Bears")
    {_angel, s} = put(s, second, "Serra Angel")
    s = lands(s, first, "Swamp", 2)
    {marauder, s} = give(s, first, "Accursed Marauder")
    s = s |> main(first) |> cast(marauder) |> resolve() |> resolve()
    s = s |> act!(hd(options(s)))
    s = s |> act!(hd(options(s)))
    assert State.creatures(s, second) == []
    assert length(State.creatures(s, first)) == 1
  end

  test "each player sacrifices at once: Falkenrath Noble sees the other creature die (101.4)" do
    {s, first, second} = start()
    {noble, s} = put(s, first, "Falkenrath Noble")
    {bears, s} = put(s, second, "Grizzly Bears")
    s = lands(s, first, "Swamp", 2)
    {marauder, s} = give(s, first, "Accursed Marauder")
    s = s |> main(first) |> cast(marauder) |> resolve() |> resolve()
    # The active player chooses first, then the other.
    assert %{player: ^first, kind: :sacrifice} = decision(s)
    s = act!(s, {:sacrifice, noble})
    assert %{player: ^second} = decision(s)
    s = act!(s, {:sacrifice, bears})
    refute on_battlefield?(s, noble) or on_battlefield?(s, bears)
    # Two Noble triggers: itself and the Bears, dying together.
    s = s |> act!({:target, {:player, second}}) |> act!({:target, {:player, second}})
    nobles = for {:trigger, _, "Falkenrath Noble", _} = e <- s.events, do: e
    assert length(nobles) == 2
  end

  test "channel: Ironhoof Boar's ability works from the hand" do
    {s, first, _} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    s = lands(s, first, "Mountain", 2)
    {boar, s} = give(s, first, "Ironhoof Boar")

    s =
      s
      |> main(first)
      |> act!({:activate_in_hand, boar, 0})
      |> act!({:target, {:permanent, bears}})

    s = s |> pay() |> resolve()
    assert Characteristics.power(s, State.permanent(s, bears)) == 5
    assert "Ironhoof Boar" in graveyard(s, first)
  end

  test "Molten Gatekeeper: another creature entering deals 1 to each opponent" do
    {s, first, second} = start()
    {_gatekeeper, s} = put(s, first, "Molten Gatekeeper")
    s = lands(s, first, "Forest", 2)
    {bears, s} = give(s, first, "Grizzly Bears")
    s = s |> main(first) |> cast(bears) |> resolve() |> resolve()
    assert life(s, second) == 19
  end
end
