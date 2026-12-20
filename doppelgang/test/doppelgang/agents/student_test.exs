defmodule Doppelgang.Agents.StudentTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.Student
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
    refute Student.teach?(%{turn: 1, next_id: 1, player: 0}, %{teach_rate: 0.0}, 3)
  end
end
