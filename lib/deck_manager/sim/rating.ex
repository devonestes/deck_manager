defmodule DeckManager.Sim.Rating do
  @moduledoc """
  How much a bot wants a card, on a rough 0–5 scale.

  The starting point is a hand-written heuristic read off Scryfall data: stats
  for cost on creatures, plus bonuses for removal, card draw, counterspells,
  tokens and evasive keywords, minus a penalty for very expensive cards. It's
  crude on purpose. It only has to be a sane prior, because `learned/2`
  corrects it from the simulated results, and that correction is the
  "learning" part of the loop.
  """

  alias DeckManager.Card
  alias DeckManager.Sim.Cube

  @keyword_bonus %{
    "Flying" => 0.7,
    "Menace" => 0.3,
    "Deathtouch" => 0.4,
    "Lifelink" => 0.3,
    "First strike" => 0.3,
    "Double strike" => 0.6,
    "Trample" => 0.2,
    "Haste" => 0.2,
    "Hexproof" => 0.3,
    "Vigilance" => 0.1,
    "Ward" => 0.2
  }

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

  @doc "Heuristic value for every card, as `%{name => value}`."
  def heuristic(cards) do
    Map.new(cards, fn card -> {card.name, value(card)} end)
  end

  @doc "Heuristic value of one card."
  def value(%Card{} = card) do
    if Cube.land?(card), do: land_value(card), else: spell_value(card)
  end

  # Dual lands help whoever is in their colors; utility lands barely register.
  defp land_value(%Card{color_identity: identity}) when length(identity) >= 2, do: 1.2
  defp land_value(_), do: 0.3

  defp spell_value(%Card{} = card) do
    text = String.downcase(card.oracle_text || "")
    # Delve and friends make a card much cheaper than its printed cost.
    discount = if text =~ ~r/\b(delve|affinity for|convoke|improvise)\b/, do: 2, else: 0
    cmc = max((card.cmc || 0) - discount, 0)

    base = if Cube.creature?(card), do: creature_value(card, cmc), else: 0.5

    (base + removal(text, card) + draw(text) + other(text) - cost_penalty(cmc))
    |> max(0.0)
    |> Float.round(2)
  end

  defp creature_value(card, cmc) do
    stats = num(card.power, cmc) + num(card.toughness, cmc) - 2 * cmc + 1
    keywords = card.keywords |> Enum.map(&Map.get(@keyword_bonus, &1, 0)) |> Enum.sum()
    1.0 + clamp(stats * 0.35, -0.6, 1.5) + keywords
  end

  defp removal(text, card) do
    best =
      @removal
      |> Enum.filter(fn {regex, _} -> Regex.match?(regex, text) end)
      |> Enum.map(&elem(&1, 1))
      |> Enum.max(fn -> 0.0 end)

    instant? = String.contains?(card.type_line || "", "Instant")
    if best > 0 and instant?, do: best + 0.2, else: best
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

    etb = if text =~ ~r/when [^.]* enters/, do: 0.3, else: 0.0
    counter + tokens + recursion + etb
  end

  defp cost_penalty(cmc) when cmc >= 6, do: 0.4 * (cmc - 5)
  defp cost_penalty(_), do: 0.0

  # "*" and "X" power/toughness: assume roughly on-curve stats.
  defp num(value, cmc) do
    case Integer.parse(value || "") do
      {n, _} -> n
      :error -> cmc
    end
  end

  defp clamp(x, lo, hi), do: x |> max(lo) |> min(hi)

  @doc """
  Corrections learned from simulated drafts: for each card, how much more (or
  less) often decks that maindecked it won than the 50% average, shrunk toward
  zero by `prior` pseudo-games so a card seen in a few decks doesn't swing
  wildly. A deck plays 7 games, so those games aren't independent evidence;
  the default prior of 100 games is about 14 decks. Returned in rating units (`scale` × win-rate delta), ready to add to
  the heuristic.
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
