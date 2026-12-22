defmodule Doppelgang.CardsInZones do
  @moduledoc "Test setup for cards in graveyards and libraries, and playing decisions out."

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, State}

  def main(s), do: pass_until(s, at(1, :main1))

  @doc "A card in `p`'s graveyard, `{id, state}`."
  def in_graveyard(s, p, name), do: in_zone(s, p, name, :graveyard, & &1)

  @doc "`p`'s library, from the top, `{ids, state}`."
  def library(s, p, names) do
    s = State.update_player(s, p, &%{&1 | library: []})

    names
    |> Enum.reverse()
    |> Enum.map_reduce(s, &in_zone(&2, p, &1, :library, fn c -> c end))
    |> then(fn {ids, s} -> {Enum.reverse(ids), s} end)
  end

  @doc "`p`'s hand, just these cards, `{ids, state}`."
  def hand(s, p, names),
    do: Enum.map_reduce(names, State.update_player(s, p, &%{&1 | hand: []}), &give(&2, p, &1))

  defp in_zone(s, p, name, zone, fun) do
    card = fun.(%Object{id: s.next_id, card: Card.get(name), owner: p, controller: p})
    s = State.update_player(s, p, &Map.update!(&1, zone, fn cards -> [card | cards] end))
    {card.id, %{s | next_id: s.next_id + 1}}
  end

  @doc "The names of the cards in a zone of `p`."
  def names(s, p, zone), do: for(o <- Map.fetch!(State.player(s, p), zone), do: o.card.name)

  def count(s, p, zone), do: length(Map.fetch!(State.player(s, p), zone))

  @doc "The permanents `p` controls with this name."
  def mine(s, p, name), do: for(o <- s.battlefield, o.controller == p, o.card.name == name, do: o)

  @doc "Activates an ability, chooses its targets and pays."
  def activate(s, id, index, targets \\ []) do
    s = act!(s, {:activate, id, index})
    s = Enum.reduce(targets, s, &act!(&2, {:target, &1}))
    pay(s)
  end

  @doc """
  Passes until the stack is empty, answering each decision on the way with `choose` (by
  default the first option).
  """
  def finish(s, choose \\ &hd(&1.options)) do
    cond do
      s.result != nil -> s
      s.pending != nil -> s |> act!(choose.(decision(s))) |> finish(choose)
      s.stack == [] -> s
      true -> s |> act!(:pass) |> finish(choose)
    end
  end

  @doc "Choices by the kind of decision, `{kind, option}` or `{kind, fun}`, else the first option."
  def choices(list) do
    fn d ->
      case List.keyfind(list, d.kind, 0) do
        nil -> hd(d.options)
        {_, fun} when is_function(fun) -> fun.(d)
        {_, option} -> option
      end
    end
  end
end
