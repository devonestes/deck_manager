defmodule Doppelgang.VintageW3Case do
  @moduledoc "Helpers for the tests of `priv/cards/vintage_w3.txt`, on top of `Doppelgang.Scenario`."

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Object, State}

  @doc "To a player's first main phase (turn 1 is the first player's, 2 the second's)."
  def main(s, turn \\ 1), do: pass_until(s, at(turn, :main1))

  @doc "A card in a zone of `p`'s, on top of the others there."
  def in_zone(s, p, zone, name, attrs \\ []) do
    object =
      struct!(Object, [id: s.next_id, card: Card.get(name), owner: p, controller: p] ++ attrs)

    s = State.update_player(s, p, &Map.update!(&1, zone, fn cards -> [object | cards] end))
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  def size(s, id) do
    o = State.permanent(s, id)
    {Characteristics.power(s, o), Characteristics.toughness(s, o)}
  end

  def has?(s, id, keyword), do: Characteristics.has?(s, State.permanent(s, id), keyword)
  def types(s, id), do: s |> Characteristics.types(State.permanent(s, id)) |> Enum.sort()
  def subtypes(s, id), do: s |> Characteristics.subtypes(State.permanent(s, id)) |> Enum.sort()

  @doc """
  The permanents with that name `p` controls (a token's may go on to say which of several of
  that name it is: "Insect 1/1").
  """
  def mine(s, p, name) do
    for o <- s.battlefield,
        o.controller == p,
        o.card.name == name or (o.token and String.starts_with?(o.card.name, name <> " ")),
        do: o
  end

  def names(s, p, zone), do: s |> State.player(p) |> Map.fetch!(zone) |> Enum.map(& &1.card.name)

  @doc "Activates an ability with these targets and pays for it."
  def activate(s, id, index, targets \\ []) do
    s = act!(s, {:activate, id, index})
    s = Enum.reduce(targets, s, &act!(&2, {:target, &1}))
    pay(s)
  end

  @doc """
  Until the stack is empty, both pass; asked to choose, `choose` gives the option (from the
  decision), or by default the first option.
  """
  def settle(s, choose \\ &hd(&1.options)) do
    cond do
      s.result != nil -> s
      s.pending != nil -> s |> act!(choose.(decision(s))) |> settle(choose)
      s.stack == [] -> s
      true -> s |> act!(:pass) |> settle(choose)
    end
  end

  @doc "A chooser for `settle/2`: `answers` by the decision's kind, else the first option."
  def answers(answers), do: fn d -> Map.get(answers, d.kind, hd(d.options)) end

  @doc "The turn's end step, with its triggered abilities resolved."
  def end_step(s, choose \\ &hd(&1.options)),
    do:
      s
      |> pass_until(&(&1.step == :end and (&1.priority != nil or &1.pending != nil)))
      |> settle(choose)
end
