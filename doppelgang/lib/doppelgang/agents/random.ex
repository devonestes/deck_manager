defmodule Doppelgang.Agents.Random do
  @moduledoc "Picks uniformly among the legal options. `seed:` makes it repeatable."

  @behaviour Doppelgang.Agent

  @impl true
  def init(player, opts) do
    seed = Keyword.get_lazy(opts, :seed, fn -> :erlang.unique_integer([:positive]) end)
    :rand.seed_s(:exsss, {seed, player + 1, 7})
  end

  @impl true
  def choose(_view, %Doppelgang.Decision{options: options}, rng) do
    {i, rng} = :rand.uniform_s(length(options), rng)
    {Enum.at(options, i - 1), rng}
  end
end
