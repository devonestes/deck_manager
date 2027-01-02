defmodule DoppelgangWeb.Labels do
  @moduledoc """
  Plain words for what the game shows the player: each option of a decision, the card it
  is about (to make that card clickable), the prompt, and the game's events.
  """

  alias Doppelgang.Decision
  alias DoppelgangWeb.GameSession

  @me 0
  @bot 1

  @doc """
  Every object the player may see, by id: battlefield, stack, graveyards, exile, own hand, a hand
  that's revealed, and the companions outside the game; and what the bot sees while the player
  controls it (723.4).
  """
  def objects(state) do
    views =
      if GameSession.controls_bot?(state),
        do: [Doppelgang.view(state, @bot), Doppelgang.view(state, @me)],
        else: [Doppelgang.view(state, @me)]

    for view <- views, o <- in_view(view), into: %{}, do: {o.id, o}
  end

  defp in_view(view) do
    view.battlefield ++
      view.stack ++
      view.hand ++
      view.library_top ++
      Enum.flat_map(view.players, fn {_, p} ->
        p.hand_revealed ++ p.graveyard ++ p.exile ++ p.companion
      end)
  end

  @doc "The cards of the bot's hand the player sees: all while they control it or it's revealed."
  def bot_hand(state) do
    if GameSession.controls_bot?(state),
      do: Doppelgang.view(state, @bot).hand,
      else: Doppelgang.view(state, @me).players[@bot].hand_revealed
  end

  @doc """
  The cards a decision shows the one making it, kept with it (a hand revealed by Grief, the
  cards looked at by a scry or a surveil, a card revealed from a library): whatever cards
  its context holds.
  """
  def revealed(%Decision{context: context}) when is_map(context) do
    Enum.flat_map(context, fn
      {_, %Doppelgang.Object{} = o} -> [o]
      {_, list} when is_list(list) -> for %Doppelgang.Object{} = o <- list, do: o
      _ -> []
    end)
  end

  def revealed(_), do: []

  @doc "The prompt for a decision."
  # 723.1: one the player makes for the bot, whose hand, library and life it's about.
  def prompt(%Decision{player: @bot, by: @me} = d, state),
    do: "For the bot, which you control: " <> prompt(%{d | by: nil}, state)

  def prompt(%Decision{kind: kind, context: ctx}, state) do
    case kind do
      :priority ->
        "Your move (#{step(state.step)}, #{if state.active == @me, do: "your", else: "their"} turn)"

      :play_or_draw ->
        "You won the toss: play first or draw?"

      :companion ->
        "Reveal a companion, outside the game?"

      :mulligan ->
        "Keep this hand?"

      :bottom ->
        "Put a card on the bottom of your library"

      :target ->
        "Choose a target" <> for_spell(ctx, state)

      :pay ->
        "Pay the cost" <> for_spell(ctx, state)

      :attack ->
        "Declare attackers: click creatures to attack (you or a planeswalker), then Done"

      :legend_rule ->
        "The legend rule: choose the one to keep; the rest go to the graveyard"

      :block ->
        "Declare blockers: choose blocks, then Done"

      :assign_damage ->
        "Divide combat damage"

      :discard when is_map_key(ctx, :left) ->
        "Discard a card"

      :discard ->
        "Discard down to seven"

      :additional_cost ->
        "Which additional cost" <> for_spell(ctx, state)

      :choose_from_hand ->
        "Choose a card for them to discard"

      :keep ->
        "Choose a permanent to keep; the rest are sacrificed"

      :order_triggers ->
        "Order your triggered abilities (the first goes on the stack first)"

      :may ->
        may(ctx.action) <> for_spell(%{spell: ctx.source}, state) <> "?"

      :choose_x ->
        "Choose X"

      :loop ->
        "Your actions repeat: how many more times?"

      :pay_times ->
        "Pay #{mana(ctx.cost)} how many times?"

      :sacrifice ->
        "Choose what to sacrifice" <> for_spell(ctx, state)

      :put_from_hand ->
        "Choose a card from your hand to put onto the battlefield"

      :tap_cost ->
        "Tap which permanent" <> for_spell(ctx, state)

      :return_to_hand ->
        "Return which permanent to its owner's hand?"

      :order_bottom ->
        "Put the rest on the bottom of the library in any order"

      :graveyard_take when ctx.to in [:battlefield, :battlefield_tapped] ->
        "Choose a card to put onto the battlefield"

      :choose_modes ->
        "Choose modes"

      :choose_attacked ->
        "What does #{name(objects(state), ctx.attacker)} attack?"

      :pay_life_or_tap ->
        "#{name(objects(state), ctx.permanent)} is entering: pay life, or it enters tapped"

      :reveal_miracle ->
        "You drew a card with miracle: reveal it?"

      :top_or_bottom ->
        "Put #{name(objects(state), ctx.permanent)} on the top or the bottom of your library?"

      :order_top ->
        "Put the cards back on top of your library in any order"

      :choose_to_cast ->
        "Which spell do you cast, and how?"

      :cast_among ->
        "Cast one of them without paying its mana cost?"

      :permanent_piles ->
        "Two piles: choose what goes in the first (the rest is the second)"

      :sacrifice_pile ->
        "Which pile do you sacrifice?"

      :give_card ->
        "Which card goes to your opponent's hand?"

      :mutate ->
        o = objects(state)
        "Mutate #{name(o, ctx.spell)} over or under #{name(o, ctx.permanent)}?"

      # Another player's zones, for cards of one name.
      :search when is_map_key(ctx, :zones) ->
        whose = if ctx.player == @me, do: "your", else: "your opponent's"
        "Exile any number of these from #{whose} graveyard, hand and library"

      :search ->
        "Search your library"

      :dig ->
        if Map.get(ctx, :into) == :exile or match?({:exile, _}, Map.get(ctx, :into)),
          do: "Choose a card to exile face down",
          else: "Choose cards to keep"

      :choose_each when is_map_key(ctx, :left) ->
        [{:put_counters, kind, _, _}] = ctx.actions
        "Where does the next #{counters(kind, 1)} go? (#{ctx.left} left)"

      :graveyard_take when hd(ctx.cards).owner != @me and ctx.to == :hand ->
        "Choose the card your opponent takes back to their hand"

      :graveyard_take when ctx.to == :hand ->
        "Choose a card to put into your hand"

      :choose_each ->
        case ctx.actions do
          [{:untap, _}] -> "Choose a permanent to untap"
          _ -> "Choose a permanent"
        end

      :ring_bearer ->
        "The Ring tempts you: choose your Ring-bearer"

      :remove_counters_cost ->
        "Which counters to remove" <> for_spell(ctx, state)

      :change_counter ->
        "Put another of these counters on #{name(objects(state), ctx.permanent)}, or remove one"

      kind when kind in [:remove_counter_cost, :remove_counter] ->
        "Remove #{counters(counter_kind(ctx), 1)} from which permanent" <> for_spell(ctx, state)

      :exile_cost ->
        "Exile which card" <> for_spell(ctx, state)

      :return_cost ->
        "Return which permanent to its owner's hand" <> for_spell(ctx, state)

      :collect_evidence ->
        "Collect evidence: exile cards from your graveyard, #{ctx.left} more mana value to go"

      kind when kind in [:scry, :surveil] ->
        away = if kind == :scry, do: "the bottom", else: "your graveyard"

        "#{word(kind)} #{length(ctx.cards)}: which cards stay on top, in what order (the first " <>
          "on top), and which go to #{away}"

      kind when kind in [:card_type, :creature_type, :colour, :land_type] ->
        what = %{card_type: "card type", land_type: "basic land type"}[kind] || word(kind)
        "Choose a #{String.downcase(what)} for #{name(objects(state), ctx.permanent)}"

      :choose_permanent ->
        "Choose a permanent for #{name(objects(state), ctx.permanent)} as it enters"

      :enter_with ->
        "Choose what #{name(objects(state), ctx.permanent)} enters with"

      :choose_host ->
        "Choose what #{name(objects(state), ctx.permanent)} is attached to"

      :enter_as_copy ->
        "Choose a permanent for it to enter as a copy of, or none"

      kind when kind in [:choose_kind, :choose_quality] ->
        "Choose one"

      :damage_one_of ->
        "Choose who or what is dealt the #{ctx.damage} damage"

      :exert_attacker ->
        "Exert #{name(objects(state), ctx.attacker)} as it attacks? " <>
          "(It won't untap during your next untap step)"

      :pay_life_amount ->
        "Pay how much life?"

      :pay_energy_amount ->
        "Pay how much energy?"

      :remove_a_counter ->
        "Remove a counter from #{name(objects(state), ctx.permanent)} " <>
          "(#{ctx.left} more at most), or stop"

      kind when kind in [:kicker, :buyback, :offspring] ->
        "Pay the #{kind} cost" <> for_spell(ctx || %{}, state) <> "?"

      :bargain ->
        "Bargain" <>
          for_spell(ctx || %{}, state) <> "? (Sacrifice an artifact, enchantment or token)"

      :gift ->
        "Promise your opponent the gift" <> for_spell(ctx || %{}, state) <> "?"

      kind when kind in [:squad, :replicate] ->
        "Pay the #{kind} cost" <> for_spell(ctx || %{}, state) <> " how many times?"

      :discard_cost ->
        "Discard which card" <> for_spell(ctx, state)

      :divide ->
        "How much for this target" <> for_spell(ctx, state) <> "?"

      :endure ->
        "Endure #{ctx.n}: put that many +1/+1 counters on it, or create a Spirit token?"

      :explore ->
        "Explore: keep the revealed card on top of your library, or put it into your graveyard?"

      :manifest ->
        "Choose a card to put onto the battlefield face down"

      :pay_unless ->
        "Pay the cost, or decline"

      :proliferate ->
        "Proliferate: choose what gets another of each kind of counter it has, then Done"

      :put_back ->
        "Put a card from your hand on top of your library"

      :separate_piles ->
        "Separate the cards into two piles: choose the face-up pile's cards"

      :choose_pile ->
        "Choose a pile"

      :tap_or_untap ->
        "Tap it or untap it?"

      :untap_lands ->
        "Choose #{ctx.n} lands to untap"

      :dredge ->
        "Draw a card, or dredge a card from your graveyard instead?"

      :exile_from_hand ->
        "Exile which card from your hand?"

      :exile_from_graveyard ->
        "Exile which card from your graveyard?"

      :reveal_from_hand ->
        "Reveal which cards from your hand?"

      :choose_room ->
        "The Undercity: which room next?"

      :vote ->
        "Vote"

      other ->
        other |> to_string() |> String.replace("_", " ") |> String.capitalize()
    end
  end

  defp may([{:pay_mana, cost}]), do: "Pay #{mana(cost)}"
  defp may([{:pay_mana_times, cost}]), do: "Pay #{mana(cost)} any number of times"
  defp may([{:return_chosen, _}]), do: "Return a permanent to its owner's hand"
  defp may([{:return_source_to_hand}]), do: "Return the card to your hand"
  defp may([{:discard, 1, :you}]), do: "Discard a card"
  defp may([{:discard, n, :you}]) when is_integer(n), do: "Discard #{n} cards"

  defp may([{:remove_counters, kind, n, :source}]) when is_integer(n),
    do: "Remove #{counters(kind, n)}"

  defp may([{:put_from_among, _, _, to}]) when to in [:battlefield, :battlefield_tapped],
    do: "Put a card from among them onto the battlefield"

  defp may([{:pay_energy, n}]), do: "Pay #{n} energy"
  defp may([{:pay_life, n}]), do: "Pay #{n} life"
  defp may([{:sacrifice_one, _}]), do: "Sacrifice a permanent"
  defp may([{:discard_one, :any}]), do: "Discard a card"

  defp may([{kind, _, _} | _]) when kind in [:search_land, :search_card],
    do: "Search your library"

  defp may([{:choose_from_hand, _, _, :discard}]), do: "Choose a card for them to discard"

  defp may([{:sacrifice_one, {:leaving, cost, _}}, {:pay_mana, _}]),
    do: "Pay #{mana(cost)} and sacrifice a permanent"

  defp may([{:discard_one, type}]) when is_atom(type) and type != :any,
    do: "Discard #{article(type)} #{type} card"

  defp may([{:draw, 1, :you}]), do: "Draw a card"
  defp may([{:draw, n, :you}]) when is_integer(n), do: "Draw #{n} cards"
  defp may([{:cast_card, _, _}]), do: "Cast the card"

  defp may([{:put_from_hand, type, _, _}]) when is_atom(type),
    do: "Put #{article(type)} #{type} card from your hand onto the battlefield"

  defp may(_action), do: "Do you want to,"

  # One instruction in words, or the name of its kind.
  defp choice_words(effect) do
    case may([effect]) do
      "Do you want to," -> word(elem(effect, 0))
      text -> text
    end
  end

  defp article(word), do: if(to_string(word) =~ ~r/^[aeiou]/, do: "an", else: "a")

  defp mana(cost), do: Enum.map_join(cost, "", &mana_symbol/1)

  defp mana_symbol({:hybrid, a, b}), do: "{#{a}/#{b}}"
  defp mana_symbol({:phyrexian, {:hybrid, a, b}}), do: "{#{a}/#{b}/P}"
  defp mana_symbol({:phyrexian, c}), do: "{#{c}/P}"
  defp mana_symbol(c), do: "{#{c}}"

  # The cost `k` times over: its generic mana added up.
  defp times(cost, k) do
    {generic, coloured} = Enum.split_with(cost, &is_integer/1)
    sum = Enum.sum(generic) * k
    if(sum > 0, do: [sum], else: []) ++ List.flatten(List.duplicate(coloured, k))
  end

  defp for_spell(%{spell: id}, state) do
    case Map.get(objects(state), id) do
      %{card: card} -> " for #{card.name}"
      _ -> ""
    end
  end

  defp for_spell(_, _), do: ""

  @doc "An option's words and the id of the card it's about (or nil)."
  def option(option, %Decision{} = d, state, objects \\ nil) do
    o =
      searched(option, d, state)
      |> Map.merge(Map.new(revealed(d), &{&1.id, Map.put_new(&1, :ability, nil)}))
      |> Map.merge(objects || objects(state))

    n = &name(o, &1)

    case option do
      :pass ->
        {"Pass", nil}

      {:loop, 0} ->
        {"Don't shortcut", nil}

      {:loop, times} ->
        {"Repeat #{times} more #{if times == 1, do: "time", else: "times"}", nil}

      :done ->
        {"Done", nil}

      :fail_to_find when is_map_key(d.context, :zones) ->
        {"No more", nil}

      {:reveal_companion, id} ->
        {"Reveal #{n.(id)} as your companion", id}

      :no_companion ->
        {"No companion", nil}

      {:take_companion, id} ->
        cost = Enum.map_join(Doppelgang.Companion.cost(), "", &mana_symbol/1)
        {"Pay #{cost}: put your companion, #{n.(id)}, into your hand", id}

      {:play_land, id} ->
        {"Play #{n.(id)}", id}

      {:play_land_back, id} ->
        {"Play #{Doppelgang.Card.get(n.(id)).modal_face}", id}

      {:play_exiled_land, id} ->
        {"Play #{n.(id)} from exile", id}

      {:play_graveyard_land, id} ->
        {"Play #{n.(id)} from your graveyard", id}

      {:play_library_land, id} ->
        {"Play #{n.(id)} from the top of your library", id}

      {:pay_life, life} ->
        {"Pay #{life} life (it enters untapped)", nil}

      :reveal ->
        {"Reveal it (you may cast it for its miracle cost)", d.context.card}

      :decline when d.kind == :reveal_miracle ->
        {"Don't reveal it", nil}

      :decline when d.kind == :pay_life_or_tap ->
        {"Don't pay (it enters tapped)", nil}

      :over when d.kind == :mutate ->
        {"Over it (#{n.(d.context.spell)} on top)", nil}

      :under when d.kind == :mutate ->
        {"Under it (#{n.(d.context.permanent)} stays on top)", nil}

      :top when d.kind == :top_or_bottom ->
        {"On top", nil}

      :bottom when d.kind == :top_or_bottom ->
        {"On the bottom", nil}

      {:cast, id} ->
        {"Cast #{n.(id)}", id}

      {:flashback, id} ->
        {"Flashback #{n.(id)}", id}

      {:cast_with, id, method} ->
        {"Cast #{n.(id)} (#{method_name(method)})", id}

      {:activate, id, i} ->
        # "~" in an ability another permanent gives it: this one.
        {"#{n.(id)}: #{o |> ability(id, i, state) |> String.replace("~", n.(id))}", id}

      {:activate_in_hand, id, i} ->
        {"#{n.(id)} from hand: #{ability(o, id, i, {:hand, state})}", id}

      {:activate_in_graveyard, id, i} ->
        {"#{n.(id)} from graveyard: ability #{i + 1}", id}

      {:target, {:player, p}} ->
        {if(p == @me, do: "Target yourself", else: "Target your opponent"), nil}

      {:target, {:permanent, id}} ->
        {"Target #{n.(id)}#{whose(o, id)}", id}

      {:target, {:spell, id}} ->
        {"Target #{n.(id)} on the stack", id}

      {:target, {:card, id}} ->
        {"Target #{n.(id)}", id}

      {:pay, colour} ->
        {"Pay #{pool_symbol(colour)} from your mana pool", nil}

      {:phyrexian, _} = symbol ->
        {"Pay 2 life for #{mana_symbol(symbol)}", nil}

      :life_for_mana ->
        {"Pay 1 life for {C}", nil}

      {:attack, id} ->
        {"Attack with #{n.(id)}", id}

      {:attack, id, walker} ->
        {"Attack #{n.(walker)} with #{n.(id)}", id}

      {:block, b, a} ->
        {"Block #{n.(a)} with #{n.(b)}", b}

      {:assign, split} ->
        {"Assign " <> Enum.map_join(split, ", ", fn {id, k} -> "#{k} to #{n.(id)}" end), nil}

      {:bottom, id} ->
        {"Bottom #{n.(id)}", id}

      {:discard, id} ->
        {"Discard #{n.(id)}", id}

      {:choose, id} when d.kind in [:cast_among, :choose_to_cast] ->
        {"Cast #{n.(id)}", id}

      {:choose, id} when is_integer(id) ->
        {"Choose #{n.(id)}", id}

      # An instruction to follow ("discard a card"), one of those an effect offers.
      {:choose, effect} when is_tuple(effect) ->
        {choice_words(effect), nil}

      {:choose, other} ->
        {"Choose #{word(other)}", nil}

      {:search, id} when is_map_key(d.context, :zones) ->
        {"Exile #{n.(id)} from the #{d.context.zones[id]}", id}

      {:search, id} ->
        {"Take #{n.(id)}", id}

      {:take, []} ->
        {"Take nothing", nil}

      {:take, ids} ->
        {"Take " <> Enum.map_join(ids, ", ", n), nil}

      {:x, x} ->
        {"X = #{x}", nil}

      {:additional, i} ->
        {additional(Map.get(o, Map.get(d.context, :spell)), i), nil}

      {:times, k} when is_map_key(d.context, :cost) ->
        {"Pay #{mana(times(d.context.cost, k))}", nil}

      {:modes, []} ->
        {"No mode", nil}

      {:modes, modes} ->
        {modes(modes, d, state), nil}

      {:attack_player, _} ->
        {"Attack the player", nil}

      {:attack_permanent, id} ->
        {"Attack #{n.(id)}", id}

      {:divide, k} ->
        {"#{k} to this target", nil}

      {:trigger_first, i} ->
        {"First: #{Enum.at(Map.get(d.context, :triggers, []), i, "trigger #{i + 1}")}", nil}

      {:remove_counters, kind} ->
        {"Remove #{counters(kind, Map.get(d.context, :n, 1))}", nil}

      {:put_counter, kind} ->
        {"Put #{counters(kind, 1)}", nil}

      {:remove_counter, id} ->
        {"Remove #{counters(counter_kind(d.context), 1)} from #{n.(id)}", id}

      {:exile, id} ->
        {"Exile #{n.(id)}", id}

      {:return, id} ->
        {"Return #{n.(id)} to its owner's hand", id}

      {:sacrifice, id} ->
        {"Sacrifice #{n.(id)}", id}

      {:keep, id} ->
        {"Keep #{n.(id)}", id}

      {:reveal, id} ->
        {"Reveal #{n.(id)}", id}

      {:room, room} ->
        {room, nil}

      {:ring_bearer, id} ->
        {"#{n.(id)} as Ring-bearer", id}

      {:tap, id} ->
        {"Tap #{n.(id)}", id}

      {:untap, ids} ->
        {"Untap " <> Enum.map_join(ids, ", ", n), nil}

      {:top_order, ids} ->
        {"On top, the first drawn first: " <> Enum.map_join(ids, ", ", n), nil}

      {:from_top, 2} ->
        {"Second from the top", nil}

      {:from_top, k} ->
        {"Number #{k} from the top", nil}

      {:pile, id} when d.kind == :permanent_piles ->
        {"#{n.(id)} in the first pile", id}

      pile when d.kind == :sacrifice_pile ->
        ids = if pile == :first, do: d.context.first, else: d.context.second

        {"Sacrifice " <> if(ids == [], do: "the empty pile", else: Enum.map_join(ids, ", ", n)),
         nil}

      {:give, id} ->
        {"Give them #{n.(id)}", id}

      {:bottom_order, ids} ->
        {"Bottom, top to bottom: " <> Enum.map_join(ids, ", ", n), nil}

      {:colour, c} ->
        {"#{colour_name(c)}", nil}

      {:host, {_, id}} ->
        {"Attach to #{if is_integer(id) and Map.has_key?(o, id), do: n.(id), else: "that player"}",
         id}

      {:land_type, type} ->
        {word(type), nil}

      {:card_type, type} ->
        {word(type), nil}

      {:enter_with, []} ->
        {"Nothing more", nil}

      # 702.82a, 614.12a: something for it to devour, a card for it to exile.
      {:enter_with, [{:devour, _n, id}]} ->
        {"Sacrifice #{n.(id)}", id}

      {:enter_with, [{:exiling, _choice, id}]} ->
        {"Exile #{n.(id)}", id}

      {:enter_with, [{:attacking, id}]} ->
        {"It attacks #{n.(id)}", id}

      # "It becomes your choice of a 3/3 creature with flying, ..."
      {:enter_with, [{:becoming, [{:pt, power, toughness}, {:keywords, keywords}]}]} ->
        {"A #{power}/#{toughness} with #{Enum.map_join(keywords, " and ", &word/1)}", nil}

      {:enter_with, chosen} ->
        {"Enters with " <> Enum.map_join(chosen, " and ", fn {_, what} -> word(what) end), nil}

      {:life, k} ->
        {"Pay #{k} life", nil}

      {:splice, id} ->
        {"Splice #{n.(id)} onto it", id}

      {:put, id} ->
        {"Put #{n.(id)} onto the battlefield", id}

      {:put_back, id} ->
        {"Put #{n.(id)} on top", id}

      {:vote, id} ->
        {"Vote for #{n.(id)}", id}

      {:replicate, k} ->
        {"Replicate #{k} times", nil}

      {:take_card, id} ->
        {"Take #{n.(id)}", id}

      {kind, top, away} when kind in [:scry, :surveil] ->
        {arrangement(kind, top, away, n), nil}

      atom when is_atom(atom) ->
        {word(atom), nil}

      {:multikicker, n} ->
        {"Kick #{n} times", nil}

      {:manifest, id} ->
        {"Put #{n.(id)} onto the battlefield face down", id}

      {:turn_face_up, id} ->
        {"Turn #{n.(id)} face up", id}

      {:turn_face_up, id, x} ->
        {"Turn #{n.(id)} face up, X = #{x}", id}

      {:unlock_door, id, half} ->
        {"Unlock #{half}", id}

      {:behold, id} ->
        {"Behold #{n.(id)}", id}

      {:harmonize, id} ->
        {"Tap #{n.(id)} to pay for it", id}

      # A mana ability paid for with a permanent of the player's choice.
      {:activate, id, i, chosen} ->
        {"#{n.(id)}: #{o |> ability(id, i, state) |> String.replace("~", n.(id))} " <>
           "(with #{Enum.map_join(List.wrap(chosen), ", ", n)})", id}

      {:convoke, id} ->
        {"Tap #{n.(id)} to help pay (convoke)", id}

      {:convoke, id, symbol} ->
        {"Tap #{n.(id)} to pay #{mana_symbol(symbol)} (convoke)", id}

      {:delve, id} ->
        {"Exile #{n.(id)} from your graveyard to pay {1} (delve)", id}

      {:foretell, id} ->
        {"Foretell #{n.(id)}: pay {2} and exile it face down, to cast later", id}

      {:plot, id} ->
        {"Plot #{n.(id)}: pay its plot cost and exile it, to cast free on a later turn", id}

      {:suspend, id} ->
        {"Suspend #{n.(id)}", id}

      {:proliferate, {:player, @me}} ->
        {"Another of each counter you have", nil}

      {:proliferate, {:player, _}} ->
        {"Another of each counter your opponent has", nil}

      {:proliferate, {:permanent, id}} ->
        {"Another of each counter on #{n.(id)}", id}

      {:pile, []} ->
        {"No card in the face-up pile", nil}

      {:pile, ids} when is_list(ids) ->
        {"Face up: " <> Enum.map_join(ids, ", ", n), nil}

      {kind, 0} when kind in [:squad, :offspring] ->
        {"Don't pay the #{kind} cost", nil}

      {:offspring, 1} ->
        {"Pay the offspring cost", nil}

      {:squad, 1} ->
        {"Pay the squad cost once", nil}

      {:squad, k} ->
        {"Pay the squad cost #{k} times", nil}

      {:creature_type, type} ->
        {word(type), nil}

      {:energy, k} ->
        {"Pay #{k} energy", nil}

      {:dredge, id} ->
        {"Dredge #{n.(id)}", id}

      other ->
        {inspect(other), nil}
    end
  end

  @doc """
  A move of the bot's (from `GameSession.bot_moves/1`) in words, as you'd say it after
  seeing it: "Attacked with Wind Drake, Boggart Brute", "Didn't block", "Cast Lightning
  Bolt, targeting you". Cards it took from hidden places stay hidden.
  """
  def bot_move(%{entries: entries}) do
    attacks =
      for %{action: action, state: s} <- entries,
          match?({:attack, _}, action) or match?({:attack, _, _}, action) do
        case action do
          {:attack, id} -> any_name(s, id)
          {:attack, id, walker} -> "#{any_name(s, id)} (at #{any_name(s, walker)})"
        end
      end

    blocks =
      for %{action: {:block, b, a}, state: s} <- entries, do: {any_name(s, a), any_name(s, b)}

    kinds = Enum.map(entries, & &1.decision.kind)

    cond do
      :attack in kinds and attacks == [] -> "Didn't attack"
      attacks != [] -> "Attacked with " <> Enum.join(attacks, ", ")
      :block in kinds and blocks == [] -> "Didn't block"
      blocks != [] -> Enum.map_join(blocks, ", ", fn {a, b} -> "Blocked #{a} with #{b}" end)
      true -> entries |> Enum.map(&bot_action/1) |> Enum.reject(&is_nil/1) |> Enum.join(", ")
    end
  end

  # The modes in the card's own words if it has a line for each, else by their numbers.
  defp modes(modes, d, state) do
    numbers = Enum.map(modes, &mode_number(&1, d, state))
    id = Map.get(d.context, :spell) || Map.get(d.context, :ability)
    object = Enum.find(state.stack, &(&1.id == id))
    lines = mode_lines(object)

    cond do
      lines != [] and Enum.all?(numbers, &(&1 <= length(lines))) ->
        Enum.map_join(numbers, " And: ", &Enum.at(lines, &1 - 1))

      match?([_], numbers) ->
        "Mode #{hd(numbers)}"

      true ->
        "Modes " <> Enum.join(numbers, " and ")
    end
  end

  # The bulleted lines of its text, if they're the modes of what's on the stack and no more.
  defp mode_lines(%{card: %{text: text} = card} = object) when is_binary(text) do
    lines = for "• " <> line <- String.split(text, "\n"), do: line

    count =
      case {object.ability, card.spell} do
        {%{modes: modes}, _} when is_list(modes) -> length(modes)
        {nil, %{choose: {:repeated, k}, modes: modes}} -> div(length(modes), k)
        {nil, %{modes: modes}} -> length(modes)
        _ -> nil
      end

    if length(lines) == count, do: lines, else: []
  end

  defp mode_lines(_), do: []

  # A mode by its place on the card: one that may be chosen again is there once for each time
  # (`Doppelgang.Card.mode_choices/1`).
  defp mode_number(i, %{context: context}, state) do
    spell = Enum.find(state.stack, &(&1.id == Map.get(context, :spell)))

    case spell && spell.card.spell do
      %{choose: {:repeated, k}} -> div(i, k) + 1
      _ -> i + 1
    end
  end

  @doc "The card an effect showed you alone this turn (`Doppelgang.State.seen`), in words, or nil."
  def seen(state) do
    look = state |> Doppelgang.State.this_turn() |> Enum.find(&match?({:look, @me, _, _}, &1))

    with {:look, _, owner, zone} <- look, [{_, _, card} | _] <- state.seen[@me] do
      whose = if owner == @me, do: "your", else: "the bot's"

      "You saw #{card} " <>
        if(zone == :hand, do: "in #{whose} hand", else: "on top of #{whose} library")
    end
  end

  @hidden [:search, :take_card, :bottom, :mulligan, :choose_card]

  defp bot_action(%{action: action, decision: d, state: s}) do
    case action do
      a when a in [:pass, :done] ->
        nil

      {:target, {:player, @me}} ->
        "targeting you"

      {:target, {:player, _}} ->
        "targeting itself"

      {:target, {_, id}} ->
        "targeting #{any_name(s, id)}"

      {:scry, top, bottom} ->
        "Scried: #{length(top)} on top, #{length(bottom)} on the bottom"

      {:surveil, top, []} ->
        "Surveilled: #{length(top)} on top"

      {:surveil, top, gone} ->
        "Surveilled: #{length(top)} on top, " <> gone_names(s, gone)

      _ when d.kind in @hidden ->
        "chose a card"

      # A card of its hand, not shown until everyone has chosen (101.4).
      _
      when is_tuple(s.pending) and elem(s.pending, 0) == :resolving and
             elem(elem(s.pending, 2), 0) == :each_card ->
        "chose a card"

      _ ->
        d |> then(&option(action, %{&1 | player: nil}, s, everything(s))) |> elem(0)
    end
  end

  defp any_name(s, id), do: name(everything(s), id)

  defp gone_names(s, gone),
    do: Enum.map_join(gone, ", ", &any_name(s, &1)) <> " into the graveyard"

  # Every object in the game, hidden or not, by id.
  defp everything(s) do
    zones =
      s.battlefield ++
        s.stack ++
        Enum.flat_map(s.players, fn {_, p} -> p.hand ++ p.graveyard ++ p.exile ++ p.library end)

    Map.new(zones, &{&1.id, Map.put_new(&1, :ability, nil)})
  end

  # Cards of your own library that your own choice names (a search, cards looked at): you see
  # those while you choose. (Of the bot's, while you choose for it.)
  defp searched(option, %Decision{player: p, by: by}, state)
       when p == @me or (p != nil and by == @me) do
    ids = option |> ids() |> MapSet.new()

    state.players[p].library
    |> Enum.filter(&(&1.id in ids))
    |> Map.new(&{&1.id, Map.put_new(&1, :ability, nil)})
  end

  defp searched(_, _, _), do: %{}

  defp ids(n) when is_integer(n), do: [n]
  defp ids(t) when is_tuple(t), do: t |> Tuple.to_list() |> Enum.flat_map(&ids/1)
  defp ids(l) when is_list(l), do: Enum.flat_map(l, &ids/1)
  defp ids(_), do: []

  # Damage can be assigned to a player (trample, 702.19c).
  defp name(_objects, {:player, @me}), do: "you"
  defp name(_objects, {:player, _}), do: "the bot"

  defp name(objects, id) do
    case Map.get(objects, id) do
      %{card: card, ability: nil} -> card.name
      %{card: card} -> "#{card.name}'s ability"
      nil -> "card #{id}"
    end
  end

  defp whose(objects, id) do
    case Map.get(objects, id) do
      %{controller: @me} -> " (yours)"
      %{controller: _} -> ""
      _ -> ""
    end
  end

  # "Top: Mulldrifter, then Lightning Bolt · Bottom: Grizzly Bears" (scry), "Graveyard: ..."
  # (surveil): the first of each list lies uppermost.
  defp arrangement(kind, top, away, n) do
    names = &Enum.map_join(&1, ", then ", n)

    [
      top != [] && "Top: " <> names.(top),
      away != [] && kind == :scry && "Bottom: " <> names.(away),
      away != [] && kind == :surveil && "Graveyard: " <> Enum.map_join(away, ", ", n)
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  # The ability by its text ("{1}, {T}, Sacrifice Mind Stone: Draw a card.", or one another
  # permanent gives it: Sanctum Lurker's "[+2]: ..." on a planeswalker), or for one
  # without, its number and cost. A permanent's are all it has now, as the engine numbers
  # them (`Doppelgang.Characteristics.abilities/2`).
  defp ability(objects, id, i, {:hand, state}) do
    abilities =
      case Map.get(objects, id) do
        nil -> []
        o -> Doppelgang.Characteristics.hand_abilities(state, o)
      end

    ability_words(Enum.at(abilities, i), i)
  end

  defp ability(objects, id, i, state) do
    list =
      case Enum.find(state.battlefield, &(&1.id == id)) do
        nil -> objects |> Map.get(id) |> then(&(&1 && &1.card.abilities))
        permanent -> Doppelgang.Characteristics.abilities(state, permanent)
      end

    ability_words(list && Enum.at(list, i), i)
  end

  @doc "One mana of a pool or an ability (`Doppelgang.Mana`), with what it may be spent on."
  def pool_symbol({:either, colours}), do: "{" <> Enum.join(colours, "/") <> "}"
  def pool_symbol({:rider, mana, %{only: _}}), do: pool_symbol(mana) <> " (restricted)"
  def pool_symbol({:rider, mana, %{not_on: _}}), do: pool_symbol(mana) <> " (restricted)"
  def pool_symbol({:rider, mana, _}), do: pool_symbol(mana)
  def pool_symbol(mana), do: "{#{mana}}"

  defp ability_words(ability, i) do
    case ability do
      %{kind: :mana, add: add} ->
        "add " <> Enum.map_join(add, "", fn {c, k} -> String.duplicate(pool_symbol(c), k) end)

      %{text: text} ->
        text

      %{cost: cost} ->
        "ability #{i + 1} (" <> Enum.map_join(List.wrap(cost), " ", &cost_word/1) <> ")"

      _ ->
        "ability #{i + 1}"
    end
  end

  # The `i`th of the additional costs a spell may be cast for
  # (`Doppelgang.Casting.alternatives/4`).
  defp additional(%{card: %{additional_each: %{cost: cost, less: n}}}, i) do
    each =
      case cost do
        {:exile_a, {:hand, _}} -> "Exile #{i} from your hand"
        {:tap_a, _} -> "Tap #{i}"
      end

    if i == 0, do: "Pay the full cost", else: "#{each}: costs {#{i * n}} less"
  end

  defp additional(%{card: %{additional_either: [_ | _] = either}}, i) do
    case Enum.at(either, i) do
      [] -> "Without the additional cost"
      costs -> costs |> Enum.map_join(", ", &additional_word/1) |> upper_first()
    end
  end

  defp additional(_spell, i), do: "Additional cost #{i + 1}"

  defp additional_word({:mana, mana}), do: "pay " <> Enum.map_join(mana, "", &mana_symbol/1)
  defp additional_word({:sacrifice_a, r}), do: "sacrifice " <> kind_word(r, "a permanent")
  defp additional_word({:tap_a, r}), do: "tap " <> kind_word(r, "a permanent")
  defp additional_word({:discard_a, :any}), do: "discard a card"
  defp additional_word({:discard_a, type}), do: "discard a #{type} card"
  defp additional_word(cost), do: cost_word(cost)

  defp kind_word(kind, _) when is_atom(kind), do: "a #{kind}"

  defp kind_word({kind, filters}, other) do
    case for({:types, types} <- filters, t <- types, do: t) do
      [] when kind in [:permanent] -> other
      [] -> "a #{kind}"
      types -> with_article(Enum.join(types, " or "))
    end
  end

  defp with_article(<<c, _::binary>> = text) when c in ~c"aeiou", do: "an " <> text
  defp with_article(text), do: "a " <> text

  defp upper_first(<<c, rest::binary>>), do: String.upcase(<<c>>) <> rest

  defp cost_word(:tap), do: "{T}"
  defp cost_word({:life, n}), do: "pay #{n} life"
  defp cost_word(:sacrifice), do: "sacrifice it"
  defp cost_word(c) when is_atom(c), do: "{#{c}}"
  defp cost_word(n) when is_integer(n), do: "{#{n}}"

  defp cost_word(other) when is_tuple(other),
    do: other |> Tuple.to_list() |> Enum.map_join(" ", &cost_word/1)

  defp cost_word(other), do: to_string(inspect(other))

  defp method_name(m) when is_atom(m), do: word(m)
  # `{basis, way}` (`Doppelgang.Casting.options/2`).
  defp method_name({basis, way}) when basis in [:free, :suspended],
    do: word(way) <> ", without paying its mana cost"

  defp method_name({_basis, way}), do: word(way)
  defp method_name(m), do: inspect(m)

  defp colour_name(c),
    do: %{W: "White", U: "Blue", B: "Black", R: "Red", G: "Green"}[c] || word(c)

  def word(a), do: a |> to_string() |> String.replace("_", " ") |> String.capitalize()

  # "a +1/+1 counter", "2 stun counters", "a counter" (any kind).
  defp counters(kind, 1), do: "a #{counter_name(kind)}counter"
  defp counters(kind, n), do: "#{n} #{counter_name(kind)}counters"

  defp counter_name(kind) when kind in [nil, :any], do: ""
  defp counter_name(:p1p1), do: "+1/+1 "
  defp counter_name(:m1m1), do: "-1/-1 "
  defp counter_name(kind), do: (kind |> to_string() |> String.replace("_", " ")) <> " "

  # The kind of counter a decision removes: from its cost ("remove a +1/+1 counter from a
  # creature you control") or the effect resolving.
  defp counter_kind(%{counter: kind}), do: kind
  defp counter_kind(%{cost: {:cost, :remove_counter, {kind, _}}}), do: kind
  defp counter_kind(_), do: nil

  def step(step), do: word(step)

  @doc "The game's events in words, newest first, with whether each is the player's."
  def events(state, n \\ 60) do
    o = objects(state)
    named = named(state.events)
    you = fn p -> if p == @me, do: "You", else: "Bot" end

    state.events
    |> Stream.map(fn e ->
      case e do
        {:turn, t, p} ->
          {"— Turn #{t}: #{if p == @me, do: "yours", else: "the bot's"} —", p == @me}

        {:restart, p} ->
          {"— #{you.(p)} restarted the game —", p == @me}

        {:play_land, p, name, _} ->
          {"#{you.(p)} played #{name}", p == @me}

        {:cast, p, name, _} ->
          {"#{you.(p)} cast #{name}", p == @me}

        {:resolve, name, _} ->
          {"#{name} resolved", nil}

        {:resolve_ability, name, _} ->
          {"#{name}'s ability resolved", nil}

        {:activate, p, name, _} ->
          {"#{you.(p)} activated #{name}", p == @me}

        {:trigger, p, name, _} ->
          {"#{name} triggered", p == @me}

        {:attack, p, list} ->
          {"#{you.(p)} attacked with " <> Enum.map_join(list, ", ", &elem(&1, 1)), p == @me}

        {:block, p, []} ->
          {"#{you.(p)} didn't block", p == @me}

        {:block, p, list} ->
          {"#{you.(p)} blocked (#{length(list)})", p == @me}

        {:combat_damage, name, {:player, p}, k} ->
          {"#{name} dealt #{k} to #{if p == @me, do: "you", else: "the bot"}", p != @me}

        {:combat_damage, name, {:permanent, id}, k} ->
          {"#{name} dealt #{k} to #{name(o, id)} in combat", nil}

        {:combat_damage, name, _, k} ->
          {"#{name} dealt #{k} in combat", nil}

        {:damage, name, {:player, p}, k} ->
          {"#{name} dealt #{k} to #{if p == @me, do: "you", else: "the bot"}", p != @me}

        {:damage, name, {:permanent, id}, k} ->
          {"#{name} dealt #{k} to #{name(o, id)}", nil}

        {:dies, _p, name, _} ->
          {"#{name} died", nil}

        {:enters, p, name, _} ->
          {"#{name} entered under #{if p == @me, do: "your", else: "the bot's"} control",
           p == @me}

        {:counter, name, target, _} ->
          {"#{name} countered #{target}", nil}

        {:gain_life, p, k} ->
          {"#{you.(p)} gained #{k} life", p == @me}

        {:pay_life, p, k} ->
          {"#{you.(p)} paid #{k} life", p == @me}

        {:pump, name, id, a, b} ->
          {"#{name} gave #{name(o, id)} +#{a}/+#{b}", nil}

        {:leaves, _p, name, _, zone} ->
          {"#{name} left for #{word(zone)}", nil}

        {:create_token, p, name, _} ->
          {"#{you.(p)} made a #{name} token", p == @me}

        {:keep, p, k} ->
          {"#{you.(p)} kept #{k}", p == @me}

        {:legend_rule, p, id} ->
          {"#{you.(p)} kept #{name(o, id)} (the legend rule)", p == @me}

        {:target, p, id, target} ->
          {"#{sourced(o, named, id)} targets #{owned(o, named, target)}", p == @me}

        {:counters, id, :loyalty, k, _} ->
          {"#{sentence(owned(o, named, {:permanent, id}))} got #{k} loyalty", nil}

        {:remove_counters, id, :loyalty, k} ->
          {"#{sentence(owned(o, named, {:permanent, id}))} lost #{k} loyalty", nil}

        {:counters, id, kind, k, _} ->
          {"#{sentence(owned(o, named, {:permanent, id}))} got #{counters(kind, k)}", nil}

        {:remove_counters, id, kind, k} ->
          {"#{sentence(owned(o, named, {:permanent, id}))} lost #{counters(kind, k)}", nil}

        {:companion, p, name} ->
          {"#{you.(p)} revealed #{name} as a companion", p == @me}

        {:companion_to_hand, p, name, _} ->
          {"#{you.(p)} put the companion #{name} into #{if p == @me, do: "your", else: "its"} hand",
           p == @me}

        {:play_or_draw, p, c} ->
          {"#{you.(p)} chose to #{c}", p == @me}

        {:loses, p, why} ->
          {"#{you.(p)} lost (#{word(why)})", p == @me}

        {:fizzle, name, _} ->
          {"#{name} fizzled", nil}

        {:mutates, id} ->
          {"#{name(o, id)} mutated", nil}

        {:sacrifice, p, name, _} ->
          {"#{you.(p)} sacrificed #{name}", p == @me}

        {:tempted, p} ->
          {"The Ring tempted #{if p == @me, do: "you", else: "the bot"}", p == @me}

        {:ring_bearer, p, id} ->
          {"#{you.(p)} chose #{name(o, id)} as Ring-bearer", p == @me}

        {:copy, p, name, _} ->
          {"#{you.(p)} copied #{name}", p == @me}

        _ ->
          nil
      end
    end)
    |> Stream.reject(&is_nil/1)
    |> Enum.take(n)
  end

  # What the events themselves call an object, `%{id => {name, player}}`: for one that has left
  # the table since.
  defp named(events) do
    for {kind, p, name, id} <- events,
        kind in [:cast, :activate, :trigger, :copy, :enters],
        into: %{},
        do: {id, {name, p}}
  end

  defp sourced(objects, named, id) do
    case named do
      %{^id => {name, _}} -> name
      _ -> name(objects, id)
    end
  end

  # What's targeted, and whose it is: a table can have many of the same name.
  defp owned(objects, _named, {:player, _} = player), do: name(objects, player)

  defp owned(objects, named, {_kind, id}) do
    case {objects, named} do
      {%{^id => %{controller: p}}, _} -> "#{possessive(p)} #{name(objects, id)}"
      {_, %{^id => {name, p}}} -> "#{possessive(p)} #{name}"
      _ -> "a card"
    end
  end

  defp sentence(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest

  defp possessive(@me), do: "your"
  defp possessive(_), do: "the bot's"
end
