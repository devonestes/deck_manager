defmodule Doppelgang.Agents.Outcome do
  @moduledoc """
  What a play leaves behind: how the rule-based agent judges what none of its rules know, without naming a card or an effect.

  The rules know plays by what they are mostly for (`Doppelgang.Card.role/1`). What fits none of that they never made of their own
  accord, and nobody they imagine playing did: fights, searching for lands, sweepers, cards back from the graveyard, taking
  a creature for a turn, most abilities. Every look ahead then took such a card for a dead one, and decks whose cards are
  nearly all of the known kinds were imagined, and learned, to be better than they are.

  So when the agent would otherwise pass, it plays the turn out to its end on one guess of the hidden cards, with each such
  play and without any, and makes the best play if what the players then have (`material/2`) is better for us than without: `play/3`. That is
  asked in its main phases (before the attack a play has to gain clearly, for it takes the mana of what comes after), and at
  the end of the opponent's turn, when open mana is about to be lost. A play that gains nothing stays in hand.

  The same for how such a spell is made: its modes and targets are those that leave it best off once it has resolved, two targets
  weighed together (`choice/4`).

  `outcome:` is how much of this an agent does: `true` (the default) all of it, `:late` not before the attack, which has a whole combat to play out for each
  play (the players the lookahead imagines, `Doppelgang.Agents.Consider`), `:choices` only modes and targets (those in a turn played out here), `false`
  nothing (those in a choice played out here): nothing is imagined within what is imagined without end.
  """

  alias Doppelgang.{Card, Characteristics}
  alias Doppelgang.Agents.{Consider, Fight, Ready}

  # In `Fight.value/2`'s terms: a card in hand, a point of life, a land, and a land more once there are plenty.
  @card 2.0
  @life 0.15
  @land 2.5
  @spare_land 0.5
  @plenty 6
  # Won or lost.
  @over 1000.0

  # What a play has to gain: before the attack; an ability, which will be there again; an instant of the kinds that have their moment
  # elsewhere (the attack, the blocks, the stack), at the end of the opponent's turn; anything else no less than its card.
  @before_attack 1.0
  @ability 0.25
  @sooner 1.5
  @elsewhere [:removal, :burn, :counter, :pump]
  # Plays looked at in one position, and ways to make one.
  @plays 4
  @ways 20

  @doc "The play to make rather than pass, or nil."
  def play(view, options, %{outcome: how, deck: deck, opponent_deck: theirs} = config)
      when how in [true, :late] and deck != nil and theirs != nil do
    with moment when moment != nil <- moment(view),
         true <- how == true or moment != :before_attack,
         [_ | _] = plays <- options |> Enum.filter(&unknown?(view, &1, moment)) |> cheapest(view) do
      once({view.turn, view.step, view.next_id, plays}, fn ->
        best(view, plays, moment, config)
      end)
    else
      _ -> nil
    end
  end

  def play(_view, _options, _config), do: nil

  # A position is asked about at every priority: once is enough. (A state's ids only grow, and every imagined game goes on from its own.)
  defp once(key, fun) do
    case Process.get({__MODULE__, :last}) do
      {^key, found} ->
        found

      _ ->
        found = fun.()
        Process.put({__MODULE__, :last}, {key, found})
        found
    end
  end

  defp best(view, plays, moment, config) do
    over? = &(&1.turn != view.turn)
    lines = [[:pass] | Enum.map(plays, &[&1])]

    case Consider.leaves(view, config, lines, over?, outcome: :choices) do
      [without | with_plays] when without != nil ->
        base = material(without, view.player)

        found =
          for {play, state} <- Enum.zip(plays, with_plays),
              state != nil,
              gain = material(state, view.player) - base,
              gain >= least(view, play, moment),
              do: {gain, play}

        if found != [], do: found |> Enum.max_by(&elem(&1, 0)) |> elem(1)

      _ ->
        nil
    end
  end

  defp least(view, play, moment) do
    card = if elem(play, 0) in [:cast, :cast_with], do: card(view, elem(play, 1))

    cond do
      moment == :before_attack -> @before_attack
      card == nil -> @ability
      Card.role(card) in @elsewhere and any_time?(card) -> @sooner
      true -> 0.0
    end
  end

  defp moment(%{stack: [], active: me, player: me, step: :main1}), do: :before_attack
  defp moment(%{stack: [], active: me, player: me, step: :main2}), do: :own_end
  defp moment(%{stack: [], active: a, player: me, step: :end}) when a != me, do: :their_end
  defp moment(_view), do: nil

  defp unknown?(view, {:cast, id}, moment), do: spell?(card(view, id), moment)
  defp unknown?(view, {:cast_with, id, _}, moment), do: spell?(card(view, id), moment)
  defp unknown?(view, {:flashback, id}, moment), do: spell?(card(view, id), moment)

  # Using a creature that then can't block waits for the end of their turn.
  defp unknown?(view, {:activate, id, i} = option, moment) do
    with %{} = source <- Enum.find(view.battlefield, &(&1.id == id)),
         %{kind: :activated} = ability <- Enum.at(Characteristics.abilities(view, source), i) do
      not Map.get(ability, :loyalty, false) and Ready.ability(view, option) == nil and
        (moment in [:their_end, :before_attack] or Map.get(ability, :sorcery, false) or
           not (:tap in ability.cost and Characteristics.creature?(view, source)))
    else
      _ -> false
    end
  end

  defp unknown?(_view, {:activate_in_graveyard, _, _}, moment), do: moment != :before_attack
  defp unknown?(_view, {:activate_in_hand, _, _}, moment), do: moment != :before_attack
  defp unknown?(_view, _option, _moment), do: false

  defp spell?(%{spell: spell, enchant: nil} = card, moment) when spell != nil do
    if any_time?(card),
      do: moment == :their_end or (moment == :own_end and Card.role(card) not in @elsewhere),
      else: moment != :their_end
  end

  defp spell?(_card, _moment), do: false

  defp any_time?(card), do: Card.instant?(card) or :flash in card.keywords

  defp card(view, id) do
    me = view.players[view.player]
    zones = view.hand ++ me.graveyard ++ (Map.get(me, :exile) || [])
    with %{card: card} <- Enum.find(zones, &(&1.id == id)), do: card
  end

  # The dearest first: they are the hardest to have mana for.
  defp cheapest(plays, view) do
    plays
    |> Enum.uniq_by(&Consider.label(view, &1))
    |> Enum.sort_by(fn play ->
      case card(view, elem(play, 1)) do
        nil -> 0
        card -> -Card.mana_value(card)
      end
    end)
    |> Enum.take(@plays)
  end

  @doc """
  The one of `options` (targets, modes) to choose for the spell being cast, by what it leaves once everything has resolved; nil when that can't
  be told or makes no difference. `sort`: which kind of decision may follow to be weighed together with it.
  """
  def choice(view, options, config, sort \\ :target)

  def choice(
        view,
        [_, _ | _] = options,
        %{outcome: how, deck: deck, opponent_deck: theirs} = config,
        sort
      )
      when how in [true, :late, :choices] and deck != nil and theirs != nil do
    settled? = fn s -> s.stack == [] and Doppelgang.decision(s).kind == :priority end
    found = Consider.ways(view, config, options, sort, @ways, settled?, outcome: false)

    scored =
      for {option, state} <- found, state != nil, do: {option, material(state, view.player)}

    case scored |> Enum.map(&elem(&1, 1)) |> Enum.uniq() do
      [_, _ | _] -> scored |> Enum.max_by(&elem(&1, 1)) |> elem(0)
      _ -> nil
    end
  end

  def choice(_view, _options, _config, _sort), do: nil

  @doc "What `player` has more than the opponent: creatures and other permanents, cards in hand, life, lands; the game itself when it is over."
  def material(game, player) do
    case Doppelgang.result(game) do
      %{winner: ^player} ->
        @over

      %{winner: nil} ->
        0.0

      %{winner: _} ->
        -@over

      nil ->
        Enum.sum(for p <- game.order, do: if(p == player, do: 1, else: -1) * holdings(game, p))
    end
  end

  defp holdings(game, p) do
    own = Enum.filter(game.battlefield, &(&1.controller == p))

    {lands, others} =
      Enum.split_with(own, &(Card.land?(&1.card) and not Characteristics.creature?(game, &1)))

    n = length(lands)

    Enum.sum(for o <- others, do: Fight.value(game, o)) + @card * length(game.players[p].hand) +
      @life * min(game.players[p].life, 20) + @land * min(n, @plenty) +
      @spare_land * max(n - @plenty, 0)
  end
end
