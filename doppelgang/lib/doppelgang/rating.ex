defmodule Doppelgang.Rating do
  @moduledoc """
  How much a drafting bot wants a card, on a rough 0–5 scale.

  The starting point is a hand-written heuristic read off the card: stats
  for cost on creatures, plus bonuses for removal, card draw, counterspells,
  tokens and evasive keywords, minus a penalty for very expensive cards
  (removal, draw and the rest are read from its oracle text). It's crude on
  purpose: it only has to be a sane prior, because `learned/2` corrects it
  from the results of drafted decks, and that correction is the learning
  part of the loop.

  `values/1` is the heuristic with the corrections learned so far added
  (`priv/rating_corrections.txt`: card name, tab, correction; `#` starts a
  comment line). Values are `%{name => value}`, as `Doppelgang.Draft` and
  `Doppelgang.Deckbuilder` take them.
  """

  alias Doppelgang.{Card, Cube}

  @keyword_bonus %{
    flying: 0.7,
    menace: 0.3,
    deathtouch: 0.4,
    lifelink: 0.3,
    first_strike: 0.3,
    double_strike: 0.6,
    trample: 0.2,
    haste: 0.2,
    hexproof: 0.3,
    vigilance: 0.1
  }
  @ward_bonus 0.2

  @removal [
    {~r/(destroy|exile) (all|each) (creatures|nonland|creature)|deals? (\d+|x) damage to each creature|all creatures get -/,
     1.6},
    {~r/(destroy|exile) target (non\w+ )?(creature|nonland permanent|permanent|attacking|blocking|tapped creature)/,
     2.2},
    {~r/deals? (\d+|x) damage to (any target|target (non\w+ )?creature|target attacking|target blocking|target creature or planeswalker)/,
     1.8},
    {~r/target creature (an opponent controls )?gets -\d+\/-\d+|target creature gets -x\/-x/,
     1.6},
    {~r/enchanted creature can't attack or block|enchanted creature doesn't untap/, 1.4},
    {~r/fights (target|another target|up to one target)|deals damage equal to its power to (target|another target)/,
     1.2},
    {~r/return target (creature|nonland permanent)[^.]* to (its|their) owner's hand/, 0.8}
  ]

  @corrections_path Path.join([__DIR__, "..", "..", "priv", "rating_corrections.txt"])
  @external_resource @corrections_path

  @corrections (if File.exists?(@corrections_path) do
                  @corrections_path
                  |> File.read!()
                  |> String.split("\n", trim: true)
                  |> Enum.reject(&String.starts_with?(&1, "#"))
                  |> Map.new(fn line ->
                    [name, value] = String.split(line, "\t")
                    {name, String.to_float(value)}
                  end)
                else
                  %{}
                end)

  @doc "The corrections learned so far, as `%{name => correction}`."
  def corrections, do: @corrections

  @doc "Every card's value: the heuristic with the learned corrections added."
  def values(cards), do: combine(heuristic(cards), @corrections)

  @doc "Heuristic value for every card, as `%{name => value}`."
  def heuristic(cards) do
    Map.new(cards, fn card -> {card.name, value(card)} end)
  end

  @doc "Heuristic value of one card."
  def value(%Card{} = card) do
    if Cube.land?(card), do: land_value(card), else: spell_value(card)
  end

  # Dual lands help whoever is in their colours; utility lands barely register.
  defp land_value(card), do: if(length(Cube.colours(card)) >= 2, do: 1.2, else: 0.3)

  defp spell_value(%Card{} = card) do
    text = String.downcase(card.text || "")
    # Delve and friends make a card much cheaper than its printed cost.
    discount = if text =~ ~r/\b(delve|affinity for|convoke|improvise)\b/, do: 2, else: 0
    mana_value = max(Card.mana_value(card) - discount, 0)

    base = if Cube.creature?(card), do: creature_value(card, mana_value), else: 0.5

    (base + removal(text, card) + draw(text) + other(text) - cost_penalty(mana_value))
    |> max(0.0)
    |> Float.round(2)
  end

  defp creature_value(card, mana_value) do
    stats = (card.power || mana_value) + (card.toughness || mana_value) - 2 * mana_value + 1

    keywords =
      Enum.sum(for k <- card.keywords, is_atom(k), do: Map.get(@keyword_bonus, k, 0)) +
        if(card.ward, do: @ward_bonus, else: 0)

    1.0 + clamp(stats * 0.35, -0.6, 1.5) + keywords
  end

  defp removal(text, card) do
    best =
      @removal
      |> Enum.filter(fn {regex, _} -> Regex.match?(regex, text) end)
      |> Enum.map(&elem(&1, 1))
      |> Enum.max(fn -> 0.0 end)

    if best > 0 and :instant in card.types, do: best + 0.2, else: best
  end

  defp draw(text) do
    cond do
      text =~ ~r/draw (three|x) cards/ -> 1.8
      text =~ ~r/draw two cards/ -> 1.3
      text =~ ~r/draw a card/ -> 0.7
      text =~ ~r/scry|surveil/ -> 0.2
      true -> 0.0
    end
  end

  defp other(text) do
    counter =
      if text =~ ~r/counter target (spell|noncreature|creature|instant)/, do: 1.0, else: 0.0

    tokens = if text =~ ~r/create[^.]*token/, do: 0.6, else: 0.0

    recursion =
      if text =~ ~r/return (target|up to one target|another target)[^.]*card from your graveyard/,
        do: 0.6,
        else: 0.0

    enters = if text =~ ~r/when [^.]* enters/, do: 0.3, else: 0.0
    counter + tokens + recursion + enters
  end

  defp cost_penalty(mana_value) when mana_value >= 6, do: 0.4 * (mana_value - 5)
  defp cost_penalty(_), do: 0.0

  defp clamp(x, lo, hi), do: x |> max(lo) |> min(hi)

  @doc """
  Corrections learned from played decks: for each card, how much more (or
  less) often decks that maindecked it won than the 50% average, shrunk
  toward zero by `prior` pseudo-games so a card seen in a few decks doesn't
  swing wildly (a deck's games aren't independent evidence: the default
  prior of 100 games is about 14 decks of 7 games). `card_stats` is
  `%{name => %{wins: w, games: g}}`. Returned in rating units (`scale` ×
  win-rate delta), ready to add to the heuristic.
  """
  def learned(card_stats, opts \\ []) do
    prior = Keyword.get(opts, :prior, 100)
    scale = Keyword.get(opts, :scale, 10.0)

    Map.new(card_stats, fn {name, %{wins: wins, games: games}} ->
      shrunk = (wins + prior * 0.5) / (games + prior)
      {name, Float.round(scale * (shrunk - 0.5), 2)}
    end)
  end

  @doc "Heuristic values with learned corrections added on top."
  def combine(heuristic, learned) do
    Map.new(heuristic, fn {name, v} -> {name, max(v + Map.get(learned, name, 0.0), 0.0)} end)
  end
end
