defmodule Doppelgang.ArchetypeLean do
  @moduledoc """
  How an archetype set (`Doppelgang.ArchetypeModel`, the identification stage's champion)
  leans a drafter or a deck builder, for any environment: no network of its own, only the set's
  card fits.

  A `table/2` holds, for the cards of an environment, each card's fit to every archetype
  (`ArchetypeModel.fits/2`), the log of that fit over the archetype's prior (its lift, within
  +-2) and each archetype's strength (`strength/1`: its decks' shrunk win rate against the
  field, less the average).

  A `spec/2` (a table and options) gives `bonus_fn/2`, `fn card_name -> points end` for a
  pool, to add to a card's rating:

    * `lean`: the card's lift under the archetype the pool is heading for (the pool's mixture:
      the prior times `exp(summed lifts / 3)`), or under the fixed archetype `force`;
    * `strength`: the card's fit-weighted archetype strength (10 points a unit of win rate)
      times the weight and a fade that falls from 1 with an empty pool to 0 at `fade` picks, so
      the format's strong decks pull early picks and the pool's own direction and the signals
      decide later ones. It does not force: it is one term among the ratings, colours and
      openness.

  A spec with a `map` (`%{name => points}`) is a fixed lean, which the identification
  stage uses to push a probe seat towards a candidate deck.
  """

  alias Doppelgang.ArchetypeModel

  @clamp 2.0
  @temperature 3.0
  @strength_unit 10.0

  @doc "The table of `model` for `names` (card names): `%{k, prior, fit, lift, strength}`."
  def table(%ArchetypeModel{} = model, names) do
    fits = ArchetypeModel.fits(model, names)
    prior = model.prior

    lift =
      Map.new(fits, fn {name, f} ->
        {name,
         Enum.zip_with(f, prior, fn p, q ->
           :math.log((p + 1.0e-4) / (q + 1.0e-4)) |> max(-@clamp) |> min(@clamp)
         end)}
      end)

    %{k: model.k, prior: prior, fit: fits, lift: lift, strength: strength(model)}
  end

  @doc """
  The archetypes' strengths, centred on their mean by share: the `:strength` of each
  (win rate less 50%, shrunk by the games behind it; 0 where unknown).
  """
  def strength(%ArchetypeModel{archetypes: archetypes}) do
    raw = Enum.map(archetypes, &(Map.get(&1, :strength) || 0.0))
    shares = Enum.map(archetypes, &(Map.get(&1, :share) || 1.0 / length(archetypes)))
    total = max(Enum.sum(shares), 1.0e-9)
    mean = Enum.sum(Enum.zip_with(raw, shares, &(&1 * &2))) / total
    Enum.map(raw, &(&1 - mean))
  end

  @doc "A spec from a table and `params` (`:lean`, `:strength`, `:strength_fade`; absent ones are off) and `force: j`."
  def spec(table, params, opts \\ []) do
    %{
      table: table,
      scale: Keyword.get(params, :lean, 0.0) * 1.0,
      strength: Keyword.get(params, :strength, 0.0) * 1.0,
      fade: Keyword.get(params, :strength_fade, 20.0) * 1.0,
      force: Keyword.get(opts, :force)
    }
  end

  @doc "A fixed-lean spec from `%{name => points}` times `scale`."
  def fixed(map, scale), do: %{map: map, scale: scale * 1.0}

  @doc "Whether the spec adds anything (a drafter without one picks as it did)."
  def active?(nil), do: false
  def active?(%{map: _}), do: true
  def active?(%{scale: s, strength: w}), do: s != 0.0 or w != 0.0

  @doc """
  `fn card_name -> points end` for a drafter or builder holding `pool` (cards or names).
  """
  def bonus_fn(nil, _pool), do: fn _ -> 0.0 end

  def bonus_fn(%{map: map, scale: scale}, _pool),
    do: fn name -> scale * Map.get(map, name, 0.0) end

  def bonus_fn(%{table: t} = spec, pool) do
    names = Enum.map(pool, &name/1)
    lifts = for n <- names, l = t.lift[n], do: l
    mix = if spec.force, do: nil, else: mixture(t, lifts)
    fade = max(0.0, 1.0 - length(names) / max(spec.fade, 1.0))

    fn n ->
      lean =
        case t.lift[n] do
          nil -> 0.0
          l when spec.force != nil -> Enum.at(l, spec.force)
          l -> dot(mix, l)
        end

      strong =
        case t.fit[n] do
          nil -> 0.0
          f -> dot(f, t.strength) * @strength_unit
        end

      spec.scale * lean + spec.strength * fade * strong
    end
  end

  @doc "The archetype mixture of a pool: the prior with `lifts` (cards' lift vectors) as evidence."
  def mixture(t, lifts) do
    evidence =
      case lifts do
        [] -> List.duplicate(0.0, t.k)
        _ -> lifts |> Enum.zip_with(&Enum.sum/1) |> Enum.map(&(&1 / @temperature))
      end

    logs = Enum.zip_with(evidence, t.prior, fn e, q -> e + :math.log(q + 1.0e-6) end)
    top = Enum.max(logs)
    es = Enum.map(logs, &:math.exp(&1 - top))
    total = Enum.sum(es)
    Enum.map(es, &(&1 / total))
  end

  defp dot(a, b), do: a |> Enum.zip_with(b, &(&1 * &2)) |> Enum.sum()
  defp name(%{name: n}), do: n
  defp name(n) when is_binary(n), do: n
end
