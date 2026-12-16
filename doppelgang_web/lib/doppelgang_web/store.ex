defmodule DoppelgangWeb.Store do
  @moduledoc """
  The one player's draft, deck and game, kept outside the pages so a reload (or a page
  crash) picks up where it was.
  """
  use Agent

  def start_link(_), do: Agent.start_link(fn -> %{} end, name: __MODULE__)

  def get(key), do: Agent.get(__MODULE__, &Map.get(&1, key))
  def put(key, value), do: Agent.update(__MODULE__, &Map.put(&1, key, value))
  def delete(key), do: Agent.update(__MODULE__, &Map.delete(&1, key))
end
