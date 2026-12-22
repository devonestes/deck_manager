defmodule Doppelgang.Companion do
  @moduledoc """
  Companions (702.139): one card with companion that a player reveals from outside the game
  before it begins, if their starting deck meets its condition, and may once put into their hand
  for {3} as a special action (`Doppelgang.Rules`).

  ## Decks that carry one

  A deck is a list of card names, everywhere: in files, training data and between processes.
  One with a companion is the same list with the companion's name marked at its end,

      ["Plains", ..., "Companion: " <> name]

  so whatever only hands decks on needs no change, and a deck without a companion is as it
  always was. `attach/2` makes such a list, `starting/1` gives the starting deck alone
  (what counts the cards of a deck or looks them up reads this) and `chosen/1` the companion's
  name. `Doppelgang.new/2` takes the list as it is.

  ## Conditions

  A card's `companion` field is its condition, as `Doppelgang.Oracle.Companion` reads it.
  `met?/3` checks a starting deck (103.2b, 100.4), `breaking/3` lists the cards that break it, and
  `restrict/2` gives the parts of a pool in which every deck meets it.
  """

  alias Doppelgang.{Card, Target}

  @mark "Companion: "

  # 100.2b: the least a limited deck may have.
  @minimum_deck 40
  def minimum_deck, do: @minimum_deck

  # 116.2g: what it costs to put it into the hand.
  @cost [3]
  def cost, do: @cost

  ## Decks

  @doc "`deck` with `companion` (a name, or nil for none) in place of any it had."
  def attach(deck, nil), do: starting(deck)

  def attach(deck, companion) when is_binary(companion),
    do: starting(deck) ++ [@mark <> companion]

  @doc "The starting deck: the names in `deck` without its companion."
  def starting(deck), do: Enum.reject(deck, &marked?/1)

  @doc "The name of the companion `deck` carries, or nil."
  def chosen(deck) do
    Enum.find_value(deck, fn
      @mark <> name -> name
      _ -> nil
    end)
  end

  @doc """
  An agent's options with its `deck:` and `opponent_deck:` as starting decks: the game itself
  shows who has which companion (`Doppelgang.View`).
  """
  def agent_options(opts) do
    Enum.map(opts, fn
      {key, deck} when key in [:deck, :opponent_deck] and is_list(deck) -> {key, starting(deck)}
      option -> option
    end)
  end

  defp marked?(@mark <> _), do: true
  defp marked?(_), do: false

  ## Conditions

  @doc "Whether the card has companion."
  def companion?(%Card{companion: condition}), do: condition != nil

  @doc "The cards of `pool` with companion, one of each."
  def candidates(pool), do: pool |> Enum.filter(&companion?/1) |> Enum.uniq_by(& &1.name)

  @doc "Whether the starting deck `cards` meets `condition`, `minimum` being the least a deck may have."
  def met?(condition, cards, minimum \\ @minimum_deck)

  def met?({:more_than_minimum, n}, cards, minimum), do: length(cards) >= minimum + n
  def met?(condition, cards, minimum), do: breaking(condition, cards, minimum) == []

  @doc """
  The cards of `cards` that keep it from meeting `condition`: those that don't fit it, or the
  second and later ones of a name, or the fewest there are to take out for the rest to share a
  type. None for a condition on the deck's size.
  """
  def breaking(condition, cards, minimum \\ @minimum_deck)
  def breaking({:more_than_minimum, _}, _cards, _minimum), do: []

  def breaking({:each, filters, :different_name}, cards, _minimum) do
    of_kind = Enum.filter(cards, &fits?(&1, filters))
    of_kind -- Enum.uniq_by(of_kind, & &1.name)
  end

  def breaking({:each, filters, :shares_type}, cards, _minimum) do
    of_kind = Enum.filter(cards, &fits?(&1, filters))

    of_kind
    |> Enum.flat_map(& &1.types)
    |> Enum.uniq()
    |> Enum.map(fn type -> Enum.reject(of_kind, &(type in &1.types)) end)
    |> Enum.min_by(&length/1, fn -> [] end)
  end

  def breaking(condition, cards, _minimum), do: Enum.reject(cards, &allows?(condition, &1))

  @doc "Whether `card` alone could be in a deck that meets `condition`."
  def allows?({:each, filters, {:fits, required}}, card),
    do: not fits?(card, filters) or fits?(card, required)

  def allows?({:none, filters, barred}, card),
    do: not (fits?(card, filters) and fits?(card, barred))

  def allows?({:only, kinds}, card), do: Enum.any?(kinds, &fits?(card, &1))
  def allows?(_condition, _card), do: true

  @doc """
  The parts of `pool` in which every deck meets `condition` (its size apart): one, or one for each
  type its cards could share.
  """
  def restrict({:each, filters, :different_name}, pool) do
    {of_kind, others} = Enum.split_with(pool, &fits?(&1, filters))
    [others ++ Enum.uniq_by(of_kind, & &1.name)]
  end

  def restrict({:each, filters, :shares_type}, pool) do
    {of_kind, others} = Enum.split_with(pool, &fits?(&1, filters))

    for type <- of_kind |> Enum.flat_map(& &1.types) |> Enum.uniq(),
        do: others ++ Enum.filter(of_kind, &(type in &1.types))
  end

  def restrict(condition, pool), do: [Enum.filter(pool, &allows?(condition, &1))]

  @doc """
  Whether `card` would do in a deck of `pool`'s cards in the colours `main` that meets
  `condition`: it breaks it no more than the pool already does. A condition on the deck's
  size wants cards it can play.
  """
  def suits?({:more_than_minimum, _}, card, _pool, main),
    do: not Card.land?(card) and Card.colours(card) -- main == []

  def suits?(condition, card, pool, _main),
    do: length(breaking(condition, [card | pool])) <= length(breaking(condition, pool))

  @doc "The size of the smallest deck that can meet `condition`."
  def deck_size(condition, minimum \\ @minimum_deck)
  def deck_size({:more_than_minimum, n}, minimum), do: minimum + n
  def deck_size(_condition, minimum), do: minimum

  @doc "What `card`'s condition says, as printed."
  def text(%Card{text: text}) do
    case Regex.run(~r/^Companion — ([^(\n]+?)\.? *(?:\(|$)/m, text || "") do
      [_, condition] -> condition
      _ -> ""
    end
  end

  defp fits?(card, filters), do: Enum.all?(filters, &Target.card_holds?(card, &1))
end
