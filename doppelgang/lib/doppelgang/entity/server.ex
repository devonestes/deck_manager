defmodule Doppelgang.Entity.Server do
  @moduledoc """
  Batches the network's calls from many games into one: a game's request waits a few
  milliseconds for others (or until `batch` have come) and they run as one compiled call, so
  the per-call cost of the compiled program is shared. Requests are `{:policy, positions}` and
  `{:belief, positions}`; the reply is the lists `Doppelgang.Entity.Net.predict/2` and
  `Doppelgang.Entity.Belief.predict/2` give. Not part of a supervision tree: whoever starts
  one (`start/2`) stops it (`stop/1`); a net whose server is gone is run directly.
  """

  use GenServer

  alias Doppelgang.Entity.{Belief, Net}

  @doc "Starts a server for `net`; returns the net with `server` set. Options: `batch:` (default 8), `wait:` ms (default 3)."
  def start(%Net{} = net, opts \\ []) do
    {:ok, pid} =
      GenServer.start(
        __MODULE__,
        {net, Keyword.get(opts, :batch, 8), Keyword.get(opts, :wait, 3)}
      )

    %{net | server: pid}
  end

  @doc "Stops the net's server."
  def stop(%Net{server: pid}) when is_pid(pid), do: GenServer.stop(pid)
  def stop(_), do: :ok

  @doc "Runs `kind` (`:policy` or `:belief`) on `positions` for `net`, through its server if it has a live one."
  def call(%Net{server: pid} = net, kind, positions) when is_pid(pid) do
    if Process.alive?(pid) do
      case GenServer.call(pid, {kind, positions}, 120_000) do
        {:ok, result} -> result
        {:error, e} -> raise e
      end
    else
      direct(net, kind, positions)
    end
  catch
    :exit, _ -> direct(net, kind, positions)
  end

  def call(net, kind, positions), do: direct(net, kind, positions)

  @doc false
  def direct(net, :policy, positions), do: Net.predict(net, positions)
  def direct(net, :belief, positions), do: Belief.predict(Net.device(:belief, net), positions)

  @impl true
  def init({net, batch, wait}),
    do: {:ok, %{net: net, batch: batch, wait: wait, queue: [], timer: nil}}

  @impl true
  def handle_call(request, from, state) do
    queue = [{from, request} | state.queue]
    state = %{state | queue: queue}

    cond do
      length(queue) >= state.batch ->
        {:noreply, flush(state)}

      state.timer == nil ->
        {:noreply, %{state | timer: Process.send_after(self(), :flush, state.wait)}}

      true ->
        {:noreply, state}
    end
  end

  @impl true
  def handle_info(:flush, state), do: {:noreply, flush(%{state | timer: nil})}
  def handle_info(_, state), do: {:noreply, state}

  defp flush(%{queue: []} = state), do: state

  defp flush(state) do
    if state.timer, do: Process.cancel_timer(state.timer)

    for {kind, group} <- Enum.group_by(Enum.reverse(state.queue), fn {_, {kind, _}} -> kind end) do
      all = Enum.flat_map(group, fn {_, {_, positions}} -> positions end)

      case run(state.net, kind, all) do
        {:ok, results} ->
          Enum.reduce(group, results, fn {from, {_, positions}}, rest ->
            {mine, rest} = Enum.split(rest, length(positions))
            GenServer.reply(from, {:ok, mine})
            rest
          end)

        {:error, e} ->
          for {from, _} <- group, do: GenServer.reply(from, {:error, e})
      end
    end

    %{state | queue: [], timer: nil}
  end

  defp run(net, kind, positions) do
    {:ok, direct(net, kind, positions)}
  rescue
    e -> {:error, e}
  end
end
