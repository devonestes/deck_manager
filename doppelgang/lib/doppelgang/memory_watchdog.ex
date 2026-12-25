defmodule Doppelgang.MemoryWatchdog do
  @moduledoc """
  Keeps one VM from eating the machine. A process samples `:erlang.memory/1` (total, binary, ets)
  every `:watchdog_ms` (250). Over the limit (`:memory_limit_mb` in the `:doppelgang` env, default
  10240: a whole training turn needs 3 to 4 GB) it finds the processes holding the most memory
  (heap, refc binaries, and the ETS tables they own), kills the games responsible (those `Doppelgang.GameGuard.run/2` registered, and
  processes linked to them) and records each as a `:memory` crash with its seed, decks and agents
  (`Doppelgang.CrashLog`). If memory stays over the limit after that, it writes a crash note and
  stops the VM (`System.stop/1`, then `System.halt/1` if that hangs), so the cycle driver can
  resume instead of the machine swapping.

  `ensure_started/0` starts it once per VM, unlinked; `Doppelgang.GameGuard.run/2` does so itself.
  """

  alias Doppelgang.CrashLog

  @table :doppelgang_games

  def limit_mb, do: Application.get_env(:doppelgang, :memory_limit_mb, 10_240)

  @doc "Starts the watchdog if it isn't running; returns its pid (another caller's, if that one won)."
  def ensure_started do
    case Process.whereis(__MODULE__) do
      nil -> spawn(&init/0)
      _ -> :ok
    end

    wait_table()
    Process.whereis(__MODULE__)
  end

  @doc false
  def table do
    case :ets.whereis(@table) do
      :undefined ->
        ensure_started()
        @table

      _ ->
        @table
    end
  end

  # Until the running watchdog has made its table; one that died before that is replaced.
  defp wait_table do
    cond do
      :ets.whereis(@table) != :undefined ->
        @table

      Process.whereis(__MODULE__) == nil ->
        spawn(&init/0)
        Process.sleep(5)
        wait_table()

      true ->
        Process.sleep(5)
        wait_table()
    end
  end

  # Several callers can start one at the same moment. Only the process that gets the name makes
  # the table, and it owns it; the others end without touching it. (When the table came first, a
  # loser could own it and take it down with it, and every game then waited for it for ever.)
  defp init do
    if claim_name() do
      # Owned here, so the games' registrations outlive any one game.
      :ets.new(@table, [:named_table, :public, :set])
      loop(0)
    end
  end

  defp claim_name do
    Process.register(self(), __MODULE__)
  rescue
    ArgumentError -> false
  end

  defp loop(strikes) do
    Process.sleep(Application.get_env(:doppelgang, :watchdog_ms, 250))
    loop(check(strikes))
  end

  @doc false
  def used_mb do
    div(:erlang.memory(:total), 1_048_576)
  end

  @doc false
  def check(strikes, limit \\ limit_mb()) do
    if used_mb() <= limit do
      0
    else
      relieve()
      # Freed binaries and tables count once the processes are gone.
      Process.sleep(200)

      cond do
        used_mb() <= limit -> 0
        strikes >= 8 -> give_up(limit)
        true -> strikes + 1
      end
    end
  end

  # Kills the registered games holding the most (and what is linked to them); how many.
  defp relieve do
    games = :ets.tab2list(@table)
    by_pid = Map.new(games, fn {pid, context} -> {pid, context} end)
    owned = ets_by_owner()

    games
    |> Enum.map(fn {pid, _} -> {pid, held(pid, owned) + linked_held(pid, owned)} end)
    |> Enum.sort_by(&elem(&1, 1), :desc)
    |> Enum.take(3)
    |> Enum.reject(fn {_, held} -> held == 0 end)
    |> Enum.map(fn {pid, _} ->
      # Record first, so the case is on disk before the game is reported dead.
      CrashLog.record(:memory, nil, [], Map.put(by_pid[pid], :where, :memory_watchdog))
      for linked <- linked(pid), do: Process.exit(linked, :kill)
      Process.exit(pid, :kill)
      :ets.delete(@table, pid)
    end)
    |> length()
  end

  defp linked(pid) do
    case Process.info(pid, :links) do
      {:links, links} -> Enum.filter(links, &(is_pid(&1) and &1 != self() and not system?(&1)))
      _ -> []
    end
  end

  defp system?(pid), do: pid == Process.whereis(:init) or pid == Process.group_leader()

  defp linked_held(pid, owned), do: Enum.sum(for l <- linked(pid), do: held(l, owned))

  defp held(pid, owned) do
    case Process.info(pid, [:memory, :binary]) do
      [memory: m, binary: b] ->
        m + Enum.reduce(b, 0, fn {_, size, _}, acc -> acc + size end) + Map.get(owned, pid, 0)

      _ ->
        0
    end
  end

  defp ets_by_owner do
    word = :erlang.system_info(:wordsize)

    Enum.reduce(:ets.all(), %{}, fn t, acc ->
      with owner when is_pid(owner) <- :ets.info(t, :owner),
           words when is_integer(words) <- :ets.info(t, :memory) do
        Map.update(acc, owner, words * word, &(&1 + words * word))
      else
        _ -> acc
      end
    end)
  end

  defp give_up(limit) do
    note = "VM memory #{used_mb()} MB stayed over the #{limit} MB limit; stopping the VM"

    dir = Application.get_env(:doppelgang, :crash_dir) || System.tmp_dir!()
    File.mkdir_p!(dir)

    File.write!(
      Path.join(dir, "memory-halt-#{System.os_time(:second)}.txt"),
      note <> "\n" <> inspect(:erlang.memory()) <> "\n"
    )

    IO.puts(:stderr, note)

    spawn(fn ->
      Process.sleep(10_000)
      System.halt(3)
    end)

    System.stop(3)
    0
  end

  @doc "Registers the calling game's process for the watchdog (`context`: what reproduces it)."
  def register(pid, context), do: :ets.insert(table(), {pid, context})

  @doc false
  def unregister(pid), do: :ets.delete(table(), pid)
end
