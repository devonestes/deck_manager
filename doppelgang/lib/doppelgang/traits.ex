defmodule Doppelgang.Traits do
  @moduledoc """
  What a card is and does, as the networks' inputs read it: worked out once per card from its engine terms and kept.
  Counts and flags only, no names and no judgement. Unknown terms simply give nothing.
  """

  alias Doppelgang.{Archetypes, Card, Cube}

  @tricks [:pump, :grant, :regenerate]
  @bounce [:return_to_hand, :put_on_library]

  @doc "The traits of `card`, a map of numbers, flags (`true`/`false`) and short lists."
  def of(%Card{} = card) do
    key =
      {__MODULE__, card.name,
       :erlang.phash2(
         {card.types, card.triggers, card.abilities, card.statics, card.static, card.keywords}
       )}

    case :persistent_term.get(key, nil) do
      nil ->
        traits = work_out(card)
        :persistent_term.put(key, traits)
        traits

      traits ->
        traits
    end
  end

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
      evasive:
        Enum.any?(
          [:flying, :menace, :unblockable, :shadow, :fear, :intimidate, :skulk],
          &(&1 in card.keywords)
        ),
      flier: :flying in card.keywords,
      fast: fast?,
      cheap: not land? and Card.mana_value(card) <= 2,
      removal: Enum.any?(does, &(&1 in [:removal, :burn])),
      fast_removal: fast? and Enum.any?(does, &(&1 in [:removal, :burn])),
      counterspell: :counter in does,
      trick: fast? and :creature not in card.types and has?(spell, @tricks),
      draws: has?(all, [:draw]),
      draws_again: has?(repeat, [:draw]),
      makes_tokens: tokens?(all),
      makes_tokens_again: tokens?(repeat),
      damage_again: has?(repeat, [:damage, :lose_life, :bite]),
      gains_again: has?(repeat, [:gain_life]),
      grows: has?(all, [:put_counters, :double_counters, :bolster, :adapt, :proliferate]),
      grows_again:
        has?(repeat, [:put_counters, :double_counters, :bolster, :adapt, :proliferate]),
      removes_again: Enum.any?(repeat, &(kind(&1) in [:destroy, :damage, :exile, :bite, :fight])),
      bounces: has?(all, @bounce),
      searches: has?(all, [:search_land, :search_card]),
      ramps:
        not land? and
          (Enum.any?(card.abilities, &(&1.kind == :mana)) or has?(all, [:search_land, :add_mana])),
      digs: targets =~ "graveyard",
      steals: has?(all, [:gain_control, :take_control, :exchange_control]),
      sweeps: Map.get(roles, :sweeper, 0.0) > 0,
      burns_face: Map.get(roles, :burn_face, 0.0) > 0,
      finisher: Map.get(roles, :finisher, 0.0),
      enters_value: enter != [],
      dies_value: dies != [],
      static: card.static != nil or card.statics != [],
      activated: length(active),
      triggers: length(lasting),
      protected:
        Enum.any?([:hexproof, :indestructible, :shroud], &(&1 in card.keywords)) or
          card.ward != nil,
      from_graveyard:
        card.flashback != nil or card.escape != nil or card.retrace or
          card.graveyard_abilities != [] or card.graveyard_triggers != [],
      cheaper: card.cost_reductions != [] or card.alternative_costs != [],
      sacrifices: String.contains?(inspect(Enum.map(active, &Map.get(&1, :cost))), "sacrifice"),
      x_cost: :X in List.flatten([card.mana_cost || []]),
      hits_creature: targets =~ ~r/:creature|:any\b/,
      hits_artifact: targets =~ ~r/:artifact|:permanent, \[\]|:nonland/,
      hits_enchantment: targets =~ ~r/:enchantment|:permanent, \[\]|:nonland/,
      hits_walker: targets =~ ~r/:planeswalker|:any\b|:permanent, \[\]/,
      fixes: length(Cube.fixing(card)),
      tapped: land? and card.enters_tapped != false
    }
  end

  defp number(n) when is_integer(n), do: n
  defp number(_), do: 0

  defp effects(nil), do: []
  defp effects(parts), do: Enum.flat_map(parts, &walk(Map.get(&1, :effects) || []))

  # Every instruction and those inside it.
  defp walk(list) when is_list(list), do: Enum.flat_map(list, &walk/1)

  defp walk(effect) when is_tuple(effect) and tuple_size(effect) > 0 do
    inside = effect |> Tuple.to_list() |> Enum.filter(&(is_list(&1) or is_map(&1)))
    if(is_atom(elem(effect, 0)), do: [effect], else: []) ++ walk(inside)
  end

  defp walk(%{effects: effects}), do: walk(effects)
  defp walk(_), do: []

  defp kind(effect), do: elem(effect, 0)
  defp has?(effects, kinds), do: Enum.any?(effects, &(kind(&1) in kinds))

  defp tokens?(effects),
    do:
      has?(effects, [
        :create_tokens,
        :create_tapped_tokens,
        :create_attacking_tokens,
        :create_copies,
        :amass,
        :populate
      ])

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
