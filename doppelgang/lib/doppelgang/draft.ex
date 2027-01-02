defmodule Doppelgang.Draft do
  @moduledoc """
  A simulated booster draft: `seats` bots each open a pack per round and
  pass (left, right, left), picking one card at a time until the packs are
  empty.

  Bots pick by `Doppelgang.Rating` value plus colour fit. Early picks take
  the best card; as a bot's pool grows it commits to its two strongest
  colours, stays open to a third colour it has fixing for, and takes fixing
  lands that cover its colours. With `:signals`, a bot also reads
  signals like a person: from the packs passed to it, which colours the
  drafters upstream are leaving (`read/5`), and while it chooses its colours
  it leans towards cards in those. `Doppelgang.Deckbuilder` then decides
  whether a splash (or more) is worth it. A little noise keeps drafts from
  repeating.

  Everything random runs off `:seed` (its own random state, not the
  process's), so a draft can be replayed exactly.
  """

  alias Doppelgang.ArchetypePick.Selector

  alias Doppelgang.{
    Card,
    CardModel,
    CardRows,
    CardSet,
    Companion,
    Cube,
    PickModel,
    PickTiming,
    SynergyModel
  }

  # With the learned ratings (Rating.values/1), whole pods drafting with 2.0 built decks that
  # beat pods with 1.0 54.1% ± 1.0 (2,560 games), and twice as many of them two colours.
  @commitment 2.0

  # How much a colour's openness (`read/5`) adds to a card's rating while a bot is still
  # choosing its colours. Off: whole pods reading signals at 1.0 or 2.0 built more
  # two-colour decks but won 49.4% and 48.9% ± 1.0 against pods that didn't (2,560 games).
  @signals 0.0

  @colours [:W, :U, :B, :R, :G]

  # Openness is clipped to this many rating units.
  @max_open 2.0

  # Picks after which a bot has settled into its colours and stops reading signals.
  @settled 15

  # What a card that suits a companion in the pool (`Doppelgang.Companion`) is worth more, in
  # rating units, once the bot has its colours; nothing at the first pick.
  @companion_pull 0.3
  @companion_picks 20

  @doc """
  Runs one draft of `source`: `Doppelgang.Card`s, one per copy (such as
  `Doppelgang.Cube.cards/0`), or a `Doppelgang.CardSet`, whose boosters are drawn as collated
  (its pack size is the set's, 14 for FDN). Returns a list of seats, each `%{seat: i,
  picks: [card], openness: %{colour => float}}`, with picks in pick order
  and how open each colour looked to it (`openness/1`).

  Options: `:seed` (required), `:values` (`%{name => rating}`, required),
  `:seat_values` (`%{seat => values}` for seats that rate cards their own
  way, to pit one set of ratings against another in the same draft),
  `:commitment` (how strongly bots keep to their colours: it scales the
  fit bonus and penalties of `pick/6`; default 2.0), `:companion_pull` (`pick/6`),
  `:signals` (how much bots lean towards cards in colours their packs show
  open while choosing their colours; default 0.0, none),
  `:synergy` (`%{vectors: %{name => vector}, scale: float}`, cards'
  vectors from `Doppelgang.SynergyModel.vectors/2`: each pick also weighs a
  card's synergy with the cards already drafted, `pick/6`; default none) and
  `:seat_synergy` (`%{seat => synergy}`, as `:seat_values`),
  `:deck_values` (`%{kind => %{name => points}}`, from
  `Doppelgang.CardModel.deck_values/3`: what each card is worth more or less
  in each kind of deck; each pick adds them weighted by how committed the
  pool is to each kind, `deck_weights/2`; default none) and `:seat_deck_values`
  (`%{seat => deck_values}`, as `:seat_values`),
  `:network` (a `Doppelgang.PickModel`: the seats pick the card the network ranks first,
  with `:noise` added to its scores; `:values` still rate cards for deck building and signals) and
  `:seat_networks` (`%{seat => model}`, as `:seat_values`, for seats that pick with a network
  while the others use the ratings),
  `:archetype_network` (a `Doppelgang.ArchetypePick.Selector` system: the seats choose an
  archetype as they draft and pick with the archetype-conditioned network; takes the place of
  `:network` for a seat that has both) and `:seat_archetype_networks` (`%{seat => system}`, as
  `:seat_values`); each result's `:archetype` is the system's final posterior over archetypes and `:packs` the packs it saw, in order, before each pick,
  `:packs` (`[round -> [seat -> pack]]`, the packs each seat opens each round, in place of the
  drawn ones: replays a draft), `:seats` (8), `:rounds` (3), `:pack_size` (15, or the set's), `:noise` (0.25),
  `:seat_style` (`%{seat => %{commitment, signals, noise, net_weight}}`, any of them: a seat's
  own style, its `lean` spec (`Doppelgang.ArchetypeLean`) and its `deck_nets` (`Doppelgang.DeckNets`:
  the style moves towards the archetype the pool leans to); with `net_weight` and a network for the seat it picks by the ratings and fit plus
  `net_weight` times the network's score, instead of by the network alone) and `:forced`
  (`%{seat => %{picks made so far => card name}}`: the seat takes that card at that pick if the
  pack has it; everything else, the random draws included, goes on as it would have, so a
  draft replayed with a forced pick differs only by what that pick leads to).
  """
  def run(source, opts) do
    seats = Keyword.get(opts, :seats, 8)
    rounds = Keyword.get(opts, :rounds, 3)
    pack_size = Keyword.get(opts, :pack_size, default_pack_size(source))
    cards = Doppelgang.Environment.cards(source)
    default = Keyword.fetch!(opts, :values)
    seat_values = Keyword.get(opts, :seat_values, %{})

    style = [
      commitment: Keyword.get(opts, :commitment, @commitment),
      signals: Keyword.get(opts, :signals, @signals),
      overlap: Keyword.get(opts, :overlap, 0.0),
      signal_fade: Keyword.get(opts, :signal_fade, @settled),
      lane_shift: Keyword.get(opts, :lane_shift, 0.0),
      companion_pull: Keyword.get(opts, :companion_pull, @companion_pull)
    ]

    seat_style = Keyword.get(opts, :seat_style, %{})
    forced = Keyword.get(opts, :forced, %{})

    styles =
      Map.new(0..(seats - 1), fn seat ->
        own = Map.get(seat_style, seat, %{})

        {seat,
         %{
           style: [
             commitment: Map.get(own, :commitment, style[:commitment]),
             signals: Map.get(own, :signals, style[:signals]),
             overlap: Map.get(own, :overlap, style[:overlap]),
             signal_fade: Map.get(own, :signal_fade, style[:signal_fade]),
             lane_shift: Map.get(own, :lane_shift, style[:lane_shift]),
             companion_pull: style[:companion_pull]
           ],
           noise: Map.get(own, :noise, Keyword.get(opts, :noise, 0.25)),
           net_weight: Map.get(own, :net_weight),
           lean: Map.get(own, :lean),
           deck_nets: Map.get(own, :deck_nets),
           cards_total: rounds * pack_size
         }}
      end)

    values = Map.new(0..(seats - 1), &{&1, Map.get(seat_values, &1, default)})
    shares = Map.new(values, fn {seat, v} -> {seat, shares(cards, v)} end)
    seat_synergy = Keyword.get(opts, :seat_synergy, %{})
    synergy = Map.new(0..(seats - 1), &{&1, Map.get(seat_synergy, &1, opts[:synergy])})

    seat_deck_values = Keyword.get(opts, :seat_deck_values, %{})

    deck_values =
      Map.new(0..(seats - 1), &{&1, Map.get(seat_deck_values, &1, opts[:deck_values])})

    networks = networks(opts, seats, cards)
    systems = systems(opts, seats, cards)
    rng = :rand.seed_s(:exsss, {Keyword.fetch!(opts, :seed), 81, 1993})

    {packs, rng} =
      case opts[:packs] do
        nil -> packs(source, seats, rounds, pack_size, rng)
        given -> {given, rng}
      end

    pools = Map.new(0..(seats - 1), &{&1, []})
    reads = Map.new(0..(seats - 1), &{&1, %{}})

    states =
      Map.new(0..(seats - 1), fn seat ->
        {seat, systems[seat] && Selector.new_state(systems[seat])}
      end)

    seen_packs = Map.new(0..(seats - 1), &{&1, []})

    {{pools, reads, states, seen_packs}, _rng} =
      packs
      |> Enum.with_index()
      |> Enum.reduce({{pools, reads, states, seen_packs}, rng}, fn {round_packs, round},
                                                                   {seen, rng} ->
        direction = if rem(round, 2) == 0, do: 1, else: -1

        setup =
          {values, shares, styles, pack_size, synergy, deck_values, {networks, systems}, forced}

        draft_round(round_packs, seen, direction, setup, rng)
      end)

    Enum.map(0..(seats - 1), fn seat ->
      %{
        seat: seat,
        picks: Enum.reverse(pools[seat]),
        openness: openness(reads[seat]),
        archetype: final_posterior(systems[seat], states[seat], pools[seat]),
        packs: seen_packs[seat] |> Enum.reverse() |> Enum.map(&elem(&1, 0)),
        timing: for({_, note} when note != nil <- Enum.reverse(seen_packs[seat]), do: note)
      }
    end)
  end

  defp final_posterior(nil, _state, _pool), do: nil

  defp final_posterior(system, state, pool) do
    state = Selector.observe(system, state, [], pool, 1)
    Selector.posterior(system, Selector.evidence(system, state), length(pool))
  end

  # Each seat's archetype system, prepared once per system for the cards drafted.
  defp systems(opts, seats, cards) do
    per_seat = Keyword.get(opts, :seat_archetype_networks, %{})
    chosen = Map.new(0..(seats - 1), &{&1, Map.get(per_seat, &1, opts[:archetype_network])})

    ready =
      chosen
      |> Map.values()
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Map.new(&{&1, Selector.prepare(&1, cards)})

    Map.new(chosen, fn {seat, system} -> {seat, system && ready[system]} end)
  end

  # Each seat's network, prepared once per model with rows for every card drafted.
  defp networks(opts, seats, cards) do
    per_seat = Keyword.get(opts, :seat_networks, %{})
    chosen = Map.new(0..(seats - 1), &{&1, Map.get(per_seat, &1, opts[:network])})

    ready =
      chosen
      |> Map.values()
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Map.new(&{&1, &1 |> PickModel.with_cards(cards) |> PickModel.ready()})

    Map.new(chosen, fn {seat, model} -> {seat, model && ready[model]} end)
  end

  defp default_pack_size(%CardSet{} = set), do: CardSet.pack_size(set)
  defp default_pack_size(_cards), do: 15

  # A set's boosters as collated; a cube's cards shuffled and dealt into packs.
  defp packs(%CardSet{} = set, seats, rounds, _pack_size, rng) do
    {packs, rng} = CardSet.packs(set, seats * rounds, rng)
    {Enum.chunk_every(packs, seats), rng}
  end

  defp packs(cards, seats, rounds, pack_size, rng) do
    needed = seats * rounds * pack_size

    if length(cards) < needed do
      raise ArgumentError,
            "the cube has #{length(cards)} cards; a #{seats}-seat draft needs #{needed}"
    end

    {shuffled, rng} = shuffle(cards, rng)

    packs =
      shuffled
      |> Enum.take(needed)
      |> Enum.chunk_every(pack_size)
      |> Enum.chunk_every(seats)

    {packs, rng}
  end

  # `packs` is indexed by the seat holding it, `values` by seat. Pools are kept newest pick
  # first while drafting; `reads` are each seat's signals so far (`read/5`).
  defp draft_round(packs, {pools, reads, states, seen}, direction, setup, rng) do
    {values, shares, styles, pack_size, synergy, deck_values, {networks, systems}, forced} = setup

    if Enum.all?(packs, &(&1 == [])) do
      {{pools, reads, states, seen}, rng}
    else
      {{packs, pools, reads, states, seen}, rng} =
        packs
        |> Enum.with_index()
        |> Enum.reduce({{[], pools, reads, states, seen}, rng}, fn {pack, seat},
                                                                   {{held, pools, reads, states,
                                                                     seen}, rng} ->
          read = read(reads[seat], pack, values[seat], shares[seat], pack_size)

          seat_style = styles[seat]

          {rstate, {%{style: style, noise: noise, net_weight: weight, lean: lean} = view, own}} =
            case seat_style.deck_nets do
              nil ->
                {nil, {seat_style, []}}

              nets ->
                rs =
                  Doppelgang.DeckNets.router_see(nets, states[seat], pack, seat_style.cards_total)

                {rs,
                 Doppelgang.DeckNets.draft_view(
                   nets,
                   seat_style,
                   Enum.map(pools[seat], & &1.name),
                   rs
                 )}
            end

          opts =
            [
              openness: openness(read),
              synergy: synergy[seat],
              deck_values: deck_values[seat],
              lean: lean
            ] ++
              style

          {card, state, note, rng} =
            case {systems[seat], networks[seat], weight} do
              {nil, net, nil} when net != nil ->
                looked = seen[seat] |> Enum.reverse() |> Enum.map(&elem(&1, 0))

                {card, rng} =
                  PickModel.pick(net, pack, pools[seat], pack_size, noise, rng, looked)

                {card, rstate, nil, rng}

              {nil, net, w} ->
                w = w && w * Map.get(view, :picks, 1.0)
                looked = seen[seat] |> Enum.reverse() |> Enum.map(&elem(&1, 0))

                blend =
                  Doppelgang.Drafter.net_blend(net, own, w, pack, pools[seat], pack_size, looked)

                rated =
                  Doppelgang.DeckNets.rate(values[seat], view[:ratings], pack ++ pools[seat])

                {scored, rng} = scored(pack, pools[seat], rated, noise, rng, opts ++ blend)
                timings = Map.get(view, :timings, [])

                about = about(view[:about], values[seat])

                {card, note} =
                  timed(scored, timings, pools[seat], rated, looked, pack_size, about)

                {card, rstate, note, rng}

              {system, _, _} ->
                {card, state, rng, _} =
                  Selector.pick(system, states[seat], pack, pools[seat], pack_size, noise, rng)

                {card, state, nil, rng}
            end

          card = forced_card(forced, seat, pools[seat], pack) || card

          {{[List.delete(pack, card) | held], Map.update!(pools, seat, &[card | &1]),
            Map.put(reads, seat, read), Map.put(states, seat, state),
            Map.update!(seen, seat, &[{pack, note} | &1])}, rng}
        end)

      draft_round(
        pass(Enum.reverse(packs), direction),
        {pools, reads, states, seen},
        direction,
        setup,
        rng
      )
    end
  end

  defp forced_card(forced, seat, pool, pack) do
    case forced |> Map.get(seat, %{}) |> Map.get(length(pool)) do
      nil -> nil
      name -> Enum.find(pack, &(&1.name == name))
    end
  end

  @doc """
  What a pack passed to a bot says about which colours are open, added to
  what it has read so far (`%{colour => {sum, weight}}`).

  For each colour, the rating left in it, against its share of all the
  rating left as the cube would have it (`shares/2`): a colour whose good
  cards keep coming round is one the drafters upstream aren't taking.
  Later picks say more (more of the pack is gone); a first pick from a
  fresh pack says nothing.
  """
  def read(read, pack, values, shares, pack_size) do
    taken = pack_size - length(pack)

    if taken == 0 do
      read
    else
      left = colour_values(pack, values)
      total = Enum.sum(Map.values(left))
      weight = min(taken, 8) / 8

      Enum.reduce(@colours, read, fn colour, read ->
        x = weight * (left[colour] - total * shares[colour])
        Map.update(read, colour, {x, weight}, fn {sum, w} -> {sum + x, w + weight} end)
      end)
    end
  end

  @doc "Each colour's share of the rating of `cards`' spells (gold cards count in each colour)."
  def shares(cards, values) do
    by_colour = colour_values(cards, values)
    total = Enum.sum(Map.values(by_colour))
    Map.new(by_colour, fn {colour, v} -> {colour, if(total > 0, do: v / total, else: 0.2)} end)
  end

  defp colour_values(cards, values) do
    for card <- cards,
        not Cube.land?(card),
        colour <- Cube.colours(card),
        reduce: Map.new(@colours, &{&1, 0.0}) do
      acc -> Map.update!(acc, colour, &(&1 + Map.get(values, card.name, 0.0)))
    end
  end

  @doc "How open each colour has looked (`read/5`), in rating units: 0 for one never read."
  def openness(read), do: Map.new(read, fn {colour, {sum, w}} -> {colour, sum / w} end)

  # Passing left means seat i receives the pack seat i-1 just held.
  defp pass(packs, 1), do: [List.last(packs) | Enum.drop(packs, -1)]
  defp pass([first | rest], -1), do: rest ++ [first]

  @doc """
  The card a bot with `pool` picks from `pack`, and the random state after.
  Options: `:commitment` and `:signals` (as for `run/2`), `:overlap` (the cost per rating unit
  of a colour the signals say upstream seats are taking; default 0), `:signal_fade` (picks over
  which signals and overlap fade to nothing; default 15) and `:openness`
  (`openness/1` of what the bot has read), `:net_scores` (`%{name => score}`) and `:net_weight`.

  Fit to the bot's colours grows as its pool does: on-colour cards, and colourless ones
  (which fit every lane), get a bonus, cards in a colour it has fixing for (two or more sources in the
  pool) a small penalty, and other off-colour cards a big one. Lands are
  never penalized; they're worth more the more of the bot's colours they
  make.

  With `:synergy` (see `run/2`), each card also gets its synergy with the
  cards already drafted that fit the bot's colours (`scale` times the dot
  product of its vector with theirs summed): what it would add to a deck of
  them, as a card that cares about counters is worth more to a pool of cards
  that put them.

  With a companion in the pool (`Doppelgang.Companion`) that its colours can cast, cards that
  suit its condition are worth up to `:companion_pull` more (default 0.3), growing from nothing
  over the first picks.
  """
  def pick(pack, pool, values, noise, rng, opts \\ []) do
    {scored, rng} = scored(pack, pool, values, noise, rng, opts)
    {scored |> Enum.max_by(&elem(&1, 0)) |> elem(1), rng}
  end

  @doc """
  The card taken from `scored` (`scored/6`) once the types' own timing networks (`[{model, p}]`,
  `Doppelgang.PickTiming`) have added what each card is worth more or less at this pick to a seat
  that has looked at the packs `seen` before, and what such a network can learn from the pick:
  `{card, %{rows:, base:, label:}}`, nil in its place without any.
  """
  def timed(scored, timings, pool, values, seen, pack_size, about \\ %{})

  def timed(scored, [], _pool, _values, _seen, _pack_size, _about),
    do: {scored |> Enum.max_by(&elem(&1, 0)) |> elem(1), nil}

  def timed(scored, timings, pool, values, seen, pack_size, about) do
    {base, pack} = Enum.unzip(scored)
    rows = PickTiming.rows(pack, pool, values, seen, pack_size, about)
    look = fn -> CardRows.sight(seen, Enum.reverse(pool), pack, pack_size) end
    added = PickTiming.added(timings, rows, look)
    {_, i} = base |> Enum.zip_with(added, &+/2) |> Enum.with_index() |> Enum.max_by(&elem(&1, 0))
    {Enum.at(pack, i), %{rows: rows, base: base, label: i}}
  end

  @doc "What a seat knows of all cards (`Doppelgang.DeckNets`' `about`) with the environment's own values of them."
  def about(known, values), do: Map.put(known || %{}, :set, values)

  @doc "The cards of `pack` with their scores for `pick/6`, `{[{score, card}], rng}`."
  def scored(pack, pool, values, noise, rng, opts \\ []) do
    commitment = Keyword.get(opts, :commitment, @commitment)
    open = Keyword.get(opts, :openness, %{})
    # Signals guide the choice of colours early on, fading as the bot settles into them.
    fade = max(0.0, 1 - length(pool) / max(Keyword.get(opts, :signal_fade, @settled), 1.0))

    lane =
      lane_fn(
        open,
        Keyword.get(opts, :signals, @signals) * fade,
        Keyword.get(opts, :overlap, 0.0) * fade
      )

    main = lane_colours(pool, values, lane, Keyword.get(opts, :lane_shift, 0.0))
    splash = splashable(pool, main)

    commit =
      pool
      |> length()
      |> Kernel.-(2)
      |> Kernel./(10)
      |> max(0.0)
      |> min(1.0)
      |> Kernel.*(commitment)

    together = together(opts[:synergy], pool, main, splash)
    in_deck = in_deck(opts[:deck_values], pool, values)
    net = Keyword.get(opts, :net_scores, %{})
    net_weight = Keyword.get(opts, :net_weight, 0.0)
    lean = Doppelgang.ArchetypeLean.bonus_fn(opts[:lean], Enum.reject(pool, &Cube.land?/1))
    companion = companion(pool, main, Keyword.get(opts, :companion_pull, @companion_pull))

    Enum.map_reduce(pack, rng, fn card, rng ->
      {r, rng} = :rand.normal_s(rng)

      {{Map.get(values, card.name, 0.0) * usable(card, main ++ splash, pool) +
          fit(card, main, splash, commit) +
          signal(card, lane) + together.(card) + in_deck.(card) +
          net_weight * Map.get(net, card.name, 0.0) + lean.(card.name) + companion.(card) +
          noise * r, card}, rng}
    end)
  end

  # The part of a card's rating the bot's colours can use (`Doppelgang.Fit`), as far as it has
  # settled on them: nothing before it has two or more picks.
  defp usable(card, colours, pool) do
    settled = min(max(length(pool) - 2, 0) / 10, 1.0)

    if colours == [],
      do: 1.0,
      else: 1.0 - settled * (1.0 - Doppelgang.Fit.factor(card, colours))
  end

  # A companion the bot's colours can cast makes the cards that suit its condition worth a
  # little more: a lean that grows with the pool, never a commitment.
  defp companion(pool, main, pull) do
    conditions =
      for %{companion: condition} = card <- Companion.candidates(pool),
          Card.castable_with?(card, main),
          do: condition

    if conditions == [] do
      fn _card -> 0.0 end
    else
      pull = pull * min(length(pool) / @companion_picks, 1.0)

      fn card ->
        if Enum.any?(conditions, &Companion.suits?(&1, card, pool, main)), do: pull, else: 0.0
      end
    end
  end

  # What a card is worth more or less in the kinds of deck the pool is heading for:
  # `fn card -> points end`, the corrections of `deck_values` weighted by `deck_weights/2`.
  defp in_deck(nil, _pool, _values), do: fn _ -> 0.0 end

  defp in_deck(deck_values, pool, values) do
    weights = deck_weights(pool, values)

    fn card ->
      Enum.sum(
        for {kind, w} <- weights,
            do: w * (deck_values |> Map.get(kind, %{}) |> Map.get(card.name, 0.0))
      )
    end
  end

  @doc """
  How committed a pool is to each colour-pair kind (`Doppelgang.CardModel.pairs/0`):
  the softmax of each pair's share of the pool's value (its two colours'
  `shares/2`) at temperature 10, less an even split. A pool with no lean
  towards any pair, such as an empty one, weighs them all 0, so deck
  corrections only come into play as the pool picks its colours; the weights
  sum to 0, each pair above or below the average one.
  """
  def deck_weights(pool, values) do
    spells = Enum.reject(pool, &Cube.land?/1)
    shares = shares(spells, values)
    pairs = CardModel.pairs()
    scores = Enum.map(pairs, fn <<a, b>> -> shares[colour(a)] + shares[colour(b)] end)
    exps = Enum.map(scores, &:math.exp(10 * (&1 - Enum.max(scores))))
    total = Enum.sum(exps)

    pairs |> Enum.zip(exps) |> Map.new(fn {kind, e} -> {kind, e / total - 1 / length(pairs)} end)
  end

  defp colour(char), do: Enum.find(@colours, &(to_string(&1) == <<char>>))

  # A card's synergy with the pool's cards in the bot's colours (all of them, before it
  # has any): `fn card -> bonus end`.
  defp together(nil, _pool, _main, _splash), do: fn _ -> 0.0 end

  defp together(%{vectors: vectors, scale: scale}, pool, main, splash) do
    fits = fn card -> Enum.all?(Cube.colours(card), &(&1 in main or &1 in splash)) end
    sum = SynergyModel.sum(vectors, if(main == [], do: pool, else: Enum.filter(pool, fits)))
    fn card -> scale * SynergyModel.dot(vectors[card.name], sum) end
  end

  # What a colour's openness is worth to a bot: an open colour (the packs passed to it keep
  # their good cards in it) attracts by `attract` per rating unit, a contested one (what upstream
  # seats take from its packs) costs `contest` per rating unit. Only the packs passed to the bot
  # say so; no other seat's pool is read.
  defp lane_fn(open, attract, contest) do
    fn colour ->
      o = open |> Map.get(colour, 0.0) |> max(-@max_open) |> min(@max_open)
      attract * max(o, 0.0) - contest * max(-o, 0.0)
    end
  end

  # How much a card's colours are worth by lane, on average (0 for colourless cards and lands).
  defp signal(card, lane) do
    case if(Cube.land?(card), do: [], else: Cube.colours(card)) do
      [] -> 0.0
      colours -> Enum.sum(Enum.map(colours, lane)) / length(colours)
    end
  end

  # The colours a bot is heading for: `top_colours/2`, each colour's pool value moved by its lane
  # worth times `shift` rating units per spell drafted, so open colours pull a young pool into them and
  # contested ones push it out. With no signals (or an empty pool) it is `top_colours/2`.
  defp lane_colours(pool, values, lane, shift) do
    spells = Enum.reject(pool, &Cube.land?/1)
    shifts = Map.new(@colours, &{&1, lane.(&1) * shift * max(length(spells), 1)})

    if spells == [] or Enum.all?(shifts, fn {_, x} -> x == 0.0 end) do
      top_colours(pool, values)
    else
      by_colour = colour_values(spells, values)

      @colours
      |> Enum.map(&{&1, by_colour[&1] + shifts[&1]})
      |> Enum.filter(fn {_, score} -> score > 0 end)
      |> Enum.sort_by(&elem(&1, 1), :desc)
      |> Enum.take(2)
      |> Enum.map(&elem(&1, 0))
    end
  end

  defp fit(card, main, splash, commit) do
    if Cube.land?(card) do
      overlap = Enum.count(Cube.fixing(card), &(&1 in main or &1 in splash))
      commit * 0.4 * min(overlap, 2)
    else
      colours = Cube.colours(card)
      off = Enum.reject(colours, &(&1 in main))

      cond do
        colours == [] -> commit * 1.0
        off == [] -> commit * 1.0
        true -> -commit * Enum.sum(Enum.map(off, &if(&1 in splash, do: 0.4, else: 1.5)))
      end
    end
  end

  @doc "Colours outside `main` the pool has at least two fixing sources for."
  def splashable(pool, main) do
    pool
    |> Enum.flat_map(&Cube.fixing/1)
    |> Enum.frequencies()
    |> Enum.filter(fn {colour, n} -> n >= 2 and colour not in main end)
    |> Enum.map(&elem(&1, 0))
  end

  @doc "A pool's two strongest colours, by summed value of its spells (gold cards split theirs)."
  def top_colours(pool, values) do
    pool
    |> Enum.reject(&Cube.land?/1)
    |> Enum.flat_map(fn %Card{} = card ->
      colours = Cube.colours(card)
      share = Map.get(values, card.name, 0.0) / max(length(colours), 1)
      Enum.map(colours, &{&1, share})
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {colour, shares} -> {colour, Enum.sum(shares)} end)
    |> Enum.sort_by(&elem(&1, 1), :desc)
    |> Enum.take(2)
    |> Enum.map(&elem(&1, 0))
  end

  # A uniform shuffle drawn from `rng`: sort by a random key each.
  defp shuffle(list, rng) do
    {keyed, rng} =
      Enum.map_reduce(list, rng, fn x, rng ->
        {r, rng} = :rand.uniform_s(rng)
        {{r, x}, rng}
      end)

    {keyed |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1)), rng}
  end
end
