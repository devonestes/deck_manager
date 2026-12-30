defmodule Doppelgang.Replay.Imitation do
  @moduledoc """
  Models of what top players do at three decisions, learned from 17Lands' replay data
  (`Doppelgang.SeventeenLands.Replays`) and conditioned on the deck's archetype
  (`Doppelgang.PlayModel.archetype/2`), from features the engine can compute as well:

    * `:attack`: the share of the creatures that could attack that attack, from the turn,
      the creatures on each side, both life totals, the opponent's hand and the lands.
    * `:spend`: the share of the lands' mana spent in the turn, from the turn, the lands, how
      many spells in hand the lands could pay for, and the boards and life totals.
    * `:hold`: the chance of casting an instant on the opponent's turn, with an instant in
      hand that the lands could pay for, from the same.

  Each is a `Doppelgang.Value.MLP` on the features and the archetype's one-hot (its target is
  a share or a 0/1, fitted by cross-entropy). `predict/4` answers with a number from a
  `model`; `rows/1` builds the training rows from games.

  What the data cannot say is what the player could have done instead; the models give
  how often, not whether it was right, and the agent (`imitate:` in `Doppelgang.Agents.Rules`)
  uses them as a guide where its own rules have no strong preference.

  Data from 17lands.com, CC BY 4.0.
  """

  alias Doppelgang.Value.MLP

  @archetypes 20
  @kinds [:attack, :spend, :hold]

  @doc "The decisions modelled."
  def kinds, do: @kinds

  @doc """
  The feature vector for a decision of `kind` for a deck of `archetype` (nil for none), from
  `ctx`, a map of the state: `:k` (own turn number), `:lands`, `:life`, `:life_oppo`,
  `:creatures`, `:creatures_oppo`, `:hand_oppo`, and for `:attack` `:available` (creatures that could
  attack) and `:hand`, for `:spend` `:castable` (spells in hand the lands could pay for) and
  `:hand`, for `:hold` `:instants` (castable instants in hand), `:spare` (lands not spent).
  """
  def features(kind, archetype, ctx), do: one_hot(archetype) ++ base(kind, ctx)

  defp one_hot(archetype),
    do:
      for(
        i <- 0..@archetypes,
        do: if(i == archetype || (archetype == nil && i == @archetypes), do: 1.0, else: 0.0)
      )

  defp c(x, hi), do: x |> min(hi) |> max(0) |> Kernel.*(1.0)

  defp base(:attack, x) do
    [
      c(x.k, 12),
      c(x.available, 8),
      c(x.creatures_oppo, 8),
      c(x.life, 30),
      c(x.life_oppo, 30),
      c(x.hand_oppo, 8),
      c(x.lands, 10),
      c(x.hand, 8),
      c(x.available - x.creatures_oppo, 8)
    ]
  end

  defp base(:spend, x) do
    [
      c(x.k, 12),
      c(x.lands, 10),
      c(x.castable, 6),
      c(x.hand, 8),
      c(x.creatures, 8),
      c(x.creatures_oppo, 8),
      c(x.life, 30),
      c(x.life_oppo, 30),
      c(x.hand_oppo, 8)
    ]
  end

  defp base(:hold, x) do
    [
      c(x.k, 12),
      c(x.lands, 10),
      c(x.spare, 10),
      c(x.instants, 4),
      c(x.creatures, 8),
      c(x.creatures_oppo, 8),
      c(x.life, 30),
      c(x.life_oppo, 30),
      c(x.hand_oppo, 8)
    ]
  end

  @doc """
  The training rows of games `%{archetype:, segments:}`: `%{kind => [{features, target}]}`.
  """
  def rows(games) do
    Enum.reduce(games, %{attack: [], spend: [], hold: []}, fn game, acc ->
      segments = game.segments

      segments
      |> Enum.with_index()
      |> Enum.reduce(acc, fn {{who, _, _} = seg, i}, acc ->
        prev = if i > 0, do: elem(Enum.at(segments, i - 1), 2)

        if who == :user,
          do: collect(acc, game.archetype, seg, Enum.at(segments, i + 1), prev),
          else: acc
      end)
    end)
  end

  defp collect(acc, archetype, {:user, k, f}, next, prev) do
    casts = f.creatures_cast + f.spells_cast + f.is_cast
    acc = add_attack(acc, archetype, k, f, casts, prev)

    acc =
      if f.hand_castable + casts > 0 do
        ctx = %{
          k: k,
          lands: f.lands,
          castable: f.hand_castable + casts,
          hand: f.hand + casts,
          creatures: f.creatures - f.creatures_cast,
          creatures_oppo: f.creatures_oppo,
          life: f.life,
          life_oppo: f.life_oppo,
          hand_oppo: f.hand_oppo
        }

        target = min(f.mana_user / max(f.lands, 1), 1.0)
        %{acc | spend: [{features(:spend, archetype, ctx), target} | acc.spend]}
      else
        acc
      end

    add_hold(acc, archetype, k, f, next)
  end

  defp add_attack(acc, _archetype, _k, _f, _casts, nil), do: acc

  defp add_attack(acc, archetype, k, f, casts, prev) do
    if prev.creatures > 0 do
      ctx = %{
        k: k,
        available: prev.creatures,
        creatures_oppo: prev.creatures_oppo,
        life: prev.life,
        life_oppo: prev.life_oppo,
        hand_oppo: prev.hand_oppo,
        lands: f.lands,
        hand: f.hand + casts
      }

      target = min(f.attacked / prev.creatures, 1.0)
      %{acc | attack: [{features(:attack, archetype, ctx), target} | acc.attack]}
    else
      acc
    end
  end

  defp add_hold(acc, archetype, k, f, {:oppo, _, g}) do
    if f.hand_instants > 0 do
      ctx = %{
        k: k,
        lands: f.lands,
        spare: max(f.lands - f.mana_user, 0),
        instants: f.hand_instants,
        creatures: f.creatures,
        creatures_oppo: f.creatures_oppo,
        life: f.life,
        life_oppo: f.life_oppo,
        hand_oppo: f.hand_oppo
      }

      target = if g.instants_cast > 0, do: 1.0, else: 0.0
      %{acc | hold: [{features(:hold, archetype, ctx), target} | acc.hold]}
    else
      acc
    end
  end

  defp add_hold(acc, _archetype, _k, _f, _next), do: acc

  @doc """
  Fits a model from `rows/1`'s output: `%{set:, nets: %{kind => MLP}}` (`set:` an option). Options as `MLP.fit/3` (`epochs:`
  default 12, `hidden:` default 24) and `max_rows:` per kind (default 600,000).
  """
  def train(rows, opts \\ []) do
    max_rows = Keyword.get(opts, :max_rows, 600_000)
    {set, opts} = Keyword.pop(opts, :set)
    opts = Keyword.drop(opts, [:max_rows])

    nets =
      Map.new(@kinds, fn kind ->
        sample = rows[kind] |> Enum.shuffle() |> Enum.take(max_rows)
        x = sample |> Enum.map(&elem(&1, 0)) |> Nx.tensor(type: :f32)
        y = sample |> Enum.map(&elem(&1, 1)) |> Nx.tensor(type: :f32)
        fit = MLP.fit(x, y, Keyword.merge([epochs: 12, hidden: 24, rate: 0.003], opts))
        {kind, fit}
      end)

    %{set: set, nets: nets}
  end

  @doc "The model's answer for a decision of `kind` (a number in 0..1): see `features/3`."
  def predict(model, kind, archetype, ctx) do
    MLP.predict(Map.fetch!(model.nets, kind), features(kind, archetype, ctx))
  end

  @doc "Saves a model to `path`."
  def save(model, path) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, :erlang.term_to_binary(model))
    path
  end

  @doc "A model from its file or already loaded; a file is read once and kept."
  def load(%{nets: _} = model), do: model

  def load(path) when is_binary(path) do
    case :persistent_term.get({__MODULE__, path}, nil) do
      nil ->
        model = path |> File.read!() |> :erlang.binary_to_term()
        :persistent_term.put({__MODULE__, path}, model)
        model

      model ->
        model
    end
  end
end
