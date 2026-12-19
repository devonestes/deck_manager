defmodule Doppelgang.Mechanics do
  @moduledoc """
  What a card's rules make it care about or cause, as a sparse feature map, read from the
  card's engine terms and never from its name.

  `features/1` gives `%{key => strength}` (0..1) with keys

    * `{:mech, m}`: conditions and filters the card's terms check. `:raid` (a creature of
      yours attacked this turn), `:morbid` (a creature died this turn), `:threshold`
      (seven or more cards in a graveyard), `:graveyard_count` (fewer), `:delirium`,
      `:power4` (a power 4 or greater filter), `:big_body` (the card's own power),
      `:spells_cast` (an instant or sorcery, or noncreature, spell is cast), `:cast_any`,
      `:opponent_casts`, `:landfall` (a land of yours entering), `:tribal` (counts a creature
      type), `:counters_count`, `:life_lost`, `:life_gained`, `:attack_matters`
    * `{:theme, t}`: the `Doppelgang.Archetypes` themes (payoff and enabler together, the
      larger), such as `:etb`, `:dies`, `:sacrifice`, `:counters`, `:graveyard`, `:lifegain`
    * `{:role, r}`: the `Doppelgang.Archetypes` roles, such as `:removal`, `:ramp`,
      `:cheap_threat`, `:counterspell`, `:finisher`
    * `{:colour, c}`: 1.0 for each colour of the card (faces together)
    * `{:type, t}` for each card type, and `{:mv, n}` for its mana value (capped at 6)

  For a card with several faces each key keeps its largest strength.
  """

  alias Doppelgang.{Archetypes, Card}

  @doc "A card's mechanic features (see the moduledoc)."
  def features(%Card{} = card) do
    arch = Archetypes.features(card)
    terms = card |> term_roots() |> Enum.flat_map(&collect/1)

    own = %{}

    own =
      case card.power do
        p when is_integer(p) and p >= 4 -> Map.put(own, {:mech, :big_body}, 1.0)
        3 -> Map.put(own, {:mech, :big_body}, 0.4)
        _ -> own
      end

    own = Enum.reduce(terms, own, &term/2)

    from_archetypes =
      Enum.reduce(arch.faces, %{}, fn face, acc ->
        acc
        |> merge(for {t, x} <- face.payoff, do: {{:theme, t}, x})
        |> merge(for {t, x} <- face.enabler, do: {{:theme, t}, x})
        |> merge(for {r, x} <- face.roles, do: {{:role, r}, x})
      end)

    colours = for c <- arch.colours, into: %{}, do: {{:colour, c}, 1.0}
    types = for t <- card.types, into: %{}, do: {{:type, t}, 1.0}
    basics = Map.put(types, {:mv, min(Card.mana_value(card), 6)}, 1.0)

    own |> merge(from_archetypes) |> merge(colours) |> merge(basics)
  end

  # The places a card's rules live: spell effects, triggers, abilities, statics, and its
  # other faces' (the adventure or back face).
  defp term_roots(card) do
    faces =
      for key <- [:spell_face, :back],
          ref = Map.get(card, key),
          ref != nil,
          name = if(is_tuple(ref), do: elem(ref, 1), else: ref),
          other = Card.get(name),
          do: [other.spell, other.triggers, other.abilities, other.statics]

    [[card.spell, card.triggers, card.abilities, card.statics] | faces]
  end

  # Every tuple, at any depth, of an engine term (maps and lists are walked through).
  defp collect(term) when is_list(term), do: Enum.flat_map(term, &collect/1)

  defp collect(term) when is_tuple(term),
    do: [term | term |> Tuple.to_list() |> Enum.flat_map(&collect/1)]

  defp collect(term) when is_map(term) and not is_struct(term),
    do: term |> Map.to_list() |> Enum.flat_map(fn {k, v} -> collect(k) ++ collect(v) end)

  defp collect(_), do: []

  defp term({:happened, events, _n}, acc),
    do: Enum.reduce(events, acc, &happened/2)

  defp term({:graveyard_at_least, n, types}, acc) do
    spells? = is_list(types) and (:instant in types or :sorcery in types)

    cond do
      n >= 7 -> put(acc, :threshold, 1.0)
      spells? -> put(acc, :spells_cast, 0.5) |> put(:graveyard_count, 0.7)
      true -> put(acc, :graveyard_count, 0.6)
    end
  end

  defp term({:graveyard_card_types_at_least, _}, acc), do: put(acc, :delirium, 1.0)
  defp term({:min_power, n}, acc) when is_integer(n) and n >= 4, do: put(acc, :power4, 1.0)

  defp term({:cast, {:spell, opts}, event_opts}, acc) when is_list(opts) do
    cond do
      Keyword.get(opts, :controller) == :opponent -> put(acc, :opponent_casts, 0.6)
      Map.get(event_opts, :turn) == :opponents -> put(acc, :opponent_casts, 0.4)
      spell_type_filter?(opts) -> put(acc, :spells_cast, 1.0)
      true -> put(acc, :cast_any, 0.5)
    end
  end

  defp term({:enters, {:permanent, opts}, _}, acc) when is_list(opts) do
    if Keyword.get(opts, :types) == [:land] and Keyword.get(opts, :controller) == :you,
      do: put(acc, :landfall, 1.0),
      else: acc
  end

  defp term({:attacks, subject, _}, acc) when subject != :self,
    do: put(acc, :attack_matters, 1.0)

  defp term({:count, {_, opts}}, acc) when is_list(opts) do
    cond do
      Keyword.has_key?(opts, :subtype) -> put(acc, :tribal, 0.8)
      Keyword.has_key?(opts, :counter) -> put(acc, :counters_count, 0.8)
      true -> acc
    end
  end

  defp term(_, acc), do: acc

  defp happened({:attacks, {:creature, _}, _}, acc), do: put(acc, :raid, 1.0)
  defp happened({:dies, _, _}, acc), do: put(acc, :morbid, 1.0)
  defp happened({:lose_life, _, _}, acc), do: put(acc, :life_lost, 0.7)
  defp happened({:gain_life, _, _}, acc), do: put(acc, :life_gained, 0.7)
  defp happened(_, acc), do: acc

  defp spell_type_filter?(opts) do
    types = Keyword.get(opts, :types, [])

    Keyword.get(opts, :not_type) == :creature or :instant in types or :sorcery in types or
      Keyword.has_key?(opts, :any_of)
  end

  defp put(acc, mech, x), do: Map.update(acc, {:mech, mech}, x, &max(&1, x))

  defp merge(map, pairs),
    do: Enum.reduce(pairs, map, fn {k, x}, acc -> Map.update(acc, k, x, &max(&1, x)) end)
end
