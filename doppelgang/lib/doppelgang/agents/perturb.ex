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

  Mode `perturb_mode: :one` (the default) changes only ONE option's value: at a decision whose
  best and second best values are a relative gap `g` apart, it perturbs with probability
  `max(0, 1 - g / size)` (always on a tie, never when the best is `size` or more ahead), and
  then picks the option to change at random among those within `size` of the best and
  scales it by a factor in `1 - size .. 1 + size`. `perturb_mode: :all` is the older rule
  above, every option scaled. Counters of decisions and changed choices: `stats/0`.

  Applies to the comparisons that carry scores: attack plans (the rules' attack, everything,
  nothing, one fewer, one more), blocks (with `replay_blocks:`), and casting or activating
  against passing (`consider:`'s plays). The rules agent's other choices (land, creature and
  removal spells, targets, mulligans, damage assignment) come from heuristics without
  scores and are not perturbed.
  """

  @doc """
  `scored` (`[{choice, value}]`) with values perturbed as described above; unchanged when
  `config.perturb` is 0. `salt` tells the comparisons within one position apart.
  """
  def scale(scored, %{perturb: size} = config, view, salt)
      when is_number(size) and size > 0 and length(scored) > 1 do
    seed = {config.perturb_seed, view.turn, view.next_id + salt}
    rng = :rand.seed_s(:exsss, {:erlang.phash2(seed, 268_435_456), view.turn, salt})

    out =
      case Map.get(config, :perturb_mode, :one) do
        :all -> all(scored, size, rng)
        _ -> one(scored, size, rng)
      end

    count(scored, out)
    out
  end

  def scale(scored, _config, _view, _salt), do: scored

  defp all(scored, size, rng) do
    {out, _} =
      Enum.map_reduce(scored, rng, fn {choice, value}, rng ->
        {u, rng} = :rand.uniform_s(rng)
        {{choice, value * (1 + size * (2 * u - 1))}, rng}
      end)

    out
  end

  defp one(scored, size, rng) do
    values = scored |> Enum.map(&elem(&1, 1)) |> Enum.sort(:desc)
    [best, second | _] = values
    gap = if best > 0, do: (best - second) / best, else: 0.0
    {roll, rng} = :rand.uniform_s(rng)

    if roll < max(0.0, 1.0 - gap / size) do
      near =
        scored
        |> Enum.with_index()
        # (Costs can take the best below 0: it is always near itself.)
        |> Enum.filter(fn {{_, v}, _} -> v >= best - abs(best) * size end)
        |> Enum.map(&elem(&1, 1))

      {k, rng} = :rand.uniform_s(length(near), rng)
      {u, _} = :rand.uniform_s(rng)
      target = Enum.at(near, k - 1)

      scored
      |> Enum.with_index()
      |> Enum.map(fn {{c, v}, i} ->
        if i == target, do: {c, v * (1 + size * (2 * u - 1))}, else: {c, v}
      end)
    else
      scored
    end
  end

  # [decisions, perturbed decisions, decisions whose best option changed]
  defp count(before, after_) do
    c = counters()
    :counters.add(c, 1, 1)
    top = fn l -> l |> Enum.max_by(&elem(&1, 1)) |> elem(0) end

    if before != after_ do
      :counters.add(c, 2, 1)
      if top.(before) != top.(after_), do: :counters.add(c, 3, 1)
    end
  end

  defp counters do
    case :persistent_term.get({__MODULE__, :counters}, nil) do
      nil ->
        c = :counters.new(3, [:atomics])
        :persistent_term.put({__MODULE__, :counters}, c)
        c

      c ->
        c
    end
  end

  @doc "`%{decisions:, perturbed:, changed:}` counted since the last `reset_stats/0`."
  def stats do
    c = counters()

    %{
      decisions: :counters.get(c, 1),
      perturbed: :counters.get(c, 2),
      changed: :counters.get(c, 3)
    }
  end

  def reset_stats do
    c = counters()
    for i <- 1..3, do: :counters.put(c, i, 0)
    :ok
  end
end
