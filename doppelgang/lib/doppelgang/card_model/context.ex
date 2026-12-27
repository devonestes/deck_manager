defmodule Doppelgang.CardModel.Context do
  @moduledoc """
  A card among the cards its deck could play: what an attribute is worth depends on the others. A 3/3 is big in one
  set and small in the next; removal is worth more where little of it is around; a card that rewards artifacts, where
  there are many. Worked out from an environment's card list and a deck's colours, for every card of it at once, and
  kept. No results of games and no names go in.

  The last inputs are what games have shown of the card in this deck (`Doppelgang.CardStats`): how games went when it was
  drawn early or late, when ahead or behind, and how often it was stuck in hand; 0 until games have said something.
  """

  alias Doppelgang.{Archetypes, CardSet, Environment, Synergy, Traits}

  @names ~w(copies playable_at_cost better_stats_at_cost bigger_creatures killed_by_share answers_share flying_blockers
            fliers_share removal_share same_role_share same_type_share same_colour_share support_share support_best
            supported_share supported_best theme_depth cost_rank average_cost fixing_share artifacts_share
            enchantments_share creatures_share multicolour_share sweepers_share tricks_share cheap_share
            unique_effect colour_depth_least cards_in_colours)
  @experience ~w(drawn_early drawn_late drawn_behind drawn_ahead stuck_when_lost second_copy leaves_value)

  def names,
    do:
      Enum.map(@names, &"among: #{&1}") ++
        Enum.map(@experience, &"games: #{&1}") ++
        Enum.map(Synergy.fit_names(), &"with the others: #{&1}")

  @none List.duplicate(0.0, length(@names) + length(@experience) + length(Synergy.fit_names()))

  @doc "The row (`names/0`) of `card` at `place`, `{environment, colours}`; zeros without a place, or for an unknown one."
  def row(nil, _card), do: @none

  def row(place, card) do
    row = Map.get(rows(place), card.name) || @none

    case Doppelgang.CardStats.get(place)[card.name] do
      nil ->
        row

      seen ->
        # In the order of `@experience`.
        shown =
          [seen.drawn - seen.late, seen.late, seen.behind, seen.ahead] ++
            [seen.stuck, seen.second - seen.drawn, seen.died]

        {front, rest} = Enum.split(row, length(@names))
        front ++ shown ++ Enum.drop(rest, length(shown))
    end
  end

  @doc "The row of `card` by name (`%{name => number}`), `%{}` without a place."
  def named(nil, _card), do: %{}

  def named(place, card) do
    key = {__MODULE__, :named, place, card.name}

    with nil <- :persistent_term.get(key, nil) do
      row = names() |> Enum.zip(row(place, card)) |> Map.new()
      :persistent_term.put(key, row)
      row
    end
  end

  defp rows({environment, colours} = place) do
    case :persistent_term.get({__MODULE__, place}, nil) do
      nil ->
        rows = work_out(environment, colours)
        :persistent_term.put({__MODULE__, place}, rows)
        rows

      rows ->
        rows
    end
  end

  defp work_out(environment, colours) do
    case Environment.parse(to_string(environment)) do
      {:ok, env} ->
        source = Environment.source(env)
        # In a cube the cards there are; in a set what a draft's boosters hold.
        copies = if match?(%CardSet{}, source), do: CardSet.expected(source)
        source |> Environment.cards() |> among(colours, copies)

      :error ->
        %{}
    end
  end

  @doc """
  The rows of `cards` among themselves, for a deck of `colours` (`[]` for any); `copies` (`%{name => number}`) how many of each a
  draft has, as many as are listed without it.
  """
  def among(cards, colours, copies \\ nil) do
    copies = copies || Enum.frequencies_by(cards, & &1.name)
    cards = Enum.uniq_by(cards, & &1.name)
    all = for c <- cards, t = Traits.of(c), not t.land, do: %{card: c, t: t, themes: themes(c)}
    mine = Enum.filter(all, &(colours == [] or &1.t.colours -- colours == []))
    lands = for c <- cards, t = Traits.of(c), t.land, do: t
    n = max(length(mine), 1)
    share = fn list, keep? -> Enum.count(list, keep?) / max(length(list), 1) end
    costs = Enum.map(mine, & &1.t.mv)

    same = [
      share.(lands, &(&1.fixes > 1)),
      share.(mine, & &1.t.artifact),
      share.(mine, & &1.t.enchantment),
      share.(mine, & &1.t.creature),
      share.(mine, &(length(&1.t.colours) > 1)),
      share.(all, & &1.t.sweeps),
      share.(all, & &1.t.trick),
      share.(mine, & &1.t.cheap)
    ]

    flying = share.(all, &(&1.t.flier or :reach in &1.card.keywords))
    removal = share.(mine, & &1.t.removal)
    fliers = share.(all, & &1.t.flier)

    # A card's combos with a whole cube take a while to look for: all cores share the cards.
    all
    |> Task.async_stream(
      fn %{card: card, t: t, themes: {payoffs, enablers}} ->
        others = Enum.reject(mine, &(&1.card.name == card.name))
        at_cost = Enum.filter(others, &(&1.t.mv == t.mv))
        size = t.power + t.toughness
        role = role(t)
        gives = for o <- others, x = dot(enablers, elem(o.themes, 0)), do: x
        gets = for o <- others, x = dot(payoffs, elem(o.themes, 1)), do: x

        answer =
          cond do
            t.creature -> :hits_creature
            t.artifact -> :hits_artifact
            t.enchantment -> :hits_enchantment
            t.planeswalker -> :hits_walker
            true -> nil
          end

        depth =
          for c <- t.colours, do: Enum.count(all, &(c in &1.t.colours)) / max(length(all), 1)

        row =
          [
            :math.log(max(Map.get(copies, card.name, 1), 0.05)),
            length(at_cost) / n,
            if(t.creature,
              do: share.(at_cost, &(&1.t.creature and &1.t.power + &1.t.toughness > size)),
              else: 0.0
            ),
            if(t.creature,
              do: share.(all, &(&1.t.creature and &1.t.toughness > t.power)),
              else: 0.0
            ),
            if(t.creature,
              do: share.(all, &(&1.t.creature and &1.t.power >= t.toughness)),
              else: 0.0
            ),
            if(answer, do: share.(all, &(&1.t.removal and &1.t[answer])), else: 0.0),
            if(t.flier, do: flying, else: 0.0),
            fliers,
            removal,
            share.(others, &(role(&1.t) == role)),
            share.(others, &(t.subtypes != [] and &1.t.subtypes -- t.subtypes != &1.t.subtypes)),
            share.(mine, &(t.colours != [] and &1.t.colours -- t.colours != &1.t.colours)),
            Enum.count(gives, &(&1 > 0.3)) / n,
            Enum.max(gives, fn -> 0.0 end),
            Enum.count(gets, &(&1 > 0.3)) / n,
            Enum.max(gets, fn -> 0.0 end),
            Enum.sum(gets) / n,
            Enum.count(costs, &(&1 < t.mv)) / n,
            Enum.sum(costs) / n / 5
          ] ++
            same ++
            [
              if(Enum.any?(others, &(role(&1.t) == role)), do: 0.0, else: 1.0),
              Enum.min(depth, fn -> 1.0 end),
              n / 100
            ]

        {card.name,
         Enum.map(row, &(&1 * 1.0)) ++
           List.duplicate(0.0, length(@experience)) ++
           Synergy.fit(card, Enum.map(others, & &1.card))}
      end,
      timeout: :infinity,
      ordered: false
    )
    |> Map.new(fn {:ok, row} -> row end)
  end

  defp role(t), do: {t.creature, t.removal, t.counterspell, t.draws, t.equipment, t.makes_tokens}

  defp themes(card) do
    faces = Archetypes.features(card).faces

    best = fn part ->
      Enum.reduce(faces, %{}, &Map.merge(&2, &1[part], fn _, a, b -> max(a, b) end))
    end

    {best.(:payoff), best.(:enabler)}
  end

  defp dot(a, b), do: Enum.reduce(a, 0.0, fn {k, x}, sum -> sum + x * Map.get(b, k, 0.0) end)
end
