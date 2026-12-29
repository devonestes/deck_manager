defmodule Doppelgang.DeckChoiceTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{DeckChoice, DeckNets, DraftRouter}

  @type_inputs DraftRouter.type_features()
  @global DraftRouter.global_features()

  # A type whose sixth input (how much of it the packs show) is `open`, the rest 0.
  defp type(open), do: List.replace_at(List.duplicate(0.0, @type_inputs), 5, open)

  defp seats(n) do
    global = List.duplicate(0.0, @global)

    for i <- 1..n do
      open = rem(i, 11) / 5 - 1.0
      [{type(open) ++ global, 0.5 + 0.2 * open, 1.0}]
    end
  end

  test "before anything was learned every type is as good" do
    assert DeckChoice.says(nil, [type(1.0), type(-1.0)], []) == [0.0, 0.0]
    assert {nil, "too few seats"} = DeckChoice.learn(nil, seats(10))
  end

  test "learns what makes a deck win, and says it of each type by the seat's own inputs" do
    {net, _} = DeckChoice.learn(nil, seats(600), epochs: 60)
    global = List.duplicate(0.0, @global)

    assert [open, middle, shut] =
             DeckChoice.says(net, [type(1.0), type(0.0), type(-1.0)], global)

    assert open > middle and middle > shut
    assert_in_delta open + middle + shut, 0.0, 1.0e-6
    assert DeckChoice.loss(net, seats(100)) < DeckChoice.loss(nil, seats(100))
  end

  test "a few seats move it less than many" do
    far = fn n ->
      {net, _} = DeckChoice.learn(nil, seats(n), epochs: 30)
      global = List.duplicate(0.0, @global)
      [a, b] = DeckChoice.says(net, [type(1.0), type(-1.0)], global)
      a - b
    end

    assert far.(60) < far.(1200)
  end

  test "is kept with the draft champion, and one that reads other inputs is none" do
    dir = Path.join(System.tmp_dir!(), "choice_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    assert DeckChoice.load(dir) == nil
    {net, _} = DeckChoice.learn(nil, seats(60))
    DeckChoice.save(net, dir)
    assert DeckChoice.load(dir) == net
    DeckChoice.save(%{net | mean: [0.0]}, dir)
    assert DeckChoice.load(dir) == nil
  end

  test "an open seat heads for the decks that come to more" do
    drafter =
      :fdn
      |> Doppelgang.TrainEnv.dir(:draft)
      |> Doppelgang.Drafter.load()

    nets = DeckNets.get(drafter.deck_nets)
    # Knows only that types the bots' practice found strong win.
    at = Enum.find_index(hd(elem(features(nets), 0)), &(&1 == hd(nets.table.types).strength))
    width = @type_inputs + @global

    choice = %{
      mean: List.duplicate(0.0, width),
      sd: List.duplicate(1.0, width),
      a: [],
      b: [],
      w: [],
      l: List.replace_at(List.duplicate(0.0, width), at, 5.0),
      c: 0.0
    }

    share = fn nets ->
      {seat, _} = DeckNets.draft_view(nets, %{style: [], noise: 0.0, lean: nil}, [])
      Map.new(seat.ratings, fn {ratings, p} -> {ratings, p} end)
    end

    before = share.(Map.put(nets, :choice, nil))
    now = share.(Map.put(nets, :choice, choice))

    {_, best} = nets.table.types |> Enum.with_index() |> Enum.max_by(fn {t, _} -> t.strength end)
    {_, last} = nets.table.types |> Enum.with_index() |> Enum.min_by(fn {t, _} -> t.strength end)
    ratings = fn i -> nets.entries[nets.ids[i]].ratings end
    assert now[ratings.(best)] > before[ratings.(best)]
    assert now[ratings.(last)] < before[ratings.(last)]
  end

  defp features(nets), do: nets.table |> DraftRouter.new_state() |> DraftRouter.features([])
end
