defmodule Doppelgang.Agents.ChooserTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.{Chooser, Rules}

  @deck Enum.flat_map(1..20, fn _ -> ["Forest", "Grizzly Bears"] end)

  defp only(name, weight) do
    i = Enum.find_index(Doppelgang.Value.names(), &(&1 == name))
    %{columns: [i], mean: [0.0], sd: [1.0], weights: [0.0, weight]}
  end

  # `first` at the declaration of attackers of turn 3 with these creatures.
  defp attacking(mine, theirs \\ []) do
    {s, first, second} = start([@deck, @deck])
    s = pass_until(s, at(3, :main1))
    {ids, s} = Enum.map_reduce(mine, s, &put(&2, first, &1))
    {theirs, s} = Enum.map_reduce(theirs, s, &put(&2, second, &1))
    s = pass_until(s, &(&1.turn == 3 and decision(&1).kind == :attack))
    {s, first, second, ids, theirs}
  end

  defp alike(s, p), do: Chooser.alike(Doppelgang.view(s, p))
  defp rng, do: :rand.seed_s(:exsss, 1)

  test "every attack there is, each once, creatures that are the same counted as one" do
    {s, me, _, _, _} = attacking(["Grizzly Bears", "Wind Drake", "Dokuchi Shadow-Walker"])
    assert length(Chooser.every(s, 16, alike(s, me))) == 8

    {s, me, _, _, _} = attacking(List.duplicate("Grizzly Bears", 6))

    assert s |> Chooser.every(16, alike(s, me)) |> Enum.map(&length/1) |> Enum.sort() ==
             Enum.to_list(0..6)
  end

  test "a creature that can't attack alone is in the attacks where it isn't" do
    {s, me, _, [pet, bears], _} = attacking(["Pet Sehlat", "Grizzly Bears"])
    plans = Chooser.every(s, 16, alike(s, me))

    assert Enum.sort(plans) ==
             Enum.sort([[], [{:attack, bears}], [{:attack, bears}, {:attack, pet}]])

    assert Chooser.arranged(s, [{:attack, pet}, {:attack, bears}], rng()) == [
             {:attack, bears},
             {:attack, pet}
           ]

    assert Chooser.arranged(s, [{:attack, pet}], rng()) == []
  end

  test "too many to have all: plans by lot, and those one piece away, are all legal" do
    names = [
      "Grizzly Bears",
      "Wind Drake",
      "Dokuchi Shadow-Walker",
      "Pet Sehlat",
      "Llanowar Elves",
      "Seven-Tail Mentor"
    ]

    {s, me, _, _, _} = attacking(names)
    assert Chooser.every(s, 16, alike(s, me)) == :many
    pieces = Chooser.pieces(s)
    assert length(pieces) == 6
    {plans, rng} = Chooser.some(s, 30, 6, rng())
    assert plans |> Enum.map(&length/1) |> Enum.uniq() |> length() > 3
    {near, _} = Chooser.near(s, hd(plans), pieces, 6, rng)

    for plan <- plans ++ near do
      assert Enum.reduce(plan, s, &act!(&2, &1)) |> act!(:done)
    end
  end

  test "a creature with menace is blocked by two or none" do
    {s, me, them, [pirate], bears} =
      attacking(["Boggart Brute"], ["Grizzly Bears", "Wind Drake", "Llanowar Elves"])

    s = attack(s, [pirate])
    assert decision(s).player == them and me != them
    plans = Chooser.every(s, 16, alike(s, them))
    assert plans != :many and [] in plans
    refute Enum.any?(plans, &(length(&1) == 1))
    assert [_, _] = Chooser.arranged(s, [{:block, hd(bears), pirate}], rng())
  end

  test "the lot gives every option a chance, and a better one to those liked" do
    options = Enum.map(1..10, &{:choose, &1})
    liking = fn {_, i} -> if i == 7, do: 0.6, else: 0.4 end
    draws = for seed <- 1..300, do: Chooser.drawn(options, 3, liking, :rand.seed_s(:exsss, seed))
    counts = draws |> Enum.concat() |> Enum.frequencies()
    assert map_size(counts) == 10
    assert Enum.all?(options, &(&1 == {:choose, 7} or counts[{:choose, 7}] > counts[&1]))
    assert Chooser.drawn(Enum.take(options, 3), 3, liking, rng()) == Enum.take(options, 3)
  end

  test "options that come to the same thing are one, unless something tells them apart" do
    {s, me, _} = start([@deck, @deck])
    s = pass_until(s, at(3, :main1))
    {ids, s} = Enum.map_reduce(1..3, s, fn _, s -> put(s, me, "Grizzly Bears") end)
    [a, b, c] = ids
    view = Doppelgang.view(s, me)
    options = for id <- ids, do: {:sacrifice, id}
    assert Chooser.distinct(view, options) == [{:sacrifice, a}]

    hurt = %{
      view
      | battlefield: Enum.map(view.battlefield, &if(&1.id == b, do: %{&1 | damage: 1}, else: &1))
    }

    assert Chooser.distinct(hurt, options) == [{:sacrifice, a}, {:sacrifice, b}]
    worn = %{view | effects: [%{object: c} | view.effects]}
    assert Chooser.distinct(worn, options) == [{:sacrifice, a}, {:sacrifice, c}]
    assert Chooser.distinct(view, [{:x, 1}, {:x, 2}, :done]) == [{:x, 1}, {:x, 2}, :done]
  end

  # The rules attack with both; the network, for which only their life counts the wrong way round, wants none.
  test "the rules' attack with a creature that can't attack alone is weighed like any other" do
    {s, me, _, _, _} = attacking(["Pet Sehlat", "Grizzly Bears"])
    deck = ["Pet Sehlat", "Grizzly Bears" | @deck]
    view = Doppelgang.view(s, me)
    config = &Rules.init(me, [deck: deck, opponent_deck: @deck] ++ &1)

    assert {{:attack, _}, %{attack: {3, [_, _]}}} =
             Rules.choose(view, decision(s), config.(consider: false))

    peaceful = config.(learn: true, consider_model: only("their life", 0.05))
    assert {:done, %{attack: {3, []}}} = Rules.choose(view, decision(s), peaceful)
  end

  test "nothing the rules think of a chosen attack changes it" do
    # A 2/2 with an empty hand behind it into two 6/6s: thrown away, and the rules keep it home. The network wants it gone.
    {s, me, _, [bears], _} =
      attacking(["Grizzly Bears"], ["Colossal Dreadmaw", "Colossal Dreadmaw"])

    s = Doppelgang.State.update_player(s, me, &%{&1 | hand: []})
    # (The library is unshuffled, and eight cards of it were drawn.)
    deck = ["Grizzly Bears" | Enum.drop(@deck, 8)]
    theirs = ["Colossal Dreadmaw", "Colossal Dreadmaw" | @deck]

    config =
      Rules.init(me,
        deck: deck,
        opponent_deck: theirs,
        learn: true,
        consider_model: only("my creatures", -3.0)
      )

    assert {{:attack, ^bears}, _} = Rules.choose(Doppelgang.view(s, me), decision(s), config)
  end
end
