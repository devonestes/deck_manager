defmodule Doppelgang.Events do
  @moduledoc """
  The one place a player's life total changes. `apply/2` takes an event, runs the
  replacement effects that modify it (614), changes the state, and records the event
  (as the tuple `Doppelgang.Triggers` and `Doppelgang.Condition` read).

  Events handled:

    * `{:gain_life, player, n}`, `{:lose_life, player, n}`, `{:pay_life, player, n}`
      (119.3, 119.4): changed, then recorded with the final amount.
    * `{:damage_life, player, n}`: damage to a player (120.3a) makes them lose that
      much life. Not recorded here: the damage event is, and triggers read it as life
      lost.

  Replacement effects are a permanent's `Doppelgang.Card` `replacements`:
  `%{event: :gain_life, whose: :you | :opponent, change: {:plus, n} | {:times, n}}`,
  "If you would gain life, you gain that much life plus 1 instead", "... twice that
  much ...". `whose` is the player the event happens to, from the controller's side;
  `:any` for no matter who. `%{event: :damage, whose: :opponent, by: :you, change: {:times,
  2}}` is "If a source you control would deal damage to an opponent or a permanent an
  opponent controls, it deals double that damage instead": `whose` is the controller of
  what it's dealt to, `by` that of the source. `%{event: :put_counters, kind: :p1p1 | :any,
  affects: requirement, change: ...}` changes the counters put on permanents that fit
  `affects` ("that many plus one", `{:plus, 1}`), `%{event: :create_tokens, whose: :you,
  change: {:times, 2}}` the tokens created under a player's control.
  When several apply, 616.1 has the affected player order them; here the order is
  fixed in the player's favour: every addition first, then every multiplication, or the
  other way round for damage, life lost and cards milled.
  Nothing happens (and no replacement applies) for an amount of 0 or less.
  """

  alias Doppelgang.{Characteristics, State}

  @type event ::
          {:gain_life | :lose_life | :pay_life | :damage_life, integer(), integer()}

  @spec apply(State.t(), event) :: State.t()
  # (119.9: gaining or losing no life is nothing.)
  def apply(s, {kind, _p, n}) when kind in [:gain_life, :lose_life] and n <= 0, do: s

  # 119.7: a player who can't gain life doesn't.
  def apply(s, {:gain_life, p, n}) do
    if State.player_has?(s, p, :cant_gain_life) or State.player_has?(s, p, :life_locked) do
      s
    else
      n = replace(s, :gain_life, p, n)
      s |> State.update_player(p, &%{&1 | life: &1.life + n}) |> State.event({:gain_life, p, n})
    end
  end

  # 119.7-8: a life total that can't change isn't lost from, nor by damage.
  def apply(s, {kind, p, n}) when kind in [:lose_life, :pay_life] do
    library = State.player(s, p).library

    cond do
      # 614.1a: "exile that many cards from the top of your library instead".
      kind == :pay_life and n > 0 and length(library) >= n and
          State.player_has?(s, p, :pays_life_with_library) ->
        for %{id: id} <- Enum.take(library, n), reduce: s do
          s ->
            {exiled, s} = State.move(s, p, :library, id, :exile)
            State.event(s, {:exile_top, p, exiled.card.name})
        end

      State.player_has?(s, p, :life_locked) ->
        s

      true ->
        lose(s, kind, p, replace(s, :lose_life, p, n))
    end
  end

  def apply(s, {:damage_life, p, n}) do
    if State.player_has?(s, p, :life_locked),
      do: s,
      else: damage_life(s, p, n, replace(s, :lose_life, p, n))
  end

  # What's lost beyond the damage ("they lose twice that much life instead") is told apart.
  defp damage_life(s, p, n, lost) do
    s = State.update_player(s, p, &%{&1 | life: damaged(s, p, &1.life, lost)})
    if lost > n, do: State.event(s, {:more_life_lost, p, lost - n}), else: s
  end

  # "Damage that would reduce your life total to less than 1 reduces it to 1 instead."
  defp damaged(s, p, life, n) do
    if life - n < 1 and State.player_has?(s, p, :damage_leaves_one),
      do: min(life, 1),
      else: life - n
  end

  defp lose(s, kind, p, n) do
    s |> State.update_player(p, &%{&1 | life: &1.life - n}) |> State.event({kind, p, n})
  end

  @doc """
  `n` after the permanents' replacement effects for `event` happening to player `p`.

  `opts` say more about the event: for damage, `:by`, the controller of its source (`p` is
  the controller of what it's dealt to); for counters, `:object`, the permanent they're put
  on, `:kind`, their kind, and `cost: true` if they're put as a cost (which an effect's
  replacements, `effect: true`, don't change).
  """
  def replace(s, event, p, n, opts \\ [])

  def replace(_s, _event, _p, n, _opts) when n <= 0, do: n

  def replace(s, event, p, n, opts) do
    # (Not those of a permanent that has lost its abilities.)
    # Effects on a player ("until your next turn, if a source would deal damage to that player
    # or a permanent that player controls, it deals double that damage instead").
    lasting =
      if event == :damage,
        do:
          for(%{damage_to: ^p, change: change} <- s.effects, do: change) ++
            for(
              %{noncombat_damage: change, player: by} <- s.effects,
              opts[:kind] == :noncombat and opts[:by] == by,
              do: change
            ),
        else: lasting(s, event, opts[:object], opts[:kind])

    case changes(s, Characteristics.saying(s, :replacements), event, p, opts, lasting) do
      [] ->
        n

      changes ->
        # (At least so much: first, as no change makes it less.)
        n = for {:at_least, k} <- changes, reduce: n, do: (acc -> max(acc, k))
        plus = for {:plus, k} <- changes, do: k
        times = for {:times, k} <- changes, reduce: 1, do: (acc -> acc * k)

        # (What takes some off always comes before what doubles it, for damage.)
        if event in [:damage, :lose_life, :mill],
          do:
            (n + Enum.sum(Enum.filter(plus, &(&1 < 0)))) * times +
              Enum.sum(Enum.filter(plus, &(&1 > 0))),
          else: (n + Enum.sum(plus)) * times
    end
  end

  # "Until end of turn, if one or more counters would be put on a permanent you control, ...".
  # (`{kind, change}`: counters of that kind on creatures.)
  defp lasting(s, :put_counters, %{controller: c} = o, kind) do
    for %{counters_changed: change, player: ^c} <- s.effects,
        n =
          (case change do
             {:creatures, ^kind, n} -> if Characteristics.creature?(s, o), do: n
             {:creatures, _, _} -> nil
             n -> n
           end),
        do: n
  end

  defp lasting(_s, _event, _object, _kind), do: []

  defp changes(_s, [], _event, _p, _opts, acc), do: acc

  defp changes(
         s,
         [%{card: %{replacements: replacements}, controller: c} = source | rest],
         event,
         p,
         opts,
         acc
       ) do
    acc =
      for %{event: ^event, change: change} = replacement <- replacements,
          relation?(Map.get(replacement, :whose, :any), c, p),
          relation?(Map.get(replacement, :by, :any), c, opts[:by]),
          Map.get(replacement, :kind, :any) in [:any, opts[:kind]],
          Map.get(replacement, :to, :any) in [:any, opts[:to]],
          event != :create_tokens or
            Map.get(replacement, :of) in [nil | List.wrap(opts[:types])],
          not (opts[:cost] == true and Map.get(replacement, :effect, false)),
          Doppelgang.Condition.holds?(s, Map.get(replacement, :condition), c, source),
          affects?(s, replacement, source, opts[:object]),
          from?(s, Map.get(replacement, :from, []), opts[:source], source),
          reduce: acc,
          do: (acc -> [amounted(s, change, source) | acc])

    changes(s, rest, event, p, opts, acc)
  end

  # "That much damage plus X, where X is ~'s power".
  defp amounted(s, {:at_least, :source_power}, source),
    do: {:at_least, max(Characteristics.power(s, source), 0)}

  defp amounted(s, {:plus, :source_power}, source),
    do: {:plus, max(Characteristics.power(s, source), 0)}

  defp amounted(_s, {:plus, {:source_counters, kind}}, source),
    do: {:plus, Map.get(source.counters, kind, 0)}

  defp amounted(_s, change, _source), do: change

  # Whether player `p` is who a replacement effect of a permanent controlled by `c` names:
  # "you", "an opponent", or anyone.
  defp relation?(:any, _c, _p), do: true
  defp relation?(_whose, _c, nil), do: false
  defp relation?(whose, c, p), do: whose == :you == (c == p)

  # "A red source", "a Wizard", "a source with an odd mana value": what the source of the
  # damage is (as it last existed, if it has left).
  defp from?(_s, [], _source, _of), do: true
  defp from?(_s, _filters, nil, _of), do: false

  defp from?(s, filters, source, of) do
    Enum.all?(filters, fn
      # "Damage ~ would deal", "damage equipped creature would deal".
      :self ->
        source.id == of.id

      :attached ->
        of.attached_to != nil and source.id == of.attached_to

      {:colour, colour} ->
        colour in Characteristics.colours(s, source)

      {:subtype, subtype} ->
        subtype in Characteristics.subtypes(s, source)

      # "A creature you control that entered this turn" (a permanent, not a spell).
      {:matching, requirement} ->
        State.permanent(s, source.id) != nil and
          Doppelgang.Target.matches?(s, source, requirement, of.controller, of.id)

      # Of the type chosen as this entered.
      :chosen_type ->
        of.chosen_type != nil and of.chosen_type in Characteristics.subtypes(s, source)

      {:mana_value, parity} ->
        value = Doppelgang.Card.mana_value(source.card, source.x || 0)
        rem(value, 2) == if(parity == :odd, do: 1, else: 0)
    end)
  end

  # "... on a creature you control": the permanent counters are put on fits the requirement.
  defp affects?(s, %{affects: requirement}, source, object),
    do: Doppelgang.Target.matches?(s, object, requirement, source.controller, source.id)

  defp affects?(_s, _replacement, _source, _object), do: true
end
