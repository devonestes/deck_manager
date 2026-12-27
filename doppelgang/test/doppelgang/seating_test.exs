defmodule Doppelgang.SeatingTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Seating

  @colours [:W, :U, :B, :R, :G]
  @pairs for {a, i} <- Enum.with_index(@colours), b <- Enum.drop(@colours, i + 1), do: [a, b]

  defp decks(sets, more \\ []) do
    for {set, i} <- Enum.with_index(sets ++ more),
        do: %{id: "#{Enum.join(set)}#{i}", colours: set}
  end

  defp seated(plans), do: Enum.flat_map(plans, &Map.values/1)

  # How much each colour was wanted: a seat in equal parts of its deck's colours.
  defp wanted(plans, decks) do
    of = Map.new(decks, &{&1.id, &1.colours})

    for id <- seated(plans), c <- of[id], reduce: %{} do
      acc -> Map.update(acc, c, 1 / length(of[id]), &(&1 + 1 / length(of[id])))
    end
  end

  defp uneven(counts) do
    {least, most} = counts |> Map.values() |> Enum.min_max()
    most / least
  end

  defp by_colours(plans, decks) do
    of = Map.new(decks, &{&1.id, Enum.sort(&1.colours)})
    plans |> seated() |> Enum.frequencies_by(&of[&1])
  end

  test "a seed always gives the same seats, and the drafts of a turn are one deal" do
    decks = decks(@pairs, [[:U, :G], [:B, :R]])
    plans = Seating.deal(decks, 30, 5_000)
    assert plans == for(k <- 0..29, do: Seating.seats(decks, 5_000 + k))
    assert Seating.seats(Enum.reverse(decks), 5_007) == Seating.seats(decks, 5_007)
    assert Seating.seats(decks, 6_007) != Seating.seats(decks, 5_007)
    for plan <- plans, do: assert(Enum.sort(Map.keys(plan)) == Enum.to_list(0..7))
  end

  test "each pair sits equally often however many decks it has, and each of its decks its part of that" do
    decks = decks(@pairs, [[:U, :G], [:G, :R], [:R, :B], [:R, :B]])
    plans = Seating.deal(decks, 100, 1)

    for plan <- plans do
      assert plan |> Map.values() |> Enum.uniq_by(&String.slice(&1, 0, 2)) |> length() == 8
    end

    assert plans |> by_colours(decks) |> Map.values() |> Enum.all?(&(&1 in 79..81))
    assert plans |> wanted(decks) |> uneven() < 1.02

    sat = plans |> seated() |> Enum.frequencies()
    assert map_size(sat) == length(decks)

    for {_, own} <- Enum.group_by(decks, &Enum.sort(&1.colours), &sat[&1.id]) do
      assert Enum.max(own) - Enum.min(own) <= 1
    end
  end

  test "where a pair has no deck the colours it lacks are made up for" do
    decks = decks(@pairs -- [[:W, :U]])
    plans = Seating.deal(decks, 200, 1)
    # (All that is possible: a pair sits once a draft at most.)
    assert plans |> wanted(decks) |> uneven() < 1.12
    # Dealt equally, white and blue would be wanted a quarter less than the others.
    assert uneven(Seating.load(Map.new(@pairs -- [[:W, :U]], &{&1, 1 / 9}))) > 1.3
  end

  test "decks of one and of three colours crowd no colour, and all of them play" do
    decks = decks(@pairs, [[:R], [:R, :G, :W], [:R, :G, :U], [:R, :G, :B], [:R, :B, :W]])
    plans = Seating.deal(decks, 300, 1)
    assert plans |> wanted(decks) |> uneven() < 1.1
    sat = plans |> seated() |> Enum.frequencies()
    even = 8 * 300 / length(decks)
    for d <- decks, do: assert(sat[d.id] >= 0.45 * even)
  end

  test "with fewer sets of colours than seats all are there before any is there twice" do
    decks = decks([[:W, :U], [:B, :R], [:G]], [[:W, :U]])

    for plan <- Seating.deal(decks, 20, 1) do
      assert plan
             |> Map.values()
             |> Enum.frequencies_by(&String.slice(&1, 0, 1))
             |> Map.values()
             |> Enum.sort() == [2, 3, 3]
    end

    assert Seating.seats([%{id: "only", colours: []}], 3) == Map.new(0..7, &{&1, "only"})
  end

  test "who sat before waits" do
    decks = [%{id: "a", colours: [:W, :U]}, %{id: "b", colours: [:U, :W]}]
    assert [plan] = Seating.deal(decks, 1, 1, %{"a" => 8})
    assert plan |> Map.values() |> Enum.uniq() == ["b"]
  end
end
