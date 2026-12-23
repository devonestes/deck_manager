defmodule Doppelgang.ManaForManaTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Mana, State}

  # "{2}, {T}: Choose a color. Add an amount of mana of that color ..." (Three Tree City) with three
  # creatures: three mana of one colour, for {2} from elsewhere.
  @city {0, [:C], {:filter, [2], for(c <- [:W, :U, :B, :R, :G], do: [[c], [c], [c]])}}

  defp units(colours), do: for({cs, i} <- Enum.with_index(colours, 1), do: {i, cs})
  defp pays?(others, cost), do: Mana.payable?(%{}, [@city | units(others)], cost)

  test "the mana a source costs is gone when what it made pays the rest" do
    # The two others pay for the City; three mana of one colour are left.
    refute pays?([[:R, :G, :W], [:W]], [:R, :W, :B])
    assert pays?([[:R, :G, :W], [:W]], [:B, :B, :B])
    refute pays?([[:R, :G, :W], [:W]], [:B, :B, :R])
    # A third one still pays its own colour, a fourth another.
    refute pays?([[:R, :G, :W], [:W], [:C]], [:R, :W, :B])
    assert pays?([[:R, :G, :W], [:W], [:C]], [:R, :B, :B])
    assert pays?([[:R, :G, :W], [:W], [:C], [:C]], [:R, :W, :B])
    # Its plain {C} still counts.
    assert pays?([[:R], [:W]], [:R, :W, 1])
  end

  test "a cost that a dozen sources of any colour can't pay is turned down at once" do
    any = List.duplicate([:W, :U, :B, :R, :G], 14)
    cost = List.duplicate(:B, 8) ++ List.duplicate(:C, 2)
    {time, payable?} = :timer.tc(fn -> Mana.payable?(%{}, units([[:C, :W] | any]), cost) end)
    refute payable?
    assert time < 1_000_000
    assert Mana.payable?(%{}, units([[:C, :W], [:C, :B] | any]), cost)
  end

  test "what sources can pay is what trying every way of paying finds" do
    :rand.seed(:exsss, {1, 2, 3})
    colours = [:W, :U, :B, :R, :G]

    for _ <- 1..400 do
      sources = for _ <- 1..Enum.random(1..5), do: Enum.take_random(colours, Enum.random(1..3))
      cost = for _ <- 1..Enum.random(1..5), do: Enum.random(colours)
      assert Mana.payable?(%{}, units(sources), cost) == some_way?(cost, sources)
    end
  end

  defp some_way?([], _sources), do: true

  defp some_way?([c | rest], sources),
    do: Enum.any?(sources, &(c in &1 and some_way?(rest, List.delete(sources, &1))))

  test "mana already in the pool pays for it as well" do
    assert Mana.payable?(%{C: 2}, [@city], [:B, :B, :B])
    refute Mana.payable?(%{B: 1, C: 1}, [@city], [:B, :R])
  end

  test "one source's mana pays for another, but not in a circle" do
    signet = fn id, a, b -> {id, [], {:filter, [1], [[[a], [b]]]}} end
    two = [signet.(1, :W, :U), signet.(2, :B, :R)]
    assert Mana.payable?(%{}, [{3, [:G]} | two], [:W, :B, :R])
    assert Mana.payable?(%{}, [{3, [:G]} | two], [:U, :B, :R])
    assert Mana.payable?(%{}, [{3, [:G]} | two], [:W, :U, :B])
    refute Mana.payable?(%{}, [{3, [:G]} | two], [:W, :U, :B, :R])
    refute Mana.payable?(%{}, two, [:W])
  end

  test "X creatures aren't sacrificed when one of them has to make the mana" do
    {s, first, _second} = start()
    s = s |> pass_until(at(1, :main1)) |> State.update_player(first, &%{&1 | hand: []})
    s = lands(s, first, "Forest", 2)
    # Only the Birds make black mana for {1}{B}{G}; the Bears may all go.
    {_, s} = put(s, first, "Birds of Paradise")
    {_, s} = put(s, first, "Grizzly Bears")
    {_, s} = put(s, first, "Grizzly Bears")
    {bargain, s} = give(s, first, "Immoral Bargain")

    {:ok, s} = Doppelgang.act(s, {:cast, bargain})
    d = Doppelgang.decision(s)
    assert d.kind == :choose_x
    assert Enum.max(for {:x, n} <- d.options, do: n) == 2
    assert ends?(s)
  end

  # However it goes on from here, there's always something to choose until the spell is cast.
  defp ends?(s) do
    case Doppelgang.decision(s) do
      %{kind: :priority} ->
        true

      %{options: options} ->
        options != [] and Enum.all?(options, &ends?(elem(Doppelgang.act(s, &1), 1)))
    end
  end
end
