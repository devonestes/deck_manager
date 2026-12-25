defmodule Doppelgang.Synergy.Filter do
  @moduledoc """
  What a rule is about, for `Doppelgang.Synergy`: a `Doppelgang.Target` requirement (or a
  static ability's `affects`) as a list of alternatives, each a map of what must hold
  (`base`, `types`, `subtypes`, `token`, `counter`, ...), and the characteristics of a card
  (`attrs/2`) to hold against one.

  `fits?/2` asks whether a card meets a filter; `compat/2` how surely something chosen under
  one filter ("sacrifice an artifact or creature") meets another ("whenever a creature
  dies"): 1.0 always, 0.5 or 0.25 when it depends on the choice, 0.0 never. `spec/1` counts
  what narrows a filter beyond "a creature", "a permanent" or "a spell": 0 is a filter nearly
  every card of a deck meets.

  A requirement that isn't understood gives `nil`, which fits nothing. What says how a permanent is
  just now (tapped, attacking, equipped, the one with the greatest power) narrows nothing a card's rules
  can be held against; what a card is whatever happens (a colour it isn't, a keyword it lacks, basic,
  historic, its toughness) is held against it.
  """

  alias Doppelgang.Card

  @simple %{
    base: :any,
    types: nil,
    not_types: [],
    subtypes: nil,
    not_subtypes: [],
    token: nil,
    colours: nil,
    counter: nil,
    kws: [],
    max_power: nil,
    min_power: nil,
    max_mv: nil,
    min_mv: nil,
    pt: nil,
    legendary: nil,
    name: nil,
    another: false,
    # More that the card itself must meet (`meets?/2`): colours it isn't, keywords it lacks, supertypes,
    # toughness, how many colours, historic, ...
    also: [],
    ctrl: :any,
    spec: 0
  }

  @permanent_types [:artifact, :battle, :creature, :enchantment, :land, :planeswalker]
  @card_types [:instant, :sorcery, :kindred | @permanent_types]

  # What says how a permanent is just now, or which of several it is: true of some, so no
  # narrowing a card's rules can be held against.
  @passing ~w(tapped untapped attacking blocking attacking_or_blocking entered_this_turn
              attacked_this_turn dealt_damage_this_turn power_above_base chosen_colour
              other_than_token was_attached_to_source put_there_this_turn from_hand least_toughness
              greatest_mana_value unpaired crewed_source saddled_source crewed_by_source equipped topmost
              single_target controller_dealt_combat_damage_by_source prepared not_chosen)a
  @passing_heads ~w(owner greatest_power power_than_source put_there_this_turn no_counter targets not_all
                    greatest_mana_value sharing_type shares_type_with named cast_from attached_to
                    controller_has_in_graveyard shares_card_type ids)a
  # What a card is or isn't whatever happens to it: held against the card (`meets?/2`).
  @also ~w(coloured multicoloured monocoloured historic toughness_above_power even_mana_value flashback
           chosen_type)a
  @also_heads ~w(not_colour without supertype not_supertype max_toughness min_toughness
                 max_total_power_toughness)a

  @doc "A filter with nothing to hold but its base (`:creature`, `:permanent`, `:spell`, `:any`)."
  def any(base \\ :any, ctrl \\ :any), do: [%{@simple | base: base, ctrl: ctrl}]

  @doc "A filter for cards of one of these types."
  def of_types(types, ctrl \\ :any),
    do: [score(%{@simple | types: List.wrap(types), ctrl: ctrl})]

  @doc "The filter with another controller (`:you`, `:opponent`, `:any`)."
  def with_ctrl(nil, _), do: nil
  def with_ctrl(filter, ctrl), do: Enum.map(filter, &%{&1 | ctrl: ctrl})

  @doc "The filter also asking for a counter of that kind."
  def with_counter(nil, _), do: nil
  def with_counter(filter, kind), do: Enum.map(filter, &score(%{&1 | counter: kind}))

  @doc "The filter's controller: `:you`, `:opponent` or `:any`."
  def ctrl(nil), do: :any
  def ctrl([%{ctrl: ctrl} | _]), do: ctrl

  @doc "Whether the filter is of something other than the rule's own source."
  def another?(nil), do: false
  def another?(filter), do: Enum.all?(filter, & &1.another)

  @doc "How much narrows the filter (the least of its alternatives'); 0 for nearly anything."
  def spec(nil), do: 0
  def spec(filter), do: filter |> Enum.map(& &1.spec) |> Enum.min()

  @doc """
  The filter of a requirement, `nil` if it isn't one of an object (a player, "any target")
  or isn't understood.
  """
  def from(requirement)

  def from(:creature), do: any(:creature)
  def from(:permanent), do: any(:permanent)
  def from(:spell), do: any(:spell)
  def from(:nonland), do: [score(%{@simple | base: :permanent, not_types: [:land]})]
  def from(:creature_card_in_your_graveyard), do: of_types([:creature], :you)
  def from(:creature_or_creature_card), do: any(:creature, :you)
  def from(:other_card), do: any(:any, :you)
  def from(type) when type in @card_types, do: of_types([type])

  def from({wrap, inner})
      when wrap in [:up_to, :other, :not_source, :any_number_of, :opponent_with_more, :x_times],
      do: from(inner)

  def from({wrap, _, inner}) when wrap in [:x_times, :divided, :up_to], do: from(inner)
  def from({:related, _, _, inner}), do: from(inner)
  def from({:leaving, _, inner}), do: from(inner)
  def from({:subtype, s}), do: [score(%{@simple | subtypes: [s]})]

  def from({base, opts}) when base in [:creature, :permanent, :spell, :source] and is_list(opts),
    do: build(if(base == :source, do: :permanent, else: base), opts)

  def from({:cards, types}), do: from({:card_in_a_graveyard, types})

  def from({zone, types}) when zone in [:card_in_your_graveyard, :card_in_a_graveyard],
    do: from({zone, types, []})

  def from({zone, types, opts})
      when zone in [:card_in_your_graveyard, :card_in_a_graveyard, :card_in_exile] and
             is_list(opts) do
    ctrl = if zone == :card_in_your_graveyard, do: :you, else: :any

    with [_ | _] = alts <- card_types(types),
         built when is_list(built) <- build(:any, opts) do
      for a <- alts, b <- built, do: score(%{merge(a, b) | ctrl: ctrl})
    else
      _ -> nil
    end
  end

  def from(_), do: nil

  # "Creature or Spacecraft card": each type, `:permanent` or `{:subtype, s}` is an alternative.
  defp card_types(:any), do: [@simple]
  defp card_types(type) when is_atom(type), do: card_types([type])

  defp card_types(types) when is_list(types) do
    {plain, others} = Enum.split_with(types, &(&1 in @card_types))

    rest =
      Enum.map(others, fn
        :permanent -> %{@simple | base: :permanent}
        :any -> @simple
        :nonland -> %{@simple | not_types: [:land]}
        {:subtype, s} -> %{@simple | subtypes: [s]}
        _ -> nil
      end)

    cond do
      Enum.any?(rest, &is_nil/1) -> []
      plain == [] -> rest
      true -> [%{@simple | types: plain} | rest]
    end
  end

  defp card_types(_), do: []

  defp build(base, opts) do
    {alts, plain} =
      Enum.split_with(opts, &(is_tuple(&1) and elem(&1, 0) in [:or, :any_of]))

    case Enum.reduce_while(plain, %{@simple | base: base}, &item/2) do
      nil ->
        nil

      one ->
        alts
        |> Enum.reduce_while([one], fn alt, acc ->
          case alternatives(alt) do
            nil -> {:halt, nil}
            list -> {:cont, for(a <- acc, b <- list, do: merge(a, b))}
          end
        end)
        |> case do
          nil -> nil
          list -> Enum.map(list, &score/1)
        end
    end
  end

  # `{:or, filters}`: any one of them; `{:any_of, [filters]}`: all of one of the lists.
  defp alternatives({:or, opts}) when is_list(opts), do: each_alternative(Enum.map(opts, &[&1]))
  defp alternatives({:any_of, lists}) when is_list(lists), do: each_alternative(lists)
  defp alternatives(_), do: nil

  defp each_alternative(lists) do
    built =
      Enum.map(lists, fn opts ->
        if is_list(opts), do: Enum.reduce_while(opts, @simple, &item/2)
      end)

    if Enum.any?(built, &is_nil/1), do: nil, else: built
  end

  defp merge(a, b) do
    Map.merge(a, b, fn
      _, x, nil -> x
      :base, x, :any -> x
      :ctrl, x, :any -> x
      k, x, y when k in [:not_types, :not_subtypes, :kws, :also] -> x ++ y
      :another, x, y -> x or y
      :spec, _, _ -> 0
      _, _, y -> y
    end)
  end

  defp item(opt, f) do
    case put(f, opt) do
      nil -> {:halt, nil}
      f -> {:cont, f}
    end
  end

  defp put(f, {:controller, c}) when c in [:you, :opponent], do: %{f | ctrl: c}
  defp put(f, {:controller, _}), do: f
  defp put(f, {:types, t}) when is_list(t), do: %{f | types: t}
  defp put(f, {:types_or_token, _}), do: f
  defp put(f, {:type, t}) when is_atom(t), do: %{f | types: [t]}
  defp put(f, {:not_type, t}), do: %{f | not_types: [t | f.not_types]}
  defp put(f, {:subtype, s}) when is_atom(s), do: %{f | subtypes: [s]}
  defp put(f, {:subtypes, s}) when is_list(s), do: %{f | subtypes: s}
  defp put(f, {:not_subtype, s}), do: %{f | not_subtypes: [s | f.not_subtypes]}
  defp put(f, :token), do: %{f | token: true}
  defp put(f, :nontoken), do: %{f | token: false}
  defp put(f, :another), do: %{f | another: true}
  defp put(f, {:colours, c}) when is_list(c), do: %{f | colours: c}
  defp put(f, {:colour, c}) when is_atom(c), do: %{f | colours: [c]}
  defp put(f, :colourless), do: %{f | colours: []}
  defp put(f, :permanent), do: %{f | not_types: [:instant, :sorcery | f.not_types]}
  defp put(f, {:total_mana_value, n}) when is_integer(n), do: %{f | max_mv: n}
  defp put(f, flag) when flag in @also, do: %{f | also: [flag | f.also]}
  defp put(f, {:counter, k}) when is_atom(k), do: %{f | counter: k}
  defp put(f, :modified), do: %{f | counter: :any}
  defp put(f, {:with, kw}) when is_atom(kw), do: %{f | kws: [kw | f.kws]}
  defp put(f, {:max_power, n}) when is_integer(n), do: %{f | max_power: n}
  defp put(f, {:min_power, n}) when is_integer(n), do: %{f | min_power: n}
  defp put(f, {:max_mana_value, n}) when is_integer(n), do: %{f | max_mv: n}
  defp put(f, {:min_mana_value, n}) when is_integer(n), do: %{f | min_mv: n}
  defp put(f, {:mana_value, n}) when is_integer(n), do: %{f | max_mv: n, min_mv: n}
  defp put(f, {:power_toughness, p, t}), do: %{f | pt: {p, t}}
  defp put(f, {:supertype, :legendary}), do: %{f | legendary: true}
  defp put(f, {:not_supertype, :legendary}), do: %{f | legendary: false}

  defp put(f, {head, x} = more) when head in @also_heads and (is_atom(x) or is_integer(x)),
    do: %{f | also: [more | f.also]}

  defp put(f, {:named, name}) when is_binary(name), do: %{f | name: name}
  defp put(f, flag) when flag in @passing, do: f

  defp put(f, {head, _}) when head in @passing_heads, do: f

  defp put(f, {head, _}) when head in [:max_power, :min_power, :max_mana_value, :mana_value],
    do: f

  defp put(f, {head, _}) when head == :min_mana_value, do: f
  # A bound that is counted in the game ("toughness less than or equal to the number of ...").
  defp put(f, {head, _}) when head in [:max_toughness, :min_toughness], do: f
  defp put(_, _), do: nil

  # What narrows it. "Creature" as a type of a permanent or a spell narrows nothing, nor does
  # "nonland".
  defp score(f) do
    types =
      case f.types do
        nil -> 0
        [:creature] -> 0
        [_ | _] -> 1
        _ -> 0
      end

    not_types = if Enum.any?(f.not_types, &(&1 != :land)), do: 1, else: 0

    points =
      types + not_types + if(f.subtypes, do: 2, else: 0) + if(f.token == true, do: 1, else: 0) +
        if(f.colours, do: 1, else: 0) + if(f.counter, do: 1, else: 0) +
        if(f.kws != [], do: 1, else: 0) +
        if(f.max_power || f.min_power || f.max_mv || f.min_mv || f.pt, do: 1, else: 0) +
        if(f.legendary == true, do: 1, else: 0) + if(f.name, do: 2, else: 0) +
        if(f.also != [], do: 1, else: 0)

    %{f | spec: points}
  end

  @doc """
  A card's characteristics, to hold against a filter: `origin` is `:intrinsic` (the card as
  it is), `:made` (a token or copy something makes) or `:self` (a rule's own source).
  """
  def attrs(%Card{} = card, token? \\ false) do
    %{
      name: card.name,
      types: card.types || [],
      subtypes: card.subtypes || [],
      legendary: :legendary in (card.supertypes || []),
      supertypes: card.supertypes || [],
      flashback: card.flashback != nil,
      colours: colours(card),
      mv: mana_value(card),
      power: if(is_integer(card.power), do: card.power),
      toughness: if(is_integer(card.toughness), do: card.toughness),
      kws: Enum.map(card.keywords || [], &if(is_tuple(&1), do: elem(&1, 0), else: &1)),
      token: token?,
      counters: counters(card.enters_with)
    }
  end

  defp counters(%{} = with), do: Map.keys(with)
  defp counters(_), do: []

  defp colours(card) do
    Card.colours(card)
  rescue
    _ -> []
  end

  defp mana_value(card) do
    Card.mana_value(card)
  rescue
    _ -> 0
  end

  @doc """
  The characteristics with all that makes the card more than a creature, or more than a card,
  taken away: what a filter must not fit for the card to be wanted for what it is.
  """
  def plain(attrs) do
    %{
      attrs
      | types: if(:creature in attrs.types, do: [:creature], else: []),
        subtypes: [],
        kws: [],
        counters: [],
        legendary: false,
        supertypes: [],
        flashback: false,
        name: nil
    }
  end

  @doc "The characteristics with a counter of that kind on it."
  def with_counter_attr(attrs, kind), do: %{attrs | counters: [kind | attrs.counters]}

  @doc "Whether something with these characteristics meets the filter."
  def fits?(_attrs, nil), do: false
  def fits?(attrs, filter), do: Enum.any?(filter, &fits_one?(attrs, &1))

  defp fits_one?(a, f) do
    base?(a, f.base) and
      (f.types == nil or Enum.any?(f.types, &(&1 in a.types))) and
      not Enum.any?(f.not_types, &(&1 in a.types)) and
      (f.subtypes == nil or Enum.any?(f.subtypes, &(&1 in a.subtypes))) and
      not Enum.any?(f.not_subtypes, &(&1 in a.subtypes)) and
      (f.token == nil or f.token == a.token) and
      (f.colours == nil or (f.colours == [] and a.colours == []) or
         Enum.any?(f.colours, &(&1 in a.colours))) and
      (f.counter == nil or f.counter in a.counters or (f.counter == :any and a.counters != [])) and
      Enum.all?(f.kws, &(&1 in a.kws)) and
      (f.max_power == nil or (a.power != nil and a.power <= f.max_power)) and
      (f.min_power == nil or (a.power != nil and a.power >= f.min_power)) and
      (f.max_mv == nil or a.mv <= f.max_mv) and
      (f.min_mv == nil or a.mv >= f.min_mv) and
      (f.pt == nil or f.pt == {a.power, a.toughness}) and
      (f.legendary == nil or f.legendary == a.legendary) and
      (f.name == nil or f.name == a.name) and Enum.all?(f.also, &meets?(a, &1))
  end

  defp meets?(a, {:not_colour, c}), do: c not in a.colours
  defp meets?(a, {:without, kw}), do: kw not in a.kws
  defp meets?(a, {:supertype, s}), do: s in supertypes(a)
  defp meets?(a, {:not_supertype, s}), do: s not in supertypes(a)
  defp meets?(a, {:max_toughness, n}), do: a.toughness != nil and a.toughness <= n
  defp meets?(a, {:min_toughness, n}), do: a.toughness != nil and a.toughness >= n

  defp meets?(a, {:max_total_power_toughness, n}),
    do: a.power != nil and a.toughness != nil and a.power + a.toughness <= n

  defp meets?(a, :coloured), do: a.colours != []
  defp meets?(a, :multicoloured), do: length(a.colours) > 1
  defp meets?(a, :monocoloured), do: length(a.colours) == 1
  # 700.6: artifacts, legendaries and Sagas are historic.
  defp meets?(a, :historic),
    do: a.legendary or :legendary in supertypes(a) or :artifact in a.types or :saga in a.subtypes

  defp meets?(a, :toughness_above_power),
    do: a.power != nil and a.toughness != nil and a.toughness > a.power

  defp meets?(a, :even_mana_value), do: rem(a.mv, 2) == 0
  defp meets?(a, :flashback), do: Map.get(a, :flashback, false)
  # A type to be chosen: any card that has one can be of it.
  defp meets?(a, :chosen_type), do: a.subtypes != []

  # Characteristics put together elsewhere (a token's, a made permanent's) may leave these out.
  defp supertypes(a), do: Map.get(a, :supertypes, [])

  defp base?(a, :creature), do: :creature in a.types
  defp base?(a, :permanent), do: :instant not in a.types and :sorcery not in a.types
  defp base?(a, :spell), do: :land not in a.types
  defp base?(_, _), do: true

  @doc """
  How surely something chosen under `given` meets `wanted`: 1.0 if all that `wanted` asks is
  asked by `given` too, 0.5 or 0.25 if one or more things are left to the choice, 0.0 if they
  can't both hold.
  """
  def compat(nil, _), do: 0.0
  def compat(_, nil), do: 0.0

  def compat(given, wanted) do
    for g <- given, w <- wanted, reduce: 0.0 do
      best -> max(best, compat_one(g, w))
    end
  end

  defp compat_one(g, w) do
    checks = [
      base(g, w.base),
      types(g, w.types),
      not_types(g, w.not_types),
      subtypes(g.subtypes, w.subtypes),
      same(g.token, w.token),
      same(g.counter, w.counter),
      colours(g.colours, w.colours),
      if(w.kws == [] or w.kws -- g.kws == [], do: :sure, else: :maybe),
      bound(g.max_power, w.max_power, &<=/2),
      bound(g.min_power, w.min_power, &>=/2),
      bound(g.max_mv, w.max_mv, &<=/2),
      bound(g.min_mv, w.min_mv, &>=/2),
      same(g.pt, w.pt),
      same(g.legendary, w.legendary),
      same(g.name, w.name),
      if(w.also -- g.also == [], do: :sure, else: :maybe)
    ]

    cond do
      :never in checks -> 0.0
      true -> elem({1.0, 0.5, 0.25}, min(Enum.count(checks, &(&1 == :maybe)), 2))
    end
  end

  defp base(_, :any), do: :sure
  defp base(%{base: b}, b), do: :sure
  defp base(%{base: :creature}, :permanent), do: :sure
  defp base(%{base: :creature}, :spell), do: :sure
  defp base(%{base: :permanent}, :spell), do: :maybe

  defp base(%{types: types}, :creature) when is_list(types) do
    cond do
      types == [:creature] -> :sure
      :creature in types -> :maybe
      true -> :never
    end
  end

  defp base(%{base: :spell}, :permanent), do: :maybe

  defp base(%{types: types}, :permanent) when is_list(types),
    do: if(Enum.all?(types, &(&1 in @permanent_types)), do: :sure, else: :maybe)

  defp base(%{base: :spell}, :creature), do: :maybe
  defp base(%{base: :any}, _), do: :maybe
  defp base(_, _), do: :maybe

  defp types(_, nil), do: :sure

  # A creature may be an artifact or an enchantment as well; hardly ever a land.
  defp types(%{types: nil, base: :creature}, wanted) do
    cond do
      :creature in wanted -> :sure
      Enum.any?(wanted, &(&1 in [:artifact, :enchantment])) -> :maybe
      true -> :never
    end
  end

  defp types(%{types: nil}, _), do: :maybe

  defp types(%{types: given, base: base}, wanted) do
    given = if base == :creature, do: [:creature | given], else: given

    cond do
      base != :creature and given -- wanted == [] -> :sure
      base == :creature and :creature in wanted -> :sure
      Enum.any?(given, &(&1 in wanted)) -> :maybe
      # An artifact may be a creature too, but a rule about artifacts isn't one about creatures.
      true -> :never
    end
  end

  defp not_types(_, []), do: :sure

  defp not_types(g, unwanted) do
    given = if g.base == :creature, do: [:creature | g.types || []], else: g.types || []

    cond do
      unwanted -- g.not_types == [] -> :sure
      given != [] and Enum.all?(given, &(&1 in unwanted)) -> :never
      given != [] and not Enum.any?(given, &(&1 in unwanted)) -> :sure
      true -> :maybe
    end
  end

  defp subtypes(_, nil), do: :sure
  defp subtypes(nil, _), do: :maybe

  defp subtypes(given, wanted) do
    cond do
      given -- wanted == [] -> :sure
      Enum.any?(given, &(&1 in wanted)) -> :maybe
      true -> :never
    end
  end

  defp colours(_, nil), do: :sure
  defp colours(nil, _), do: :maybe
  defp colours(given, wanted), do: if(given -- wanted == [], do: :sure, else: :maybe)

  defp same(_, nil), do: :sure
  defp same(nil, _), do: :maybe
  defp same(x, x), do: :sure
  defp same(_, :any), do: :sure
  defp same(_, _), do: :never

  defp bound(_, nil, _), do: :sure
  defp bound(nil, _, _), do: :maybe
  defp bound(g, w, holds), do: if(holds.(g, w), do: :sure, else: :maybe)
end
