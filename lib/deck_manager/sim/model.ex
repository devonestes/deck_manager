defmodule DeckManager.Sim.Model do
  @moduledoc """
  The learned pick and deck models (`ml/serve.py`), run as a Python process
  behind a GenServer. Workers share one process; requests are small and fast
  next to the Forge games they feed, so serializing them costs little.

      {:ok, _} = Model.start_link()
      Model.picks([{pack, pool, pick_no}, ...])   # -> [card, ...]
      Model.builds([pool, ...])                   # -> [%{spells:, lands:, basics:, colors:}]

  Packs and pools are lists of `%Card{}`; results are cards from them.
  """

  use GenServer

  alias DeckManager.Sim.Cube

  @root Path.expand("../../..", __DIR__)
  @timeout 120_000

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "The model's pick from each `{pack, pool, pick_no}`, in one batch."
  def picks(seats) do
    req = %{
      op: "pick",
      seats:
        Enum.map(seats, fn {pack, pool, n} ->
          %{pack: names(pack), pool: names(pool), pick_no: n}
        end)
    }

    %{"picks" => picks} = call(req)
    seats |> Enum.zip(picks) |> Enum.map(fn {{pack, _, _}, i} -> Enum.at(pack, i) end)
  end

  @doc "A deck built by the model from each pool, shaped like `Deckbuilder.build/2`'s."
  def builds(pools) do
    %{"decks" => decks} = call(%{op: "build", pools: Enum.map(pools, &names/1)})
    pools |> Enum.zip(decks) |> Enum.map(fn {pool, d} -> deck(pool, d) end)
  end

  defp names(cards), do: Enum.map(cards, & &1.name)

  # Turn chosen names back into the pool's cards (one per copy chosen).
  defp deck(pool, %{"cards" => chosen, "basics" => basics}) do
    {cards, _} =
      Enum.reduce(chosen, {[], pool}, fn name, {acc, left} ->
        card = Enum.find(left, &(&1.name == name))
        {[card | acc], List.delete(left, card)}
      end)

    {lands, spells} = cards |> Enum.reverse() |> Enum.split_with(&Cube.land?/1)
    colors = spells |> Enum.flat_map(&Cube.colors/1) |> Enum.uniq()

    %{
      colors: Enum.filter(~w(W U B R G), &(&1 in colors)),
      spells: spells,
      lands: lands,
      basics: basics
    }
  end

  defp call(req) do
    case GenServer.call(__MODULE__, {:call, Jason.encode!(req)}, @timeout) do
      %{"error" => error} -> raise "model server: #{error}"
      reply -> reply
    end
  end

  @impl true
  def init(opts) do
    uv = System.find_executable("uv") || raise "uv not found (brew install uv)"
    args = ["run", "--project", "ml", "python", "ml/serve.py"] ++ Keyword.get(opts, :args, [])

    port =
      Port.open({:spawn_executable, uv}, [
        :binary,
        :exit_status,
        {:line, 16_000_000},
        {:args, args},
        {:cd, @root}
      ])

    {:ok, _} = read_line(port, "")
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
      {^port, {:exit_status, status}} -> raise "model server exited with #{status}"
    after
      @timeout -> raise "model server timed out"
    end
  end
end
