defmodule DeckManager.Play.Models do
  @moduledoc """
  The learned play models (`ml/play/serve.py`) as a Python process behind a
  GenServer, shared by every game in the VM. Started on first use.

      Models.mulligan([%{hand: [name, ...], deck: %{name => n}, on_play: true, mulligans: 0}])
      # -> [{true, 0.93}]
  """

  use GenServer

  @root Path.expand("../../..", __DIR__)
  @timeout 120_000

  @doc "For each hand, `{keep?, p}`: p is how likely a strong player is to keep it."
  def mulligan(hands) do
    %{"keep" => keep, "threshold" => t} = call(%{op: "mulligan", hands: hands})
    Enum.map(keep, &{&1 >= t, &1})
  end

  defp call(req) do
    ensure_started()

    case GenServer.call(__MODULE__, {:call, Jason.encode!(req)}, @timeout) do
      %{"error" => error} -> raise "play model server: #{error}"
      reply -> reply
    end
  end

  defp ensure_started do
    case GenServer.start(__MODULE__, [], name: __MODULE__) do
      {:ok, _} -> :ok
      {:error, {:already_started, _}} -> :ok
    end
  end

  @impl true
  def init(_opts) do
    uv = System.find_executable("uv") || raise "uv not found (brew install uv)"

    port =
      Port.open({:spawn_executable, uv}, [
        :binary,
        :exit_status,
        {:line, 16_000_000},
        {:args, ["run", "--project", "ml", "python", "ml/play/serve.py"]},
        {:cd, @root}
      ])

    {:ok, %{"ready" => true}} = read_line(port, "")
    {:ok, %{port: port}}
  end

  @impl true
  def handle_call({:call, json}, _from, %{port: port} = state) do
    Port.command(port, json <> "\n")
    {:ok, reply} = read_line(port, "")
    {:reply, reply, state}
  end

  defp read_line(port, acc) do
    receive do
      {^port, {:data, {:eol, chunk}}} -> {:ok, Jason.decode!(acc <> chunk)}
      {^port, {:data, {:noeol, chunk}}} -> read_line(port, acc <> chunk)
      {^port, {:exit_status, status}} -> raise "play model server exited with #{status}"
    after
      @timeout -> raise "play model server timed out"
    end
  end
end
