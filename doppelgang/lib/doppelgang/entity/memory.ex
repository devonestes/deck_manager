defmodule Doppelgang.Entity.Memory do
  @moduledoc """
  What a player has noticed about the opponent over the game, from public information only:
  how many spells they have cast, whether they cast anything on their last turns, and how much
  mana they left untapped at the end of those turns (a sign of a held instant or flash
  creature). `update/2` is given each view the player gets; `vector/2` is the numbers the
  belief network reads (`size/0`).
  """

  alias Doppelgang.Card

  @size 8

  @doc "Width of `vector/2`."
  def size, do: @size

  @doc "An empty memory."
  def new,
    do: %{turn: nil, cast: false, open: 0, past: [], spells: 0, seen: MapSet.new(), last_cast: 0}

  @doc "The memory after seeing `view`."
  def update(mem, view) do
    me = view.player
    opp = Enum.find(view.order, &(&1 != me))

    open =
      Enum.count(view.battlefield, fn o ->
        o.controller == opp and not o.tapped and
          Enum.any?(o.card.abilities, &(&1[:kind] == :mana))
      end)

    fresh =
      for o <- view.stack,
          o.controller == opp,
          o.ability == nil,
          not MapSet.member?(mem.seen, o.id),
          do: o.id

    mem = %{
      mem
      | spells: mem.spells + length(fresh),
        seen: Enum.reduce(fresh, mem.seen, &MapSet.put(&2, &1))
    }

    cond do
      view.active != opp ->
        # On my own turn: close the opponent's last turn, if one was being tracked.
        close(mem)

      mem.turn != view.turn ->
        mem = close(mem)
        %{mem | turn: view.turn, cast: fresh != [], open: open}

      true ->
        %{mem | cast: mem.cast or fresh != [], open: open}
    end
    |> then(fn m ->
      if fresh != [], do: %{m | last_cast: view.turn}, else: m
    end)
  end

  defp close(%{turn: nil} = mem), do: mem

  defp close(mem),
    do: %{
      mem
      | turn: nil,
        past: Enum.take([{mem.cast, mem.open} | mem.past], 3),
        cast: false,
        open: 0
    }

  @doc "The belief network's history numbers (`size/0`)."
  def vector(mem, view) do
    me = view.player
    opp = Enum.find(view.order, &(&1 != me))
    past = mem.past
    n = max(length(past), 1)
    held = Enum.count(past, fn {cast, open} -> not cast and open >= 2 end)
    lands = Enum.count(view.battlefield, &(&1.controller == opp and Card.land?(&1.card)))
    hand = view.players[opp].hand

    [
      Enum.sum(for {_, o} <- past, do: o) / n / 5,
      held / 3,
      if(match?([{true, _} | _], past), do: 1.0, else: 0.0),
      min(mem.spells / 10, 2.0),
      min((view.turn - mem.last_cast) / 10, 2.0),
      min(lands / 8, 2.0),
      min(hand / 7, 2.0),
      min(hand / (view.turn / 2 + 7), 2.0)
    ]
  end
end
