defmodule Doppelgang.AlwaysOnTest do
  @moduledoc "A network that exists for a decision is always used, by every deck."
  use ExUnit.Case, async: true

  alias Doppelgang.{
    Builder,
    BuildStudent,
    Card,
    Champion,
    DeckModel,
    Draft,
    Drafter,
    PickModel,
    Traits,
    Widen
  }

  alias Doppelgang.Agents.Student

  @pool ["Lightning Bolt", "Grizzly Bears", "Llanowar Elves", "Counterspell", "Divination"]

  test "a deck is built with its student and its judge, whatever its saved settings say" do
    pool = Enum.flat_map(@pool, &List.duplicate(Card.get(&1), 9))
    values = Map.new(@pool, &{&1, 1.5})
    off = [net_weight: 0.0, polish: 0]

    # A student that likes blue cards: the same pool makes another deck.
    names = BuildStudent.names()
    blue = Enum.find_index(names, &(&1 == "U"))
    fresh = Doppelgang.Net.unpack(BuildStudent.fresh())
    one = List.replace_at(List.duplicate(0.0, length(names)), blue, 1.0)
    keen = %{fresh | w1: [one | tl(fresh.w1)], w2: [6.0 | tl(fresh.w2)]}

    count = fn student ->
      deck = Builder.build(Builder.new(off, student: student), pool, values)
      Enum.count(deck, &(&1 in ["Counterspell", "Divination"]))
    end

    assert count.(keen) > count.(nil)

    # And a judge that hates red: it swaps cards out.
    k = length(DeckModel.names())
    burn = Enum.find_index(DeckModel.names(), &(&1 == "total burn"))
    zero = List.duplicate(0.0, k)

    judge =
      Widen.fresh(DeckModel.names(), 1)
      |> Map.merge(%{names: DeckModel.names(), u: List.replace_at(zero, burn, -5.0), play: 0.0})

    bolts = fn value ->
      off
      |> Builder.new(value: value)
      |> Builder.build(pool, %{values | "Lightning Bolt" => 3.0})
      |> Enum.count(&(&1 == "Lightning Bolt"))
    end

    assert bolts.(judge) < bolts.(nil)
  end

  test "a pick network counts even where it was once switched off" do
    cards = Enum.map(@pool, &Card.get/1)
    keys = PickModel.feature_keys(cards)
    table = PickModel.table(cards, keys, %{})

    net =
      PickModel.model(
        PickModel.init(length(cards), length(hd(table.rows)), dim: 8, hidden: 8),
        table,
        keys,
        false
      )

    opts = Drafter.draft_opts(%{0 => Drafter.heuristic([net_weight: 0.0], net)})
    assert opts[:seat_networks][0] == net
    assert opts[:seat_style][0].net_weight > 0
    assert Code.ensure_loaded?(Draft)
  end

  test "every kind of choice has a network, which knows as many inputs as it is given" do
    assert Champion.skilled(learn: false, student_weight: 0.0)[:student_weight] > 0

    s =
      Doppelgang.new([List.duplicate("Lightning Bolt", 40), List.duplicate("Grizzly Bears", 40)],
        seed: 2
      )

    view = Doppelgang.view(s, 0)

    for {_, net} <- Student.widen(%{}) do
      row = Student.features(view, :pass, true)
      assert length(row) == length(Student.names()) and length(row) == Doppelgang.Net.width(net)
      assert Enum.all?(row, &is_float/1)
      assert Doppelgang.Value.MLP.predict(net, row) == 0.5
    end

    rows = BuildStudent.rows(Enum.map(@pool, &Card.get/1), %{})
    assert Enum.all?(rows, fn {_, x} -> length(x) == length(BuildStudent.names()) end)
    assert length(Traits.vector(Card.get("Lightning Bolt"))) == length(Traits.names())
  end
end
