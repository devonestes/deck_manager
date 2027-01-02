defmodule Doppelgang.Agents.StudentTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.{Lessons, Student}
  alias Doppelgang.Value

  test "packs are sliced to the columns a model takes" do
    pack = Value.pack(for i <- 1..5, do: {[i, 2.0, 3.0, 4.0], rem(i, 2) == 0})
    assert Value.width(pack) == 4
    sliced = Value.slice(pack, 2)
    assert Value.width(sliced) == 2 and sliced.n == 5
    assert Value.slice(%{x: <<>>, y: <<>>, n: 0}, 2).n == 0
  end

  test "students are fitted per kind of choice from enough teacher rows" do
    rows =
      for i <- 1..500 do
        {:target, List.duplicate(rem(i, 7) / 7, 21), 0.4 + rem(i, 7) / 50}
      end ++ [{:discard, List.duplicate(0.0, 21), 0.5}]

    student = Student.train(rows, 400)
    assert Map.keys(student) == [:target]
    assert is_float(Doppelgang.Value.MLP.predict(student.target, List.duplicate(0.3, 21)))
  end

  test "without a student, or with teaching off, nothing changes" do
    assert Student.predict(%{}, :target, %{}, :pass, false) == nil
    refute Lessons.take?(%{turn: 1, next_id: 1, player: 0}, %{teach_rate: 0.0}, :target, 3)
  end

  test "what is only true of the games learned from is not learned" do
    # 60 games of 12 choices each: a game's rows share its looks, and how it ended has nothing to do with them.
    :rand.seed(:exsss, {1, 2, 3})
    width = length(Student.names())

    rows =
      for game <- 1..60,
          won = :rand.uniform(2) - 1.0,
          looks = for(_ <- 1..width, do: :rand.normal()),
          _ <- 1..12 do
        {:choice, Enum.map(looks, &(&1 + 0.05 * :rand.normal())), won, rem(game, 5) == 0}
      end

    start = %{choice: Student.widen(%{}).choice}
    assert Student.train(rows, 200, start) == start

    # A choice's own merit is learned, on games never seen too.
    real =
      for game <- 1..300, _ <- 1..12, x = :rand.uniform() do
        looks = [x | for(_ <- 2..width, do: 0.0)]
        {:choice, looks, if(:rand.uniform() < x, do: 1.0, else: 0.0), rem(game, 5) == 0}
      end

    held = Enum.filter(real, &elem(&1, 3))
    new = Student.train(real, 200, start)
    assert Student.loss(new.choice, held) < Student.loss(start.choice, held) - 0.01
  end
end
