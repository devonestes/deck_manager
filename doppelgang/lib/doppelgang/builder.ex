defmodule Doppelgang.Builder do
  @moduledoc """
  A deck builder as the build loop (`Doppelgang.BuildLoop`) and the table see it: the settings
  of `Doppelgang.Deckbuilder` (`params`: `:spells`, `:min_creatures`, `:colour_cost`), a student
  network (`Doppelgang.BuildStudent`) whose card scores, times `:net_weight`, are added to the
  card ratings, and `:polish` swaps by a deck value network (`Doppelgang.DeckModel`) at the end.
  With a deck value network the number of lands is no setting: the pool is built with 15, 16, 17 and 18 of 40, each
  also with a third colour made cheap, and the network says which of these decks is the best, among the kinds of deck
  it has learned from (`learned/2`; `:spells` and `:colour_cost` say what a type's usual deck is, which is always one
  of them), or among all of them once it knows what mana is worth (`Doppelgang.Judgement`). In practice (`:card_noise`) every second deck is any of them, so that there is something to learn from.
  A builder loaded from a champion folder with per-deck builders (`Doppelgang.DeckNets`, `deck_nets`)
  builds a pool with the settings of the archetype the pool leans into (`specialise/2`).
  `lean` is an archetype-set spec (`Doppelgang.ArchetypeLean`, set when a loop conditions the builder on the identified archetypes; not saved). `base` is other options for the deckbuilder (the archetype builder of a set with 17Lands data).
  """

  alias Doppelgang.{BuildStudent, Card, CardNet, Companion, DeckModel, Deckbuilder, Judgement}

  # How far the judge's word on whole decks is moved in practice, per unit of `:card_noise`: in its log-odds.
  @judge_noise 0.25

  @defaults [
    spells: 23,
    min_creatures: 13,
    colour_cost: 1.0,
    net_weight: 0.5,
    polish: 3,
    max_colours: 5,
    curve: 0.0,
    card_noise: 0.0
  ]

  @doc "A builder, by default today's: the plain deckbuilder."
  def new(params \\ [], opts \\ []) do
    %{
      params: Keyword.merge(@defaults, params),
      student: opts[:student],
      value: opts[:value],
      base: Keyword.get(opts, :base, []),
      lean: Keyword.get(opts, :lean)
    }
  end

  @doc """
  The 40 card names of the deck `builder` makes of `pool` (cards), rated by `values`, with its
  companion if it plays one (`Doppelgang.Companion.attach/2`; such a deck may have more).
  """
  def build(builder, pool, values) do
    builder = specialise(builder, pool)
    values = Map.merge(values, Map.get(builder, :ratings) || %{})
    params = always(builder.params)

    # The student always has its say; a deck without one yet has one that likes every card alike.
    student = builder.student || BuildStudent.fresh()
    bonus = BuildStudent.bonus(student, pool, values, params[:net_weight])

    bonus = lean_bonus(bonus, builder.lean, pool)
    bonus = shape_bonus(bonus, pool, params[:curve], params[:card_noise])

    opts = fn spells, colour_cost, max_colours ->
      builder.base ++
        [
          spells: spells,
          min_creatures: params[:min_creatures],
          colour_cost: colour_cost,
          max_colours: max_colours,
          companions: Keyword.get(params, :companions, true),
          card_bonus: bonus
        ]
    end

    build = fn {spells, colour_cost, max_colours, _} ->
      pool
      |> Deckbuilder.build(values, opts.(spells, colour_cost, max_colours))
      |> Deckbuilder.decklist()
    end

    usual = {params[:spells], params[:colour_cost], params[:max_colours], false}

    case builder.value do
      nil ->
        build.(usual)

      # Which kind of deck it is comes first, then the last word on its cards.
      judge ->
        key = pool |> Enum.map(& &1.name) |> Enum.sort()
        practice? = (params[:card_noise] || 0.0) > 0
        all = choices(usual)

        if practice? and rem(:erlang.phash2({key, :explore}), 2) == 0 do
          # Every second practice deck is any of them: the judge can only learn what decks it has seen do.
          all |> Enum.at(rem(:erlang.phash2({key, :which}), length(all))) |> build.()
        else
          all
          |> Enum.filter(&known?(&1, usual, judge))
          |> Enum.map(build)
          |> Enum.uniq_by(&Enum.sort/1)
          |> judged(judge, pool, params)
        end
        |> then(&polish(builder, &1, pool))
    end
  end

  # How many of 40 cards may be spells: 15 to 18 lands.
  @spells 22..25
  # What a third colour costs in the deck that is built to see whether one is worth it.
  @splash 0.25
  # Decks of a kind a judge must have learned from to say anything of that kind.
  @enough 8

  # The decks a pool could be: with each number of lands, and with a third colour for its best cards if it has the
  # mana for them. Which of them it is, the deck judge says: from the curve, the mana and the colours of each.
  defp choices({spells, colour_cost, max_colours, _}) do
    for spells <- Enum.uniq([spells | Enum.to_list(@spells)]),
        {cost, colours, splash?} <- [
          {colour_cost, max_colours, false},
          {colour_cost * @splash, max(max_colours || 5, 3), true}
        ],
        do: {spells, cost, colours, splash?}
  end

  # A judge is asked about the kinds of deck it has learned from (`learned/2`), and about its type's usual one.
  defp known?({spells, _, _, splash?} = choice, usual, judge) do
    seen = Map.get(judge, :seen, %{lands: [], splash: false})

    choice == usual or ((40 - spells) in seen.lands and (seen.splash or not splash?)) or
      Judgement.knows_mana?(judge)
  end

  @doc """
  `judge` (a deck value network) knowing which kinds of deck it has learned from in `decks`, the decks of its type in
  the games it was just fitted on, beside those it knew: the numbers of lands (per 40 cards) that at least #{@enough} of
  them had, and whether as many played a third colour. Only among such decks is it asked to choose (`build/3`).
  """
  def learned(judge, decks) do
    was = Map.get(judge, :seen, %{lands: [], splash: false})

    decks =
      decks
      |> Enum.uniq()
      |> Enum.map(fn names -> names |> Companion.starting() |> Enum.map(&Card.get/1) end)

    lands =
      decks
      |> Enum.frequencies_by(fn deck ->
        round(Enum.count(deck, &Card.land?/1) * 40 / length(deck))
      end)
      |> Enum.filter(fn {_, n} -> n >= @enough end)
      |> Enum.map(&elem(&1, 0))

    splash = Enum.count(decks, &third_colour?/1) >= @enough

    Map.put(judge, :seen, %{
      lands: Enum.sort(Enum.uniq(was.lands ++ lands)),
      splash: was.splash or splash
    })
  end

  defp third_colour?(deck) do
    counts =
      deck |> Enum.reject(&Card.land?/1) |> Enum.flat_map(&Card.colours/1) |> Enum.frequencies()

    map_size(counts) > 2
  end

  defp judged([deck], _judge, _pool, _params), do: deck

  defp judged(decks, judge, pool, params) do
    names = Enum.map(pool, & &1.name)
    key = Enum.sort(names)
    land? = fn name -> Card.land?(Card.get(name)) end

    Enum.max_by(decks, fn deck ->
      left_out = Enum.reject(names -- Companion.starting(deck), land?)

      # In practice near-equal decks take turns (`:card_noise`), so that the judge sees what each does.
      unit = rem(:erlang.phash2({key, Enum.sort(deck)}, 20_001), 20_001) / 10_000 - 1.0

      Judgement.strength(judge, deck, left_out) +
        @judge_noise * (params[:card_noise] || 0.0) * unit
    end)
  end

  @doc """
  `builder` with the settings of the archetype `pool` leans into (`Doppelgang.DeckNets.route/2`;
  a top share under `DeckNets.min_share/0` is none, and the shared settings stay), without its
  `deck_nets`, and with the archetype's own student, deck value network and card ratings where it
  has them.
  A builder without per-deck builders is returned as it is.
  """
  def specialise(%{deck_nets: nets} = builder, pool) do
    own = Doppelgang.DeckNets.entry_for(nets, Enum.map(pool, & &1.name))
    builder = Map.delete(builder, :deck_nets)

    if own do
      params = Keyword.merge(builder.params, own.params)
      student = Map.get(own, :student) || builder.student

      Map.put(
        %{
          builder
          | params: params,
            student:
              CardNet.asked(
                student,
                (own[:deck_value] || %{})[:environment],
                Map.get(own, :ratings)
              ),
            value: Map.get(own, :deck_value) || builder.value
        },
        :ratings,
        Map.get(own, :ratings)
      )
    else
      builder
    end
  end

  def specialise(builder, _pool), do: builder

  @doc "`builder` with `nets` (a `Doppelgang.DeckNets` handle or loaded nets) as its per-deck builders; nil takes them away."
  def with_deck_nets(builder, nil), do: Map.delete(builder, :deck_nets)
  def with_deck_nets(builder, nets), do: Map.put(builder, :deck_nets, nets)

  # A curve bonus (cheap cards up, expensive ones down, around a mana value of 3) and noise on
  # the card ratings, fixed by the pool and the card so the same pool always builds the same deck.
  defp shape_bonus(bonus, _pool, curve, noise)
       when curve in [nil, 0, 0.0] and noise in [nil, 0, 0.0],
       do: bonus

  defp shape_bonus(bonus, pool, curve, noise) do
    key = pool |> Enum.map(& &1.name) |> Enum.sort()

    Enum.reduce(pool, bonus, fn card, acc ->
      unit = rem(:erlang.phash2({key, card.name}, 20_001), 20_001) / 10_000 - 1.0
      cheap = -(curve || 0.0) * (min(Card.mana_value(card), 7) - 3) * 0.3

      Map.update(
        acc,
        card.name,
        cheap + (noise || 0.0) * unit,
        &(&1 + cheap + (noise || 0.0) * unit)
      )
    end)
  end

  # The pool's pull towards the archetype it is mostly in (`Doppelgang.ArchetypeLean`).
  defp lean_bonus(bonus, nil, _pool), do: bonus

  defp lean_bonus(bonus, spec, pool) do
    if Doppelgang.ArchetypeLean.active?(spec) do
      lean = Doppelgang.ArchetypeLean.bonus_fn(Map.put(spec, :strength, 0.0), pool)

      Enum.reduce(pool, bonus, fn card, acc ->
        Map.update(acc, card.name, lean.(card.name), &(&1 + lean.(card.name)))
      end)
    else
      bonus
    end
  end

  # The deck judge always has the last word on a few cards.
  defp polish(%{value: value, params: params}, names, pool),
    do:
      Deckbuilder.improve(names, Enum.map(pool, & &1.name), value,
        max_swaps: always(params)[:polish]
      )

  # A network is never switched off: settings saved when it could be count as the default.
  defp always(params) do
    Enum.reduce([:net_weight, :polish], params, fn key, params ->
      if (params[key] || 0) > 0, do: params, else: Keyword.put(params, key, @defaults[key])
    end)
  end

  @doc """
  The deck `builder` makes of `pool`, in the form of `Doppelgang.Deckbuilder.build/3`:
  `%{colours, spells, lands, basics}`, and `companion` if it has one.
  """
  def deck(builder, pool, values), do: builder |> build(pool, values) |> to_deck()

  @doc "A 40-card decklist (names) as `Deckbuilder.build/3` returns a deck."
  def to_deck(names) do
    cards = cards(names)
    {lands, spells} = Enum.split_with(cards, &Doppelgang.Cube.land?/1)
    {basics, lands} = Enum.split_with(lands, &(:basic in &1.supertypes))

    deck = %{
      colours: spells |> Enum.flat_map(&Card.colours/1) |> Enum.uniq(),
      spells: spells,
      lands: lands,
      basics: basics |> Enum.map(& &1.name) |> Enum.frequencies()
    }

    case Companion.chosen(names) do
      nil -> deck
      name -> Map.put(deck, :companion, Card.get(name))
    end
  end

  @doc "A built deck's cards, without its companion."
  def cards(names), do: names |> Companion.starting() |> Enum.map(&Card.get/1)

  @doc "A deck's strength by the builder's value network (0.0 without one)."
  def strength(%{value: nil}, _names), do: 0.0
  def strength(%{value: value}, names), do: DeckModel.strength(value, names)

  @doc "Saves the builder's files in `dir`."
  def save(builder, dir) do
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "params.etf"), :erlang.term_to_binary(builder.params))
    student = Path.join(dir, "student.etf")
    value = Path.join(dir, "value.etf")

    if builder.student,
      do: Doppelgang.Net.write(student, CardNet.bare(builder.student)),
      else: File.rm(student)

    if builder.value, do: DeckModel.save(builder.value, value), else: File.rm(value)
    :ok
  end

  @doc """
  The builder saved in `dir`, with `base` options and the per-deck builders saved in `dir/decks`
  unless `decks: false` (the shared build loop trains the shared builder alone).
  """
  def load(dir, base \\ [], opts \\ []) do
    params = dir |> Path.join("params.etf") |> File.read!() |> :erlang.binary_to_term()
    student = Path.join(dir, "student.etf")
    value = Path.join(dir, "value.etf")

    builder =
      new(params,
        student:
          if(File.exists?(student),
            do: student |> Doppelgang.Net.read!() |> Doppelgang.BuildStudent.widen()
          ),
        value: if(File.exists?(value), do: value |> DeckModel.load() |> DeckModel.widen()),
        base: base
      )

    case if(Keyword.get(opts, :decks, true), do: Doppelgang.DeckNets.load(dir)) do
      nil -> builder
      nets -> with_deck_nets(builder, nets)
    end
  end
end
