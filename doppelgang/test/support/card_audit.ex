defmodule Doppelgang.CardAudit do
  @moduledoc "Steps for the tests that hold the older cubes' cards against their official text."

  import Doppelgang.Scenario

  alias Doppelgang.State

  @doc "The permanent dies (or goes to another zone), whatever would stop it."
  def buried(s, id, zone \\ :graveyard),
    do: s |> State.leave_battlefield(State.permanent(s, id), zone) |> elem(1)

  @doc "The answer that goes along with what's offered: yes, or paying, or the first choice."
  def yes(d) do
    cond do
      :yes in d.options -> :yes
      d.kind == :pay_unless -> Enum.find(d.options, &(&1 != :decline))
      true -> hd(d.options)
    end
  end

  @doc "The answer that turns it down, or the first choice when there's no turning down."
  def no(d), do: Enum.find([:no, :decline, :done, :none], hd(d.options), &(&1 in d.options))

  def both_pass(s), do: s |> act!(:pass) |> act!(:pass)

  @doc "Passes until something is asked, or nothing is left on the stack."
  def settle(s), do: s |> act!(:pass) |> pass_until(&(&1.pending != nil or &1.stack == []))

  @doc "Declares `attackers`, nothing passed yet: their triggers are on the stack."
  def declared(s, attackers),
    do: attackers |> Enum.reduce(s, &act!(&2, {:attack, &1})) |> act!(:done)

  @doc "`pass_until/2`, answering what's asked on the way with `choose`."
  def play_until(s, stop?, choose \\ &hd(&1.options)) do
    cond do
      stop?.(s) -> s
      decision(s).kind in [:attack, :block] -> s |> act!(:done) |> play_until(stop?, choose)
      decision(s).kind == :priority -> s |> act!(:pass) |> play_until(stop?, choose)
      true -> s |> act!(choose.(decision(s))) |> play_until(stop?, choose)
    end
  end

  @doc "Whether `kind` is being asked."
  def asked?(s, kind), do: s.pending != nil and decision(s).kind == kind

  def permanent(id), do: {:target, {:permanent, id}}
  def player(p), do: {:target, {:player, p}}
  def damage(s, id), do: State.permanent(s, id).damage

  @doc "The names of what the options now are about, sorted."
  def offered(s) do
    names = names(s)
    Enum.sort(for o <- options(s), name = names[about(o)], do: name)
  end

  @doc "Takes the option about the card or permanent with that name."
  def pick(s, name) do
    names = names(s)

    case Enum.find(options(s), &(names[about(&1)] == name)) do
      nil -> raise "nothing about #{name} in #{inspect(decision(s))}"
      option -> act!(s, option)
    end
  end

  @doc "Whether any option is about the object `id`."
  def about?(s, id), do: Enum.any?(options(s), &(about(&1) == id))

  # The id in an option: the last whole number of it.
  defp about({_, {_, id}}) when is_integer(id), do: id
  defp about({_, id}) when is_integer(id), do: id
  defp about({kind, id, _}) when is_atom(kind) and is_integer(id), do: id
  defp about(id) when is_integer(id), do: id
  defp about({_, [id]}), do: id
  defp about({:keep, _, id}), do: id
  defp about(_), do: nil

  defp names(s) do
    zones = for {_, p} <- s.players, z <- [:hand, :library, :graveyard, :exile], do: Map.get(p, z)

    Map.new(
      List.flatten([s.battlefield, s.stack | zones]),
      &{&1.id, &1.card.name}
    )
  end
end
