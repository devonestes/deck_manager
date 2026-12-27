defmodule Doppelgang.Agents.Ready do
  @moduledoc """
  Abilities that get their own permanent ready to fight this turn, told by the shape of the effect and never by the
  card: one that makes its source a creature until end of turn (crew, 702.122; a land or artifact that animates
  itself) and saddle (702.171).

  Such an ability is worth what the permanent then does in combat, so it is weighed where that is known
  (`window/2`): on its own turn at the beginning of combat, the last moment before attackers are declared (one
  usable only as a sorcery in the first main phase), and on the opponent's turn once their attackers are declared,
  before blocks. In its first main phase one that can wait for combat is held for it (`later?/2`). Used on what
  already is a creature, or when the permanent can't attack or block any more this turn, it is `idle?/2`: still an
  option, at a cost (`cost/3`), since some cards reward being crewed.

  `payers/3` is who would be tapped for a crew cost: what is missed least this turn, and no more than needed.
  `imagine/3` is the position right after the ability, for the rules' own plans.
  """

  alias Doppelgang.Characteristics
  alias Doppelgang.Agents.Fight

  @before_attackers [:upkeep, :draw, :main1, :beginning_of_combat]
  @before_blocks [:upkeep, :draw, :main1, :beginning_of_combat, :declare_attackers]

  @doc "`{source, ability}` if `option` activates such an ability of a permanent, else nil."
  def ability(view, {:activate, id, i}) do
    # (By its card first: nearly every option is a land's mana ability, and this is asked at every priority.)
    with %{} = source <- Enum.find(view.battlefield, &(&1.id == id)),
         true <- Enum.any?(Doppelgang.Card.abilities(source.card), &ready?/1),
         %{kind: :activated, effects: effects} = ability <-
           Enum.at(Characteristics.abilities(view, source), i),
         true <- Enum.any?(effects, &readies?/1) do
      {source, ability}
    else
      _ -> nil
    end
  end

  def ability(_view, _option), do: nil

  @doc """
  The abilities `source` has that would make it a creature for the turn, none if it is one. For telling what a
  side's board could still become (`Doppelgang.Value.Position`).
  """
  def dormant(game, %{card: card} = source) do
    if Enum.any?(Doppelgang.Card.abilities(card), &animates?/1) and
         not Characteristics.creature?(game, source),
       do: Enum.filter(Characteristics.abilities(game, source), &animates?/1),
       else: []
  end

  defp ready?(%{kind: :activated, effects: effects}), do: Enum.any?(effects, &readies?/1)
  defp ready?(_ability), do: false

  defp animates?(%{kind: :activated, effects: effects}),
    do: Enum.any?(effects, &(&1 != {:saddle} and readies?(&1)))

  defp animates?(_ability), do: false

  @doc "The power and toughness `source` fights with once `ability` has made it ready."
  def size(game, source, ability) do
    case for(
           {:become, %{base: {p, t}}, :source} when is_integer(p) and is_integer(t) <-
             ability.effects,
           do: {p, t}
         ) do
      [size | _] -> size
      [] -> with {p, t} <- Characteristics.power_toughness(game, source), do: {p || 0, t || 0}
    end
  end

  @doc "The crew cost of the ability (702.122a), 0 if it has none."
  def crew(ability),
    do:
      Enum.find_value(ability.cost, 0, fn c -> with {:crew, n} <- c, do: n, else: (_ -> nil) end)

  defp readies?({:saddle}), do: true

  defp readies?({:become, %{} = change, :source}),
    do:
      Map.get(change, :until) == nil and
        :creature in (Map.get(change, :add_types) || Map.get(change, :set_types) || [])

  defp readies?(_effect), do: false

  @doc "Whether the ability would still change what its source is this turn."
  def fresh?(view, source, ability) do
    if {:saddle} in ability.effects,
      do: not source.saddled,
      else: not Characteristics.creature?(view, source)
  end

  @doc "Whether `source`, once ready, could still attack (its controller's turn) or block (the opponent's) this turn."
  def use?(view, source) do
    if view.active == view.player do
      view.step in @before_attackers and not source.tapped and
        (not source.summoning_sick or Characteristics.has?(view, source, :haste)) and
        not Characteristics.has?(view, source, :defender)
    else
      view.step in @before_blocks and not source.tapped
    end
  end

  @doc """
  The options among `options` to weigh now for combat: with the stack empty, at the last moment before the attack
  or the blocks they could join, those that still change something and whose permanent can then fight.
  """
  def window(%{stack: []} = view, options) do
    mine? = view.active == view.player

    cond do
      mine? and view.step == :beginning_of_combat ->
        useful(view, options, fn _ -> true end)

      mine? and view.step == :main1 ->
        useful(view, options, &Map.get(&1, :sorcery, false))

      not mine? and view.step == :declare_attackers and view.attackers != [] ->
        useful(view, options, fn _ -> true end)

      true ->
        []
    end
  end

  def window(_view, _options), do: []

  defp useful(view, options, keep?) do
    Enum.filter(options, fn option ->
      case ability(view, option) do
        {source, ability} ->
          keep?.(ability) and fresh?(view, source, ability) and use?(view, source)

        nil ->
          false
      end
    end)
  end

  @doc """
  The attacks to weigh together with `option` on its own turn, as lists of attackers' ids: with one of `window/2`'s
  the permanent it readies beside everything that can attack and isn't tapped for it, and that permanent alone;
  with `:pass` everything that can attack as things are. So what is readied, who pays for it and the attack are
  one plan, not a ready permanent left to whatever attack the rules then make.
  """
  def attacks(view, :pass) do
    case able(view) do
      [] -> []
      ids -> [ids]
    end
  end

  def attacks(view, option) do
    case ability(view, option) do
      {source, ability} ->
        paid = for o <- payers(view, source, ability), do: o.id
        Enum.uniq([[source.id | able(view) -- [source.id | paid]], [source.id]])

      nil ->
        []
    end
  end

  # Its creatures that could be declared as attackers now (508.1a).
  defp able(view) do
    for o <- Fight.creatures(view, view.player),
        not o.tapped,
        not o.summoning_sick or Characteristics.has?(view, o, :haste),
        not Characteristics.has?(view, o, :defender),
        do: o.id
  end

  @doc "Whether `option` is held for the beginning of combat: in its own first main phase, one that can wait."
  def later?(%{step: :main1, active: me, player: me} = view, option) do
    case ability(view, option) do
      {source, ability} -> not Map.get(ability, :sorcery, false) and fresh?(view, source, ability)
      nil -> false
    end
  end

  def later?(_view, _option), do: false

  @doc "Whether `option` readies what is ready already, or what can't attack or block any more this turn."
  def idle?(view, option) do
    case ability(view, option) do
      {source, ability} -> not (fresh?(view, source, ability) and use?(view, source))
      nil -> false
    end
  end

  @doc """
  What a play costs in the weighing for the moment it is made at, in chance of winning: an idle use `idle_cost:`, a
  card that could be cast later what `Doppelgang.Agents.Early.cost/3` says, anything else 0.0.
  """
  def cost(view, option, config) do
    if match?({:activate, _, _}, option) and idle?(view, option),
      do: Map.get(config, :idle_cost, 0.05),
      else: Doppelgang.Agents.Early.cost(view, option, config)
  end

  @doc "The creatures (objects) the ability's crew cost would tap, `[]` if it has none or can't be paid."
  def payers(view, source, ability) do
    case Enum.find(ability.cost, &match?({:crew, _}, &1)) do
      {:crew, n} ->
        able =
          for o <- Fight.creatures(view, view.player),
              not o.tapped and o.id != source.id,
              not Characteristics.has?(view, o, :cant_crew),
              do: o

        pay(view, able, n)

      nil ->
        []
    end
  end

  @doc """
  Which of `able` to tap for a crew cost of `need`: those missed least this turn first (on its own turn those that
  can't attack anyway, then the weakest), and none that the rest could do without. `[]` if they can't pay.
  """
  def pay(view, able, need) do
    mine? = view.active == view.player

    sorted =
      able
      |> Enum.map(&{&1, crew_power(view, &1)})
      |> Enum.filter(fn {_, power} -> power > 0 end)
      |> Enum.sort_by(fn {o, _} ->
        {mine? and not o.summoning_sick and not o.tapped, Fight.value(view, o)}
      end)

    {taken, left} =
      Enum.reduce_while(sorted, {[], need}, fn {_, power} = x, {taken, left} ->
        if left <= 0, do: {:halt, {taken, left}}, else: {:cont, {[x | taken], left - power}}
      end)

    if left > 0 do
      []
    else
      # The dearest first: whoever the others can do without stays untapped.
      {kept, _spare} =
        Enum.reduce(taken, {[], -left}, fn {o, power}, {kept, spare} ->
          if power <= spare, do: {kept, spare - power}, else: {[o | kept], spare}
        end)

      kept
    end
  end

  # 702.122a: its power, or as though it were greater ("crews Vehicles as though its power were 2 greater").
  defp crew_power(view, o) do
    bonus =
      for {:crew_power, n} <- Characteristics.keywords(view, o), reduce: 0, do: (sum -> sum + n)

    max(Characteristics.power(view, o) || 0, 0) + bonus
  end

  @doc """
  `view` as it is once the ability has resolved: its crew tapped and its source what it becomes. Nil if what it
  becomes depends on things worked out as it resolves, or if only the source itself could pay its mana.
  """
  def imagine(view, source, ability) do
    paid = for o <- payers(view, source, ability), do: o.id

    changes =
      for {:become, change, :source} <- ability.effects, do: Map.drop(change, [:statics, :until])

    if Enum.all?(changes, &fixed?/1) and affordable?(view, source, ability) do
      effects =
        for change <- changes do
          Map.merge(
            %{
              object: source.id,
              power: 0,
              toughness: 0,
              keywords: [],
              timestamp: view.next_id - 0.5
            },
            change
          )
        end

      battlefield =
        Enum.map(view.battlefield, fn o ->
          cond do
            o.id in paid -> %{o | tapped: true}
            o.id == source.id and {:saddle} in ability.effects -> %{o | saddled: true}
            true -> o
          end
        end)

      %{view | battlefield: battlefield, effects: view.effects ++ effects}
    end
  end

  @doc """
  The ways to pay for `spell` (an ability on the stack) without tapping its own source for mana, when the ability
  is to ready that source and something else can pay: a land that taps itself to become a creature can't attack.
  """
  def spare(%{ability: %{source: source, effects: effects}}, options) when source != nil do
    with true <- Enum.any?(effects, &readies?/1),
         [_ | _] = others <- Enum.reject(options, &match?({:activate, ^source, _}, &1)) do
      others
    else
      _ -> options
    end
  end

  def spare(_spell, options), do: options

  # Whether its mana can come from other permanents than the source.
  defp affordable?(view, source, ability) do
    need =
      for {:mana, symbols} <- ability.cost, symbol <- symbols, reduce: 0 do
        sum -> sum + if(is_integer(symbol), do: symbol, else: 1)
      end

    need == 0 or
      need <=
        Enum.count(view.battlefield, fn o ->
          o.controller == view.player and o.id != source.id and not o.tapped and
            Enum.any?(Doppelgang.Card.abilities(o.card), &(&1.kind == :mana))
        end)
  end

  defp fixed?(%{base: {p, t}}), do: is_integer(p) and is_integer(t)
  defp fixed?(_change), do: true
end
