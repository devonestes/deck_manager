defmodule Doppelgang.GameGuard do
  @moduledoc """
  Runs one game (or any one unit of work) in its own process with a memory limit and a
  wall-clock limit, so a runaway game is killed and reported while the rest of the run goes on.

  The memory limit is the process's own heap (`max_heap_size`, kill on exceeding it), plus the
  large binaries it holds, which the heap limit doesn't count (checked every `@poll` ms). Limits
  come from `Application` env `:doppelgang`: `:game_heap_mb` (default 1024) and
  `:game_timeout_ms` (default 120_000), or the `heap_mb:` and `timeout:` options.
  """

  alias Doppelgang.MemoryWatchdog

  @poll 1_000
  @stopped_at {__MODULE__, :stopped_at}

  defmodule MemoryLimit do
    defexception message: "game over the memory limit"
  end

  @doc "The heap limit in megabytes."
  def heap_mb, do: Application.get_env(:doppelgang, :game_heap_mb, 1024)

  @doc "The default wall-clock limit in milliseconds."
  def timeout_ms, do: Application.get_env(:doppelgang, :game_timeout_ms, 120_000)

  @doc "Sets the heap limit (kill when exceeded) on the calling process."
  def limit_heap(mb \\ heap_mb()) do
    Process.flag(:max_heap_size, %{size: div(mb * 1_048_576, 8), kill: true, error_logger: false})
  end

  @doc """
  Raises `MemoryLimit` when the calling process holds more refc binaries than the limit (the
  heap limit doesn't count them). Games call it every few decisions.
  """
  def check_self do
    case Process.info(self(), :binary) do
      {:binary, list} ->
        if Enum.reduce(list, 0, fn {_, size, _}, acc -> acc + size end) > heap_mb() * 1_048_576,
          do: raise(MemoryLimit)

      _ ->
        :ok
    end
  end

  @doc """
  Runs `fun` in a fresh process: `{:ok, value}`, `:timeout`, `:memory` (the heap or binaries
  went over the limit, or the watchdog killed it) or `{:exit, reason}` (it raised or was killed some other way).
  """
  def run(fun, opts \\ []) do
    mb = Keyword.get(opts, :heap_mb, heap_mb())
    timeout = Keyword.get(opts, :timeout, timeout_ms())
    parent = self()
    ref = make_ref()
    Process.delete(@stopped_at)

    {pid, mref} =
      spawn_monitor(fn ->
        limit_heap(mb)
        send(parent, {ref, fun.()})
      end)

    MemoryWatchdog.register(pid, Keyword.get(opts, :context, %{}))

    try do
      wait(pid, mref, ref, mb * 1_048_576, System.monotonic_time(:millisecond) + timeout)
    after
      MemoryWatchdog.unregister(pid)
    end
  end

  defp wait(pid, mref, ref, bytes, deadline) do
    left = deadline - System.monotonic_time(:millisecond)

    if left <= 0 do
      stop(pid, mref)
      :timeout
    else
      receive do
        {^ref, value} ->
          Process.demonitor(mref, [:flush])
          {:ok, value}

        {:DOWN, ^mref, _, _, :killed} ->
          :memory

        {:DOWN, ^mref, _, _, {%MemoryLimit{}, _}} ->
          :memory

        {:DOWN, ^mref, _, _, reason} ->
          {:exit, reason}
      after
        min(left, @poll) ->
          if binaries(pid) > bytes do
            stop(pid, mref)
            :memory
          else
            wait(pid, mref, ref, bytes, deadline)
          end
      end
    end
  end

  @doc "The stack trace of the last `run/2` of this process as it was stopped, `[]` if it wasn't or is gone."
  def stopped_at, do: Process.get(@stopped_at, [])

  defp stop(pid, mref) do
    with {:current_stacktrace, stacktrace} <- Process.info(pid, :current_stacktrace),
         do: Process.put(@stopped_at, stacktrace)

    Process.exit(pid, :kill)
    Process.demonitor(mref, [:flush])
  end

  defp binaries(pid) do
    case Process.info(pid, :binary) do
      {:binary, list} -> Enum.reduce(list, 0, fn {_, size, _}, acc -> acc + size end)
      nil -> 0
    end
  end
end
