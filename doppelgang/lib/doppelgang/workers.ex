defmodule Doppelgang.Workers do
  @moduledoc """
  How many games, drafts or decks a training plays at once when it isn't told (`--workers`): one for
  each core, so that it uses the whole machine. The VM has a scheduler for each core as it is; what
  leaves cores idle is too few workers. Run one training at a time, under `nice`.
  """

  def default, do: System.schedulers_online()

  @doc """
  `fun` of each of `items`, `workers` of them at once, in their order. For fits, which take long and must all work: what one
  raises is raised here. (What `fun` holds is copied for each: weights and rows as binaries aren't.)
  """
  def map(items, workers, fun) do
    items
    |> Task.async_stream(
      fn item ->
        try do
          {:ok, fun.(item)}
        rescue
          e -> {:raised, e, __STACKTRACE__}
        end
      end,
      max_concurrency: max(workers, 1),
      timeout: :infinity
    )
    |> Enum.map(fn
      {:ok, {:ok, x}} -> x
      {:ok, {:raised, e, trace}} -> reraise e, trace
    end)
  end
end
