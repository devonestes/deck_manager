defmodule Doppelgang.Copy do
  @moduledoc """
  Copies of objects (707).

  An object's copiable values (707.2) are its `card`: the values printed on
  it, as changed by other copy effects (a permanent that's a copy has the
  copied card as its `card`) and by the exceptions of those effects (707.9b),
  and a prototyped permanent's prototype characteristics (718.3c). Counters,
  Auras, and every other effect (`Doppelgang.Characteristics`) aren't part
  of them, since they're kept on the object and in the game's effects, not
  on its card. Nor is being bestowed or impending (702.103b, 702.176a):
  those come from how it was cast; nor an attached reconfigure Equipment's not
  being a creature (702.151b).

  A copy effect makes an object's card the copiable values of what it
  copies, then the exceptions: `{:pt, power, toughness}` (base power and
  toughness), `{:add_subtypes, subtypes}`, `{:add_types, types}`, `{:add_supertypes,
  supertypes}`, `{:not_supertype, supertype}`, `{:colours, colours}`, `{:no_mana_cost}`, `{:name, name}`,
  `{:keywords, keywords}`, `{:vanishing, n, triggers}` (unless it has vanishing) and `{:abilities, added}`, the abilities (lists under
  `abilities`, `triggers`, `statics`) a quoted ability adds (707.9a, 707.9b). A card that's a copy keeps its
  own card as `original`, which it is again when it leaves the battlefield
  (400.7) or when a copy effect with a duration ends.
  """

  alias Doppelgang.{Card, Object}

  @doc "The copiable values of an object (707.2), or of a card."
  def copiable(%Object{card: card}), do: copiable(card)

  # What an Aura has become able to enchant isn't one (`:put_by_source`).
  def copiable(%Card{enchant: {:creature, [:put_by_source]}, original: %Card{} = card}),
    do: copiable(card)

  # (Of a card in a graveyard too, what it is on the battlefield, where the copy is.)
  def copiable(%Card{} = card),
    do: %{
      (card
       |> Card.typed([])
       |> Card.on_battlefield()
       |> Card.as_it_was())
      | painted: [],
        original: nil,
        face_down: false,
        mana_value: nil
    }

  @doc "The card `object` has while it's a copy of `card` with `exceptions`."
  def become(%Object{card: own}, %Card{} = card, exceptions) do
    copy = card |> copiable() |> except(exceptions)
    %{copy | original: own.original || own}
  end

  @doc """
  The exceptions as they are for `object`'s ability (`:own_name`, its name; `:this_ability`, the
  `ability` making the copy).
  """
  def exceptions(exceptions, %Object{card: card}, ability \\ nil) do
    Enum.map(exceptions, fn
      :own_name -> {:name, card.name}
      :this_ability when is_map_key(ability, :when) -> {:abilities, %{triggers: [ability]}}
      :this_ability -> {:abilities, %{abilities: List.wrap(ability)}}
      :own_other_abilities -> {:abilities, other_abilities(card)}
      exception -> exception
    end)
  end

  @doc """
  What a card says besides the ability that's being used (the one that has it enter as a copy, or the
  one of the card in a graveyard): the lists of `Card` with something in them.
  """
  def other_abilities(%Card{} = card) do
    for field <- [:keywords, :triggers, :statics, :abilities, :player_has],
        [_ | _] = said <- [Map.fetch!(card, field)],
        into: %{},
        do: {field, said}
  end

  @doc "A spell's copy, with exceptions (707.9)."
  def excepting(%Card{} = card, exceptions), do: except(card, exceptions)

  @doc "A copy of `card` (a token's), with `exceptions` (707.9)."
  def of(%Card{} = card, exceptions), do: card |> copiable() |> except(exceptions)

  @doc """
  `object` with what else it says from now on (613.1f, the fields of a card): not among its copiable
  values, nor its card's anywhere else (400.7).
  """
  def gaining(%Object{card: card} = object, said) do
    gained = Card.merged(card, [struct(Card, said)])
    before = Map.new(said, fn {field, _} -> {field, Map.fetch!(card, field)} end)
    was = Map.merge(before, card.was || %{})
    %{object | card: %{gained | was: was, original: card.original || card}}
  end

  @doc "The card it was before any copy effect (and a no-op if there's none)."
  def original(%Card{original: nil} = card), do: card
  def original(%Card{original: card}), do: card

  defp except(card, exceptions) do
    added = Enum.flat_map(exceptions, &if(match?({:add_types, _}, &1), do: elem(&1, 1), else: []))
    creature? = :creature in card.types or :creature in added

    Enum.reduce(exceptions, card, fn
      # A permanent that isn't a creature or Vehicle by its copiable values, only by another
      # effect, has no power and toughness for the copy to have others of (Mindlink Mech's
      # ruling): made a creature, it's 0/0.
      {:pt, p, t}, card ->
        if creature? or card.power != nil,
          do: %{card | power: p, toughness: t, cda: nil},
          else: card

      {:colours, colours}, card ->
        %{card | colours: colours}

      {:add_colours, colours}, card ->
        %{card | colours: Enum.uniq(Card.colours(card) ++ colours)}

      # 202.1b: its mana value is 0, and its colours are what the effect says.
      {:no_mana_cost}, card ->
        %{card | mana_cost: []}

      {:add_subtypes, subtypes}, card ->
        %{card | subtypes: Enum.uniq(card.subtypes ++ subtypes)}

      # 205.1b: "It's a 5/5 black Demon": the new subtypes replace those of the same set (its
      # creature types), not its other subtypes (an Equipment or Saga creature stays one).
      {:subtypes, subtypes}, card ->
        %{card | subtypes: Doppelgang.Oracle.Words.replace_subtypes(card.subtypes, subtypes)}

      {:only, types, subtypes}, card ->
        %{card | types: types, subtypes: subtypes}

      {:add_types, types}, card ->
        %{card | types: Enum.uniq(card.types ++ types)}

      {:add_supertypes, supertypes}, card ->
        %{card | supertypes: Enum.uniq(card.supertypes ++ supertypes)}

      {:name, name}, card ->
        %{card | name: name}

      {:not_supertype, s}, card ->
        %{card | supertypes: card.supertypes -- [s]}

      {:keywords, keywords}, card ->
        %{card | keywords: Enum.uniq(card.keywords ++ keywords)}

      # 702.63: "it has vanishing 3 if that creature doesn't have vanishing".
      {:vanishing, n, triggers}, card ->
        if Enum.any?(triggers, &(&1 in card.triggers)),
          do: card,
          else: %{
            card
            | enters_with: Map.put(card.enters_with, :time, n),
              triggers: card.triggers ++ triggers
          }

      {:abilities, added}, card ->
        Enum.reduce(added, card, fn {k, v}, c -> Map.update!(c, k, &(&1 ++ v)) end)
    end)
  end
end
