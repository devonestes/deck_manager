defmodule Doppelgang.Agents.ReadyTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Game, State}
  alias Doppelgang.Agents.{Ready, Rules}

  @bike "High-Speed Hoverbike"
  @deck List.duplicate("Plains", 17) ++ List.duplicate("Seven-Tail Mentor", 23)

  # `first`'s turn 3 in its first main phase (or `second`'s declare attackers step), with `mine` and `theirs`
  # (`{name, attrs}` or a name) in play and four Plains each. Returns `{state, first, second, ids, decks}`.
  defp table(mine, theirs) do
    {s, a, b} = start([@deck, @deck])
    s = s |> lands(a, "Plains", 4) |> lands(b, "Plains", 4)
    card = fn x -> if is_tuple(x), do: x, else: {x, []} end

    place = fn list, p, s ->
      Enum.map_reduce(list, s, &put(&2, p, elem(card.(&1), 0), elem(card.(&1), 1)))
    end

    {mine_ids, s} = place.(mine, a, s)
    {their_ids, s} = place.(theirs, b, s)
    names = fn list -> Enum.map(list, &elem(card.(&1), 0)) end

    decks = %{
      a => @deck ++ List.duplicate("Plains", 4) ++ names.(mine),
      b => @deck ++ List.duplicate("Plains", 4) ++ names.(theirs)
    }

    {pass_until(s, at(s.turn, :main1)), a, b, mine_ids ++ their_ids, decks}
  end

  defp seats(decks, a, b, opts) do
    Map.new([{a, b}, {b, a}], fn {p, other} ->
      {p, {Rules, Rules.init(p, [deck: decks[p], opponent_deck: decks[other]] ++ opts)}}
    end)
  end

  # Plays `s` on with the rules agent in both seats until `over`, and gives the events that came.
  defp play(s, decks, a, b, opts, over) do
    r = Game.run(s, seats(decks, a, b, opts), until: over, max_decisions: 2_000).state
    {r, Enum.take(r.events, length(r.events) - length(s.events))}
  end

  defp attacked(events, p),
    do: for({:attack, ^p, attackers} <- events, {id, _, _} <- attackers, do: id)

  defp readied(events), do: for({:become, _, id} <- events, do: id)

  for {name, opts} <- [{"the rules", [consider: false]}, {"the lookahead", [learn: true]}] do
    @opts opts

    test "#{name}: a creature that can't attack yet crews, and the Vehicle attacks an empty board" do
      {s, a, b, [bike, mentor], decks} =
        table([@bike, {"Seven-Tail Mentor", summoning_sick: true}], [])

      {r, events} = play(s, decks, a, b, @opts, &(&1.turn != s.turn))

      assert readied(events) == [bike]
      assert attacked(events, a) == [bike]
      assert {:crew, a, mentor} in events
      assert r.players[b].life == 18
    end

    test "#{name}: crews once the attackers are known, and the Vehicle's block stops lethal damage" do
      {s, a, b, [bike, _mentor, drake], decks} =
        table([@bike, "Seven-Tail Mentor"], ["Wind Drake"])

      s = State.update_player(s, a, &%{&1 | life: 2})
      s = pass_until(s, &(&1.turn == s.turn + 1 and decision(&1).kind == :attack))
      s = s |> act!({:attack, drake}) |> act!(:done) |> act!(:pass)
      assert s.step == :declare_attackers and decision(s).player == a

      {r, events} = play(s, decks, a, b, @opts, &(&1.step == :main2))

      assert readied(events) == [bike]
      assert Enum.any?(events, &match?({:block, ^a, [{^bike, ^drake}]}, &1))
      assert r.players[a].life == 2
    end

    test "#{name}: what is a creature already isn't crewed again" do
      mentor = {"Seven-Tail Mentor", summoning_sick: true}
      {s, a, b, [bike | _], decks} = table([@bike, mentor, mentor, mentor], [])
      {_, events} = play(s, decks, a, b, @opts, &(&1.turn == s.turn + 2))

      assert readied(events) == [bike]
    end

    test "#{name}: the only good attacker isn't tapped for a smaller Vehicle" do
      {s, a, b, [_bike, big], decks} = table([@bike, "Dokuchi Shadow-Walker"], [])
      {r, events} = play(s, decks, a, b, @opts, &(&1.turn != s.turn))

      assert readied(events) == []
      assert attacked(events, a) == [big]
      assert r.players[b].life == 15
    end
  end

  for {name, opts} <- [{"the rules", [consider: false]}, {"the lookahead", [learn: true]}] do
    @opts opts

    test "#{name}: a land that can become a creature does at the beginning of combat, and attacks" do
      {s, a, b, [conclave | _], decks} = table(["Faerie Conclave", "Island", "Island"], [])
      {r, events} = play(s, decks, a, b, @opts, &(&1.turn != s.turn))

      assert readied(events) == [conclave]
      assert attacked(events, a) == [conclave]
      assert r.players[b].life == 18
    end

    test "#{name}: a Mount is saddled before combat by a creature that can't attack, and attacks" do
      {s, a, b, [lynx, mentor], decks} =
        table(["Gloryheath Lynx", {"Seven-Tail Mentor", summoning_sick: true}], [])

      {_, events} = play(s, decks, a, b, @opts, &(&1.turn != s.turn))

      assert {:saddled, mentor, lynx} in events
      assert attacked(events, a) == [lynx]
    end
  end

  test "who crews: those that can't attack first, and nobody the others can do without" do
    {s, a, _b, [mech, sick, _weak, strong], _} =
      table(
        [
          "Mobilizer Mech",
          {"Network Disruptor", summoning_sick: true},
          "Network Disruptor",
          "Seven-Tail Mentor"
        ],
        []
      )

    view = Doppelgang.view(s, a)
    option = Enum.find(options(s), &match?({:activate, ^mech, _}, &1))
    {source, ability} = Ready.ability(view, option)

    # Crew 3 from powers 1 (can't attack), 1 and 2: the two that are missed least.
    assert view |> Ready.payers(source, ability) |> Enum.map(& &1.id) |> Enum.sort() ==
             Enum.sort([sick, strong])

    assert Ready.later?(view, option)
    refute Ready.idle?(view, option)
    assert Ready.window(view, options(s)) == []
  end

  test "the networks' inputs: what a Vehicle could be, what crewing it taps, and when it still matters" do
    alias Doppelgang.Agents.Student
    alias Doppelgang.Value.Position

    {s, a, b, [bike, _], _} = table([@bike, {"Seven-Tail Mentor", summoning_sick: true}], [])
    position = fn s, p -> Map.new(Enum.zip(Position.names(), Position.features(s, p))) end

    option = fn s, choice ->
      Map.new(Enum.zip(Student.names(), Student.features(Doppelgang.view(s, a), choice, false)))
    end

    row = position.(s, a)
    assert row["my dormant_fighters"] == 1.0 and row["my dormant_power"] == 2.0
    assert row["my dormant_crewable"] == 1.0 and row["my crew_power_open"] == 2.0
    assert position.(s, b)["their dormant_power"] == 2.0

    crew = Enum.find(options(s), &match?({:activate, ^bike, _}, &1))
    row = option.(s, crew)

    assert row["readies_it"] == 1.0 and row["ready_already"] == 0.0 and
             row["ready_can_fight"] == 1.0

    assert_in_delta row["ready_power"], 2 / 6, 1.0e-9
    assert_in_delta row["ready_cost"], 1 / 6, 1.0e-9
    assert_in_delta row["ready_taps_power"], 2 / 6, 1.0e-9
    # The one creature it taps couldn't attack this turn anyway.
    assert row["ready_taps_fighters"] == 0.0
    assert row["before_attackers"] == 1.0 and row["before_blocks"] == 0.0
    assert option.(s, :pass)["readies_it"] == 0.0

    # Crewed: a creature now, and crewing again would change nothing.
    s =
      s
      |> act!(crew)
      |> Doppelgang.Table.finish()
      |> pass_until(&(&1.stack == [] and &1.step == :main2))

    row = position.(s, a)
    assert row["my dormant_fighters"] == 0.0 and row["my crew_power_open"] == 2.0
    refute Enum.any?(options(s), &match?({:activate, ^bike, _}, &1))
  end

  test "a position network saved before these inputs still gets each of its inputs by name" do
    alias Doppelgang.Value

    {s, a, _b, _, _} = table([@bike, "Seven-Tail Mentor"], ["Wind Drake"])
    new? = &String.contains?(&1, ["dormant_", "crew_power_open"])
    old = Enum.reject(Value.names(), new?)
    assert length(Value.names()) - length(old) == 8

    full = Value.inputs(%{archetype: "neo", names: Value.names()}, s, a)
    types = length(full) - length(Value.names())
    kept = for {x, name} <- Enum.zip(full, Value.names()), not new?.(name), do: x

    assert Value.inputs(%{archetype: "neo", names: old}, s, a) == kept ++ Enum.take(full, -types)
    assert Enum.zip(Value.names(), full) |> Enum.any?(fn {n, x} -> new?.(n) and x != 0.0 end)
  end
end
