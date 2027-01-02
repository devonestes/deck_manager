# What the cards' terms say that can't be meant: an effect on a player whose target is a permanent,
# "what triggered this" where nothing did, a target no effect looks at.
#
#     cd doppelgang && mix run --no-start scripts/check_terms.exs [FILE-OR-GLOB ...]
#
# One line for each fault: kind, term, card, line of text it is probably from.
defmodule CheckTerms do
  # Effects (by name) on a player and on an object, with the place of the one they're on.
  @on_player %{
    draw: 2,
    mill: 2,
    lose_life: 2,
    gain_life: 2,
    discard: 2,
    get_poison: 2,
    get_energy: 2,
    get_rad: 2,
    discard_hand: 1,
    lose_game: 1,
    win_game: 1,
    reveal_hand: 1,
    scry: 2,
    surveil: 2,
    sacrifice_n: 3,
    exile_graveyard: 1,
    exile_top: 2,
    create_tokens: 3,
    create_tapped_tokens: 3
  }
  @on_object %{
    destroy: 1,
    tap: 1,
    untap: 1,
    pump: 3,
    grant: 2,
    put_counters: 3,
    remove_counters: 3,
    goad: 1,
    exile: 1,
    return_to_hand: 1,
    return_to_battlefield: 1,
    blink: 1,
    flicker: 1,
    blink_at_end: 1,
    regenerate: 1,
    become: 2,
    skip_untap: 1,
    gain_control: 1,
    detain: 1,
    counter: 1,
    attach: 1,
    shuffle_into_library: 1,
    put_on_library: 1,
    explore: 1,
    connive: 2,
    double_counters: 2,
    grant_abilities: 2,
    fight: 1,
    suspect: 1,
    phase_out: 1,
    exile_until: 1,
    sacrifice: 1,
    take_control: 2,
    move_counter: 2,
    transform: 1,
    bite: 2
  }
  # What an object is called that only an effect before it has made so, and the effects that do.
  @made %{
    token:
      ~w(create token copies copy amass incubate investigate populate embalm make mobilize halves
              manifest cloak fabricate endure offspring role food treasure clue map encore unearth)a,
    entered:
      ~w(battlefield put return reveal search cast manifest blink flicker entered meld revealed dig
                offer discover cloak ids enter look put_chosen exiled put_from)a
  }

  def run(globs) do
    globs = if globs == [], do: ["priv/cards/*.txt", "priv/cards.txt"], else: globs

    for glob <- globs,
        path <- Path.wildcard(glob),
        block <- path |> File.read!() |> String.split(~r/\n\s*\n/, trim: true),
        text =
          block
          |> String.split("\n")
          |> Enum.reject(&String.starts_with?(&1, "#"))
          |> Enum.join("\n")
          |> String.trim(),
        text != "",
        {:ok, card, tokens} <- [parse(text)],
        face <- [card | Map.get(card, :faces, [])],
        {kind, term} <-
          Enum.uniq(
            faults(face) ++
              for(t <- made(face), not is_map_key(tokens, t), do: {:unknown_token, t})
          ) do
      name = text |> String.split("\n") |> hd()

      IO.puts(
        Enum.join([kind, inspect(term, limit: 12), name, Path.basename(path, ".txt")], "\t")
      )
    end
  end

  defp parse(text) do
    Doppelgang.Oracle.parse(text)
  rescue
    _ -> :crash
  end

  defp faults(card) do
    spell = Map.get(card, :spell)

    Enum.concat([
      if(spell, do: of_spell(spell), else: []),
      for(
        key <- [:abilities, :hand_abilities, :graveyard_abilities],
        a <- Map.get(card, key) || [],
        f <- block(a, :activated),
        do: f
      ),
      for(
        key <- [:triggers, :graveyard_triggers],
        t <- Map.get(card, key) || [],
        f <- block(t, :trigger),
        do: f
      ),
      for(
        s <- Map.get(card, :statics) || [],
        is_map(s),
        a <- Map.get(s, :abilities) || [],
        f <- block(a, :activated),
        do: f
      ),
      for(
        s <- Map.get(card, :statics) || [],
        is_map(s),
        t <- Map.get(s, :triggers) || [],
        f <- block(t, :trigger),
        do: f
      )
    ])
  end

  # The names of the tokens it makes (known by name among all cards: another's would be made).
  defp made({kind, _, name})
       when kind in [:create_tokens, :create_tapped_tokens, :create_attacking_tokens] and
              is_binary(name),
       do: [name]

  defp made({kind, _, name, _})
       when kind in [:create_tokens, :create_tapped_tokens] and is_binary(name),
       do: [name]

  defp made(term) when is_tuple(term), do: term |> Tuple.to_list() |> made()
  defp made(term) when is_list(term), do: Enum.flat_map(term, &made/1)
  defp made(%{} = term) when not is_struct(term), do: term |> Map.values() |> made()
  defp made(_), do: []

  defp of_spell(spell) do
    targets = Map.get(spell, :targets) || []
    # Modes share the spell's targets; other targets may take their place.
    modal? = Map.has_key?(spell, :modes)
    kicked = Map.get(spell, :kicked_targets) || []
    targets = if length(kicked) > length(targets), do: kicked, else: targets

    block(%{targets: targets, effects: Map.get(spell, :effects) || []}, :spell)
    |> Enum.reject(fn {k, _} -> modal? and k == :unused end)
  end

  defp block(%{} = b, how) do
    targets = Map.get(b, :targets) || []
    effects = Map.get(b, :effects) || []
    event = Map.get(b, :when)
    found = walk(effects, targets, how, event)
    whole = inspect(Map.drop(b, [:text]), limit: :infinity)

    unused =
      for {t, i} <- Enum.with_index(targets),
          effects != [],
          not Regex.match?(~r/each_from|x_times|divided|target_players|kicked/, whole),
          not uses?(effects, i),
          do: {:unused, {i, t}}

    found ++ unused ++ order(effects)
  end

  defp uses?(term, i) when is_integer(term), do: term == i
  defp uses?(term, i) when is_list(term), do: Enum.any?(term, &uses?(&1, i))
  defp uses?(term, i) when is_tuple(term), do: term |> Tuple.to_list() |> uses?(i)
  defp uses?(%{} = term, i) when not is_struct(term), do: term |> Map.to_list() |> uses?(i)
  defp uses?(_, _), do: false

  # Inner blocks have targets and events of their own.
  defp walk(%{effects: effects} = b, targets, how, _event) when not is_struct(b) do
    own = if Map.has_key?(b, :targets) and b.targets != [], do: b.targets, else: targets
    event = Map.get(b, :when)
    walk(effects, own, if(event, do: :trigger, else: how), event)
  end

  defp walk(%{} = m, targets, how, event) when not is_struct(m),
    do:
      Enum.flat_map(m, fn
        {k, v} when k in [:triggers] ->
          Enum.flat_map(List.wrap(v), &block(&1, :trigger))

        {k, v} when k in [:abilities] and is_list(v) ->
          Enum.flat_map(v, &if(is_map(&1), do: block(&1, :activated), else: []))

        {_, v} ->
          walk(v, targets, how, event)
      end)

  defp walk(list, targets, how, event) when is_list(list),
    do: Enum.flat_map(list, &walk(&1, targets, how, event))

  defp walk({:reflexive, %{} = b}, _targets, _how, event),
    do: block(Map.put(b, :when, Map.get(b, :when, event)), :trigger)

  defp walk({:delayed, %{} = b, _}, _targets, _how, _event),
    do: walk(Map.get(b, :effects, []), Map.get(b, :targets, []), :trigger, b.when)

  defp walk(term, targets, how, event) when is_tuple(term) and tuple_size(term) > 0 do
    name = elem(term, 0)

    here =
      cond do
        player?(term, name, targets) ->
          [{:not_a_player, {term, target(term, @on_player[name], targets)}}]

        object?(term, name, targets) ->
          [{:not_an_object, {term, target(term, @on_object[name], targets)}}]

        true ->
          []
      end

    about =
      if how != :trigger and
           Enum.any?(
             Tuple.to_list(term),
             &(&1 in [:subject, :subject_card, :subject_controller, :event_player, :event])
           ),
         do: [{:nothing_triggered, term}],
         else: []

    here ++ about ++ walk(Tuple.to_list(term), targets, how, event)
  end

  defp walk(_, _, _, _), do: []

  defp target(term, at, targets) do
    i = at && tuple_size(term) > at && elem(term, at)
    if is_integer(i), do: Enum.at(targets, i, :no_such_target)
  end

  defp player?(term, name, targets) do
    case target(term, @on_player[name], targets) do
      nil -> false
      t -> not may_be_player?(t)
    end
  end

  defp object?(term, name, targets) do
    case target(term, @on_object[name], targets) do
      nil -> false
      :no_such_target -> true
      t -> only_player?(t)
    end
  end

  defp may_be_player?(t) when t in [:player, :opponent, :any], do: true
  defp may_be_player?({k, _}) when k in [:not_source, :opponent_with_more], do: true
  defp may_be_player?({:any_of, ts}), do: Enum.any?(ts, &may_be_player?/1)
  defp may_be_player?({:related, _, _, t}), do: may_be_player?(t)

  defp may_be_player?({k, t})
       when k in [:up_to, :any_number_of, :x_times, :by_opponent, :player, :other],
       do: may_be_player?(t) or k == :player

  defp may_be_player?(_), do: false

  defp only_player?(t) when t in [:player, :opponent], do: true
  defp only_player?({k, t}) when k in [:up_to, :any_number_of], do: only_player?(t)
  defp only_player?({:related, _, _, t}), do: only_player?(t)
  defp only_player?(_), do: false

  # "The token", "what has entered": said of nothing if no effect before it makes one.
  defp order(effects) do
    for {what, makers} <- @made,
        [first | _] <- [Enum.filter(Enum.with_index(effects), fn {e, _} -> says?(e, what) end)],
        {effect, i} = first,
        before =
          effects
          |> Enum.take(i + 1)
          |> inspect(limit: :infinity)
          |> String.replace(~r/:#{what}\b/, ""),
        not Enum.any?(makers, &(before =~ ~r/#{&1}/i)),
        do: {:nothing_made, {what, effect}}
  end

  defp says?(term, what) when is_atom(term), do: term == what
  # (In a list it's a quality: "a token".)
  defp says?(term, what) when is_list(term),
    do: Enum.any?(term, &(not is_atom(&1) and says?(&1, what)))

  defp says?(term, what) when is_tuple(term), do: term |> Tuple.to_list() |> says?(what)
  defp says?(%{} = term, what) when not is_struct(term), do: term |> Map.values() |> says?(what)
  defp says?(_, _), do: false
end

CheckTerms.run(System.argv())
