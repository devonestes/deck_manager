defmodule Doppelgang.Tally do
  @moduledoc """
  Amounts static abilities count all the time: a "*" power or toughness (604.3, 613.4a) and what
  others get "for each ..." or "where X is ..." (613.4c). They're the terms of
  `Doppelgang.Oracle.Quantity`, counted without asking for any power or toughness, as those would
  ask for this amount again: `counts?/1` says which amounts can be. `Doppelgang.Characteristics`
  asks with only the effects of layer 4 (types) in the game, for the same reason.

  `of` is what has the ability: its controller, counters and what it's attached to.
  """

  alias Doppelgang.{Card, Characteristics, State, Target, Triggers}

  @party [:cleric, :rogue, :warrior, :wizard]

  # What may be asked of a permanent: nothing layers 5 to 7 change but its colours.
  @filters ~w(controller owner types not_type subtype subtypes not_subtype supertype not_supertype
              colours not_colour counter named or any_of)a
  @plain ~w(another tapped untapped token nontoken colourless multicoloured attacking blocking snow
            nonbasic basic legendary attached_to_source)a

  @doc "Whether an amount can be counted all the time."
  @spec counts?(term()) :: boolean()
  def counts?(n) when is_integer(n), do: true
  def counts?({kind, n, a}) when kind in [:plus, :times, :per] and is_integer(n), do: counts?(a)
  def counts?({:half, _, a}), do: counts?(a)
  def counts?({:sum, a, b}), do: counts?(a) and counts?(b)

  def counts?({:as_player, who, a}) when who in [:opponent, :attached_controller],
    do: counts?(a)

  def counts?({kind, {_, filters}})
      when kind in [:count, :greatest_mana_value, :total_mana_value, :different_names] and
             is_list(filters),
      do: Enum.all?(filters, &filter?/1)

  def counts?({:counters_among, _, {_, filters}}) when is_list(filters),
    do: Enum.all?(filters, &filter?/1)

  def counts?({:hand_cards, :any}), do: true

  def counts?({kind, _})
      when kind in [
             :graveyard_cards,
             :all_graveyard_cards,
             :opponents_graveyard_cards,
             :graveyard_matching,
             :card_types_among,
             :exile_cards,
             :exile_and_graveyard_cards,
             :source_counters,
             :basic_land_types,
             :happened_count,
             :occurrences,
             :party
           ],
      do: true

  def counts?({:measure, {:counters, _}, of}), do: of in [:source, :attached]
  def counts?({:measure, :mana_value, of}), do: of in [:source, :attached]
  def counts?({:devotion, _}), do: true
  def counts?({:amplify, _}), do: true

  def counts?(amount),
    do: amount in [:life_total, :experience, :speed, :namesakes_in_graveyards, :opponents_poison]

  defp filter?({:or, alternatives}), do: Enum.all?(alternatives, &filter?/1)
  defp filter?({:any_of, groups}), do: groups |> List.flatten() |> Enum.all?(&filter?/1)
  defp filter?({kind, _}), do: kind in @filters
  defp filter?(filter), do: filter in @plain

  @doc "The amount now, in a state or a player's view."
  def count(_game, _of, n) when is_integer(n), do: n
  def count(game, of, {:plus, n, a}), do: n + count(game, of, a)
  def count(game, of, {:times, n, a}), do: n * count(game, of, a)
  def count(game, of, {:per, n, a}), do: div(count(game, of, a), n)
  def count(game, of, {:sum, a, b}), do: count(game, of, a) + count(game, of, b)

  # 107.1a.
  def count(game, of, {:half, way, a}) do
    n = count(game, of, a)
    if way == :up, do: div(n + 1, 2), else: div(n, 2)
  end

  def count(game, of, {:as_player, :opponent, a}),
    do: count(game, %{of | controller: opponent(game, of)}, a)

  # "The creature cards in its controller's graveyard", of what it's attached to.
  def count(game, of, {:as_player, :attached_controller, a}) do
    case of.attached_to && State.permanent(game, of.attached_to) do
      %{controller: p} -> count(game, %{of | controller: p}, a)
      _ -> 0
    end
  end

  def count(game, of, {:count, requirement}), do: game |> among(of, requirement) |> length()

  def count(game, of, {:greatest_mana_value, requirement}) do
    for o <- among(game, of, requirement),
        reduce: 0,
        do: (most -> max(most, Target.mana_value(game, o)))
  end

  def count(game, of, {:total_mana_value, requirement}),
    do: game |> among(of, requirement) |> Enum.map(&Target.mana_value(game, &1)) |> Enum.sum()

  def count(game, of, {:different_names, requirement}),
    do: game |> among(of, requirement) |> Enum.uniq_by(& &1.card.name) |> length()

  def count(game, of, {:counters_among, kind, requirement}),
    do: game |> among(of, requirement) |> Enum.map(&counters(&1, kind)) |> Enum.sum()

  # (A player's view has only the size of an opponent's hand.)
  def count(game, of, {:hand_cards, :any}) do
    case game.players[of.controller].hand do
      n when is_integer(n) -> n
      cards -> Enum.count(cards, &(not &1.token))
    end
  end

  def count(game, of, {:graveyard_cards, types}),
    do: State.graveyard_count(game, [of.controller], types)

  def count(game, _of, {:all_graveyard_cards, types}),
    do: State.graveyard_count(game, game.order, types)

  def count(game, of, {:opponents_graveyard_cards, types}),
    do: State.graveyard_count(game, [opponent(game, of)], types)

  def count(game, of, {:graveyard_matching, filters}) do
    Enum.count(game.players[of.controller].graveyard, fn o ->
      Enum.all?(filters, &Target.card_holds?(o.card, &1))
    end)
  end

  def count(game, of, {:card_types_among, :graveyard}),
    do: State.graveyard_card_types(game, [of.controller])

  def count(game, _of, {:card_types_among, :all_graveyards}),
    do: State.graveyard_card_types(game, game.order)

  def count(game, of, {:exile_cards, types}), do: State.exile_count(game, of.controller, types)

  def count(game, of, {:exile_and_graveyard_cards, types}),
    do: State.exile_and_graveyard_count(game, of.controller, types)

  def count(_game, of, {:source_counters, kind}), do: counters(of, kind)
  def count(_game, of, {:measure, {:counters, kind}, :source}), do: counters(of, kind)
  def count(_game, of, {:measure, :mana_value, :source}), do: Card.mana_value(of.card, of.x)

  def count(game, of, {:measure, measure, :attached}) do
    case State.permanent(game, of.attached_to) do
      nil -> 0
      host when measure == :mana_value -> Target.mana_value(game, host)
      host -> counters(host, elem(measure, 1))
    end
  end

  def count(game, of, {:basic_land_types, :you}), do: Characteristics.domain(game, of.controller)

  def count(game, of, {kind, events}) when kind in [:happened_count, :occurrences],
    do: Triggers.happened(game, events, of.controller, of.id)

  def count(game, of, {:party, :you}), do: party(game, of.controller)

  def count(game, of, {:devotion, colour}),
    do: Characteristics.devotion(game, of.controller, colour)

  # 702.38a: so many for each creature card in their hand that shares a creature type with it.
  def count(game, of, {:amplify, n}) do
    types = Enum.filter(of.card.subtypes, &Doppelgang.Oracle.Words.creature_type?/1)

    n *
      Enum.count(
        game.players[of.controller].hand,
        &(Doppelgang.Card.creature?(&1.card) and
            Enum.any?(&1.card.subtypes, fn t -> t in types end))
      )
  end

  def count(game, of, :life_total), do: game.players[of.controller].life
  def count(game, of, :experience), do: game.players[of.controller].experience

  def count(game, of, :opponents_poison),
    do: Enum.sum(for {p, player} <- game.players, p != of.controller, do: player.poison)

  def count(game, of, :speed), do: game.players[of.controller].speed || 0

  def count(game, of, :namesakes_in_graveyards) do
    for {_, player} <- game.players,
        o <- player.graveyard,
        o.card.name == of.card.name,
        reduce: 0 do
      n -> n + 1
    end
  end

  @doc """
  700.8: how many creatures are in a player's party: up to one each of Cleric, Rogue, Warrior
  and Wizard among those they control, as many as there can be.
  """
  def party(game, player) do
    roles =
      for o <- game.battlefield,
          o.controller == player and Characteristics.creature?(game, o),
          subtypes = Characteristics.subtypes(game, o),
          mine = Enum.filter(@party, &(&1 in subtypes)),
          mine != [],
          do: mine

    most_roles(roles, @party)
  end

  defp most_roles([], _free), do: 0
  defp most_roles(_roles, []), do: 0

  defp most_roles([mine | rest], free) do
    taken = for role <- mine, role in free, do: 1 + most_roles(rest, List.delete(free, role))
    Enum.max([most_roles(rest, free) | taken])
  end

  defp among(game, of, requirement),
    do:
      Enum.filter(game.battlefield, &Target.matches?(game, &1, requirement, of.controller, of.id))

  defp opponent(game, of), do: Enum.find(game.order, &(&1 != of.controller))

  defp counters(o, :any), do: o.counters |> Map.values() |> Enum.sum()
  defp counters(o, kind), do: Map.get(o.counters, kind, 0)
end
