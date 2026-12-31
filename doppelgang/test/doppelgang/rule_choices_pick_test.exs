defmodule Doppelgang.RuleChoicesPickTest do
  # 608.2d, 115.1: what other players choose: among their permanents and cards, targets, cards revealed.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.State

  defp zone(s, p, zone), do: for(o <- Map.fetch!(State.player(s, p), zone), do: o.card.name)

  # Each decision but paying answered by whoever is asked: `ids` where one of them is offered.
  defp choosing(ids) do
    fn d ->
      Enum.find(d.options, hd(d.options), fn
        {kind, _} when kind == :pay -> true
        option when is_tuple(option) -> Enum.any?(ids, &about?(option, &1))
        _ -> false
      end)
    end
  end

  defp about?(option, id),
    do: elem(option, tuple_size(option) - 1) in [id, {:permanent, id}, {:player, id}]

  defp play(s, first, name, ids) do
    {spell, s} = give(rich(s, first), first, name)
    s |> act!({:cast, spell}) |> finish(choosing(ids))
  end

  test "each player keeps the creature they choose" do
    {s, first, second} = table()
    {[a, _], s} = put_all(s, first, ["Grizzly Bears", "Hill Giant"])
    {[_, d], s} = put_all(s, second, ["Grizzly Bears", "Hill Giant"])
    {[alone], s} = put_all(s, second, ["Glorious Anthem"])
    s = play(s, first, "Divine Reckoning", [a, d])
    assert for(o <- s.battlefield, :creature in o.card.types, do: o.id) == [a, d]
    assert on_battlefield?(s, alone)
  end

  test "up to two, the rest sacrificed by those told to choose" do
    {s, first, second} = table()
    {_, s} = put(s, first, "Archfiend of Depravity")
    {bears, s} = put_all(s, second, List.duplicate("Grizzly Bears", 4))
    {mine, s} = put(s, first, "Grizzly Bears")
    s = pass_until(s, &(&1.active == second and &1.step == :end and &1.stack != []))
    s = finish(s, choosing(bears))
    assert length(mine(s, second, "Grizzly Bears")) == 2
    assert on_battlefield?(s, mine)
  end

  test "all but those chosen, whoever's they are" do
    {s, first, second} = table()
    {sylex, s} = put(rich(s, first, 2), first, "Urza's Sylex")
    {_, s} = put_all(s, second, ["Forest", "Forest", "Grizzly Bears"])
    s = s |> activate(sylex, 0) |> finish(choosing([]))
    assert length(Enum.filter(s.battlefield, &(&1.controller == first))) == 6
    # Fewer than six: all of them stay.
    assert for(o <- s.battlefield, o.controller == second, do: o.card.name) == [
             "Forest",
             "Forest"
           ]
  end

  test "the target chooses which creature is destroyed" do
    {s, first, second} = table()
    {[_, giant], s} = put_all(s, second, ["Grizzly Bears", "Hill Giant"])
    s = play(s, first, "Wei Assassins", [giant])
    assert for(o <- s.battlefield, o.controller == second, do: o.card.name) == ["Grizzly Bears"]
  end

  test "you gain control of the creature they choose" do
    {s, first, second} = table()
    {[_, giant], s} = put_all(rich(s, first), second, ["Grizzly Bears", "Hill Giant"])
    {riches, s} = in_graveyard(s, first, "Rags")
    way = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == riches))
    s = s |> act!(way) |> finish(choosing([giant]))
    assert [_] = mine(s, first, "Hill Giant")
    assert [_] = mine(s, second, "Grizzly Bears")
  end

  test "an opponent exiles one of yours until it leaves" do
    {s, first, _} = table()
    {giant, s} = put(s, first, "Hill Giant")
    s = play(s, first, "Wormfang Crab", [giant])
    assert zone(s, first, :exile) == ["Hill Giant"]
    [crab] = mine(s, first, "Wormfang Crab")
    {spell, s} = give(rich(s, first), first, "Murder")
    s = s |> cast(spell, [{:permanent, crab.id}]) |> finish()
    assert [_] = mine(s, first, "Hill Giant")
    assert zone(s, first, :exile) == []
  end

  test "cards of a graveyard: two kept, the rest exiled; one put onto the battlefield" do
    {s, first, second} = table()
    {watchers, s} = put(s, first, "Watchers of the Dead")

    {ids, s} =
      Enum.map_reduce(
        ["Forest", "Hill Giant", "Murder", "Sol Ring"],
        s,
        &in_graveyard(&2, second, &1)
      )

    kept = s |> activate(watchers, 0) |> finish(choosing(Enum.take(ids, 2)))
    assert Enum.sort(zone(kept, second, :graveyard)) == ["Forest", "Hill Giant"]
    assert Enum.sort(zone(kept, second, :exile)) == ["Murder", "Sol Ring"]

    s = play(s, first, "Scrounge", [])
    assert [_] = mine(s, first, "Sol Ring")
  end

  test "one of the cards revealed" do
    for {spell, cards, to, others} <- [
          {"Murmurs from Beyond", ["Forest", "Hill Giant", "Murder"], :graveyard, :hand},
          {"Animal Magnetism", ["Forest", "Hill Giant", "Murder", "Grizzly Bears", "Sol Ring"],
           :battlefield, :graveyard}
        ] do
      {s, first, second} = table()
      {ids, s} = Enum.map_reduce(Enum.reverse(cards), s, &on_top(&2, first, &1))
      giant = Enum.at(ids, Enum.find_index(Enum.reverse(cards), &(&1 == "Hill Giant")))
      {id, s} = give(rich(s, first), first, spell)
      s = s |> cast(id) |> act!(:pass) |> act!(:pass)
      assert decision(s).player == second
      if to == :battlefield, do: assert(length(options(s)) == 2)
      s = s |> act!({:give, giant}) |> finish()

      if to == :battlefield,
        do: assert([_] = mine(s, first, "Hill Giant")),
        else: assert("Hill Giant" in graveyard(s, first))

      assert (cards -- ["Hill Giant"]) -- zone(s, first, others) == []
    end
  end

  describe "targets of an opponent's choice" do
    test "of a spell" do
      {s, first, second} = table()
      {[_, giant], s} = put_all(rich(s, first), second, ["Grizzly Bears", "Hill Giant"])
      {spell, s} = give(s, first, "Evangelize")
      s = act!(s, {:cast, spell})
      s = if decision(s).kind != :target, do: act!(s, hd(options(s))), else: s
      assert decision(s).player == second
      s = s |> act!({:target, {:permanent, giant}}) |> pay() |> finish(choosing([]))
      assert State.permanent(s, giant).controller == first
    end

    test "of an ability, after your own" do
      {s, first, second} = table()
      {witches, s} = put(s, first, "Cuombajj Witches")
      s = act!(s, {:activate, witches, 0})
      assert decision(s).player == first
      s = act!(s, {:target, {:player, second}})
      assert decision(s).player == second
      s = s |> act!({:target, {:player, first}}) |> finish()
      assert {life(s, first), life(s, second)} == {19, 19}
    end

    test "of a triggered ability" do
      {s, first, second} = table()
      {_, s} = in_graveyard(s, first, "Grizzly Bears")
      {giant, s} = in_graveyard(s, first, "Hill Giant")
      {turnkey, s} = give(rich(s, first), first, "Mausoleum Turnkey")
      s = s |> cast(turnkey) |> pass_until(&(&1.pending != nil))
      assert decision(s).player == second
      s = s |> act!({:target, {:card, giant}}) |> finish()
      assert "Hill Giant" in hand(s, first)
    end
  end
end
