defmodule Doppelgang.Agents.Perturb do
  @moduledoc """
  Exploration by perturbing the agent's own judgement rather than by random moves.

  Where `Doppelgang.Agents.Consider` compares options by their value (the chance of winning
  that the value network gives after imagining the option), `perturb: size` (an agent option,
  default 0.0 = off) multiplies each option's value by its own factor in `1 - size .. 1 + size`
  before the comparison and the margin test. An option within `(1 - size) / (1 + size)` of the
  best (74% of it at 0.15) can then win; the second best often does when it is close, and a
  clearly worse option almost never. The factors come from `perturb_seed:` and the position
  (turn, next object id, option index), so the same game replays identically.

  Applies to the comparisons that carry scores: attack plans (the rules' attack, everything,
  nothing, one fewer, one more), blocks (with `replay_blocks:`), and casting or activating
  against passing (`consider:`'s plays). The rules agent's other choices (land, creature and
  removal spells, targets, mulligans, damage assignment) come from heuristics without
  scores and are not perturbed.
  """

  @doc """
  `scored` (`[{choice, value}]`) with every value multiplied by its factor; unchanged when
  `config.perturb` is 0. `salt` tells the comparisons within one position apart.
  """
  def scale(scored, %{perturb: size} = config, view, salt) when is_number(size) and size > 0 do
    seed = {config.perturb_seed, view.turn, view.next_id + salt}
    rng = :rand.seed_s(:exsss, {:erlang.phash2(seed, 268_435_456), view.turn, salt})

    {out, _} =
      Enum.map_reduce(scored, rng, fn {choice, value}, rng ->
        {u, rng} = :rand.uniform_s(rng)
        {{choice, value * (1 + size * (2 * u - 1))}, rng}
      end)

    out
  end

  def scale(scored, _config, _view, _salt), do: scored
end
