defmodule Doppelgang.SameArchitectureTest do
  @moduledoc """
  Every set and cube identifies, drafts, builds and plays the same way: its decks have the same
  networks reading the same things, and only what they learned differs. Packs are the one thing an
  environment has rules of its own for.
  """
  use ExUnit.Case, async: true

  alias Doppelgang.{Champion, DeckNets, DeckSet, Environment, TrainEnv, Value}

  # What a network reads and how big it is, not what it learned.
  defp shape(:value, net),
    do:
      {net.names, length(net.w1), length(net.mean) - Value.Archetype.size(net.archetype),
       Map.new(net.student, fn {piece, n} -> {piece, {length(n.mean), length(n.w1)}} end)}

  defp shape(:deck_value, net), do: {net.names, length(net.w1), length(net.mean)}
  defp shape(:card_value, net), do: {net.names, Enum.map(Tuple.to_list(net.params), &Nx.shape/1)}

  defp shape(:pick, net),
    do: {net.keys, net.params |> Map.delete(:e) |> Map.new(fn {k, t} -> {k, Nx.shape(t)} end)}

  # The networks that rank options are part of the position network.
  defp shape(:student, net), do: {length(net.mean), length(net.w1)}

  defp shape(:timing, net), do: {net.names, length(net.w1), length(hd(net.w1))}

  defp shape(:hand_value, net),
    do: for(n <- List.wrap(net.nets), do: {length(n.mean), length(n.w1)})

  defp dirs(env),
    do: [
      draft: TrainEnv.dir(env, :draft),
      build: TrainEnv.dir(env, :build),
      play: Champion.dir(env)
    ]

  # (It reads every deck of every environment: minutes beside other work.)
  @tag timeout: 1_800_000
  test "the decks of every environment have the same networks of the same shape" do
    shapes =
      for env <- Environment.all(), {stage, dir} <- dirs(env), id <- DeckSet.ids(dir) do
        entry = DeckNets.entry(DeckNets.dir(dir), id)

        for key <- DeckSet.networks(stage) do
          assert entry[key],
                 "#{env} #{stage}: #{id} has no #{key}; mix doppelgang.decks #{env} --fill"

          {{stage, key}, env, shape(key, entry[key])}
        end
      end

    for {network, found} <- shapes |> List.flatten() |> Enum.group_by(&elem(&1, 0)) do
      by_shape =
        Enum.group_by(found, &elem(&1, 2), &elem(&1, 1)) |> Map.values() |> Enum.map(&Enum.uniq/1)

      assert length(by_shape) == 1, "#{inspect(network)} differs between #{inspect(by_shape)}"
    end
  end
end
