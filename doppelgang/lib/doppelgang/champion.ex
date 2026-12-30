defmodule Doppelgang.Champion do
  @moduledoc """
  The best play agent the play loop (`Doppelgang.PlayLoop`) has found for an environment, saved
  in `priv/play_models/<env>_champion/`: its options (`params.etf`, exploration off) and its
  value network (`value.etf`), used to judge options, and, if it has one, the network that judges
  its opening hands (`hand_value.etf`, `Doppelgang.HandModel`) in decks without their own.
  """

  # How every trained bot plays, whatever the environment and deck: a part of the player like its
  # networks, not something a loop finds for one deck.
  @skills [learn: true, play_horizon: :their_turn, hand_value: true]

  @doc """
  Saved agent options as a trained bot plays them: with today's tactics and the skills every
  environment's bots have (all choices by the network, plays judged through the opponent's next turn).
  """
  def skilled(params) do
    params = params |> Doppelgang.Agents.Tactics.migrate() |> Keyword.merge(@skills)
    # The network that ranks options is never switched off.
    if (params[:student_weight] || 0) > 0,
      do: params,
      else: Keyword.put(params, :student_weight, 0.3)
  end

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
      |> skilled()

    value = Doppelgang.DeckNets.position(Path.join(dir, "value.etf"))
    nets = if Keyword.get(opts, :decks, true), do: Doppelgang.DeckNets.load(dir)

    hands = Path.join(dir, "hand_value.etf")

    hand =
      if File.exists?(hands),
        do: [hand_model: hands |> Doppelgang.HandModel.load() |> Doppelgang.HandModel.widen()],
        else: []

    Keyword.put(params, :perturb, 0.0) ++
      [consider_model: value] ++ hand ++ if(nets, do: [deck_nets: nets], else: [])
  end
end
