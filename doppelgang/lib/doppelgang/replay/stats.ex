defmodule Doppelgang.Replay.Stats do
  @moduledoc """
  What a player does, turn by turn, as ratios that can be set side by side between top
  players (`Doppelgang.SeventeenLands.Replays`) and the engine (`Doppelgang.Replay.Trace`):
  both give a game's turn segments `{who, k, %{field => integer}}`.

  `collect/1` takes games `%{archetype:, won:, segments:}` and gives `%{archetype =>
  %{metric => {numerator, denominator}}}`, with `:all` for every game; `compare/3` sets two
  such tables side by side.

  Metrics, for the user's own turns `k` (own turn number) unless said otherwise:

    * `{:mana_use, k}`: mana spent over lands in play at the turn's end.
    * `{:creatures, k}`, `{:spells, k}`: creatures and other spells cast, per turn.
    * `:castable_held`: share of own turns from the second on that end with a spell in hand
      that the lands in play could pay for.
    * `:stranded_held`: share of own turns from the second on that end with a spell in hand
      that the mana left over could pay for (a spell not cast though it could have been, or
      an instant held for the opponent's turn).
    * `:attack_all`: creatures attacking over creatures in play at the turn's start (those
      alive at the end of the opponent's last turn), when there were some;
      `:attack_open`: the same when the opponent had no creature, `:attack_blocked`: when it had.
    * `:attack_any`: share of such turns with at least one attacker.
    * `:block_any`: when the opponent attacked and the user had creatures, the share of those
      turns it blocked with one; `:block_rate`: blockers over the smaller of attackers and
      creatures.
    * `:instants_own`, `:instants_theirs`: the user's instants and sorceries cast per own turn
      and per opponent's turn; `:instant_share_theirs`: the share of its instants cast on the
      opponent's turn.
    * `:holds_up`: share of opponent's turns (from the third) on which the user cast an
      instant.
    * `{:life_diff, k}`: own life minus the opponent's at the end of own turn `k` (as a mean).
    * `{:land_drop, k}`: share of own turns `k` (up to 6) with a land played.
  """

  @max_k 8

  @doc "The metric tables of `games`."
  def collect(games) do
    Enum.reduce(games, %{}, fn game, acc ->
      metrics = game_metrics(game.segments)

      Enum.reduce([game.archetype, :all], acc, fn arch, acc ->
        Map.update(acc, arch, metrics, &merge(&1, metrics))
      end)
    end)
  end

  defp merge(a, b), do: Map.merge(a, b, fn _, {n1, d1}, {n2, d2} -> {n1 + n2, d1 + d2} end)

  defp game_metrics(segments) do
    segments
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn {{who, k, f}, i}, acc ->
      prev = if i > 0, do: elem(Enum.at(segments, i - 1), 2)
      segment(acc, who, k, f, prev)
    end)
  end

  defp add(acc, key, n, d), do: merge(acc, %{key => {n, d}})

  defp segment(acc, :user, k, f, prev) do
    acc =
      if k <= @max_k do
        acc
        |> add({:mana_use, k}, min(f.mana_user, f.lands), max(f.lands, 1))
        |> add({:creatures, k}, f.creatures_cast, 1)
        |> add({:spells, k}, f.spells_cast, 1)
        |> add({:life_diff, k}, f.life - f.life_oppo, 1)
      else
        acc
      end

    acc = if k <= 6, do: add(acc, {:land_drop, k}, min(f.lands_played, 1), 1), else: acc

    acc =
      if k >= 2,
        do: add(acc, :castable_held, if(f.hand_castable > 0, do: 1, else: 0), 1),
        else: acc

    acc =
      if k >= 2,
        do: add(acc, :stranded_held, if(f.hand_stranded > 0, do: 1, else: 0), 1),
        else: acc

    acc = add(acc, :instants_own, f.is_cast, 1)
    attack(acc, f, prev)
  end

  defp segment(acc, :oppo, k, f, prev) do
    acc = add(acc, :instants_theirs, f.is_cast, 1)

    acc =
      if k >= 3,
        do: add(acc, :holds_up, if(f.instants_cast > 0, do: 1, else: 0), 1),
        else: acc

    acc = add(acc, :instants_all_theirs, f.instants_cast, 1)
    block(acc, f, prev)
  end

  defp attack(acc, _f, nil), do: acc

  defp attack(acc, f, prev) do
    mine = prev.creatures

    if mine > 0 do
      key = if prev.creatures_oppo == 0, do: :attack_open, else: :attack_blocked

      acc
      |> add(:attack_all, min(f.attacked, mine), mine)
      |> add(key, min(f.attacked, mine), mine)
      |> add(:attack_any, if(f.attacked > 0, do: 1, else: 0), 1)
    else
      acc
    end
  end

  defp block(acc, _f, nil), do: acc

  defp block(acc, f, prev) do
    mine = prev.creatures

    if f.attacked > 0 and mine > 0 do
      acc
      |> add(:block_any, if(f.blocking > 0, do: 1, else: 0), 1)
      |> add(:block_rate, min(f.blocking, min(mine, f.attacked)), min(mine, f.attacked))
    else
      acc
    end
  end

  @doc "A metric's value (numerator over denominator), nil if it never occurred."
  def rate({_n, 0}), do: nil
  def rate({n, d}), do: n / d
  def rate(nil), do: nil

  @doc """
  The metrics whose value differs most between tables `a` and `b` for `arch` (default `:all`):
  `[{metric, value_a, value_b, relative_difference, smaller_denominator}]`, largest difference
  first, among metrics with at least `min` (default 300) occurrences in both.
  """
  def compare(a, b, arch \\ :all, min \\ 300) do
    ma = Map.get(a, arch, %{})
    mb = Map.get(b, arch, %{})

    for {metric, {_, da} = x} <- ma,
        {_, db} = y = Map.get(mb, metric, {0, 0}),
        da >= min and db >= min,
        va = rate(x),
        vb = rate(y),
        scale = max(abs(va), abs(vb)),
        scale > 0.02 do
      {metric, va, vb, (vb - va) / scale, min(da, db)}
    end
    |> Enum.sort_by(&(-abs(elem(&1, 3))))
  end

  @doc "Metrics ordered for printing."
  def order(metric) when is_atom(metric), do: {1, Atom.to_string(metric), 0}
  def order({name, k}), do: {0, Atom.to_string(name), k}
end
