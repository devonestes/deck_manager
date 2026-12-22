defmodule Doppelgang.Table do
  @moduledoc "More steps for tests that play cards at a table, over `Doppelgang.Scenario`."

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Object, State}

  @doc "A game, at the first player's first main phase with nothing done: `{state, first, second}`."
  def table do
    {s, first, second} = start()
    {pass_until(s, at(1, :main1)), first, second}
  end

  @doc "One of each named permanent for `p`: `{ids, state}`."
  def put_all(s, p, names), do: Enum.map_reduce(names, s, &put(&2, p, &1))

  def in_graveyard(s, p, name) do
    card = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [card | &1.graveyard]})
    {card.id, %{s | next_id: s.next_id + 1}}
  end

  @doc "A card put on top of `p`'s library."
  def on_top(s, p, name) do
    card = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | library: [card | &1.library]})
    {card.id, %{s | next_id: s.next_id + 1}}
  end

  @doc "Lands enough for any spell: `n` of each colour."
  def rich(s, p, n \\ 3),
    do: Enum.reduce(~w(Plains Island Swamp Mountain Forest), s, &lands(&2, p, &1, n))

  def size(s, id) do
    o = State.permanent(s, id)
    {Characteristics.power(s, o), Characteristics.toughness(s, o)}
  end

  def has?(s, id, keyword), do: Characteristics.has?(s, State.permanent(s, id), keyword)

  def counters(s, id, kind), do: Map.get(State.permanent(s, id).counters, kind, 0)

  def mine(s, p, name),
    do: for(o <- s.battlefield, o.controller == p, o.card.name == name, do: o)

  def hand(s, p), do: for(o <- State.hand(s, p), do: o.card.name)

  @doc "Casts a card another way than for its mana cost, or with choices before its targets."
  def cast_with(s, id, method, choices \\ []) do
    s = act!(s, {:cast_with, id, method})
    choices |> Enum.reduce(s, &act!(&2, &1)) |> pay()
  end

  def cast_choosing(s, id, choices) do
    choices |> Enum.reduce(act!(s, {:cast, id}), &act!(&2, &1)) |> pay()
  end

  def activate(s, id, index, choices \\ []) do
    choices |> Enum.reduce(act!(s, {:activate, id, index}), &act!(&2, &1)) |> pay()
  end

  @doc "Takes the option `choose` gives each time something is asked, until the stack is empty."
  def finish(s, choose \\ &hd(&1.options)) do
    cond do
      s.pending != nil -> s |> act!(choose.(decision(s))) |> finish(choose)
      s.stack == [] -> s
      true -> s |> act!(:pass) |> finish(choose)
    end
  end
end
