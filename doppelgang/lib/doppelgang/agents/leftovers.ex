defmodule Doppelgang.Agents.Leftovers do
  @moduledoc """
  What the rule-based agent casts when it would otherwise pass: spells whose worth neither
  its rules by role (`Doppelgang.Agents.Spells`) nor the lookahead
  (`Doppelgang.Agents.Consider`) can see, judged by their effects, never by name:

    * an Aura that makes a land a creature: a creature that can attack at once if it has
      haste; one that has a land make more mana, while there's something to spend it on
    * cards put from its graveyard onto the battlefield, or back into its hand: what comes back
      against what the spell costs
    * a permanent sacrificed to cast it for cards, or for a card put onto the battlefield from
      its library: what it gets against what it gives up (`worth_sacrificing?/3`)
    * a card with the name of a creature on the battlefield, from its library
    * "exile the top X cards of your library, you may play them": at the end of the opponent's
      turn, for as much mana as it has left
    * exiling and returning a permanent: one of its own that's about to die, that does something
      as it enters or that an Aura of theirs holds, or a token of theirs, which doesn't return
    * a permanent card in exile it may cast

  A spell with an effect not named here is left to the rest of the agent. What it knows of its
  library is what a player does: its decklist, less the cards it has seen since.
  """

  alias Doppelgang.{Card, Characteristics, Target}
  alias Doppelgang.Agents.{Fight, Spells}

  # What a card drawn is worth, in `Fight.value/2`'s terms.
  @card 2.0

  # What a permanent put onto the battlefield, or a card returned, must be worth for each mana.
  @per_mana 0.7

  # The cards it keeps in its library when it exiles cards from it.
  @library_kept 10

  @doc "A spell to cast rather than pass, or nil."
  def to_cast(view, options, config) do
    from_hand =
      for {:cast, id} = option <- options,
          object = object(view.hand, id),
          object != nil,
          worth = worth(view, object, options, config),
          do: {worth, option}

    from_exile =
      for {:cast_with, id, basis} = option <- options,
          basis in [:may_play, :may_cast],
          object = object(view.players[view.player].exile, id),
          object != nil,
          worth = exiled_worth(view, object.card),
          do: {worth, option}

    case from_hand ++ from_exile do
      [] -> nil
      found -> found |> Enum.max_by(&elem(&1, 0)) |> elem(1)
    end
  end

  # What casting it now is worth, or nil for not now.
  defp worth(view, %{card: card}, options, config) do
    case kind(card) do
      :land_creature -> if aura_now?(view, card, options), do: body(card.static)
      :land_mana -> if aura_now?(view, card, options) and mana_wanted?(view, card), do: 1.0
      :reanimate -> if main?(view, :main2), do: reanimated(view, card)
      :recover -> if resupply?(view, card), do: recovered(view, card)
      :sacrifice -> if sacrifice_now?(view, card), do: sacrifice_worth(view, card, config)
      :namesake -> if their_end_step?(view), do: namesake_worth(view, card, config)
      :exile_to_play -> if their_end_step?(view), do: exile_worth(view, card)
      :blink -> with {_, worth} <- blink_best(view, card), do: worth
      nil -> nil
    end
  end

  defp kind(%{enchant: enchant} = card) when enchant != nil do
    cond do
      not land_only?(enchant) -> nil
      Fight.animates?(card) -> :land_creature
      makes_mana?(card) -> :land_mana
      true -> nil
    end
  end

  defp kind(%{spell: %{effects: [_ | _] = effects}} = card) do
    cond do
      sacrifices(card) != [] ->
        :sacrifice

      reanimates?(card) ->
        :reanimate

      recovers?(card) ->
        :recover

      match?([{:blink, 0}], effects) or match?([{:blink, 0, _}], effects) ->
        :blink

      namesake?(card) ->
        :namesake

      match?(
        [{:exile_top, {:amount, :x}, :you}, may] when elem(may, 0) == :may_play_exiled,
        effects
      ) and
          Card.instant?(card) ->
        :exile_to_play

      true ->
        nil
    end
  end

  defp kind(_card), do: nil

  ## Auras for lands

  defp land_only?({:permanent, filters}) when is_list(filters),
    do: Keyword.keyword?(filters) and filters[:types] == [:land]

  defp land_only?(_requirement), do: false

  defp makes_mana?(%{static: %{abilities: abilities}}),
    do: Enum.any?(abilities, &(&1.kind == :mana))

  defp makes_mana?(_card), do: false

  defp body(%{base: {power, toughness}}), do: 1.0 * power + 0.5 * toughness
  defp body(_static), do: 1.0

  # Before attacking if that matters for the attack (haste, a counter for a creature it has),
  # but not with mana a creature in hand needs; else after.
  defp aura_now?(view, card, options) do
    early? =
      :haste in Map.get(card.static, :keywords, []) or
        (card.triggers != [] and mine(view) != [])

    main?(view, :main2) or
      (early? and main?(view, :main1) and not creature_waits?(view, card, options))
  end

  defp creature_waits?(view, card, options) do
    left = mana_open(view) - Card.mana_value(card)

    Enum.any?(options, fn
      {:cast, id} ->
        other = object(view.hand, id).card
        Card.creature?(other) and Card.mana_value(other) > left

      _ ->
        false
    end)
  end

  # Something in hand that costs more than it could spend, or that it couldn't cast besides
  # another; or a counter that comes with it.
  defp mana_wanted?(view, card) do
    lands = Enum.count(view.battlefield, &(&1.controller == view.player and Card.land?(&1.card)))
    others = Enum.reject(view.hand, &(&1.card.name == card.name or Card.land?(&1.card)))

    (card.triggers != [] and mine(view) != []) or
      Enum.sum(Enum.map(others, &Card.mana_value(&1.card))) > lands
  end

  ## From the graveyard

  defp reanimates?(%{spell: %{effects: [first | _] = effects}} = card) do
    returns? =
      case first do
        {:return_to_battlefield, 0} -> own_graveyard?(List.first(Card.targets(card)))
        {:each, requirement, [{:return_to_battlefield, :each}]} -> own_graveyard?(requirement)
        _ -> false
      end

    # What else it does is for what came back, or its own creatures.
    returns? and
      Enum.all?(tl(effects), fn e ->
        match?({:if, _, [{:put_counters, :p1p1, _, :entered}], []}, e) or
          match?({:distribute, :p1p1, _, _}, e)
      end)
  end

  defp reanimated(view, card) do
    legends = for o <- mine_all(view), :legendary in o.card.supertypes, do: o.card.name

    back =
      for o <- returnable(view, card),
          o.card.name not in legends,
          not Spells.backfires?(view, o.card),
          do: reward(view, o)

    worth =
      case hd(card.spell.effects) do
        {:each, _, _} -> Enum.sum(back)
        _ -> Enum.max(back, fn -> 0.0 end)
      end

    counters =
      Enum.sum(for {:distribute, :p1p1, n, _} <- card.spell.effects, is_integer(n), do: n)

    creature? = mine(view) != [] or Enum.any?(returnable(view, card), &Card.creature?(&1.card))
    worth = if creature?, do: worth + counters, else: worth
    if back != [] and worth >= @per_mana * Card.mana_value(card), do: worth
  end

  # The cards in its graveyard the spell's first instruction could put onto the battlefield.
  defp returnable(view, card) do
    requirement =
      case hd(card.spell.effects) do
        {:each, requirement, _} -> requirement
        _ -> hd(Card.targets(card))
      end

    in_graveyard(view, requirement)
  end

  defp in_graveyard(view, requirement) do
    for {:card, id} <- Target.candidates(view, requirement, view.player, nil),
        o = object(view.players[view.player].graveyard, id),
        do: o
  end

  defp own_graveyard?(:creature_card_in_your_graveyard), do: true

  defp own_graveyard?(requirement) when is_tuple(requirement),
    do: elem(requirement, 0) == :card_in_your_graveyard

  defp own_graveyard?(_requirement), do: false

  # Nothing but cards returned to its hand.
  defp recovers?(%{spell: %{effects: effects}} = card) do
    targets = Card.targets(card)

    targets != [] and Enum.all?(targets, &own_graveyard?/1) and
      Enum.all?(effects, &match?({:return_to_hand, i} when is_integer(i), &1))
  end

  defp recovered(view, card) do
    best =
      for requirement <- Card.targets(card),
          cards = in_graveyard(view, requirement),
          cards != [],
          do: cards |> Enum.map(&Card.mana_value(&1.card)) |> Enum.max()

    room? = length(view.hand) + length(best) <= 8

    if room? and Enum.sum(best) >= Card.mana_value(card), do: @card * length(best)
  end

  ## Sacrificing for something

  @doc """
  Whether a spell in hand that costs a sacrifice gets more than it gives up: cards drawn, or
  the best card of its decklist it may still find to put onto the battlefield, against the
  permanent it would sacrifice and the spell itself.
  """
  def worth_sacrificing?(view, {:cast, id}, config) do
    case object(view.hand, id) do
      %{card: %{spell: %{}} = card} -> sacrifice_worth(view, card, config) != nil
      _ -> false
    end
  end

  def worth_sacrificing?(_view, _option, _config), do: false

  # An instant also with what's about to die anyway.
  defp sacrifice_now?(view, card) do
    resupply?(view, card) or
      (Card.instant?(card) and
         Enum.any?(sacrifices(card), fn requirement ->
           Enum.any?(
             mine_all(view),
             &(Target.matches?(view, &1, requirement, view.player) and Spells.doomed?(view, &1))
           )
         end))
  end

  defp sacrifice_worth(view, card, config) do
    with [requirement] <- sacrifices(card),
         [_ | _] = ids <- matching(view, requirement),
         %{} = given <- given_up(view, ids),
         gain when gain != nil <- gain(view, card, given, config),
         net = gain - @card - lost(view, given),
         true <- net >= 0 do
      net
    else
      _ -> nil
    end
  end

  defp sacrifices(card),
    do: for({:sacrifice_a, requirement} <- card.additional_costs, do: requirement)

  defp matching(view, requirement) do
    for o <- mine_all(view), Target.matches?(view, o, requirement, view.player), do: o.id
  end

  @doc "What it sacrifices for a cost, of the permanents `ids`: `Spells.fodder/2`, else the least valuable."
  def given_up(view, ids) do
    Spells.fodder(view, ids) ||
      ids |> Enum.map(&object(view.battlefield, &1)) |> Enum.min_by(&Fight.value(view, &1))
  end

  # What it loses with a permanent: nothing with one that's about to die.
  defp lost(view, o) do
    cond do
      Spells.doomed?(view, o) -> 0.0
      Characteristics.creature?(view, o) -> Fight.value(view, o)
      o.token -> 0.5
      true -> reward(view, o)
    end
  end

  # What the spell gets it, or nil if it does anything else.
  defp gain(view, card, given, config) do
    Enum.reduce_while(card.spell.effects, 0.0, fn effect, sum ->
      case effect do
        {:draw, n, :you} when is_integer(n) ->
          {:cont, sum + @card * n}

        {:gain_life, {:amount, :cost_sacrificed_mana_value}, :you} ->
          {:cont, sum + 0.15 * Card.mana_value(given.card)}

        {:create_tokens, n, _} when is_integer(n) ->
          {:cont, sum + 0.5 * n}

        # What it would have cost to cast besides.
        {:search_card, filters, :battlefield} ->
          {:cont, sum + best_in_library(view, filters, config)}

        {:if, _, [{:scry, _, :you}], []} ->
          {:cont, sum}

        _ ->
          {:halt, nil}
      end
    end)
  end

  defp best_in_library(view, filters, config) do
    view
    |> library(config)
    |> Enum.filter(fn card -> Enum.any?(filters, &found_by?(card, &1)) end)
    |> Enum.map(&card_reward/1)
    |> Enum.max(fn -> 0.0 end)
  end

  defp found_by?(card, filter) when is_list(filter) do
    Enum.all?(filter, fn
      {:types, types} -> Enum.any?(types, &(&1 in card.types))
      {:subtypes, subtypes} -> Enum.any?(subtypes, &(&1 in card.subtypes))
      {:colours, colours} -> Enum.any?(colours, &(&1 in Card.colours(card)))
      _ -> false
    end)
  end

  defp found_by?(_card, _filter), do: false

  # The cards of its decklist it hasn't seen: in its library, or (what it exiled or shuffled
  # away face down aside) nowhere it could know of.
  defp library(_view, %{deck: nil}), do: []

  defp library(view, %{deck: deck}) do
    me = view.player
    player = view.players[me]

    seen =
      for o <- view.hand ++ view.battlefield ++ view.stack ++ player.graveyard ++ player.exile,
          o.owner == me,
          do: o.card.name

    Enum.map(deck -- seen, &Card.get/1)
  end

  @doc """
  The best of the cards found by a search for a card to put onto the battlefield that a
  permanent was sacrificed for.
  """
  def best_found(found), do: Enum.max_by(found, &card_reward(&1.card))

  @doc "Whether the search under way is for such a card."
  def sacrificed_search?(%{pending: {:resolving, id, {:search, _, _, :battlefield}, _}} = view) do
    case object(view.stack, id) do
      %{ability: nil, card: card} -> sacrifices(card) != []
      _ -> false
    end
  end

  def sacrificed_search?(_view), do: false

  ## A card with the same name

  defp namesake?(%{spell: %{effects: [{:search_card, [filter], to}]}})
       when is_list(filter) and to in [:battlefield, :battlefield_tapped],
       do: {:named, {:target, 0}} in filter

  defp namesake?(_card), do: false

  defp namesake_worth(view, card, config) do
    with %{additional_each: %{less: n, cost: {:exile_a, {:hand, colour}}}} <- card do
      cards = Enum.count(view.hand, &(colour in Card.colours(&1.card))) - 1
      mana = mana_open(view) - length(Card.coloured_symbols(card))

      best =
        for(
          k <- 0..max(cards, 0),
          do: namesake_reached(view, card, mana + n * k, config) - @card * k
        )
        |> Enum.max()

      if best >= 2.5, do: best
    else
      _ ->
        x = mana_open(view) - length(Card.coloured_symbols(card))
        worth = namesake_reached(view, card, x, config)
        if worth >= 2.5, do: worth
    end
  end

  @doc """
  What a spell with X that finds a card with its target's name finds at best with X as `x`, or
  nil for a spell that does something else.
  """
  def reached(view, card, x, config) do
    if namesake?(card), do: namesake_reached(view, card, x, config)
  end

  defp namesake_reached(view, card, x, config) do
    requirement = Target.with_x(hd(Card.targets(card)), x)

    Target.candidates(view, requirement, view.player, nil, card)
    |> Enum.map(&namesake_value(view, &1, config))
    |> Enum.max(fn -> 0.0 end)
  end

  defp namesake_value(view, {:permanent, id}, config) do
    name = object(view.battlefield, id).card.name

    case Enum.find(library(view, config), &(&1.name == name)) do
      nil -> 0.0
      card -> if :legendary in card.supertypes, do: 0.0, else: card_reward(card)
    end
  end

  defp namesake_value(_view, _target, _config), do: 0.0

  ## Cards exiled to play

  defp exile_worth(view, card) do
    x = mana_open(view) - length(Card.coloured_symbols(card))
    me = view.players[view.player]
    if x >= 2 and me.library >= x + @library_kept and length(view.hand) <= 5, do: @card
  end

  defp exiled_worth(view, card) do
    if main?(view, :main2) and Card.permanent?(card) and card.enchant == nil and
         not Card.land?(card) and not Spells.backfires?(view, card),
       do: max(card_reward(card), 0.5)
  end

  ## Exiling and returning

  # The best permanent to exile and return now with what that's worth, or nil.
  defp blink_best(view, card) do
    view
    |> Target.candidates(hd(Card.targets(card)), view.player, nil, card)
    |> Enum.flat_map(fn {:permanent, id} ->
      worth = blink_worth(view, object(view.battlefield, id))
      if worth >= 2.0, do: [{id, worth}], else: []
    end)
    |> Enum.max_by(&elem(&1, 1), fn -> nil end)
  end

  defp blink_worth(view, o) do
    mine? = o.controller == view.player
    quiet? = their_end_step?(view) or main?(view, :main2)

    cond do
      # 111.8: a token that has left the battlefield can't come back.
      o.token -> if mine? or not quiet?, do: 0.0, else: Fight.value(view, o)
      not mine? -> 0.0
      Spells.doomed?(view, o) -> max(Fight.value(view, o), entering(view, o.card))
      not quiet? -> 0.0
      held?(view, o) -> card_reward(o.card)
      true -> if their_end_step?(view), do: entering(view, o.card), else: 0.0
    end
  end

  # An opponent's Aura that makes it worse.
  defp held?(view, o) do
    Enum.any?(
      view.battlefield,
      &(&1.attached_to == o.id and &1.controller != view.player and &1.card.enchant != nil and
          Card.role(&1.card) == :removal)
    )
  end

  # What a permanent does as it enters.
  defp entering(view, card) do
    if Spells.backfires?(view, card) do
      0.0
    else
      Enum.sum(
        for %{when: {:enters, :self, _}, effects: effects} <- card.triggers, effect <- effects do
          case effect do
            {:draw, n, :you} when is_integer(n) -> @card * n
            {:create_tokens, n, _} when is_integer(n) -> @card * n
            {kind, _, _} when kind in [:search_card, :search_land] -> @card
            {:return_to_hand, _} -> @card
            {:damage, n, _} when is_integer(n) -> 0.75 * n
            {kind, _} when kind in [:destroy, :exile] -> @card
            {:gain_life, n, :you} when is_integer(n) -> 0.25 * n
            _ -> 0.0
          end
        end
      )
    end
  end

  ## Targets

  @doc """
  The target for one of these spells as it's cast, or nil to leave it to the caller: for one
  that exiles a permanent and returns it, its own (or a token of theirs); for one that finds a
  card with its target's name, the creature it has another of.
  """
  def target(view, %{ability: nil, card: card} = spell, options, config) do
    choice =
      case kind(card) do
        :blink ->
          bare = %{view | stack: Enum.reject(view.stack, &(&1.id == spell.id))}
          with nil <- blink_best(bare, card), do: blink_own(view, options)

        :namesake ->
          best_target(options, &namesake_value(view, &1, config))

        _ ->
          nil
      end

    case choice do
      nil -> nil
      {:target, _} = option -> if option in options, do: option
      {id, _worth} -> if {:target, {:permanent, id}} in options, do: {:target, {:permanent, id}}
    end
  end

  def target(_view, _spell, _options, _config), do: nil

  # Nothing worth it (any more): of its own cards the one that does most, never a gift to them.
  defp blink_own(view, options) do
    own =
      for {:target, {:permanent, id}} = option <- options,
          o = object(view.battlefield, id),
          o.controller == view.player and not o.token,
          do: {{entering(view, o.card), Fight.value(view, o)}, option}

    if own != [], do: own |> Enum.max_by(&elem(&1, 0)) |> elem(1)
  end

  defp best_target(options, worth) do
    targets = for {:target, t} = option <- options, w = worth.(t), w > 0, do: {w, option}
    if targets != [], do: targets |> Enum.max_by(&elem(&1, 0)) |> elem(1)
  end

  ## Helpers

  # What a permanent put onto the battlefield is worth, what it leaves behind when it dies
  # included (`Fight.value/2` takes that off: it's for what losing the creature costs).
  defp reward(view, o) do
    if Card.creature?(o.card),
      do: Fight.value(view, o) + Fight.leaves_behind(o),
      else: card_reward(o.card)
  end

  # The same for a card, wherever it is: a Vehicle needs a crew.
  defp card_reward(card) do
    size = fn n -> if is_integer(n), do: n, else: 1 end

    cond do
      Card.land?(card) ->
        1.0

      Card.creature?(card) ->
        max(size.(card.power) + 0.5 * size.(card.toughness), 0.5 * Card.mana_value(card))

      card.power != nil ->
        0.7 * (size.(card.power) + 0.5 * size.(card.toughness))

      true ->
        max(1.0 * Card.mana_value(card), 0.5)
    end
  end

  # When to spend mana on cards: an instant at the end of their turn, anything else once it has
  # attacked.
  defp resupply?(view, card),
    do: if(Card.instant?(card), do: their_end_step?(view), else: main?(view, :main2))

  defp main?(view, step),
    do: view.active == view.player and view.step == step and view.stack == []

  defp their_end_step?(view),
    do: view.active != view.player and view.step == :end and view.stack == []

  defp mana_open(view) do
    pool = view.players[view.player].mana |> Map.values() |> Enum.sum()

    pool +
      Enum.count(mine_all(view), fn o ->
        not o.tapped and Enum.any?(Card.abilities(o.card), &(&1.kind == :mana))
      end)
  end

  defp mine(view), do: Enum.filter(mine_all(view), &Characteristics.creature?(view, &1))
  defp mine_all(view), do: Enum.filter(view.battlefield, &(&1.controller == view.player))
  defp object(objects, id), do: Enum.find(objects, &(&1.id == id))
end
