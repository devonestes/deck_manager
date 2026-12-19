defmodule Doppelgang.BuildModel.Features do
  @moduledoc """
  What `Doppelgang.BuildModel` reads of a card in a pool, for one archetype.

  An item is one copy of a non-land card in the pool. Its input is the card's mechanic
  vector (`Doppelgang.Mechanics`, over the archetype model's keys) and `scalars/0` contextual
  numbers: the card's fit to the archetype, its rating, its colours against the archetype's
  colour pair, the pool's composition (colours, how many playables the pair has, its curve,
  creatures and removal) and the card's rank among the pair's playables.
  """

  alias Doppelgang.{ArchetypeModel, Card, Cube, Mechanics}

  @colours [:W, :U, :B, :R, :G]
  @letters %{"W" => :W, "U" => :U, "B" => :B, "R" => :R, "G" => :G}

  @scalars ~w(fit_log fit max_fit fit_rank pair_fit_rank value pair_value_rank pair_overlap
              in_pair off_pips mix copy2 copy3 pool_size cW cU cB cR cG shared same_set
              pair_n pair_creatures pair_removal b12 b3 b4 b5 own_bucket bucket_rank)

  @doc "Names of the contextual numbers, in order."
  def scalars, do: @scalars

  @doc "The colours a pair string like `\"WB\"` names."
  def pair_colours(pair), do: pair |> String.graphemes() |> Enum.map(&Map.fetch!(@letters, &1))

  @doc """
  What is needed of each card name in `names`: `%{name => info}` with the card, its
  colours, mana value, creature and removal flags, its fit to every archetype, its
  rating and its mechanic vector (list over the model's `keys`).
  """
  def infos(%ArchetypeModel{} = am, names, values) do
    names = names |> Enum.uniq() |> Enum.reject(&Cube.land?(Card.get(&1)))

    Map.new(names, fn name ->
      card = Card.get(name)
      mech = Mechanics.features(card)

      {name,
       %{
         name: name,
         card: card,
         colours: Card.colours(card),
         mv: Card.mana_value(card),
         creature: Cube.creature?(card),
         removal: Map.get(mech, {:role, :removal}, 0.0) > 0.0,
         fit: ArchetypeModel.fit(am, name),
         value: Map.get(values, name, 0.0),
         mech: for(k <- am.keys, do: Map.get(mech, k, 0.0))
       }}
    end)
  end

  @doc """
  The items of a pool (`%{name => count}`, lands ignored): `{pool context, [{info, copy}]}`.
  The context holds what does not depend on the archetype.
  """
  def pool(infos, pool) do
    items =
      for {name, n} <- pool, info = infos[name], not Cube.land?(info.card), j <- 1..n//1 do
        {info, j}
      end
      |> Enum.sort_by(fn {i, j} -> {i.name, j} end)

    counts = for c <- @colours, do: Enum.count(items, fn {i, _} -> c in i.colours end)
    {%{n: length(items), counts: counts}, items}
  end

  @doc """
  The scalar rows (one list per item, in the order of `items`) for archetype `a` whose colour
  pair is `pair` (a list of colours) and which the pool's mixture gives `mix_a`.
  """
  def rows({ctx, items}, a, pair, mix_a) do
    k = length(hd(items) |> elem(0) |> Map.fetch!(:fit))
    inpair = Enum.filter(items, fn {i, _} -> Enum.all?(i.colours, &(&1 in pair)) end)
    bucket = fn i -> bucket_of(i.mv) end
    pair_buckets = Enum.frequencies(Enum.map(inpair, fn {i, _} -> bucket.(i) end))
    b = fn n -> Map.get(pair_buckets, n, 0) / 8 end
    fit = fn i -> Enum.at(i.fit, a) end

    all_fit = Enum.map(items, fn {i, _} -> fit.(i) end)
    pair_fit = Enum.map(inpair, fn {i, _} -> fit.(i) end)
    pair_value = Enum.map(inpair, fn {i, _} -> i.value end)

    pair_creatures = Enum.count(inpair, fn {i, _} -> i.creature end)
    pair_removal = Enum.count(inpair, fn {i, _} -> i.removal end)
    n = max(ctx.n, 1)

    for {i, j} <- items do
      f = fit.(i)
      off = Enum.count(i.colours, &(&1 not in pair))

      shared =
        Enum.count(items, fn {o, _} ->
          i.colours == [] or Enum.any?(o.colours, &(&1 in i.colours))
        end)

      same = Enum.count(items, fn {o, _} -> o.colours == i.colours end)
      own_b = bucket.(i)

      same_bucket_better =
        Enum.count(inpair, fn {o, _} -> bucket.(o) == own_b and o.value > i.value end)

      [
        clamp(:math.log(f * k + 1.0e-3), -4.0, 4.0) / 4.0,
        f,
        Enum.max(i.fit),
        Enum.count(all_fit, &(&1 > f)) / n,
        Enum.count(pair_fit, &(&1 > f)) / 23,
        i.value / 2.5,
        Enum.count(pair_value, &(&1 > i.value)) / 23,
        overlap(i.colours, pair),
        if(off == 0, do: 1.0, else: 0.0),
        off / 2,
        mix_a,
        if(j == 2, do: 1.0, else: 0.0),
        if(j >= 3, do: 1.0, else: 0.0),
        ctx.n / 45
        | Enum.map(ctx.counts, &(&1 / 15))
      ] ++
        [
          shared / 25,
          same / 15,
          length(inpair) / 30,
          pair_creatures / 15,
          pair_removal / 6,
          b.(0),
          b.(1),
          b.(2),
          b.(3),
          b.(own_b),
          same_bucket_better / 6
        ]
    end
  end

  @doc "The mana-value bucket 0..3 of cards costing up to 2, 3, 4, and 5 or more."
  def bucket_of(mv) when mv <= 2, do: 0
  def bucket_of(3), do: 1
  def bucket_of(4), do: 2
  def bucket_of(_), do: 3

  defp overlap([], _pair), do: 1.0
  defp overlap(colours, pair), do: Enum.count(colours, &(&1 in pair)) / length(colours)

  defp clamp(x, lo, hi), do: x |> max(lo) |> min(hi)
end
