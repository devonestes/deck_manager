defmodule Doppelgang.AdvantageTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{BuildStudent, DeckFit, WholeDeck}

  # Builds that stray from the student: each card in or out at random, whatever it says. `helps` is an input whose cards
  # make decks win.
  defp rows(pods, helps?) do
    width = length(BuildStudent.names())

    for pod <- pods, cards = for(_ <- 1..20, do: {:rand.uniform(), :rand.uniform() < 0.5}) do
      played = for {x, true} <- cards, do: x - 0.5
      luck = 0.3 * :rand.normal()
      rate = if helps?, do: Enum.sum(played) / 4 + luck / 3, else: luck
      weight = rate |> max(-1.0) |> min(1.0)
      for {x, in?} <- cards, do: {[x | List.duplicate(0.0, width - 1)], in?, pod, weight}
    end
    |> Enum.concat()
  end

  # A student sure that cards with much of the first input belong in the deck.
  defp sure do
    width = length(BuildStudent.names())

    rows =
      for i <- 1..2000, x = rem(i, 100) / 100, do: {[x | List.duplicate(0.0, width - 1)], x > 0.5}

    BuildStudent.train(rows, Enum.take(rows, 200),
      start: BuildStudent.fresh(),
      rate: 0.003,
      epochs: 30
    )
  end

  defp said(net, x),
    do:
      Doppelgang.Value.MLP.predict(net, [
        x | List.duplicate(0.0, length(BuildStudent.names()) - 1)
      ])

  test "random builds with random results leave a student as sure as it was; to imitate them would not" do
    :rand.seed(:exsss, {1, 2, 3})
    start = sure()
    assert said(start, 0.9) > 0.9 and said(start, 0.1) < 0.1
    {train, held} = {rows(1..500, false), rows(501..600, false)}

    now =
      case DeckFit.student(start, train, held, seed: 1) do
        {:ok, net, _} -> net
        {:skip, _} -> start
      end

    assert said(now, 0.9) > 0.85 and said(now, 0.1) < 0.15

    good = fn rows -> for {x, y, pod, w} <- rows, w > 0, do: {x, y, pod} end
    {:ok, imitated, _} = DeckFit.student(start, good.(train), good.(held), seed: 1)
    assert said(imitated, 0.9) < 0.7
  end

  test "what decks that won did more than those that lost is learned" do
    :rand.seed(:exsss, {4, 5, 6})
    {train, held} = {rows(1..600, true), rows(601..720, true)}
    fresh = BuildStudent.fresh()
    {:ok, now, _} = DeckFit.student(fresh, train, held, seed: 1)
    assert said(now, 0.95) > said(now, 0.05) + 0.02
  end

  test "a draft counts by how it went against the usual of its type" do
    drafts = [
      %{id: "a", rate: 0.8},
      %{id: "a", rate: 0.6},
      %{id: "b", rate: 0.3},
      %{id: "b", rate: 0.1}
    ]

    better = WholeDeck.advantage(drafts)
    assert_in_delta Enum.sum(Enum.map(drafts, better)), 0.0, 1.0e-9
    assert better.(hd(drafts)) > 0 and better.(List.last(drafts)) < 0
  end
end
