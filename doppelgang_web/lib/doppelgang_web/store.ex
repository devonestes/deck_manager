defmodule DoppelgangWeb.Store do
  @moduledoc """
  The one player's draft, deck and game, kept outside the pages so a reload (or a page
  crash) picks up where it was. Every change is also written to `.table_state` (git-ignored),
  so restarting the server keeps them too (`TABLE_STATE` names another file).
  """
  use Agent
  require Logger

  @default_path Path.expand("../../.table_state", __DIR__)

  # TABLE_STATE moves the file, e.g. for a second table on another PORT.
  defp path, do: System.get_env("TABLE_STATE", @default_path)

  def start_link(_), do: Agent.start_link(&load/0, name: __MODULE__)

  def get(key), do: Agent.get(__MODULE__, &Map.get(&1, key))
  def put(key, value), do: Agent.update(__MODULE__, &save(Map.put(&1, key, value)))
  def delete(key), do: Agent.update(__MODULE__, &save(Map.delete(&1, key)))

  defp load do
    with {:ok, binary} <- File.read(path()),
         %{} = state <- :erlang.binary_to_term(binary) do
      current(state)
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
    File.write!(path(), :erlang.term_to_binary(state, [:compressed]))
    state
  end
end
