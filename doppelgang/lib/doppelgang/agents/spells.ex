defmodule Doppelgang.Agents.Spells do
  @moduledoc """
  When and how the rule-based agent casts spells other than burn, counter
  spells and Duress-style discard: removal, combat tricks, tokens, life
  gain, card draw and tapping. Cards are judged by their effects
  (`Doppelgang.Card.role/1` and the effect list), not by name.

    * Removal (destroy, exile, bounce, -X/-X): on the opponent's most
      valuable creature it would actually get rid of (a bounced token is
      gone for good; any other bounce counts half). Cast when that creature
      attacks, at the end of the opponent's turn, or in its own first main
      phase if the creature is a big threat (worth 4 or more).
    * Combat tricks (+X/+X, keywords, +1/+1 counters): once blocks are
      declared, on the creature whose fight it changes most (saving it,
      killing what it fights, or getting damage through), judged with
      `Doppelgang.Agents.Fight`. Also in response to burn or -X/-X that would
      kill one of its creatures when the trick saves it. Counters that are
      left over go on its best creature after combat.
    * Tokens: at the end of the opponent's turn, or as surprise blockers
      once they've attacked.
    * Life gain: at the end of the opponent's turn when at 12 life or less,
      or in response to burn that would kill it.
    * Card draw: sorceries after combat; instants at the end of the
      opponent's turn. A spell that makes a player draw and lose life
      targets the agent itself above 8 life, or the opponent if it's lethal.
    * Tapping: the opponent's best blocker before its own attack if that
      blocker would block well, otherwise any creature at the end of their
      turn (for the card).
    * Discard of the player's choice: in the first main phase when the
      opponent holds two or more cards.
    * Auras: one that stops a creature attacking and blocking (or shrinks
      it) on the opponent's most valuable creature, in its first main
      phase; one that helps, on its own most valuable creature.
    * Equipment: cast in its first main phase, and equipped to its most
      valuable creature when it isn't attached to anything.
    * Loyalty abilities: see `loyalty_to_activate/2`.
  """

  alias Doppelgang.{Card, Characteristics, Mana, Object, Target}
  alias Doppelgang.Agents.Fight

  @doc "A spell to cast now, or nil."
  def to_cast(view, options) do
    aura(view, options) || equipment(view, options) ||
      removal(view, options) || trick(view, options) || tokens(view, options) ||
      lifegain(view, options) || draw(view, options) || tapper(view, options) ||
      mind_rot(view, options) || removal_permanent(view, options) ||
      other_permanent(view, options)
  end

  @doc """
  Whether a spell that helps what it targets has nothing of ours to help: casting it could
  only put it on one of theirs.
  """
  def helps_nobody?(view, card) do
    card.spell != nil and card.enchant == nil and Card.role(card) == :pump and
      Card.targets(card) != [] and not for_graveyard?(card) and
      not Enum.any?(creatures(view, view.player), &allowed?(view, card, &1))
  end

  # What it targets first is a card in its own graveyard: what it helps comes from there.
  defp for_graveyard?(card) do
    case Card.targets(card) do
      [:creature_card_in_your_graveyard | _] ->
        true

      [requirement | _] when is_tuple(requirement) ->
        elem(requirement, 0) == :card_in_your_graveyard

      _ ->
        false
    end
  end

  @doc "The target for one of these spells, or nil to leave it to the caller."
  def target(view, spell, requirement, options) do
    card = spell.card

    choice =
      case {Card.role(card), requirement} do
        _ when card.enchant != nil -> aura_target(view, card, options)
        {:removal, _} -> with {id, _} <- removal_target(view, card), do: {:permanent, id}
        {:pump, _} -> pump_target(view, spell, card)
        {:tap, _} -> with %{} = c <- tap_target(view), do: {:permanent, c.id}
        {:draw, :player} -> draw_target(view, card)
        {:discard, :player} -> {:player, opponent(view)}
        _ -> nil
      end

    cond do
      choice && {:target, choice} in options ->
        {:target, choice}

      # Whatever else is true, what helps goes on what's ours.
      Card.role(card) == :pump and card.enchant == nil ->
        mine =
          for {:target, {:permanent, id}} = t <- options,
              mine?(view, {:permanent, id}),
              do: {t, id}

        case mine do
          [] ->
            nil

          _ ->
            mine |> Enum.max_by(fn {_, id} -> target_value(view, {:permanent, id}) end) |> elem(0)
        end

      true ->
        nil
    end
  end

  ## Triggered abilities

  @doc """
  A target for one of its own triggered abilities: harmful effects at the
  opponent (the best creature it would kill, else their best creature, or
  their face for damage that can go there and when it's lethal or there's
  nothing to kill), helpful ones at its own things, and the most valuable
  creature card to get back from its graveyard.
  """
  def ability_target(_view, _ability, _requirement, [:done]), do: :done

  def ability_target(view, ability, _requirement, options) do
    case for {:target, t} <- options, do: t do
      [] -> hd(options)
      targets -> chosen_target(view, ability, targets, options)
    end
  end

  defp chosen_target(view, ability, targets, options) do
    effects = Object.effects(ability)
    damage = for({:damage, n, to} <- effects, to != :you, is_integer(n), do: n) |> Enum.sum()
    them = opponent(view)

    choice =
      cond do
        # A card in a graveyard: the costliest, an opponent's to exile it and otherwise whoever's
        # it is (an "up to" target left out rather than exile one of our own).
        Enum.all?(targets, &match?({:card, _}, &1)) ->
          exiled? = Enum.any?(effects, &(elem(&1, 0) in [:exile, :exile_with_counter]))
          theirs = Enum.reject(targets, &mine?(view, &1))

          cond do
            not exiled? -> Enum.max_by(targets, &card_value(view, &1))
            theirs != [] -> Enum.max_by(theirs, &card_value(view, &1))
            :no_target in options -> :no_target
            true -> Enum.min_by(targets, &card_value(view, &1))
          end

        damage > 0 ->
          damage_target(view, targets, damage, them)

        # Another counter of each kind there or one less: where that's worth the most.
        Enum.any?(effects, &(elem(&1, 0) == :change_counters)) ->
          Enum.max_by(
            targets,
            &{counters_worth(view, &1), mine?(view, &1), target_value(view, &1)}
          )

        # -X/-X kills like X damage would (Grim Bauble).
        shrink =
            Enum.find_value(effects, fn e ->
              match?({:pump, _, t, _} when is_integer(t) and t < 0, e) && -elem(e, 2)
            end) ->
          damage_target(view, targets, shrink, them)

        Enum.any?(effects, &harms_target?/1) ->
          theirs = Enum.reject(targets, &mine?(view, &1))

          cond do
            theirs != [] -> Enum.max_by(theirs, &target_value(view, &1))
            :no_target in options -> :no_target
            true -> Enum.max_by(targets, &own_payoff(view, &1))
          end

        true ->
          mine = Enum.filter(targets, &mine?(view, &1))
          if mine != [], do: Enum.max_by(mine, &target_value(view, &1)), else: hd(targets)
      end

    if choice == :no_target, do: :no_target, else: {:target, choice}
  end

  @harmful [:destroy, :exile, :exile_until, :tap, :return_to_hand, :phase_out] ++
             [:mill, :skip_untap, :top_or_bottom]

  # What's better done to them or theirs: milled, unable to block, back in the library.
  defp harms_target?({:mill, _, who}) when not is_integer(who), do: false
  defp harms_target?(effect), do: elem(effect, 0) in @harmful or hinders?(effect)

  @doc "Whether an effect stops its target attacking or blocking (\"target creature can't block\")."
  def hinders?({:grant, keywords, _}) when is_list(keywords),
    do: :cant_block in keywords or :cant_attack in keywords

  def hinders?(_effect), do: false

  defp counters_worth(view, {:permanent, id}) do
    Enum.sum(
      for {kind, n} <- object(view.battlefield, id).counters, n > 0 do
        if kind == :loyalty, do: 2, else: 1
      end
    )
  end

  defp counters_worth(_view, _target), do: 0

  @doc "Whether a counter of that kind does its permanent's controller good."
  def good_counter?(kind), do: kind not in [:m1m1, :m0m1, :stun, :finality, :time, :fade]

  # What a card in a graveyard is worth: its mana value.
  defp card_value(view, {:card, id}) do
    case graveyard_card(view, id) do
      nil -> 0
      o -> Card.mana_value(o.card)
    end
  end

  defp graveyard_card(view, id),
    do: Enum.find_value(view.players, fn {_, player} -> object(player.graveyard, id) end)

  @doc """
  601.2d: the next target for damage divided among any number of targets, or `:done`. Their
  best creatures (or planeswalkers) it can finish off with what's left to divide, one after
  another; the first target even if it can't be killed.
  """
  def divided_target(view, spell, total, options) do
    them = opponent(view)
    chosen = spell.targets
    left = total - Enum.sum(Enum.map(chosen, &lethal(view, &1)))

    fresh =
      for {:target, {:permanent, id} = t} <- options,
          t not in chosen,
          o = object(view.battlefield, id),
          o.controller == them,
          do: {t, o}

    killable = Enum.filter(fresh, fn {t, _} -> lethal(view, t) <= left end)

    cond do
      killable != [] ->
        {:target, killable |> Enum.max_by(&Fight.value(view, elem(&1, 1))) |> elem(0)}

      chosen != [] ->
        :done

      fresh != [] ->
        {:target, fresh |> Enum.max_by(&Fight.value(view, elem(&1, 1))) |> elem(0)}

      true ->
        # Nothing of theirs to hit and a target still required: the least costly of its own, one
        # that survives if there is one.
        own =
          for {:target, {:permanent, id} = t} <- options,
              o = object(view.battlefield, id),
              do: {t, o}

        case own do
          [] ->
            Enum.find(options, &(&1 != :done))

          own ->
            own
            |> Enum.min_by(fn {t, o} -> {lethal(view, t) <= total, Fight.value(view, o)} end)
            |> elem(0)
            |> then(&{:target, &1})
        end
    end
  end

  @doc "601.2d: how much of the damage the next target gets: what kills it, or what's left."
  def divided_amount(view, target, options) do
    amounts = for {:divide, n} <- options, do: n
    wanted = lethal(view, target)
    {:divide, Enum.find(Enum.reverse(amounts), List.last(amounts), &(&1 <= wanted))}
  end

  @doc """
  "Pay X life": the X (`{:x, n}` of the options) for which what dies of theirs is worth most
  more than what dies of its own and the life paid, the least of those as good. Life counts
  for more the less of it is left.
  """
  def life_for_x(view, card, options) do
    life = view.players[view.player].life

    Enum.min_by(options, fn {:x, n} ->
      cost = if n >= life, do: 1000.0, else: 0.25 * n * 20 / max(life - n, 1)
      {cost - x_kills(view, card, n), n}
    end)
  end

  # What dies at X = n, theirs less its own.
  defp x_kills(view, %{spell: %{effects: effects}}, n) do
    creatures = for o <- view.battlefield, Characteristics.creature?(view, o), do: o
    toughness = &(Characteristics.toughness(view, &1) - &1.damage)

    Enum.sum(
      for effect <- effects do
        case effect do
          {:each, requirement, [{:pump, _, {:minus, {:amount, :x}}, :each}]} ->
            creatures
            |> Enum.filter(&(fits?(view, &1, requirement, n) and toughness.(&1) <= n))
            |> net(view)

          {:each, requirement, [{kind, :each}]} when kind in [:destroy, :exile] ->
            view.battlefield |> Enum.filter(&fits?(view, &1, requirement, n)) |> net(view)

          # Divided: the best of theirs it can kill, the cheapest to kill first.
          {:damage, :divided, _} ->
            creatures
            |> Enum.reject(&(&1.controller == view.player))
            |> Enum.sort_by(toughness)
            |> Enum.reduce({n, 0.0}, fn o, {left, worth} ->
              t = max(toughness.(o), 1)
              if t <= left, do: {left - t, worth + Fight.value(view, o)}, else: {left, worth}
            end)
            |> elem(1)

          _ ->
            0.0
        end
      end
    )
  end

  defp fits?(view, o, requirement, n),
    do: Target.matches?(view, o, Target.with_x(requirement, n), view.player)

  defp net(objects, view) do
    Enum.sum(
      for o <- objects do
        worth = Fight.value(view, o)
        if o.controller == view.player, do: -worth, else: worth
      end
    )
  end

  @doc "Whether a card counts the colours of mana spent to cast it (converge, sunburst)."
  def counts_colours?(card), do: mentions?([card.enters_with, card.spell], :colours_spent)

  defp mentions?(term, term), do: true
  defp mentions?(term, atom) when is_tuple(term), do: mentions?(Tuple.to_list(term), atom)
  defp mentions?(term, atom) when is_list(term), do: Enum.any?(term, &mentions?(&1, atom))

  defp mentions?(term, atom) when is_map(term) and not is_struct(term),
    do: Enum.any?(term, fn {_, v} -> mentions?(v, atom) end)

  defp mentions?(_term, _atom), do: false

  @doc "A step of paying that spends, or makes, mana of a colour not spent on the spell yet; or nil."
  def pay_new_colour(view, spell, options) do
    spent = Map.keys(spell.spent)
    pool = for {:pay, key} <- options, do: key
    new? = fn key -> Enum.any?(Mana.colours_of(key), &(&1 != :C and &1 not in spent)) end

    cond do
      key = Enum.find(pool, new?) ->
        {:pay, key}

      # What's in the pool is spent before more is made.
      pool != [] ->
        nil

      true ->
        Enum.find(options, fn
          {:activate, id, i} ->
            source = object(view.battlefield, id)
            ability = Enum.at(Characteristics.abilities(view, source), i)
            Enum.any?(Map.keys(ability.add), new?)

          _ ->
            false
        end)
    end
  end

  # What it takes to kill a creature or planeswalker.
  defp lethal(view, {:permanent, id}) do
    case object(view.battlefield, id) do
      nil -> 1
      o when o.card.power == nil -> max(Map.get(o.counters, :loyalty, 1), 1)
      o -> max(Characteristics.toughness(view, o) - o.damage, 1)
    end
  end

  defp lethal(_view, _target), do: 1

  defp damage_target(view, targets, damage, them) do
    creatures =
      for {:permanent, id} = t <- targets,
          c = object(view.battlefield, id),
          do: {t, c}

    {theirs, mine} = Enum.split_with(creatures, fn {_, c} -> c.controller == them end)

    killed =
      for {t, c} <- theirs,
          Characteristics.toughness(view, c) - c.damage <= damage,
          not Characteristics.has?(view, c, :indestructible),
          do: {t, c}

    face = {:player, them}

    cond do
      face in targets and view.players[them].life <= damage -> face
      killed != [] -> killed |> Enum.max_by(&Fight.value(view, elem(&1, 1))) |> elem(0)
      face in targets -> face
      theirs != [] -> theirs |> Enum.max_by(&Fight.value(view, elem(&1, 1))) |> elem(0)
      mine != [] -> mine |> Enum.min_by(&Fight.value(view, elem(&1, 1))) |> elem(0)
      true -> hd(targets)
    end
  end

  defp mine?(view, {:player, p}), do: p == view.player

  defp mine?(view, {:permanent, id}),
    do: match?(%{controller: c} when c == view.player, object(view.battlefield, id))

  defp mine?(view, {:card, id}), do: object(view.players[view.player].graveyard, id) != nil
  defp mine?(_view, _target), do: false

  # A copy keeps its original targets unless new ones are chosen (707.10c), so one may no
  # longer be on the battlefield: it's worth nothing.
  defp target_value(view, {:permanent, id}) do
    case object(view.battlefield, id) do
      nil -> 0.0
      o -> Fight.value(view, o)
    end
  end

  defp target_value(_view, _target), do: 0.0

  # Of our own permanents to destroy: the one whose death leaves the most behind for its worth.
  defp own_payoff(view, {:permanent, id}) do
    case object(view.battlefield, id) do
      nil -> 0.0
      o -> Fight.leaves_behind(o) - Fight.value(view, o)
    end
  end

  defp own_payoff(_view, _target), do: 0.0

  @doc """
  Whether casting this permanent would turn its own enters ability against
  us: a harmful ability that must target a creature when the opponent has
  none we could target (Flametongue Kavu would have to hit our own).
  """
  def backfires?(view, card) do
    Enum.any?(card.triggers, fn t ->
      harmful =
        Enum.any?(t.effects, fn e -> elem(e, 0) in [:damage, :destroy, :exile, :tap] end)

      match?({:enters, :self, _}, t.when) and harmful and :creature in t.targets and
        not Enum.any?(creatures(view, opponent(view)), &targetable?(view, &1))
    end)
  end

  ## Activated abilities

  @doc """
  An activated ability to use now (`{:activate, id, index}`), or nil:

    * damage for {T} (a pinger): to kill a creature of theirs when it
      attacks or blocks, or at the end of their turn (at their face if
      there's nothing to kill), or whenever it's lethal
    * damage for sacrificing the source: when the source is about to die
      anyway (a spell or fight that kills it), for a kill worth more than
      the source, or for lethal
    * destroying a tapped creature: whenever there's one worth 2 or more
    * pumping the source: once blocks are declared, when it changes the
      fight the source is in or gets more damage through
    * copying an ability: one of its own on top of the stack
  """
  def to_activate(view, options) do
    Enum.find(options, fn
      {:activate, id, i} ->
        source = object(view.battlefield, id)
        ability = source && Enum.at(Characteristics.abilities(view, source), i)
        match?(%{kind: :activated}, ability) and activate?(view, source, ability)

      _ ->
        false
    end)
  end

  @doc """
  606: a loyalty ability to activate now, or nil: in its own main phase, one
  for each planeswalker. In order: its ultimate (the planeswalker's
  costliest minus ability, 6 or more) when it can pay for it; a minus
  ability that targets something of the opponent's worth 2 or more, if the
  planeswalker survives it; the plus (or 0) ability that adds most; the
  cheapest minus ability it survives; else the costliest it can pay.
  """
  def loyalty_to_activate(view, options) do
    if my_main_phase?(view) and view.stack == [] do
      options
      |> Enum.flat_map(fn
        {:activate, id, i} = option ->
          source = object(view.battlefield, id)
          ability = source && Enum.at(Characteristics.abilities(view, source), i)
          if match?(%{loyalty: true}, ability), do: [{option, source, ability}], else: []

        _ ->
          []
      end)
      |> Enum.group_by(fn {_, source, _} -> source.id end)
      |> Enum.find_value(fn {_, choices} -> loyalty_choice(view, choices) end)
    end
  end

  defp loyalty_choice(view, [{_, source, _} | _] = choices) do
    loyalty = Map.get(source.counters, :loyalty, 0)
    stays? = Characteristics.has?(view, source, :zero_loyalty_stays)
    survives? = fn ability -> stays? or loyalty + loyalty_change(ability) > 0 end

    costliest =
      for(%{loyalty: true} = a <- Characteristics.abilities(view, source), do: loyalty_change(a))
      |> Enum.min()

    by_change = Enum.sort_by(choices, fn {_, _, a} -> loyalty_change(a) end)
    minus = for {_, _, a} = c <- by_change, loyalty_change(a) < 0, do: c
    plus = for {_, _, a} = c <- by_change, loyalty_change(a) >= 0, do: c

    choice =
      Enum.find(minus, fn {_, _, a} -> loyalty_change(a) == costliest and costliest <= -6 end) ||
        Enum.find(minus, fn {_, _, a} -> survives?.(a) and worth_targeting?(view, source, a) end) ||
        best_plus(plus) || Enum.find(Enum.reverse(minus), fn {_, _, a} -> survives?.(a) end) ||
        List.first(minus)

    with {option, _, _} <- choice, do: option
  end

  # The plus (or zero) ability that does the most: by what its effects are worth, then the
  # loyalty it adds. One that only makes mana or exiles cards to play needs follow-up that
  # often doesn't come, so it's worth little.
  defp best_plus([]), do: nil

  defp best_plus(plus) do
    Enum.max_by(plus, fn {_, _, a} -> {ability_worth(a), loyalty_change(a)} end)
  end

  defp ability_worth(ability) do
    Enum.sum(
      for effect <- ability.effects do
        case elem(effect, 0) do
          kind when kind in [:emblem] -> 4.0
          kind when kind in [:create_tokens, :create_tapped_tokens, :create_copies] -> 3.0
          kind when kind in [:draw, :destroy, :exile, :exile_until] -> 3.0
          kind when kind in [:damage, :dig, :scry, :surveil, :return_to_hand] -> 2.0
          kind when kind in [:pump, :grant, :put_counters, :gain_life] -> 1.5
          kind when kind in [:add_mana, :exile_top, :may_play_exiled] -> 0.3
          _ -> 1.0
        end
      end
    )
  end

  defp loyalty_change(ability) do
    Enum.sum(
      for part <- ability.cost do
        case part do
          {:put_counters, :loyalty, n} -> n
          # "−X": at least one, to do anything.
          {:remove_counters, :loyalty, :x} -> -1
          {:remove_counters, :loyalty, n} -> -n
          _ -> 0
        end
      end
    )
  end

  # Something of the opponent's worth 2 or more that one of its targets may be, or a card in its
  # own graveyard worth as much that it puts onto the battlefield (or a copy of), for less
  # than all its loyalty.
  defp worth_targeting?(view, source, ability) do
    them = opponent(view)
    loyalty = Map.get(source.counters, :loyalty, 0)

    puts? =
      Enum.any?(ability.effects, &(elem(&1, 0) in [:create_copies, :return_to_battlefield]))

    x? = {:remove_counters, :loyalty, :x} in ability.cost

    Enum.any?(ability.targets, fn requirement ->
      (puts? and
         Enum.any?(
           Target.candidates(view, own_graveyard(requirement), view.player, nil),
           fn {:card, id} ->
             o = Enum.find(view.players[view.player].graveyard, &(&1.id == id))
             Fight.value(view, o) >= 2 and (not x? or Card.mana_value(o.card) < loyalty)
           end
         )) or
        Enum.any?(view.battlefield, fn o ->
          o.controller == them and Fight.value(view, o) >= 2 and
            Target.matches?(view, o, requirement, view.player, source.id)
        end)
    end)
  end

  defp own_graveyard(requirement) when is_tuple(requirement) do
    if elem(requirement, 0) == :card_in_your_graveyard,
      do: requirement,
      else: {:card_in_your_graveyard, [], []}
  end

  defp own_graveyard(:creature_card_in_your_graveyard = requirement), do: requirement
  defp own_graveyard(_requirement), do: {:card_in_your_graveyard, [], []}

  # Equip (702.6): an Equipment that isn't attached to anything.
  defp activate?(view, source, %{effects: [{:attach, _}]}),
    do: source.attached_to == nil and my_main_phase?(view) and creatures(view, view.player) != []

  defp activate?(view, source, ability) do
    damage =
      for({:damage, n, to} <- ability.effects, to != :you, is_integer(n), do: n) |> Enum.sum()

    them = opponent(view)
    lethal? = damage > 0 and view.players[them].life <= damage and :any in ability.targets

    cond do
      lethal? ->
        true

      damage > 0 and :sacrifice in ability.cost ->
        best = best_kill(view, damage)

        doomed?(view, source) or
          (best != nil and Fight.value(view, best) > Fight.value(view, source) + 0.5)

      damage > 0 ->
        best = best_kill(view, damage)
        fighting? = best != nil and (best.id in view.attackers or blocking?(view, best))
        fighting? or their_end_step?(view)

      Enum.any?(ability.effects, &match?({:destroy, _}, &1)) ->
        destroy_worth?(view, source, ability)

      # Copying an ability (707.10): more of what its own ability on top of the stack does,
      # unless that's a copy itself or can't be copied.
      Enum.any?(ability.effects, &match?({:copy_spell, {:target, _}, _}, &1)) ->
        case view.stack do
          [%{controller: p, ability: %{effects: effects} = top} | _] when p == view.player ->
            not Map.get(top, :uncopyable, false) and
              not Enum.any?(effects, &match?({:copy_spell, _, _}, &1))

          _ ->
            false
        end

      # Looking at cards (Grim Bauble's surveil) and drawing or looting: at the end of their
      # turn. Not by sacrificing a mana source (Mind Stone) before it has six lands.
      Enum.all?(ability.effects, &(elem(&1, 0) in [:scry, :surveil, :draw, :discard])) ->
        mana_source? = Enum.any?(Card.abilities(source.card), &(&1.kind == :mana))

        lands =
          Enum.count(view.battlefield, &(&1.controller == view.player and Card.land?(&1.card)))

        their_end_step?(view) and view.stack == [] and
          (:sacrifice not in ability.cost or not mana_source? or lands >= 6)

      Enum.any?(ability.effects, &match?({:pump, _, _, :source}, &1)) ->
        {:pump, p, t, :source} = Enum.find(ability.effects, &match?({:pump, _, _, :source}, &1))
        boosted = with_effect(view, source.id, pumped(view, p), pumped(view, t), [])
        combat_gain(view, boosted, source) > 0 or unblocked_gain?(view, source)

      true ->
        false
    end
  end

  # A pump's number: "+X/+0, where X is the number of artifacts you control" by what's there now
  # (any other amount as none).
  defp pumped(_view, n) when is_integer(n), do: n

  defp pumped(view, {:amount, {:count, requirement}}),
    do: Enum.count(view.battlefield, &Target.matches?(view, &1, requirement, view.player, nil))

  defp pumped(_view, _amount), do: 0

  # A destroy ability is worth using on a permanent of theirs it can target: a tapped creature
  # worth 2 or more, or another permanent worth more than a sacrificed source.
  defp destroy_worth?(view, source, ability) do
    them = opponent(view)

    targets =
      for o <- view.battlefield,
          o.controller == them,
          targetable?(view, o),
          requirement = List.first(ability.targets),
          requirement != nil and Target.permanent?(view, o, requirement, view.player, source),
          do: o

    Enum.any?(targets, fn o ->
      if Card.creature?(o.card) do
        o.tapped and Fight.value(view, o) >= 2
      else
        Fight.value(view, o) >= 1.0 and
          (:sacrifice not in ability.cost or Fight.value(view, o) > Fight.value(view, source))
      end
    end)
  end

  @doc """
  Whether an activated ability that destroys, exiles, taps or bounces what it targets has
  nothing of theirs it could target and nothing of ours worth hitting: a permanent of ours
  is only worth it when what its death leaves behind beats its worth, the source it
  sacrifices and the mana spent by `@own_margin`.
  """
  @own_margin 2.0

  def hits_only_ours?(view, {:activate, id, i}) do
    source = object(view.battlefield, id)
    ability = source && Enum.at(Characteristics.abilities(view, source), i)

    with %{kind: :activated, effects: [_ | _], targets: [requirement | _]} <- ability,
         true <-
           Enum.all?(ability.effects, &(elem(&1, 0) in [:destroy, :exile, :tap, :return_to_hand])) do
      them = opponent(view)

      matching =
        Enum.filter(view.battlefield, fn o ->
          Target.permanent?(view, o, requirement, view.player, source)
        end)

      destroys? = Enum.any?(ability.effects, &(elem(&1, 0) in [:destroy, :exile]))
      sacrifices = if :sacrifice in ability.cost, do: Fight.value(view, source), else: 0.0
      spent = 0.5 * mana_in(ability.cost)

      not Enum.any?(matching, fn o ->
        o.controller == them or
          (destroys? and
             Fight.leaves_behind(o) - Fight.value(view, o) - sacrifices - spent >= @own_margin)
      end)
    else
      _ -> false
    end
  end

  def hits_only_ours?(_view, _option), do: false

  defp mana_in(cost) do
    Enum.sum(
      for {:mana, symbols} <- cost,
          s <- symbols,
          do: if(is_integer(s), do: s, else: 1)
    )
  end

  defp best_kill(view, damage) do
    view
    |> creatures(opponent(view))
    |> Enum.filter(
      &(targetable?(view, &1) and not Characteristics.has?(view, &1, :indestructible))
    )
    |> Enum.filter(&(Characteristics.toughness(view, &1) - &1.damage <= damage))
    |> Enum.max_by(&Fight.value(view, &1), fn -> nil end)
  end

  defp blocking?(view, c), do: Enum.any?(view.blocks, fn {b, _} -> b == c.id end)

  @doc """
  What casting `card` with X as `x` reaches at best: the value of the opponent's best permanent
  it could target then (or deal lethal damage to, for damage X); 0 for one that X does nothing
  of the kind for.
  """
  def reached(view, card, x) do
    [requirement | _] = Card.targets(card) ++ [nil]
    damage? = Enum.any?(card.spell.effects, &match?({:damage, {:amount, :x}, _}, &1))
    limited? = requirement != nil and Doppelgang.Target.with_x(requirement, x) != requirement

    if damage? or limited? do
      for {:permanent, id} <-
            Doppelgang.Target.candidates(
              view,
              Doppelgang.Target.with_x(requirement, x),
              view.player,
              nil,
              card
            ),
          o = Enum.find(view.battlefield, &(&1.id == id)),
          o.controller != view.player,
          not damage? or
            (Characteristics.creature?(view, o) and
               Characteristics.toughness(view, o) - o.damage <= x),
          reduce: 0.0,
          do: (best -> max(best, Fight.value(view, o)))
    else
      0.0
    end
  end

  @doc """
  What it would sacrifice for a cost ("Sacrifice a creature"): a creature
  that's about to die anyway, else a token worth little (an Eldrazi Spawn, a
  Treasure); nil if there's nothing it would give up. `allowed` are the ids
  it may choose from.
  """
  def fodder(view, allowed) do
    mine = for o <- view.battlefield, o.id in allowed, do: o

    Enum.find(mine, &(Card.creature?(&1.card) and doomed?(view, &1))) ||
      mine
      |> Enum.filter(&(&1.token and cheap?(view, &1)))
      |> Enum.min_by(&Fight.value(view, &1), fn -> nil end)
  end

  defp cheap?(view, o), do: Fight.value(view, o) <= 1.0

  @doc """
  Whether a permanent is about to die: the opponent's spell on the stack kills it, or the
  fight it's in does.
  """
  def doomed?(view, source) do
    on_stack =
      case view.stack do
        [%{controller: c, targets: targets} = top | _] when c != view.player ->
          {:permanent, source.id} in targets and
            (harm(top) >= Characteristics.toughness(view, source) - source.damage or
               Enum.any?(Object.effects(top), &(elem(&1, 0) in [:destroy, :exile])))

        _ ->
          false
      end

    on_stack or fight_kills?(view, source)
  end

  defp fight_kills?(view, source) do
    blocks_declared? = view.step in [:declare_blockers, :first_strike_damage] and view.stack == []

    cond do
      not blocks_declared? ->
        false

      source.id in view.attackers ->
        blockers =
          for {b, a} <- view.blocks, a == source.id, o = object(view.battlefield, b), do: o

        blockers != [] and Fight.resolve(view, source, blockers).attacker_dies

      attacker_id = Enum.find_value(view.blocks, fn {b, a} -> if b == source.id, do: a end) ->
        attacker = object(view.battlefield, attacker_id)

        blockers =
          for {b, a} <- view.blocks, a == attacker_id, o = object(view.battlefield, b), do: o

        attacker != nil and source.id in Fight.resolve(view, attacker, blockers).dead

      true ->
        false
    end
  end

  defp unblocked_gain?(view, source) do
    view.step == :declare_blockers and view.stack == [] and source.id in view.attackers and
      not Enum.any?(view.blocks, fn {_, a} -> a == source.id end)
  end

  ## Auras and Equipment

  defp aura(view, options) do
    Enum.find_value(options, fn
      {:cast, id} ->
        card = object(view.hand, id).card

        if card.enchant != nil and my_main_phase?(view) and view.step == :main1 and
             aura_worth(view, card) >= 2.0,
           do: {:cast, id}

      _ ->
        nil
    end)
  end

  defp equipment(view, options) do
    Enum.find_value(options, fn
      {:cast, id} ->
        card = object(view.hand, id).card
        if :equipment in card.subtypes and my_main_phase?(view), do: {:cast, id}

      _ ->
        nil
    end)
  end

  # What the Aura is worth on its best target: the creature's value, for one that stops it
  # (on theirs) or helps it (on ours).
  defp aura_worth(view, card) do
    case best_for_aura(view, card) do
      nil -> 0.0
      c -> Fight.value(view, c)
    end
  end

  @doc """
  Whether the more is paid for this Aura's X the better for what it hinders: it goes on one of
  theirs, and its X is counters there ("put X +1/+1 counters on enchanted permanent").
  """
  def x_for_them?(card) do
    card.enchant != nil and Card.role(card) == :removal and
      Enum.any?(card.triggers, fn t ->
        Enum.any?(t.effects, &match?({:put_counters, :p1p1, {:amount, :x}, :attached}, &1))
      end)
  end

  defp best_for_aura(view, card) do
    whose = if Card.role(card) == :removal, do: opponent(view), else: view.player

    view.battlefield
    |> Enum.filter(
      &(&1.controller == whose and Target.permanent?(view, &1, card.enchant, view.player, nil) and
          not Enum.any?(view.battlefield, fn a -> a.attached_to == &1.id and a.card.enchant end))
    )
    |> Enum.max_by(&{Fight.value(view, &1), ready?(card, &1)}, fn -> nil end)
  end

  # For an Aura that makes a land a creature: whether that one could attack now.
  defp ready?(card, o), do: Fight.animates?(card) and not o.tapped and not o.summoning_sick

  defp aura_target(view, card, options) do
    case best_for_aura(view, card) do
      nil -> with [{:target, t} | _] <- options, do: t
      c -> {:permanent, c.id}
    end
  end

  # A permanent whose enters ability exiles or destroys (Oblivion Ring, Journey to Nowhere):
  # in its first main phase, when the opponent has a creature worth answering.
  defp removal_permanent(view, options) do
    Enum.find_value(options, fn
      {:cast, id} ->
        card = object(view.hand, id).card

        if plain_permanent?(card) and enters_removal?(card) and view.step == :main1 and
             my_main_phase?(view) and best_threat(view) >= 2.0,
           do: {:cast, id}

      _ ->
        nil
    end)
  end

  # Any other artifact or enchantment (Mind Stone): in its second main phase. A planeswalker,
  # or a permanent that strengthens its creatures (an anthem), in its first, so that it works
  # before the attack; only it has a creature for that to matter.
  defp other_permanent(view, options) do
    Enum.find_value(options, fn
      {:cast, id} ->
        card = object(view.hand, id).card

        if plain_permanent?(card) and not enters_removal?(card) and
             view.step == permanent_step(view, card) and
             my_main_phase?(view) and not legend_held?(view, card),
           do: {:cast, id}

      _ ->
        nil
    end)
  end

  defp permanent_step(view, card) do
    early? =
      :planeswalker in card.types or
        (creatures(view, view.player) != [] and strengthens_creatures?(card))

    if early?, do: :main1, else: :main2
  end

  defp strengthens_creatures?(card),
    do:
      Enum.any?(card.statics, fn st ->
        is_map(st) and match?({:your_creatures, _}, st[:affects]) and
          (Map.get(st, :power, 0) > 0 or Map.get(st, :toughness, 0) > 0 or
             Map.get(st, :keywords, []) != [])
      end)

  # 704.5j: another legendary permanent with its name would only send one to the graveyard.
  defp legend_held?(view, card),
    do:
      :legendary in card.supertypes and
        Enum.any?(view.battlefield, &(&1.controller == view.player and &1.card.name == card.name))

  defp plain_permanent?(card),
    do:
      card.spell == nil and card.enchant == nil and not Card.creature?(card) and
        not Card.land?(card) and :equipment not in card.subtypes

  defp enters_removal?(card) do
    Enum.any?(card.triggers, fn t ->
      match?({:enters, :self, _}, t.when) and
        Enum.any?(t.effects, &(elem(&1, 0) in [:exile, :exile_until, :destroy]))
    end)
  end

  defp best_threat(view) do
    view
    |> creatures(opponent(view))
    |> Enum.map(&Fight.value(view, &1))
    |> Enum.max(fn -> 0.0 end)
  end

  defp my_main_phase?(view),
    do: view.active == view.player and view.step in [:main1, :main2] and view.stack == []

  ## Removal

  defp removal(view, options) do
    with {id, card} <- castable(view, options, :removal),
         {target, worth} <- removal_target(view, card),
         true <- removal_now?(view, target, worth) do
      _ = card
      {:cast, id}
    else
      _ -> nil
    end
  end

  defp removal_now?(view, target, worth) do
    theirs? = view.active != view.player

    cond do
      worth < 1.5 -> false
      theirs? and target in view.attackers and view.step == :declare_attackers -> true
      theirs? and view.step == :end and view.stack == [] -> true
      not theirs? and view.step == :main1 and view.stack == [] and worth >= 4 -> true
      true -> false
    end
  end

  @doc "The best creature of theirs a removal card gets rid of, as `{id, worth}`, or nil."
  def removal_best(view, card), do: removal_target(view, card)

  # The best creature of theirs the card gets rid of, with what that's worth to us.
  defp removal_target(view, card) do
    for c <- creatures(view, opponent(view)),
        allowed?(view, card, c),
        worth = removal_worth(view, card, c),
        worth > 0,
        reduce: nil do
      best -> if best == nil or worth > elem(best, 1), do: {c.id, worth}, else: best
    end
  end

  defp removal_worth(view, card, creature) do
    value = Fight.value(view, creature)
    attacking = if creature.id in view.attackers, do: 0.5, else: 0.0

    worth =
      Enum.reduce(card.spell.effects, 0.0, fn
        {:destroy, _}, w ->
          if Characteristics.has?(view, creature, :indestructible), do: w, else: max(w, value)

        {:exile, _}, w ->
          max(w, value)

        {:return_to_hand, _}, w ->
          max(w, if(creature.token, do: value, else: value / 2))

        {:pump, _, t, _}, w when is_integer(t) and t < 0 ->
          left = Characteristics.toughness(view, creature) - creature.damage
          if left + t <= 0, do: max(w, value), else: w

        _, w ->
          w
      end)

    if worth > 0, do: worth + attacking, else: 0.0
  end

  ## Combat tricks

  defp trick(view, options) do
    Enum.find_value(castables(view, options, :pump), fn {id, card} ->
      if trick_worth(view, card) >= 1.5, do: {:cast, id}
    end) || counters_after_combat(view, options)
  end

  # What the trick is worth now: for one that targets, on the creature of ours it helps
  # most; for one that boosts every creature of ours, in all the fights they are in.
  @doc false
  def trick_worth(view, card) do
    case Card.targets(card) do
      [] ->
        {power, toughness, keywords} = boost(card)
        mine = creatures(view, view.player)

        boosted =
          Enum.reduce(mine, view, fn c, v -> with_effect(v, c.id, power, toughness, keywords) end)

        if power == 0 and toughness == 0 and keywords == [],
          do: 0.0,
          else:
            Enum.sum(
              for c <- mine,
                  do: max(combat_gain(view, boosted, c), saved_from_stack(view, boosted, c))
            )

      _ ->
        case trick_target(view, card) do
          {_, gain} -> gain
          nil -> 0.0
        end
    end
  end

  # A +1/+1 counter is worth having even outside combat: put it on after combat.
  defp counters_after_combat(view, options) do
    with true <- view.active == view.player and view.step == :main2 and view.stack == [],
         {id, card} <- castable(view, options, :pump),
         true <- Enum.any?(card.spell.effects, &match?({:put_counters, _, _, _}, &1)),
         [_ | _] <- creatures(view, view.player) do
      {:cast, id}
    else
      _ -> nil
    end
  end

  # A spell that helps what it targets goes on a creature of ours: the one it helps most,
  # judged as if the spell weren't on the stack yet, else our best.
  defp pump_target(view, spell, card) do
    bare = %{view | stack: Enum.reject(view.stack, &(&1.id == spell.id))}

    case trick_target(bare, card) do
      {id, _} ->
        {:permanent, id}

      nil ->
        mine = for c <- creatures(view, view.player), allowed?(view, card, c), do: c

        with [_ | _] <- mine,
             do: {:permanent, Enum.max_by(mine, &Fight.value(view, &1)).id}
    end
  end

  # The creature of ours the trick helps most now, and by how much.
  defp trick_target(view, card) do
    {power, toughness, keywords} = boost(card)

    for c <- creatures(view, view.player), allowed?(view, card, c), reduce: nil do
      best ->
        boosted = with_effect(view, c.id, power, toughness, keywords)
        gain = max(combat_gain(view, boosted, c), saved_from_stack(view, boosted, c))
        if gain > 0 and (best == nil or gain > elem(best, 1)), do: {c.id, gain}, else: best
    end
  end

  @doc false
  def boost(card) do
    card.spell.effects
    |> boosting()
    |> Enum.reduce({0, 0, []}, fn
      {:pump, p, t, _}, {pp, tt, k} when is_integer(p) and is_integer(t) ->
        {pp + p, tt + t, k}

      {:grant, keywords, _}, {p, t, k} ->
        {p, t, k ++ keywords}

      {:put_counters, :p1p1, n, _}, {p, t, k} when is_integer(n) ->
        {p + n, t + n, k}

      # Divided among creatures as we like: all on this one.
      {:put_counters, :p1p1, {:amount, {:divided, n, 0}}, _}, {p, t, k} when is_integer(n) ->
        {p + n, t + n, k}

      _, acc ->
        acc
    end)
  end

  # The effects that boost creatures: those done to each creature of ours, and the plain
  # branch of a kicker's "if it was kicked".
  defp boosting(effects) do
    Enum.flat_map(effects, fn
      {:each, {_kind, [{:controller, :you} | _]}, inner} when is_list(inner) -> boosting(inner)
      {:if, :kicked, _yes, no} -> boosting(no)
      effect -> [effect]
    end)
  end

  defp with_effect(view, id, power, toughness, keywords) do
    effect = %{object: id, power: power, toughness: toughness, keywords: keywords, timestamp: 0}
    %{view | effects: view.effects ++ [effect]}
  end

  # After blocks: how much better the fight this creature is in goes with the boost.
  defp combat_gain(view, boosted, c) do
    blocks_declared? = view.step in [:declare_blockers, :first_strike_damage]

    cond do
      not blocks_declared? or view.stack != [] ->
        0.0

      c.id in view.attackers ->
        blockers = for {b, a} <- view.blocks, a == c.id, o = object(view.battlefield, b), do: o
        fight_gain(view, boosted, c, blockers, :attacker)

      attacker_id = Enum.find_value(view.blocks, fn {b, a} -> if b == c.id, do: a end) ->
        attacker = object(view.battlefield, attacker_id)

        blockers =
          for {b, a} <- view.blocks, a == attacker_id, o = object(view.battlefield, b), do: o

        if attacker, do: fight_gain(view, boosted, attacker, blockers, {:blocker, c}), else: 0.0

      true ->
        0.0
    end
  end

  defp fight_gain(view, boosted, attacker, blockers, :attacker) do
    before = Fight.resolve(view, attacker, blockers)
    after_ = Fight.resolve(boosted, attacker, blockers)
    them = opponent(view)

    lethal =
      if blockers == [] and after_.to_player >= view.players[them].life and
           before.to_player < view.players[them].life,
         do: 100.0,
         else: 0.0

    saved =
      if before.attacker_dies and not after_.attacker_dies,
        do: Fight.value(view, attacker),
        else: 0.0

    killed =
      for b <- blockers, b.id in after_.dead and b.id not in before.dead, reduce: 0.0 do
        sum -> sum + Fight.value(view, b)
      end

    lethal + saved + killed + 0.2 * (after_.to_player - before.to_player)
  end

  defp fight_gain(view, boosted, attacker, blockers, {:blocker, mine}) do
    before = Fight.resolve(view, attacker, blockers)
    after_ = Fight.resolve(boosted, attacker, blockers)

    saved =
      if mine.id in before.dead and mine.id not in after_.dead,
        do: Fight.value(view, mine),
        else: 0.0

    killed =
      if after_.attacker_dies and not before.attacker_dies,
        do: Fight.value(view, attacker),
        else: 0.0

    saved + killed
  end

  # In response to the opponent's burn or -X/-X at this creature, if the boost saves it.
  defp saved_from_stack(view, boosted, c) do
    case view.stack do
      [%{controller: controller, targets: targets} = spell | _] ->
        if controller != view.player and {:permanent, c.id} in targets do
          hit = harm(spell)
          left = Characteristics.toughness(view, c) - c.damage
          left_boosted = Characteristics.toughness(boosted, c) - c.damage
          if left - hit <= 0 and left_boosted - hit > 0, do: Fight.value(view, c), else: 0.0
        else
          0.0
        end

      _ ->
        0.0
    end
  end

  # Damage, or toughness lost, that a spell or ability on the stack deals to its target.
  defp harm(stack_object) do
    Enum.reduce(Object.effects(stack_object), 0, fn
      {:damage, n, _}, sum when is_integer(n) -> sum + n
      {:pump, _, t, _}, sum when is_integer(t) and t < 0 -> sum - t
      _, sum -> sum
    end)
  end

  ## Tokens, life, cards, tapping, discard

  defp tokens(view, options) do
    with {id, _} <- castable(view, options, :tokens),
         true <- their_end_step?(view) or ambush?(view) do
      {:cast, id}
    else
      _ -> nil
    end
  end

  defp ambush?(view),
    do: view.active != view.player and view.step == :declare_attackers and view.attackers != []

  defp lifegain(view, options) do
    with {id, _} <- castable(view, options, :lifegain),
         true <-
           (their_end_step?(view) and view.players[view.player].life <= 12) or
             lethal_on_stack?(view) do
      {:cast, id}
    else
      _ -> nil
    end
  end

  defp lethal_on_stack?(view) do
    case view.stack do
      [%{controller: c, targets: targets} = spell | _] ->
        c != view.player and {:player, view.player} in targets and
          harm(spell) >= view.players[view.player].life

      _ ->
        false
    end
  end

  defp draw(view, options) do
    case castable(view, options, :draw) do
      {id, card} ->
        cond do
          Card.instant?(card) and their_end_step?(view) ->
            {:cast, id}

          Card.sorcery?(card) and view.step == :main2 and draw_target(view, card) != nil ->
            {:cast, id}

          true ->
            nil
        end

      nil ->
        nil
    end
  end

  # Drawing that costs life: ourselves while life allows, or them if it's lethal.
  defp draw_target(view, card) do
    loss = for({:lose_life, n, _} <- card.spell.effects, is_integer(n), do: n) |> Enum.sum()
    them = opponent(view)

    cond do
      loss > 0 and view.players[them].life <= loss -> {:player, them}
      loss == 0 or view.players[view.player].life > 8 -> {:player, view.player}
      true -> nil
    end
  end

  defp tapper(view, options) do
    with {id, _} <- castable(view, options, :tap),
         %{} <- tap_target(view),
         true <- my_beginning_of_combat?(view) or their_end_step?(view) do
      {:cast, id}
    else
      _ -> nil
    end
  end

  # Before our attack, their best untapped creature; at their end step, any creature.
  defp tap_target(view) do
    theirs = for c <- creatures(view, opponent(view)), targetable?(view, c), do: c

    if my_beginning_of_combat?(view) do
      theirs |> Enum.reject(& &1.tapped) |> Enum.max_by(&Fight.value(view, &1), fn -> nil end)
    else
      Enum.max_by(theirs, &Fight.value(view, &1), fn -> nil end)
    end
  end

  defp mind_rot(view, options) do
    with {id, card} <- castable(view, options, :discard),
         true <- Enum.any?(card.spell.effects, &match?({:discard, _, _}, &1)),
         true <- view.step == :main1 and view.players[opponent(view)].hand >= 2 do
      {:cast, id}
    else
      _ -> nil
    end
  end

  ## Helpers

  # Spells by role (an Aura's role is judged separately: it has no spell effects).
  defp castable(view, options, role) do
    Enum.find_value(options, fn
      {:cast, id} ->
        card = object(view.hand, id).card

        if card.spell != nil and Card.role(card) == role and not for_graveyard?(card),
          do: {id, card}

      _ ->
        nil
    end)
  end

  # Every spell of a role that's castable, with its card.
  defp castables(view, options, role) do
    for {:cast, id} <- options,
        card = object(view.hand, id).card,
        card.spell != nil and Card.role(card) == role,
        do: {id, card}
  end

  defp their_end_step?(view),
    do: view.active != view.player and view.step == :end and view.stack == []

  defp my_beginning_of_combat?(view),
    do: view.active == view.player and view.step == :beginning_of_combat and view.stack == []

  # Whether the spell's first target requirement lets it target this creature.
  defp allowed?(view, card, c) do
    case Card.targets(card) do
      [requirement | _] -> Target.creature?(view, c, requirement, view.player, nil)
      [] -> false
    end
  end

  defp targetable?(view, c),
    do: c.controller == view.player or not Characteristics.has?(view, c, :hexproof)

  defp creatures(view, p), do: Fight.creatures(view, p)

  defp object(objects, id), do: Enum.find(objects, &(&1.id == id))
  defp opponent(view), do: Enum.find(view.order, &(&1 != view.player))
end
