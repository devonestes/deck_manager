defmodule Doppelgang.InputAudit do
  @moduledoc """
  What the networks' inputs don't read, found by changing it: every field of `Doppelgang.Object`, `Doppelgang.Player` and `Doppelgang.State`,
  every part of an effect and every term a card is made of is given another value in positions of real games, and the inputs are worked out
  again. Nothing here knows what fields or terms there are, so one that comes later is looked at like the others.

  Each is told for three readers: `objects` (the rows of single objects, `Doppelgang.Objects`), `totals` (the plain inputs of the
  position network, `Doppelgang.Value.features/2`) and `options` (those of an option, `Doppelgang.Agents.Student.features/3`).
  """

  alias Doppelgang.{
    Card,
    Environment,
    Object,
    Objects,
    Player,
    State,
    Synergy,
    Terms,
    Traits,
    Value
  }

  alias Doppelgang.Agents.{Learn, Rules, Student}

  # Positions each field is changed in.
  @positions 40
  @options 6
  @readers [:objects, :totals, :options]

  @doc """
  `%{fields: [...], effects: [...], terms: [...]}` from `states` (`positions/3`) and the parsed `cards`: each `%{what:, name:, objects:, totals:, options:, why:}`,
  a reader's answer being whether any of its inputs changed; `why` is why no row has a field (`Doppelgang.Objects.unread/0`).
  """
  def run(states, cards, readers \\ @readers),
    do: %{fields: fields(states, readers), effects: effects(states, readers), terms: terms(cards)}

  @doc "Positions of `games` games between decks (lists of names) played by the rules."
  def positions(decks, games, seed \\ 1) do
    decks
    |> Enum.chunk_every(2, 2, :discard)
    |> Stream.cycle()
    |> Enum.take(games)
    |> Enum.with_index(seed)
    |> Enum.flat_map(fn {[a, b], seed} ->
      configs =
        for {p, own, other} <- [{0, a, b}, {1, b, a}], into: %{} do
          {p, Rules.init(p, deck: own, opponent_deck: other, consider: false)}
        end

      [a, b]
      |> Doppelgang.new(seed: seed)
      |> Doppelgang.Worth.put([{0, [deck: a]}, {1, [deck: b]}])
      |> walk(configs, [])
    end)
  end

  defp walk(s, configs, acc) do
    case Doppelgang.decision(s) do
      nil ->
        acc

      d ->
        {choice, config} = Rules.choose(Doppelgang.view(s, d.player), d, configs[d.player])

        case Doppelgang.act(s, choice) do
          {:ok, next} -> walk(next, Map.put(configs, d.player, config), [s | acc])
          _ -> acc
        end
    end
  rescue
    _ -> acc
  end

  ## Fields

  defp fields(states, readers) do
    states = spread(states, @positions)
    looked = Enum.map(states, &{&1, read(&1, Doppelgang.decision(&1), readers)})

    for {module, default} <- [{Object, %Object{}}, {Player, %Player{}}, {State, %State{}}],
        field <- default |> Map.from_struct() |> Map.keys() |> Enum.sort() do
      seen =
        Enum.reduce_while(looked, %{}, fn {s, was}, seen ->
          seen =
            for other <- changes(module, field, s),
                {reader, true} <- differs(was, other, s),
                into: seen,
                do: {reader, true}

          if map_size(seen) == length(readers), do: {:halt, seen}, else: {:cont, seen}
        end)

      entry(module |> Module.split() |> List.last(), field, seen, Objects.unread()[module][field])
    end
  end

  defp entry(what, name, seen, why \\ nil) do
    %{
      what: what,
      name: name,
      objects: Map.get(seen, :objects, false),
      totals: Map.get(seen, :totals, false),
      options: Map.get(seen, :options, false),
      why: why
    }
  end

  defp spread(list, n), do: Enum.take_every(list, max(div(length(list), n), 1))

  # The inputs of a position, by reader; nil of one that can't be worked out.
  defp read(s, decision, readers) do
    me = if decision, do: decision.player, else: hd(s.order)

    how = %{
      objects: fn -> s |> Objects.position(me) |> Objects.pack() end,
      totals: fn -> Value.features(s, me) end,
      options: fn ->
        view =
          s
          |> Doppelgang.view(me)
          |> Rules.shown(decision)
          |> Learn.asking(decision.kind, decision.context)

        for o <- Enum.take(decision.options, @options), do: Student.features(view, o, false)
      end
    }

    Map.new(readers, &{&1, tried(how[&1])})
  end

  defp tried(fun) do
    fun.()
  rescue
    _ -> nil
  catch
    _, _ -> nil
  end

  # (A value the engine can't work with says nothing of a reader.)
  defp differs(was, other, s) do
    now = read(other, Doppelgang.decision(s), Map.keys(was))
    for {reader, x} <- was, x != nil and now[reader] != nil, do: {reader, now[reader] != x}
  end

  defp changes(State, field, s),
    do: for(v <- safe(Map.fetch!(s, field), s), do: Map.put(s, field, v))

  defp changes(Player, field, s) do
    for p <- s.order, v <- safe(Map.fetch!(s.players[p], field), s) do
      State.update_player(s, p, &Map.put(&1, field, v))
    end
  end

  # One object of each zone that has any.
  defp changes(Object, field, s) do
    table =
      for zone <- [:battlefield, :stack],
          list = Map.fetch!(s, zone),
          o <- Enum.take(Enum.filter(list, &(not Card.land?(&1.card))), 2),
          v <- others(Map.fetch!(o, field), s),
          do: Map.put(s, zone, put(list, o, field, v))

    cards =
      for p <- s.order,
          zone <- [:hand, :graveyard, :exile],
          list = Map.fetch!(s.players[p], zone),
          o <- Enum.take(list, 1),
          v <- others(Map.fetch!(o, field), s),
          do: State.update_player(s, p, &Map.put(&1, zone, put(list, o, field, v)))

    table ++ cards
  end

  defp put(list, o, field, v),
    do: Enum.map(list, &if(&1.id == o.id, do: Map.put(&1, field, v), else: &1))

  # (In a list of objects an atom would be taken for a module.)
  defp safe(value, s),
    do: Enum.reject(others(value, s), &(&1 == :audited or match?([:audited | _], &1)))

  # What else a field could hold: something of the same kind, or what fields of this kind hold at other times.
  defp others(true, _s), do: [false]
  defp others(false, _s), do: [true]
  defp others(n, _s) when is_number(n), do: [n + 1, n + 7]
  defp others(nil, s), do: [1, true, :audited, {:audited, 1}, [0]] ++ ids(s)
  defp others(a, s) when is_atom(a), do: [:audited, nil] ++ ids(s)

  defp others(list, s) when is_list(list),
    do: [[:audited | list], [{:audited, 1} | list]] ++ for(id <- ids(s), do: [id | list])

  defp others(%MapSet{} = set, _s), do: [MapSet.put(set, :audited), MapSet.new([0, 1])]
  defp others(%_{}, _s), do: []

  defp others(%{} = map, s),
    do:
      [Map.put(map, :p1p1, 2), Map.put(map, :audited, 3), Map.put(map, 0, {1, :turn})] ++
        for(id <- ids(s), do: Map.put(map, id, 1))

  defp others(t, s) when is_tuple(t), do: [{:audited, 1}, nil] ++ ids(s)
  defp others(_other, _s), do: []

  defp ids(s), do: for(o <- Enum.take(s.battlefield, -1), do: o.id)

  ## Effects

  # Every key an effect on a permanent had in these games, each put on a permanent that has none.
  defp effects(states, readers) do
    found =
      for s <- states,
          e <- s.effects,
          {k, v} <- e,
          k not in [:object, :timestamp],
          v not in [0, [], nil],
          reduce: %{} do
        acc -> Map.put_new(acc, k, {s, e})
      end

    for {key, {s, e}} <- Enum.sort_by(found, fn {k, _} -> inspect(k) end) do
      other = %{s | effects: Enum.map(s.effects, &if(&1 == e, do: Map.delete(&1, key), else: &1))}

      entry(
        "effect",
        key,
        Map.new(
          Enum.filter(differs(read(s, Doppelgang.decision(s), readers), other, s), &elem(&1, 1))
        )
      )
    end
  end

  ## Terms

  # Each term any of `cards` uses, renamed in a card that uses it; and each number of a card made another.
  defp terms(cards) do
    users =
      for card <- cards, {class, term} <- Terms.of(card), class != :field, reduce: %{} do
        acc ->
          Map.update(acc, {class, term}, [card], &if(length(&1) < 3, do: [card | &1], else: &1))
      end

    for {{class, term}, cards} <- Enum.sort_by(users, fn {k, _} -> inspect(k) end) do
      seen =
        for card <- cards,
            {reader, true} <- read_card(card, renamed(card, term)),
            into: %{},
            do: {reader, true}

      entry(class, term, seen)
    end
  end

  @doc "Which readers tell `card` from `other`: `[{:objects | :totals | :options, boolean}]`. (What plain inputs say of a card is its traits and what it does with others.)"
  def read_card(card, other) do
    # (Traits are kept by name.)
    {other, card} =
      {%{other | name: card.name <> " (other)"}, %{card | name: card.name <> " (as it is)"}}

    plain? = tried(fn -> Traits.vector(other) end) != tried(fn -> Traits.vector(card) end)

    together? =
      tried(fn -> Synergy.group([other, other]) end) !=
        tried(fn -> Synergy.group([card, card]) end)

    facts = fn c -> tried(fn -> c |> Objects.card_facts() |> Enum.sort() end) end

    [
      objects: facts.(other) != facts.(card),
      totals: plain? or together?,
      options: plain? or together?
    ]
  end

  @doc "`card` with every `term` in it called something else."
  def renamed(%Card{} = card, term) do
    for {k, v} <- Map.from_struct(card), k not in [:name, :text], reduce: card do
      acc -> Map.put(acc, k, rename(v, term))
    end
  end

  defp rename(term, term), do: :audited_term
  defp rename(list, term) when is_list(list), do: Enum.map(list, &rename(&1, term))

  defp rename(t, term) when is_tuple(t),
    do: t |> Tuple.to_list() |> Enum.map(&rename(&1, term)) |> List.to_tuple()

  defp rename(%_{} = struct, _term), do: struct

  defp rename(%{} = map, term),
    do: Map.new(map, fn {k, v} -> {rename(k, term), rename(v, term)} end)

  defp rename(other, _term), do: other

  ## Of an environment

  @doc "`run/2` with an environment's cards and games of its drafted decks; `games:` (4), `seed:`, `cards:` (`:known`: every card of the engine), `readers:` (all three)."
  def of(env, opts \\ []) do
    source = Environment.source(env)
    cards = Environment.cards(source)
    values = Environment.values(env, cards)
    seed = Keyword.get(opts, :seed, 1)

    decks =
      source
      |> Doppelgang.Draft.run(seed: 830_000 + seed, values: values)
      |> Enum.map(
        &(&1.picks
          |> Doppelgang.Deckbuilder.build(values)
          |> Doppelgang.Deckbuilder.decklist())
      )

    cards = if opts[:cards] == :known, do: Enum.map(Card.known(), &Card.get/1), else: cards

    decks
    |> positions(Keyword.get(opts, :games, 4), seed)
    |> run(cards, Keyword.get(opts, :readers, @readers))
  end

  @doc "`run/2`'s result as text: what no reader sees, then everything."
  def text(found) do
    all = found.fields ++ found.effects ++ found.terms
    blind = Enum.reject(all, &(&1.objects or &1.totals or &1.options))
    only = Enum.filter(all, &(&1.objects and not &1.totals and not &1.options))

    counts =
      for {what, own} <- Enum.group_by(all, &to_string(&1.what)) |> Enum.sort() do
        n = fn key -> Enum.count(own, & &1[key]) end

        "#{pad(what, 12)} #{pad(length(own), 6)} #{pad(n.(:objects), 8)} #{pad(n.(:totals), 7)} #{n.(:options)}"
      end

    lines = fn list ->
      for e <- list,
          do:
            "#{pad(e.what, 12)} #{pad(inspect(e.name), 36)} #{mark(e)}#{if e.why, do: "  (#{e.why})"}"
    end

    [
      "kind         there  objects  totals  options",
      counts,
      "",
      "Read by nothing (#{length(blind)})",
      lines.(blind),
      "",
      "Read only since objects are read one by one (#{length(only)})",
      lines.(only),
      "",
      "Everything",
      lines.(all)
    ]
    |> List.flatten()
    |> Enum.join("\n")
  end

  defp mark(e) do
    Enum.map_join([objects: "objects", totals: "totals", options: "options"], " ", fn {k, name} ->
      if e[k], do: name, else: String.duplicate("-", String.length(name))
    end)
  end

  defp pad(x, n), do: x |> to_string() |> String.pad_trailing(n)
end
