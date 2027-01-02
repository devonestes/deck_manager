defmodule Doppelgang.InputCheckTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{InputCheck, Net, Widen}
  alias Doppelgang.Agents.{Facts, Learn, Rules, Student}

  defp kinds(found), do: for({:decision, kind, _, _, gap} <- found, do: {kind, gap})

  test "options that lead to different results and look the same are found, others are not" do
    {s, me, _} = start()
    s = pass_until(s, at(3, :beginning_of_combat))

    attacks = fn names ->
      s = Enum.reduce(names, s, fn name, s -> s |> put(me, name) |> elem(1) end) |> to_attacks()
      [{:attack, gap}] = kinds(InputCheck.look(s, decision(s)))
      gap
    end

    assert attacks.(["Grizzly Bears", "Colossal Dreadmaw"]) == nil
    # Two that are one: no gap. Two cards of the same size and cost: only their names differ.
    assert attacks.(["Grizzly Bears", "Grizzly Bears"]) == nil

    assert %{what: :names, options: [_, _], difference: "table" <> _} =
             attacks.(["Grizzly Bears", "Bear Cub"])
  end

  test "a decision that can't be looked at is told, not raised" do
    {s, _, _} = start()
    odd = %{decision(s) | options: [{:cast, :nothing, 3}, {:activate, -1, 99}, :pass]}
    assert is_list(InputCheck.look(s, odd))

    assert [{:failed, "looking at: may", _}] =
             InputCheck.look(s, %{odd | kind: :may, options: :none})
  end

  test "a small run over a set gives a report" do
    found = InputCheck.run(:trk, games: 1, workers: 1, minutes: 1)
    assert found.games == 1
    assert Enum.any?(found.kinds, &(&1.kind == :priority))
    assert InputCheck.text(found) =~ "1 games"
    assert InputCheck.run(:trk, games: 4, workers: 1, minutes: 0).games == 0
  end

  test "blocks with the same creatures in other pairs, and lands of other colours, are told apart" do
    {s, me, them} = start()
    s = pass_until(s, at(3, :beginning_of_combat))
    {bears, s} = put(s, me, "Grizzly Bears")
    {maw, s} = put(s, me, "Colossal Dreadmaw")
    {wall, s} = put(s, them, "Wall of Omens")
    {bear, s} = put(s, them, "Grizzly Bears")
    s = s |> to_attacks() |> attack([bears, maw])
    assert decision(s).kind == :block
    view = Learn.asking(Doppelgang.view(s, them), :block, %{})
    told = &Student.features(view, {:plan, &1}, false)
    one = [{:block, wall, bears}, {:block, bear, maw}]
    other = [{:block, wall, maw}, {:block, bear, bears}]
    assert told.(one) != told.(other)

    # 510: in the second the two Bears trade and the wall falls to the Dreadmaw, which tramples over for 2.
    at = length(Student.names()) - Facts.fights()
    assert [kills, loses, _, _, damage | _] = Enum.drop(told.(other), at)

    for {x, n} <- [{kills, 1 / 3}, {loses, 2 / 3}, {damage, 2 / 6}],
        do: assert_in_delta(x, n, 1.0e-6)
  end

  test "networks that don't read the new inputs choose as before" do
    deck =
      List.duplicate("Forest", 17) ++
        List.duplicate("Grizzly Bears", 12) ++ List.duplicate("Llanowar Elves", 11)

    later = length(Doppelgang.Steps.names()) + length(Facts.names())
    names = Enum.drop(Student.names(), -later)

    # A network of yesterday with something to say of every input it reads.
    old = fn piece ->
      net = names |> Widen.fresh(4) |> Net.unpack()
      w2 = for i <- 1..4, do: :math.sin(i + :erlang.phash2(piece, 9)) / 5
      Net.pack(%{net | w2: w2})
    end

    before = Map.new(~w(priority target discard choice attack block)a, &{&1, old.(&1)})
    now = before |> Student.widen() |> Map.take(Map.keys(before))
    {s, me, _} = start([deck, deck])
    s = pass_until(s, at(3, :main1))
    view = Learn.asking(Doppelgang.view(s, me), :priority, %{})

    likes = fn nets -> Student.likings(%{student: nets}, :priority, view, options(s), :pass) end
    assert match?([_, _ | _], likes.(before))

    for {{option, a}, {option2, b}} <- Enum.zip(likes.(before), likes.(now)) do
      assert option == option2
      assert_in_delta a, b, 1.0e-6
    end

    moves = fn nets ->
      model = %{columns: [0], mean: [0.0], sd: [1.0], weights: [0.0, 0.01], student: nets}

      bot = [
        learn: true,
        student_weight: 1.0,
        consider_model: model,
        deck: deck,
        opponent_deck: deck
      ]

      seats = Map.new([0, 1], &{&1, {Rules, Rules.init(&1, bot)}})
      Doppelgang.Game.run(s, seats, until: &(&1.turn > 8)).state.events
    end

    assert moves.(before) == moves.(now)
  end
end
