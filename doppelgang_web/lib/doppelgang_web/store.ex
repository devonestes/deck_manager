defmodule DoppelgangWeb.Store do
  @moduledoc """
  The one player's draft, deck and game, kept outside the pages so a reload (or a page
  crash) picks up where it was. Every change is also written to `.table_state` (git-ignored),
  so restarting the server keeps them too (`TABLE_STATE` names another file). The bot's networks are in it once, in a
  file beside it that is written only when they change: with every move they would make saving take seconds.
  """
  use Agent
  require Logger

  @default_path Path.expand("../../.table_state", __DIR__)

  # TABLE_STATE moves the file, e.g. for a second table on another PORT.
  defp path, do: System.get_env("TABLE_STATE", @default_path)

  def start_link(_), do: Agent.start_link(&load/0, name: __MODULE__)

  def get(key), do: Agent.get(__MODULE__, &Map.get(&1, key))
  # (However busy the laptop is: a page mustn't break because a file is slow.)
  def put(key, value), do: Agent.update(__MODULE__, &save(Map.put(&1, key, value)), :infinity)
  def delete(key), do: Agent.update(__MODULE__, &save(Map.delete(&1, key)), :infinity)

  defp load do
    with {:ok, binary} <- File.read(path()),
         %{} = state <- :erlang.binary_to_term(binary) do
      state |> with_networks(networks()) |> current()
    else
      _ -> %{}
    end
  rescue
    e ->
      Logger.warning("couldn't read #{path()}, starting afresh: #{Exception.message(e)}")
      %{}
  end

  @doc """
  What was saved by an older version, with the fields its structs have now: a game in progress
  goes on after the engine has changed.
  """
  def current(%module{} = struct) do
    fields = struct |> Map.from_struct() |> Map.new(fn {k, v} -> {k, current(v)} end)

    if Code.ensure_loaded?(module) and function_exported?(module, :__struct__, 0),
      do: struct(module, fields),
      else: struct
  end

  def current(%{} = map), do: Map.new(map, fn {k, v} -> {current(k), current(v)} end)
  def current([head | tail]), do: [current(head) | current(tail)]

  def current(tuple) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> current() |> List.to_tuple()

  def current(term), do: term

  defp save(state) do
    {light, networks} = without_networks(state, %{})
    names = networks |> Map.keys() |> Enum.sort()

    if names != [] and names != Process.get(:networks_saved) do
      File.write!(networks_path(), :erlang.term_to_binary(networks, compressed: 1))
      Process.put(:networks_saved, names)
    end

    File.write!(path(), :erlang.term_to_binary(light, compressed: 1))
    state
  end

  defp networks_path, do: path() <> ".networks"

  defp networks do
    with {:ok, binary} <- File.read(networks_path()),
         do: :erlang.binary_to_term(binary),
         else: (_ -> %{})
  end

  # The options of a bot that are networks: each is kept once, and its name is left in its place.
  @networks [:consider_model, :hand_model]

  @doc "`term` with a name in place of each network in it, and those networks by name, added to `found`."
  def without_networks(%Doppelgang.State{} = state, found), do: {state, found}

  def without_networks(%{} = map, found) do
    # (A struct as well: a game, a draft.)
    map
    |> Map.to_list()
    |> Enum.reduce({map, found}, fn {k, v}, {map, found} ->
      {v, found} = named(k, v, found)
      {Map.put(map, k, v), found}
    end)
  end

  def without_networks({k, v}, found) when k in @networks do
    {v, found} = named(k, v, found)
    {{k, v}, found}
  end

  def without_networks(tuple, found) when is_tuple(tuple) do
    {list, found} = tuple |> Tuple.to_list() |> Enum.map_reduce(found, &without_networks/2)
    {List.to_tuple(list), found}
  end

  def without_networks([head | tail], found) do
    {head, found} = without_networks(head, found)
    {tail, found} = without_networks(tail, found)
    {[head | tail], found}
  end

  def without_networks(term, found), do: {term, found}

  defp named(k, %{} = network, found) when k in @networks do
    name = :erlang.phash2(network, 4_294_967_296)
    {{:network, name}, Map.put(found, name, network)}
  end

  defp named(_k, v, found), do: without_networks(v, found)

  @doc "`without_networks/2` undone."
  def with_networks(%Doppelgang.State{} = state, _networks), do: state
  def with_networks({:network, name}, networks) when is_integer(name), do: networks[name]

  def with_networks(%{} = map, networks),
    do:
      map
      |> Map.to_list()
      |> Enum.reduce(map, fn {k, v}, map -> Map.put(map, k, with_networks(v, networks)) end)

  def with_networks(tuple, networks) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> with_networks(networks) |> List.to_tuple()

  def with_networks([head | tail], networks),
    do: [with_networks(head, networks) | with_networks(tail, networks)]

  def with_networks(term, _networks), do: term
end
