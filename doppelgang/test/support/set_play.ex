defmodule Doppelgang.SetPlay do
  @moduledoc """
  Playing out the cards of a set in tests: a table with mana for the first player, casting a card
  and answering what it asks, attacking and going on to later turns.
  """

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  @doc """
  `{state, me, them, ids}`: the first player with mana for anything and these permanents, and
  no cards in either hand.
  """
  def ready(names \\ [], n \\ 3) do
    {s, me, them} = table()
    s = Enum.reduce([me, them], s, &State.update_player(&2, &1, fn p -> %{p | hand: []} end))
    s = rich(s, me, n)
    {ids, s} = put_all(s, me, names)
    {s, me, them, ids}
  end

  def at_permanent(id), do: {:target, {:permanent, id}}
  def at_player(p), do: {:target, {:player, p}}

  @doc "Takes the `wanted` answers as they come up, saying yes to the rest and doing what it can."
  def choosing(s, wanted \\ []) do
    finish(s, fn d ->
      Enum.find(wanted, &(&1 in d.options)) ||
        if(:yes in d.options, do: :yes, else: something(d.options))
    end)
  end

  # The first thing to do rather than nothing.
  defp something(options),
    do:
      Enum.find(
        options,
        hd(options),
        &(&1 not in [:no, :done, :no_target, :decline, {:take, []}])
      )

  @doc "Gives `me` the card and casts it, answering as `choosing/2` does."
  def play(s, me, name, wanted \\ []) do
    {id, s} = give(s, me, name)
    s |> act!({:cast, id}) |> choosing(wanted)
  end

  @doc "On until `stop?` with nothing waiting, answering as `choosing/2` does."
  def onward(s, stop?, wanted \\ []) do
    cond do
      s.stack == [] and s.pending == nil and stop?.(s) ->
        s

      s.pending != nil ->
        d = decision(s)

        answer =
          Enum.find(wanted, &(&1 in d.options)) ||
            cond do
              :yes in d.options -> :yes
              d.kind in [:block, :attack] -> :done
              true -> something(d.options)
            end

        s |> act!(answer) |> onward(stop?, wanted)

      true ->
        s |> act!(:pass) |> onward(stop?, wanted)
    end
  end

  @doc "Attacks this turn with these, to the second main phase."
  def hit(s, attackers, wanted \\ []) do
    s
    |> pass_until(at(s.turn, :declare_attackers))
    |> attack(List.wrap(attackers))
    |> onward(&(&1.step == :main2), wanted)
  end

  @doc "To the first main phase of `me`'s next turn."
  def next_turn(s, me, wanted \\ []),
    do: onward(s, &(&1.turn > s.turn and &1.active == me and &1.step == :main1), wanted)

  @doc "Past this turn's end step, with what triggers there done."
  def to_end(s, wanted \\ []), do: onward(s, &(&1.turn > s.turn), wanted)

  @doc "On until this kind of thing is asked, answering what is wanted, or yes, or the first there is."
  def asked(s, kind, wanted \\ []) do
    d = decision(s)

    cond do
      d.kind == kind ->
        s

      d.kind == :priority ->
        s |> act!(:pass) |> asked(kind, wanted)

      true ->
        s
        |> act!(Enum.find(wanted ++ [:yes], hd(d.options), &(&1 in d.options)))
        |> asked(kind, wanted)
    end
  end

  @doc "What's asked of a spell or ability being cast or activated, until it's on the stack."
  def pay_with(s, wanted) do
    case s.pending do
      nil ->
        s

      _ ->
        d = decision(s)
        s |> act!(Enum.find(wanted, hd(d.options), &(&1 in d.options))) |> pay_with(wanted)
    end
  end

  @doc "`p`'s library, these cards and no others, the first on top."
  def library(s, p, names) do
    s = State.update_player(s, p, &%{&1 | library: [], known_top: 0})
    names |> Enum.reverse() |> Enum.reduce(s, fn name, s -> s |> on_top(p, name) |> elem(1) end)
  end

  def tokens(s, p, type),
    do: for(o <- s.battlefield, o.token, o.controller == p, type in o.card.subtypes, do: o)

  def in_yard(s, p, name),
    do: Enum.find_value(State.player(s, p).graveyard, &(&1.card.name == name && &1.id))

  def exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  def tapped(s, id), do: State.update_permanent(s, id, &%{&1 | tapped: true})

  def with_counters(s, id, kind, n),
    do: State.update_permanent(s, id, &%{&1 | counters: Map.put(&1.counters, kind, n)})

  @doc "The permanent `p` controls with this name, or nil."
  def mine_now(s, p, name), do: List.first(mine(s, p, name))
end
