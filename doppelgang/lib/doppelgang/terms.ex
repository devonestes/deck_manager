defmodule Doppelgang.Terms do
  @moduledoc """
  What the engine's terms mean, for the networks' inputs: every term a card can be made of (effects,
  trigger events, conditions, costs, keywords, fields of the card, parts of a static ability) and the
  general things it does, so a term added for one card is read like the older ones that do the same.

    * `of/1`: the terms a card uses, as `{class, term}`
    * `means/1`: what a term means (a list of meanings; `[]` if it has none here)
    * `terms/1`: the terms with a meaning
    * `meanings/1`: all the meanings of a card's terms
    * `silent/0`: the terms that say nothing the inputs could use, each group with its reason
    * `elsewhere/0`: the terms other inputs than traits and synergy read

  `Doppelgang.Traits` turns meanings into inputs. Nothing here knows a card by name. A term that is
  nowhere (not here, not in `silent/0`, not read by name in traits or synergy) fails
  `test/doppelgang/terms_test.exs`: give it a meaning.
  """

  alias Doppelgang.Card

  @means %{
    # A card to hand, now or each turn (the monarch draws at each end step).
    draws:
      ~w(manifest_from_hands reveal_for_each_other pair_chosen keep_drawn draw becomes_monarch become_monarch reveal_top_to_hand reveal_top_land)a,
    # Looking at cards and choosing among them: the next draws get better, not more.
    selects:
      ~w(shuffle_under_looked milled_to_hand scry surveil dig look_top look_top_may_reveal put_from_among put_rest rest_exiled reveal_cards revealed_put reveal_until reveal_top_if
         exile_top_until top_revealed looks_at_top look_at_card search_keep put_this_way picks
         separate_piles opponent_picks revealed_pick revealed_piles if_none_taken from_top bottom_from_hand)a,
    # Cards from a library to a graveyard or to exile for good.
    mills: ~w(those_to_graveyard mill exile_zone exile_but_bottom dredge)a,
    # Playing cards from somewhere other than the hand. Exiling the top of a library (`exile_top`) is
    # not in itself: the card plays from elsewhere if another of these terms lets someone play what was
    # exiled, and mills if none does (`Doppelgang.Traits`).
    plays_elsewhere:
      ~w(plots_from_top play_exiled_not_hand may_cast_milled cast_top_if_equal top_taken plays_from_hand play_from_top reveal_for_colours exile_lesser_to_cast may_play_exiled play_exiled cast_among cascade discover cast_card ripple
         may_cast_source_from_exile may_play_outvalued may_cast_from_graveyard may_play_from_graveyard
         may_cast_from_graveyard_card graveyard_adventure becomes_plotted grant_flashback grant_harmonize
         grant_while_exiled exile_casting cast_from_top lands_from_library_top lands_from_graveyard
         graveyard_casting free_casts foretell plot suspend rebound hand_cards_have
         graveyard_retrace graveyard_dredge graveyard_scavenge graveyard_beam cast_from_exile may_play_milled paradigm)a,
    # A second one of a spell or a permanent.
    copies:
      ~w(becomes_card copy_attached copy_all_yours grant_embalm copy_for_each_other copy_except halves_of copy_spell_gaining card_copies cast_copies copy_spell cast_copy become_copy chain_copy create_copies enters_as_copy replicate prepare enters_prepared become_source_copy_of copy_each_subject
         unprepare sacrifice_copies abilities_of keywords_of others_activated_abilities)a,
    # More turns, combats or steps than a turn has.
    extra_turns:
      ~w(extra_step control_player extra_turns additional_combat additional_combats extra_end_step)a,
    # Poison counters (704.5c).
    poisons: ~w(get_poison toxic infect)a,
    # Creatures made to attack or to block.
    forces_combat:
      ~w(must_block blocks_each_combat everyone_attacks must_attack attacks_each_combat provoke must_be_blocked flagbearer)a,
    # It goes through stages: chapters (714), class levels (716), level up, doors (709.5), speed, stations.
    staged:
      ~w(take_initiative become_solved turn_door chapter set_class_level class_level_between becomes_level unlocks_door station
         start_your_engines max_speed counters_between tempt ascend)a,
    # It turns into its other face, or face up.
    transforms:
      ~w(disguise morph_less turned_up_with cloak_pile manifest_top_of turn_face_up transform exile_return_transformed enter_transformed return_transformed daybound meld
         turned_face_up morph back_castable)a,
    # It changes what a permanent is: a land or an artifact becomes a creature, a creature another one.
    changes_type:
      ~w(all_land_types become_if become earthbend add_types set_types add_subtypes set_subtypes add_supertypes remove_types
         land_type creature_type add_colours set_base_power reconfigure bestow elsewhere is_elsewhere)a,
    # Your other spells and abilities cost less, or nothing.
    cheapens:
      ~w(plot_for_less next_spell_free next_spell_has next_spell_costs_less spells_cost_less ability_cost_reductions free_casts any_colour_for first_equip_free
         no_mana_cost equipped_for_less)a,
    # The opponent can do less: dearer or forbidden spells and attacks, cards that don't reach or
    # leave the graveyard as they should, abilities taken away.
    taxes:
      ~w(attack_costs player_cant_activate skip_turns halve player_cant_attack player_cant_cast opponents_hand_size exposed spells_cost_more cast_limit reduce_speed blockers_barred no_power_up_next_turn opponents_cant_cast opponents_cast_as_sorcery owner_cant_cast_namesakes
         attackers_barred cant_be_attacked max_attackers max_blockers others_enter_tapped split_second
         uncast_exiled graveyard_exiled dying_exiled exile_instead_of_graveyard exile_dying
         exile_graveyard loses_abilities loses_keywords cant_have end_turn silent_combat entering_silent
         cant_turn_face_up nobody_casts)a,
    # What the card costs you for having it.
    drawback:
      ~w(attacks_for blocks_for energy_or_sacrifice cant_block_alone defender decayed cant_attack cant_block doesnt_untap cant_crew blocks_only no_mana_to_cast
         exiled_if_it_leaves exile_if_dies echo enters_unless flash_then_sacrificed cast_only
         remove_counter_or_sacrifice exert may_exert cant_block_these keeps_damage
         cant_attack_alone cant_be_beamed)a,
    # Pay more as you cast it and it does more.
    kicks:
      ~w(second_kicker kicker multikicker additional_kicks additional_either additional_each bargain gift offspring
         squad escalate entwine buyback waterbend splice kicked bargained paid pay_mana_times x_min
         text_changed)a,
    # The game is won or lost outright (104.2b, 104.3e).
    ends_game: ~w(win_game lose_game)a,
    # Damage, triggers or counters count for more: doubled, added to, not to be prevented.
    amplifies:
      ~w(noncombat_damage_plus damage_changed unpreventable triggers_again double double_counters
         counters_changed)a,
    # A life total goes up, down, or to a number.
    changes_life:
      ~w(exchange_life_with set_life life_x exchange_life gain_life opponents_gain_life gain_life_equal_to lose_life lose_life_equal pay_life pay_any_life)a,
    # Counters are taken off permanents.
    spends_counters:
      ~w(remove_counter_of_choice remove_any_counters remove_counter_each remove_counters remove_one_counter
         remove_all_counters lose_player_counters)a,
    # A spell or ability gets other targets.
    redirects: ~w(change_target change_target_to_source choose_new_targets)a,
    # A rule of the game is changed for a player: no hand size, no life gained, no loss at 0 loyalty.
    player_rules: ~w(player_has max_hand_size zero_loyalty_stays has_until_next_turn storied)a,
    # Spells and abilities that wait for your own main phase can be used at any time.
    gives_flash: ~w(cast_with_flash next_flash flash_for loyalty_at_instant equip_at_instant
         flash_if)a,
    # Your spells get an ability or a rule of their own.
    spells_gain: ~w(gives_rebound spells_are spells_have)a,
    # Attackers, or one that attacks alone, get more.
    attack_bonus: ~w(pump_attackers exalted)a,
    # Your untapped creatures or artifacts pay or work for it.
    tap_to_pay:
      ~w(pay_waterbend tap_x saddle become_saddled crew_power saddle_power crews_by_toughness convoke improvise)a,
    # Permanents untap when they otherwise wouldn't.
    untaps: ~w(untap untapping others_enter_untapped tap_or_untap untap_lands)a,
    # A colour, a type, a kind or a permanent is chosen, and the card is about that.
    chooses:
      ~w(choose_exiled_card choose_colour choose_type choose_permanent enters_choosing others_enter_choosing choose_kind
         choose_quality)a,
    # 702.139: it may start outside the game if the deck is built for it.
    companion: ~w(companion)a,
    # It blocks more or fights with its toughness.
    defends: ~w(assigns_toughness attacks_despite_defender extra_block)a,
    # Its bonus is counted from what else there is.
    scales:
      ~w(per_named_alike per_creature_type per_greatest_value per_happened per_attached per_every per_namesake per_player)a,
    # Chance decides: a coin, a die, a card at random.
    random:
      ~w(put_random_exiled flip_coins at_random discard_at_random flip_coin roll discard_random exile_random put_random)a,
    # A hand is shown.
    peeks: ~w(reveal_hand behold)a,
    # A graveyard goes back into its library.
    refills: ~w(redraw_hand graveyard_to_library zones_to_library graveyard_to_bottom)a,
    # Equipment and Auras are attached or moved without paying.
    attaches_free:
      ~w(attach_targets attach_between attach_entered attach_one attach_subject attach_target attach_to
         attach_to_army attach_tokens attach_token_to_source return_source_attached attach_entered_to_source)a,
    # --- Meanings older inputs have.
    makes_tokens:
      ~w(treasures_for_discovered create_card_token life_rounds create_tokens create_tapped_tokens create_attacking_tokens create_copies amass populate
         create_role empower incubate manifest_dread manifest_top mobilize offspring squad)a,
    grows:
      ~w(put_counters_divided more_loyalty gains_other_abilities counters_of_keywords put_counters move_one_counter transfer_counters counters_moved double_counters bolster adapt proliferate put_source_counters move_counter move_counters move_x_counters another_counter_of_each
         move_all_counters distribute earthbend empower station get_experience change_counters
         next_enter_with others_enter_with enters_with_if escapes_with chosen_type_counters evolve
         another_counter)a,
    # Off the battlefield, to its owner's hand or library.
    bounces:
      ~w(exiled_target_to return_to_hand put_on_library top_or_bottom shuffle_into_library)a,
    # A creature made to leave by its controller's or the card's own doing; `Card.does/1` has the rest.
    removes:
      ~w(bites_together exile_linked damage_creature_or_player remove_a_counter exile_spell_suspended each_player_chooses pick_some pick_rest sacrifice_unlike keep_total_power sacrifice_each exile_until down_to_fewest keep_one_of_each sacrifice_pile)a,
    # Kept from untapping or from doing anything.
    taps:
      ~w(remove_from_combat skip_next skip_combats detain skip_untap cant_untap deals_no_damage)a,
    searches: ~w(offer search_land search_card search_zones search_keep exiled_to_hand)a,
    ramps:
      ~w(search_land add_mana add_mana_of firebend untap_lands reveal_top_land keep_mana mana_extra)a,
    steals:
      ~w(votes search_other gain_control flicker_away take_control exchange_control gain_control_while controls_host)a,
    protected:
      ~w(shield_from_chosen shield_from_opponents_sources prevent_combat_damage damage_to_counters hexproof indestructible shroud hexproof_from umbra_armor cant_be_countered protection
         phantom spells_uncounterable next_spell_uncounterable player_protection
         shield_from_opponents prevents no_combat_damage_to takes_your_damage
         grant_while_source no_abilities_from)a,
    # Cards come back from a graveyard.
    digs:
      ~w(put_exiled_this_way enchant_put return_as_aura return_to_battlefield_attached graveyard_take exchange_graveyards
         may_cast_from_graveyard may_play_from_graveyard graveyard_adventure grant_harmonize
         return_then_discard lands_from_graveyard graveyard_casting collect_evidence evidence forage forages foraged
         vote_return graveyard_retrace graveyard_scavenge trade
         return_discarded take_discarded)a,
    # The card itself is used from its owner's graveyard.
    from_graveyard: ~w(unearth harmonize from_graveyard_with from_graveyard_costs dredge mayhem
         beam_up bottom_from_graveyard return_source_attached)a,
    # Another, cheaper way to cast or to put it onto the battlefield.
    cheaper:
      ~w(ways_given cast_for ninjutsu morph mutate prototype impending miracle suspend foretell plot emerge_a
         begins_on_battlefield compleated)a,
    trick: ~w(share_keywords pump grant regenerate double set_base_power match_power_toughness)a,
    evasive:
      ~w(suspect skulk flying not_blocked_by_weaker menace unblockable shadow fear intimidate skulk only_blocked_by min_blockers
         cant_be_blocked_by cant_be_blocked_by_power landwalk horsemanship)a
  }

  # Read by other inputs than traits and synergy.
  @elsewhere %{
    # `Doppelgang.DeckModel`'s keyword inputs, in the card and deck networks.
    deck_model_keywords: ~w(deathtouch first_strike haste reach vigilance)a,
    # `Card.does/1`, the roles of the card and deck networks and the removal traits.
    card_does: ~w(counter_all choose_from_hand counter_unless_pays)a
  }

  @silent %{
    # How an effect is carried out or put together; what is done is in the effects inside or beside it.
    wrappers:
      ~w(each_as as_each_with_most as_enchanted_player each_card_now reflexive_of copy_gains only gains_text exiled_gains reflexive_about exile_source_card gives_gift they_choose as_exiled_owner repeated as_controller_of as_each as_others_than_controller_of at_once controllers_this_way kept as_owner_of
         delayed_about each_card each_token ids if_target in_exile instead must of_targeting one_of
         one_of_targets only_once repeat repeat_may put_all_wanted times until_your_next_turn zones process hybrid
         target_fits target_is shares_card_type has_this_turn remember_chosen
         card_exiled_with_source countered_source dealt_by pair vote_for mana_costs several
         name_unlike as_player harness)a,
    # Attaching and unattaching: the Equipment or Aura and what it gives are read where they are.
    attaching:
      ~w(attach_these host_is attach_to_token attached_to unattach unattach_when_lost granter)a,
    # Where cards that were looked at, revealed or exiled end up afterwards, and tidying a library.
    afterwards:
      ~w(exiled_with_to reveal_from_hand explore_after top_to turn_exiled_up reveal_top_card exiled_enters_tapped hands_to_library championed then_exile_subject put_back return_exiled return_cards exile_from_hand exile_namesakes exile_with_namesakes
         exile_with_counter exile_suspended shuffle_library into_library put_in_graveyard
         put_source_from_hand exiling_face_down reveal_looked exile_hand reveal_some_choose
         owner_puts_top_permanent)a,
    # Bookkeeping of single cards: who sacrifices what an Aura brought back, who controls what they own
    # again, what a spell notes as it is cast, a battle's defense number, the wrapper of "as long as",
    # the game begun again, and events that only start triggers.
    rare:
      ~w(attacker_takes restart_game before_attackers sacrifice_by_controller owners_control exchange_zones enters_under stays_attached tempted as_cast while defense crime search state bent airbend)a,
    # (A power-up ability that works again, damage that heals what was there, every creature type.)
    single_rules:
      ~w(loses_printed unsuspect cant_be_suspected give_control strive choose_secretly shield megamorph morph_cost shield_divided damage_spill unpreventable_by_this shield_from_creatures within_controllers_graveyard reveal_all uncopyable may_stay_tapped no_counters power_up_again exhaust_again heals_other_damage all_creature_types)a,
    # A power that is negative, and events of combat and of permanents that only start triggers.
    combat_rules:
      ~w(spells_uncountered against_source shares_colour not_targeted_by blocks_shadow extra_blocks host_of_source landwalk_ignored unblocked_attack turn_face_down assigns_none assigns_unblocked blocks_any_number landwalk_of activated_by cant_block_it blocked_only_by not_blocked_by next_combat_only cant_be_sacrificed sacrifice_at stations_toughness blocks_one assigns_greater_toughness wither assigns_negative_power becomes_unattached blocked_by player_attacked tapped_by exerted blocked combat_with
         activate dilemma)a,
    # The number a static ability's count starts from; the bonus itself is read.
    static_counting: ~w(base_amount)a,
    # What must hold for an effect or an ability; it is read whether or not the condition is, and the
    # `conditional` trait says that there is one.
    conditions:
      ~w(controls_more in_steps attackers_declared adventure owns_in_exile sources_dealt_at_least subjects_from suspected enchanted face_down made_fits exiled_this_way_at_most initiative completed_dungeon kicked_with treasure_mana_spent colour_spent_on nothing_spent_on energy_paid_at_least coloured first_cast_of opponent_hand_at_most gifted unlocked_doors_at_least exiled_with_at_least control_prime discarded_to_cast colours_among_at_least from_graveyard_if not_their_turn attacking_each exile_at_least your_main_phase counter_kinds_at_least opponent_controls_more first_counters_this_turn total_toughness_at_least end_step lands_could_produce graveyard_has some_graveyard_at_least unspent_mana_at_least subject_from_graveyard underpaid attacking_power_at_least attacking_you_at_least begun_extra_turn can_behold others_and_in_graveyard graveyard_permanent_types_at_least subjects_unpaid could_produce most_cards_in_hand graveyard_mana_values_at_least monstrous opponents_at_least opponent_graveyard_at_least
         cast_from counters_among_at_least
         counters_parity creature_mana_spent declare_blockers descended_this_turn devotion_at_least
         different_names_at_least enchanting_yours event_amount_at_least exiled_card_types_at_least
         exiled_share_type sacrificed_as_cost life_at_most
         first_combat_phase first_spell_this_game had_counters subject_counters_at_least hand_between hand_exactly is_subtype
         jace lands_at_least last_turn library_between mana_spent_at_least mana_spent_of monarch
         most_life no_creatures on_battlefield_at_least opponent_life_at_most opponent_lost_life
         opponent_lost_life_at_least own_and_control player_dealt_combat_damage source_colour
         source_has source_is spent_more_than subject_cast subject_not_cast_from_hand
         total_power_at_least card_exiled_this_turn life_gained_at_least opponent_controls
         opponent_has_more_cards fits with_attached warped_this_turn was_creature x_at_least your_turn)a,
    # A kind of counter or permanent that a condition or a replacement is about.
    kinds:
      ~w(assassin mercenary pirate rogue warlock charge spacecraft glimmer rat otter frog bird)a,
    # Costs that are mana symbols, or paid with a counter: the cost inputs count the mana.
    costs:
      ~w(exile_worth exile_symbols choose_a sacrifice_many exile_x W U B R G C put_counter remove_counter_a)a
  }

  @by_term (for {meaning, terms} <- @means, term <- terms, reduce: %{} do
              acc -> Map.update(acc, term, [meaning], &[meaning | &1])
            end)

  @doc "What `term` means: a list of meanings, `[]` when it has none here."
  def means(term), do: Map.get(@by_term, term, [])

  @doc "The terms that mean `meaning`."
  def terms(meaning), do: Map.fetch!(@means, meaning)

  @doc "Every meaning."
  def all, do: Map.keys(@means)

  @doc "The terms with nothing to say to the inputs, by the reason why."
  def silent, do: @silent

  @doc "The terms other inputs than traits and synergy read, by which."
  def elsewhere, do: @elsewhere

  @doc "All the meanings of the terms `card` uses."
  def meanings(%Card{} = card),
    do: card |> of() |> Enum.flat_map(fn {_, term} -> means(term) end) |> MapSet.new()

  @plain ~w(name text types subtypes supertypes mana_cost power toughness colours spell abilities
            triggers keywords statics static back spell_face)a
  @default Map.from_struct(%Card{})

  @doc """
  The terms `card` uses, each once, as `{class, term}`: `:effect`, `:trigger` (its event),
  `:condition`, `:cost`, `:keyword`, `:static` (a part of a static ability), `:replacement` and `:field`
  (a field of the card that isn't empty). Other faces' terms are with it.
  """
  def of(%Card{} = card) do
    fields =
      for {key, value} <- Map.from_struct(card),
          key not in @plain,
          value != Map.fetch!(@default, key),
          do: {:field, key}

    Enum.uniq(fields ++ deep(Map.from_struct(card)))
  end

  defp deep(%Card{} = card), do: of(card)

  defp deep(%{} = map) do
    map = if is_struct(map), do: Map.from_struct(map), else: map

    Enum.flat_map(map, fn
      {:effects, effects} -> instructions(effects) ++ deep(effects)
      {:when, event} -> heads(:trigger, event) ++ deep(event)
      {key, c} when key in [:condition, :if, :unless, :while] -> conditions(c) ++ deep(c)
      {key, cost} when key in [:cost, :costs] -> heads(:cost, cost) ++ deep(cost)
      {:keywords, keywords} -> heads(:keyword, keywords) ++ deep(keywords)
      {:replacements, replacements} -> heads(:replacement, replacements) ++ deep(replacements)
      {key, statics} when key in [:statics, :static] -> parts(List.wrap(statics)) ++ deep(statics)
      {_, value} -> deep(value)
    end)
  end

  defp deep(list) when is_list(list), do: Enum.flat_map(list, &deep/1)
  defp deep(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> deep()
  defp deep(_), do: []

  @static_plain [:keywords, :power, :toughness, :affects, :condition]
  defp parts(statics),
    do: for(%{} = s <- statics, key <- Map.keys(s), key not in @static_plain, do: {:static, key})

  defp heads(class, list) when is_list(list), do: Enum.flat_map(list, &heads(class, &1))

  defp heads(class, tuple)
       when is_tuple(tuple) and tuple_size(tuple) > 0 and is_atom(elem(tuple, 0)),
       do: [{class, elem(tuple, 0)}]

  defp heads(class, %{kind: kind}) when is_atom(kind), do: [{class, kind}]

  defp heads(class, atom) when is_atom(atom) and atom not in [nil, true, false],
    do: [{class, atom}]

  defp heads(_, _), do: []

  defp conditions(list) when is_list(list), do: Enum.flat_map(list, &conditions/1)

  defp conditions(tuple)
       when is_tuple(tuple) and tuple_size(tuple) > 0 and is_atom(elem(tuple, 0)) do
    inside = tuple |> Tuple.to_list() |> tl() |> Enum.filter(&(is_tuple(&1) or is_list(&1)))
    [{:condition, elem(tuple, 0)} | conditions(inside)]
  end

  defp conditions(atom) when is_atom(atom) and atom not in [nil, true, false],
    do: [{:condition, atom}]

  defp conditions(_), do: []

  @doc """
  Every instruction in `effects` and those inside them, as `{:effect, term}`. `effects/1` gives the
  instructions themselves.
  """
  def instructions(effects), do: for(effect <- effects(effects), do: {:effect, elem(effect, 0)})

  @doc "Every instruction in a list of effects, and those inside them (in `may`, `each`, `if`, ...)."
  def effects(list) when is_list(list), do: Enum.flat_map(list, &effects/1)

  def effects(effect) when is_tuple(effect) and tuple_size(effect) > 0 do
    # What another player does ("target opponent ...") is not this card's controller's doing.
    direct? = elem(effect, 0) not in [:by, :as_controller_of, :as_others_than_controller_of]

    inside =
      effect |> Tuple.to_list() |> Enum.filter(&(inside?(&1) and (direct? or not is_tuple(&1))))

    if(is_atom(elem(effect, 0)), do: [effect], else: []) ++ effects(inside)
  end

  def effects(%{effects: effects}), do: effects(effects)
  def effects(_), do: []

  # An instruction straight inside another ("until your next turn, ...", "search your graveyard, hand
  # and library for ..."): a tuple that ends in a list of effects, or one of the terms with a meaning.
  defp inside?(part) when is_list(part) or is_map(part), do: true

  defp inside?(part) when is_tuple(part) and tuple_size(part) > 1 and is_atom(elem(part, 0)),
    do: is_map_key(@by_term, elem(part, 0)) and elem(part, 0) not in [:creature_type, :land_type]

  defp inside?(_), do: false
end
