defmodule Doppelgang.Champion do
  @moduledoc """
  The best play agent the play loop (`Doppelgang.PlayLoop`) has found for an environment, saved
  in `priv/play_models/<env>_champion/`: its options (`params.etf`, exploration off) and its
  value network (`value.etf`), used to judge options, and, if it has one, the network that judges
  its opening hands (`hand_value.etf`, `Doppelgang.HandModel`) in decks without their own.
  """

  @doc "The champion's folder for `env`."
  def dir(env), do: Path.join([:code.priv_dir(:doppelgang), "play_models", "#{env}_champion"])

  @doc "Whether `env` has a champion."
  def exists?(env), do: File.exists?(Path.join(dir(env), "params.etf"))

  @doc """
  Options for `Doppelgang.Agents.Rules` that play like the champion saved in `dir` (by default
  `env`'s), with exploration off, and `deck_nets:` its per-deck nets (`Doppelgang.DeckNets`) when
  it has them, unless `decks: false`.
  """
  def opts(env, dir \\ nil, opts \\ []) do
    dir = dir || dir(env)

    params =
      Path.join(dir, "params.etf")
      |> File.read!()
      |> :erlang.binary_to_term()
      |> Doppelgang.Agents.Tactics.migrate()

    value = Doppelgang.Value.load(Path.join(dir, "value.etf"))
    nets = if Keyword.get(opts, :decks, true), do: Doppelgang.DeckNets.load(dir)

    hands = Path.join(dir, "hand_value.etf")

    hand =
      if File.exists?(hands), do: [hand_model: Doppelgang.HandModel.load(hands)], else: []

    Keyword.put(params, :perturb, 0.0) ++
      [consider_model: value] ++ hand ++ if(nets, do: [deck_nets: nets], else: [])
  end
end
