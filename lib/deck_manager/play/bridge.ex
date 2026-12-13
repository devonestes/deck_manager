defmodule DeckManager.Play.Bridge do
  @moduledoc """
  One Forge harness JVM (`forge_harness/run.sh`) behind a GenServer: JSON
  requests in, one JSON reply each. Forge is only the rules engine here; the
  game loop and every decision live in `DeckManager.Play.Game` and the player
  processes.

  Starting a bridge loads Forge's card database (~10 s), so a bridge is kept
  for many games. A request that gets no reply within its timeout kills the
  JVM and stops the bridge, so a hung game never blocks a run: the caller
  gets an exit and starts a fresh bridge.
  """

  use GenServer

  @root Path.expand("../../..", __DIR__)
  @start_timeout 180_000
  @timeout 60_000

  @doc "Options: `:script` (default `forge_harness/run.sh`), `:log` (Forge's stderr), `:env`."
  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts)

  @doc "Send `req` (a map) and return the decoded reply."
  def request(bridge, req, timeout \\ @timeout) do
    GenServer.call(bridge, {:request, Jason.encode!(req), timeout}, timeout + 5_000)
  end

  def stop(bridge), do: GenServer.stop(bridge, :normal, 15_000)

  @impl true
  def init(opts) do
    script = Keyword.get(opts, :script, Path.join(@root, "forge_harness/run.sh"))
    # Forge logs a lot on stderr; keep it out of the console.
    log = Keyword.get(opts, :log, Path.join(@root, "forge_harness/.forge-home/bridge.log"))
    File.mkdir_p!(Path.dirname(log))
    env = for {k, v} <- Keyword.get(opts, :env, []), do: {to_charlist(k), to_charlist(v)}

    port =
      Port.open({:spawn_executable, "/bin/sh"}, [
        :binary,
        :exit_status,
        {:line, 64_000_000},
        {:args, ["-c", ~s(exec "$0" 2>>"$1"), script, log]},
        {:env, env},
        {:cd, @root}
      ])

    {:os_pid, os_pid} = Port.info(port, :os_pid)
    state = %{port: port, os_pid: os_pid}

    case read_line(port, "", @start_timeout) do
      {:ok, %{"ready" => true}} -> {:ok, state}
      other -> {:stop, {:harness_start, other}}
    end
  end

  @impl true
  def handle_call({:request, json, timeout}, _from, %{port: port} = state) do
    Port.command(port, json <> "\n")

    case read_line(port, "", timeout) do
      {:ok, reply} ->
        {:reply, reply, state}

      {:error, reason} ->
        kill(state)
        {:stop, {:harness, reason}, {:error, reason}, %{state | port: nil}}
    end
  end

  @impl true
  def handle_info({port, {:exit_status, status}}, %{port: port} = state),
    do: {:stop, {:harness_exited, status}, %{state | port: nil}}

  def handle_info(_msg, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, %{port: nil}), do: :ok

  def terminate(_reason, %{port: port} = state) do
    try do
      Port.command(port, ~s({"op":"quit"}\n))
      read_line(port, "", 5_000)
    rescue
      _ -> :ok
    end

    kill(state)
  end

  defp kill(%{os_pid: pid}) do
    System.cmd("kill", ["-9", to_string(pid)], stderr_to_stdout: true)
    :ok
  end

  defp read_line(port, acc, timeout) do
    receive do
      {^port, {:data, {:eol, chunk}}} -> {:ok, Jason.decode!(acc <> chunk)}
      {^port, {:data, {:noeol, chunk}}} -> read_line(port, acc <> chunk, timeout)
      {^port, {:exit_status, status}} -> {:error, {:exited, status}}
    after
      timeout -> {:error, :timeout}
    end
  end
end
