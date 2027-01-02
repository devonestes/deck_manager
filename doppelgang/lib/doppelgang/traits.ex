defmodule Doppelgang.Traits do
  @moduledoc """
  What a card is and does, as the networks' inputs read it: worked out once per card from its engine terms and kept.
  Counts and flags only, no names and no judgement. Unknown terms simply give nothing.
  """

  alias Doppelgang.{Archetypes, Card, Cube, Terms}

  @tricks Terms.terms(:trick)
  @bounce Terms.terms(:bounces)
  @draws Terms.terms(:draws)
  @tokens Terms.terms(:makes_tokens)
  @grows Terms.terms(:grows)
  @removes [:destroy, :damage, :exile, :bite, :bites, :bite_each_other, :fight] ++
             Terms.terms(:removes)
  @searches Terms.terms(:searches)
  @ramps Terms.terms(:ramps)
  @steals Terms.terms(:steals)
  @digs Terms.terms(:digs)
  @evasive Terms.terms(:evasive)
  @protected Terms.terms(:protected)
  @itself [:source, :self, :source_card]

  @doc "The traits of `card`, a map of numbers, flags (`true`/`false`) and short lists."
  def of(%Card{} = card) do
    key =
      {__MODULE__, card.name,
       :erlang.phash2(
         {card.types, card.triggers, card.abilities, card.statics, card.static, card.keywords}
       )}

    case :persistent_term.get(key, nil) do
      nil ->
        traits = card |> work_out() |> with_lookups(card)
        :persistent_term.put(key, traits)
        traits

      traits ->
        traits
    end
  end

  @lists [:colours, :subtypes]
  @numbers [:mv, :pips, :power, :toughness, :finisher, :activated, :triggers, :fixes]
  @flags ~w(creature artifact enchantment planeswalker legendary equipment aura vehicle evasive flier fast cheap
            removal fast_removal counterspell trick draws draws_again makes_tokens makes_tokens_again damage_again
            gains_again grows grows_again removes_again bounces searches ramps digs steals sweeps burns_face
            enters_value dies_value static protected from_graveyard cheaper sacrifices x_cost hits_creature
            hits_artifact hits_enchantment hits_walker land tapped
            selects mills plays_elsewhere copies extra_turns poisons forces_combat staged transforms
            changes_type cheapens taxes drawback kicks ends_game
            amplifies changes_life spends_counters redirects player_rules gives_flash spells_gain attack_bonus
            tap_to_pay untaps chooses companion defends scales random peeks refills attaches_free conditional)a
  # What `Doppelgang.Terms` alone tells: a flag for each of these meanings.
  @meant ~w(selects mills plays_elsewhere copies extra_turns poisons forces_combat staged transforms
            changes_type cheapens taxes drawback kicks ends_game
            amplifies changes_life spends_counters redirects player_rules gives_flash spells_gain attack_bonus
            tap_to_pay untaps chooses companion defends scales random peeks refills attaches_free)a
  # Numbers that came after the flags: how much it makes the opponent's spells dearer and its
  # controller's cheaper.
  @later [:taxing, :cheapening]
  @vector @numbers ++ @flags ++ @later

  # The keyword abilities the play and position networks read of a card or a permanent, printed or
  # granted. New ones go at the end.
  @keywords ~w(flying first_strike double_strike deathtouch haste hexproof indestructible lifelink menace reach
               trample vigilance defender flash prowess ward shroud protection unblockable infect toxic shadow
               cant_block cant_attack doesnt_untap attacks_each_combat convoke delve storm cant_be_countered
               exalted extort improvise fear intimidate skulk landwalk horsemanship phantom)a

  @doc "The keyword abilities with an input of their own (`keyword_flags/1`). New ones go at the end."
  def keywords, do: @keywords

  @doc "The meanings (`Doppelgang.Terms`) a card has or hasn't, each a flag of `of/1`; `of(card).means` lists those it has."
  def meanings, do: @meant ++ [:conditional]

  @doc "For each of `keywords/0`, 1.0 if it is among these keyword abilities (as a permanent has them), else 0.0."
  def keyword_flags(keywords) do
    heads = Enum.map(keywords, &head/1)
    Enum.map(@keywords, &if(&1 in heads, do: 1.0, else: 0.0))
  end

  @doc """
  The traits added after networks began to say what they read (`Doppelgang.Widen.names/2`): the first 54 are from
  before. Nothing needs adding here.
  """
  def since(:named_networks), do: Enum.drop(names(), 54)

  @doc "The names of `vector/1`'s numbers. New ones go at the end."
  def names, do: Enum.map(@vector, &Atom.to_string/1)

  @doc "A card's traits as numbers (`names/0`), flags as 0 and 1; `#{inspect(@lists)}` are only in `of/1`."
  def vector(%Card{} = card), do: of(card).vector

  defp vector_of(traits) do
    Enum.map(@vector, fn key ->
      case Map.fetch!(traits, key) do
        true -> 1.0
        false -> 0.0
        n -> n * 1.0
      end
    end)
  end

  # What is looked up many times a game, worked out once with the traits: the vector, the meanings
  # the card has, its printed keywords as flags, its abilities that can be used once, and its steps
  # (`Doppelgang.Steps`).
  defp with_lookups(traits, card) do
    printed = if card.ward, do: [:ward | card.keywords], else: card.keywords
    abilities = Card.abilities(card)

    Map.merge(traits, %{
      vector: vector_of(traits),
      means: Enum.filter(meanings(), &Map.fetch!(traits, &1)),
      keyword_flags: keyword_flags(printed),
      once: Enum.filter(abilities, &(Map.get(&1, :once_each_turn, false) == true)),
      exhaust: for(a <- abilities, line = Map.get(a, :exhaust), do: line),
      steps: Doppelgang.Steps.of_card(card)
    })
  end

  @doc "The sum of `vector/1` over `cards`: what a hand, a pool or a deck has of everything."
  def total([]), do: List.duplicate(0.0, length(@vector))
  def total(cards), do: cards |> Enum.map(&vector/1) |> Enum.zip_with(&Enum.sum/1)

  defp work_out(card) do
    land? = Card.land?(card)
    does = Card.does(card)
    spell = effects(card.spell && [card.spell | Map.get(card.spell, :modes) || []])
    {enter, lasting} = Enum.split_with(card.triggers, &match?(%{when: {:enters, :self, _}}, &1))

    dies =
      Enum.filter(lasting, &match?(%{when: {event, :self, _}} when event in [:dies, :leaves], &1))

    active = Enum.reject(card.abilities, &(&1.kind == :mana))
    repeat = effects(lasting -- dies) ++ effects(active)
    all = spell ++ effects(card.triggers) ++ effects(active)
    targets = targets(card)
    fast? = :instant in card.types or :flash in card.keywords
    roles = roles(card)
    colours = Card.colours(card)
    used = Terms.of(card)
    meant = for {_, term} <- used, meaning <- Terms.means(term), into: MapSet.new(), do: meaning
    # What its fields, keywords and static abilities mean, apart from its effects.
    besides =
      for {class, term} <- used,
          class in [:field, :keyword, :static, :condition],
          meaning <- Terms.means(term),
          into: MapSet.new(),
          do: meaning

    keywords = Enum.map(card.keywords, &head/1)

    # "Spells you cast cost {1} less", "spells your opponents cast cost {1} more".
    dues = for %{n: n} <- card.spell_costs, is_integer(n), do: n

    meant =
      meant
      |> then(&if(Enum.any?(dues, fn n -> n < 0 end), do: MapSet.put(&1, :cheapens), else: &1))
      |> then(&if(Enum.any?(dues, fn n -> n > 0 end), do: MapSet.put(&1, :taxes), else: &1))

    # What its other faces mean it comes to mean too (a saga's back, an adventure, the other half).
    meant = Enum.reduce(other_faces(card), meant, &MapSet.union(&2, Terms.meanings(&1)))

    # The top of a library exiled with nobody let to play it or to take it back is gone like a milled card.
    meant =
      if {:effect, :exile_top} in used and :plays_elsewhere not in meant and
           {:effect, :exiled_to_hand} not in used,
         do: MapSet.put(meant, :mills),
         else: meant

    %{
      land: land?,
      mv: if(land?, do: 0, else: Card.mana_value(card)),
      pips: length(Card.coloured_symbols(card)),
      colours: colours,
      creature: :creature in card.types,
      artifact: :artifact in card.types,
      enchantment: :enchantment in card.types,
      planeswalker: :planeswalker in card.types,
      legendary: :legendary in card.supertypes,
      equipment: :equipment in card.subtypes,
      aura: :aura in card.subtypes,
      vehicle: :vehicle in card.subtypes,
      subtypes: if(:creature in card.types, do: card.subtypes, else: []),
      power: number(card.power),
      toughness: number(card.toughness),
      evasive: Enum.any?(keywords, &(&1 in @evasive)),
      flier: :flying in card.keywords,
      fast: fast?,
      cheap: not land? and Card.mana_value(card) <= 2,
      removal: Enum.any?(does, &(&1 in [:removal, :burn])),
      fast_removal: fast? and Enum.any?(does, &(&1 in [:removal, :burn])),
      counterspell: :counter in does,
      trick: fast? and :creature not in card.types and has?(spell, @tricks),
      draws: has?(all, @draws),
      draws_again: has?(repeat, @draws),
      makes_tokens: has?(all, @tokens) or :makes_tokens in besides,
      makes_tokens_again: has?(repeat, @tokens),
      damage_again:
        has?(repeat, [
          :damage,
          :lose_life,
          :bite,
          :bites,
          :bite_each_other,
          :damage_player_or_walker
        ]),
      gains_again: has?(repeat, [:gain_life]),
      grows: has?(all, @grows) or :grows in besides,
      grows_again: has?(repeat, @grows),
      removes_again: has?(repeat, @removes),
      bounces: Enum.any?(all, &bounce?/1),
      searches: has?(all, @searches),
      ramps:
        not land? and
          (Enum.any?(card.abilities, &(&1.kind == :mana)) or has?(all, @ramps) or
             :ramps in besides),
      digs: targets =~ "graveyard" or has?(all, @digs) or :digs in besides,
      steals: has?(all, @steals) or :steals in besides,
      sweeps: Map.get(roles, :sweeper, 0.0) > 0,
      burns_face: Map.get(roles, :burn_face, 0.0) > 0,
      finisher: Map.get(roles, :finisher, 0.0),
      enters_value: enter != [],
      dies_value: dies != [],
      static: card.static != nil or card.statics != [],
      activated: length(active),
      triggers: length(lasting),
      protected:
        Enum.any?(keywords, &(&1 in @protected)) or card.ward != nil or :protected in besides or
          has?(all, @protected),
      from_graveyard:
        card.flashback != nil or card.escape != nil or card.retrace or
          card.graveyard_abilities != [] or card.graveyard_triggers != [] or
          :from_graveyard in meant,
      cheaper: card.cost_reductions != [] or card.alternative_costs != [] or :cheaper in meant,
      sacrifices: String.contains?(inspect(Enum.map(active, &Map.get(&1, :cost))), "sacrifice"),
      x_cost: :X in List.flatten([card.mana_cost || []]),
      hits_creature: targets =~ ~r/:creature|:any\b/,
      hits_artifact: targets =~ ~r/:artifact|:permanent, \[\]|:nonland/,
      hits_enchantment: targets =~ ~r/:enchantment|:permanent, \[\]|:nonland/,
      hits_walker: targets =~ ~r/:planeswalker|:any\b|:permanent, \[\]/,
      fixes: length(Cube.fixing(card)),
      tapped: land? and card.enters_tapped != false
    }
    |> Map.merge(Map.new(@meant, &{&1, &1 in meant}))
    # Something it does or has depends on a condition.
    |> Map.put(:conditional, Enum.any?(used, &match?({:condition, _}, &1)))
    |> Map.merge(%{
      taxing: dues |> Enum.filter(&(&1 > 0)) |> Enum.sum(),
      cheapening: -(dues |> Enum.filter(&(&1 < 0)) |> Enum.sum())
    })
  end

  defp other_faces(card) do
    for key <- [:spell_face, :back, :modal_face],
        ref = Map.get(card, key),
        name = if(is_tuple(ref), do: elem(ref, 1), else: ref),
        is_binary(name),
        name != card.name,
        face = face(name),
        face != nil,
        do: face
  end

  defp face(name) do
    Card.get_any(name)
  rescue
    _ -> nil
  end

  defp head(keyword) when is_tuple(keyword), do: elem(keyword, 0)
  defp head(keyword), do: keyword

  # "Return this card to its owner's hand" and "shuffle this into its owner's library" bounce nothing.
  defp bounce?(effect) when tuple_size(effect) > 1,
    do:
      kind(effect) in @bounce and
        (kind(effect) in [:return_to_hand, :put_on_library] or elem(effect, 1) not in @itself)

  defp bounce?(_), do: false

  defp number(n) when is_integer(n), do: n
  defp number(_), do: 0

  defp effects(nil), do: []
  defp effects(parts), do: Enum.flat_map(parts, &Terms.effects(Map.get(&1, :effects) || []))

  defp kind(effect), do: elem(effect, 0)
  defp has?(effects, kinds), do: Enum.any?(effects, &(kind(&1) in kinds))

  # What it can be aimed at, as text to look for kinds of permanents in.
  defp targets(card) do
    spell = if card.spell, do: [card.spell | Map.get(card.spell, :modes) || []], else: []

    (spell ++ card.triggers ++ card.abilities)
    |> Enum.map(&(Map.get(&1, :targets) || []))
    |> inspect(limit: :infinity)
  end

  defp roles(card) do
    if Card.land?(card) do
      %{}
    else
      for face <- Archetypes.features(card).faces, reduce: %{} do
        acc -> Map.merge(acc, face.roles, fn _, a, b -> max(a, b) end)
      end
    end
  end
end
