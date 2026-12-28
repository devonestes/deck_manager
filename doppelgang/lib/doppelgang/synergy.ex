defmodule Doppelgang.Synergy do
  @moduledoc """
  What cards do for each other, read from their rules: tight synergy as numbers a network
  can weigh.

  Every card has a profile (`Doppelgang.Synergy.Profile`): what it causes (events, with how
  much, how often and to what) and what it wants (triggers, costs to pay, things it counts,
  conditions, targets, things done to it). A link from A to B is a cause of A meeting a want
  of B. Nothing here says what is good, and nothing knows a card by name; a card or term it
  can't read simply has no links.

    * `links/2`: how A feeds B, a number for each kind of link (`link_names/0`), then how often
      and how freely (the traits at the end)
    * `strength/2`: both directions in one number
    * `loops/1`: closed cycles of one to four cards
    * `group/1`: what a collection (a deck, a hand, a board; repeats count) holds together
    * `fit/2`: what one card adds to a collection
    * `key/2`: how much of a collection's synergy hangs on one card

  Cards may be `Doppelgang.Card`s, names, or anything with a `card` (an object on the
  battlefield). All numbers are between 0 and 3, and every list has the length of its names
  whatever it's given.

  A kind's number is the sum, over B's wants of that kind, of the best cause of A for each:
  `sureness * amount * frequency * weight`, then bent under 3. A card that is what another
  wants by being of a type only links if the want is narrower than "a creature" or "a spell"
  (an artifact for affinity, an Elf for an Elf lord): otherwise every creature would link to
  every card that mentions one. Tokens, copies and things put back count for any want.

  A loop is a round of rules that feed each other through every card in it: each rule's needs
  (the event that sets it off, the thing to sacrifice, the untap, the cast again) met by what
  another does. It is `infinite?` when nothing is missing and the mana it makes covers the mana
  it costs; otherwise `needs_mana` says what a pass costs and `missing` names the one piece it
  lacks (`:graveyard`, `:fodder`, `:recast`, `:untap`, `:comes_back`, ...). Rounds that can only
  go once a turn are left out.

  Profiles, pairs and the loops of a set of cards are worked out once and kept in an ETS table
  (`reset/0` empties it).
  """

  import Bitwise

  alias Doppelgang.Card
  alias Doppelgang.Synergy.{Filter, Profile}

  @table :doppelgang_synergy

  @kinds ~w(trigger_enters trigger_leaves trigger_cast trigger_counters trigger_cards
            trigger_graveyard trigger_life trigger_combat trigger_tap trigger_land trigger_target
            trigger_token trigger_other retriggers_self feeds_replacement cheapens pays_sacrifice
            pays_cards pays_counters pays_tap pays_mana gives_targets raises_count meets_condition
            buffs grants_wanted returns replays untaps protects copies finds fills_graveyard)a
  @traits ~w(wanted_type once each_turn repeatable free optional opposing)a
  @link_names @kinds ++ @traits
  @kind_count length(@kinds)
  @link_count length(@link_names)
  @index @link_names |> Enum.with_index() |> Map.new()
  @zero_links List.duplicate(0.0, @link_count)

  @group_head ~w(cards links density strength strength_per_card pair_1 pair_2 pair_3 hub_1 hub_2
                 hub_partners hub_share mutual no_partner payoffs enablers payoffs_unfed
                 enablers_unused loops loops_infinite loops_need_mana loops_one_short
                 loop_cards)a
  @group_names @group_head ++ @link_names

  @fit_head ~w(gives gets partners partner_share best_partner second_partner mutual loops
               loops_infinite loops_short first_enabler first_payoff payoff enabler unfed unused
               copies)a
  @fit_names @fit_head ++
               Enum.map(@link_names, &:"gives_#{&1}") ++ Enum.map(@kinds, &:"gets_#{&1}")

  @key_head ~w(lost share partners best_partner hub_rank is_hub orphans payoffs_unfed_without
               enablers_unused_without loops_broken infinite_broken loops_left copies_left)a
  @key_names @key_head ++
               Enum.map(@kinds, &:"lost_gives_#{&1}") ++ Enum.map(@kinds, &:"lost_gets_#{&1}")

  @no_head {nil, 0, 0, 0, 0, 0, 0}
  @none {[], [], 0.0, false, false}
  @max_loop_sets 60
  @max_loop_tries 400
  @max_entries 500_000
  @gone ~w(dies leaves sacrifice put_into_graveyard to_graveyard exiled returned_to_hand)a
  @loop_steps 4_000

  @gives %{
    mana: :mana,
    enters: :enters,
    token_made: :tokens,
    dies: :deaths,
    sacrifice: :deaths,
    counters_put: :counters,
    draw: :cards,
    gain_life: :life,
    lose_life: :damage,
    burn: :damage,
    mill: :mill,
    binned: :mill,
    cast: :casts,
    untap_obj: :untaps,
    energy: :energy,
    discard: :discards
  }

  @doc "The names of the numbers of `links/2`: the kinds of link, then the traits."
  def link_names, do: @link_names

  @doc "The kinds of link alone."
  def kinds, do: @kinds

  @doc "The names of the numbers of `group/1`."
  def group_names, do: @group_names

  @doc "The names of the numbers of `fit/2`."
  def fit_names, do: @fit_names

  @doc "The names of the numbers of `key/2`."
  def key_names, do: @key_names

  @doc "Forgets every profile and pair worked out so far."
  def reset do
    if :ets.whereis(@table) != :undefined, do: :ets.delete_all_objects(@table)
    :ok
  end

  @doc "A card's profile: what it causes and what it wants."
  def profile(card) do
    case head(card) do
      {nil, _, _, _, _, _, _} -> %Profile{}
      head -> profile_of(head)
    end
  end

  @doc """
  How `card_a` feeds `card_b`: a number for each of `link_names/0`. Each kind is 0..3; the
  traits say how much of it comes from A being of a type B wants, happens once, each turn or
  again and again, costs no mana, is a choice, or is about the opponent's things.
  """
  def links(card_a, card_b) do
    {ab, _, _, _, _} = pair(head(card_a), head(card_b))
    dense(ab)
  end

  @doc "How much two cards do for each other, both directions together: 0 for nothing, up to 3."
  def strength(card_a, card_b) do
    {_, _, strength, _, _} = pair(head(card_a), head(card_b))
    strength
  end

  @doc """
  The closed cycles among these cards: one to four of them that feed each other so that each
  can go again. `infinite?` when a pass pays for itself and nothing limits it; `needs_mana`
  is the mana a pass costs beyond what it makes; `gives` what a pass makes happen (`:mana`
  only if it makes more than it costs); `missing` what a pass uses up and doesn't give back
  (at most one thing: cycles short of more aren't listed).
  """
  def loops(cards) do
    cards
    |> Enum.map(&head/1)
    |> Enum.reject(&(elem(&1, 0) == nil))
    |> Enum.uniq_by(&elem(&1, 1))
    |> found_loops()
    |> Enum.map(&Map.drop(&1, [:ids, :blemished]))
  end

  @doc "What a collection of cards holds together: a number for each of `group_names/0`."
  def group(cards) do
    heads = cards |> Enum.map(&head/1) |> List.to_tuple()
    n = tuple_size(heads)
    a = analyse(heads)
    loops = found_loops(distinct(heads))
    {first, second, third} = top3(a.pairs)
    hubs = a.hub |> Tuple.to_list() |> Enum.sort(:desc)
    hub = Enum.at(hubs, 0, 0.0)
    best = index_of_max(a.hub)
    cards_in = max(n, 1)
    payoffs = count(heads, &payoff?/1)
    enablers = count(heads, &enabler?/1)
    in_loops = loops |> Enum.flat_map(& &1.ids) |> MapSet.new()

    [
      lg(n),
      lg(a.links),
      3.0 * a.linked / max(div(n * (n - 1), 2), 1),
      lg(a.total),
      min(3.0, 2 * a.total / cards_in),
      first,
      second,
      third,
      soft(hub, 6.0),
      soft(Enum.at(hubs, 1, 0.0), 6.0),
      if(best, do: lg(elem(a.partners, best)), else: 0.0),
      if(a.total > 0, do: min(3.0, 3.0 * hub / (2 * a.total)), else: 0.0),
      lg(a.mutual),
      3.0 * count_index(n, &(elem(a.partners, &1) == 0)) / cards_in,
      3.0 * payoffs / cards_in,
      3.0 * enablers / cards_in,
      3.0 * count_index(n, &(payoff?(elem(heads, &1)) and elem(a.in_n, &1) == 0)) / cards_in,
      3.0 * count_index(n, &(enabler?(elem(heads, &1)) and elem(a.out_n, &1) == 0)) / cards_in,
      lg(length(loops)),
      cap(Enum.count(loops, & &1.infinite?)),
      cap(Enum.count(loops, &(not &1.infinite? and &1.missing == []))),
      cap(Enum.count(loops, &(&1.missing != []))),
      3.0 * count(heads, &MapSet.member?(in_loops, elem(&1, 1))) / cards_in
      | a.by_kind |> Tuple.to_list() |> Enum.map(&lg/1)
    ]
  end

  @doc """
  What `card` adds to a collection: a number for each of `fit_names/0`. The collection is
  taken as it is, without the card (a copy of it there is another copy).
  """
  def fit(card, cards) do
    x = head(card)
    others = Enum.map(cards, &head/1)
    n = length(others)

    start = %{
      gives: :erlang.make_tuple(@link_count, 0.0),
      gets: :erlang.make_tuple(@kind_count, 0.0),
      out: 0.0,
      in: 0.0,
      partners: 0,
      mutual: 0,
      best: 0.0,
      second: 0.0,
      fed: [],
      feeders: [],
      loop_in?: false,
      loop_out?: false,
      copies: 0
    }

    acc =
      Enum.reduce(others, start, fn y, acc ->
        acc = if elem(y, 1) == elem(x, 1), do: %{acc | copies: acc.copies + 1}, else: acc

        case pair(x, y) do
          {[], [], _, false, false} ->
            acc

          {xy, yx, s, loop_xy, loop_yx} ->
            {best, second} = top2(acc.best, acc.second, s)

            %{
              acc
              | gives: add_sparse(acc.gives, xy, @link_count),
                gets: add_sparse(acc.gets, yx, @kind_count),
                out: acc.out + total(xy),
                in: acc.in + total(yx),
                partners: acc.partners + if(s > 0, do: 1, else: 0),
                mutual: acc.mutual + if(xy != [] and yx != [], do: 1, else: 0),
                best: best,
                second: second,
                fed: if(xy != [], do: [y | acc.fed], else: acc.fed),
                feeders: if(yx != [], do: [y | acc.feeders], else: acc.feeders),
                loop_in?: acc.loop_in? or loop_yx,
                loop_out?: acc.loop_out? or loop_xy
            }
        end
      end)

    loops =
      if (acc.loop_in? and acc.loop_out?) or self_loop?(x),
        do: loops_through(x, others),
        else: []

    first_enabler =
      Enum.count(Enum.uniq(acc.fed), &(payoff?(&1) and not fed_by_other?(&1, others)))

    first_payoff =
      Enum.count(Enum.uniq(acc.feeders), &(enabler?(&1) and not feeds_other?(&1, others)))

    [
      soft(acc.out, 6.0),
      soft(acc.in, 6.0),
      lg(acc.partners),
      3.0 * acc.partners / max(n, 1),
      acc.best,
      acc.second,
      lg(acc.mutual),
      cap(length(loops)),
      cap(Enum.count(loops, & &1.infinite?)),
      cap(Enum.count(loops, &(not &1.infinite?))),
      lg(first_enabler),
      lg(first_payoff),
      flag(payoff?(x)),
      flag(enabler?(x)),
      flag(payoff?(x) and acc.in == 0.0),
      flag(enabler?(x) and acc.out == 0.0),
      lg(acc.copies)
      | squash(acc.gives, squash(acc.gets, []))
    ]
  end

  @doc """
  How much of a collection's synergy hangs on `card`: a number for each of `key_names/0`.
  The card is taken as one of the collection (if it isn't there it's added): what goes
  with it is what removing it, or protecting it, is about.
  """
  def key(card, cards) do
    x = head(card)
    heads = Enum.map(cards, &head/1)
    at = Enum.find_index(heads, &(elem(&1, 1) == elem(x, 1)))
    {heads, at} = if at, do: {heads, at}, else: {[x | heads], 0}
    heads = List.to_tuple(heads)
    n = tuple_size(heads)
    a = analyse(heads)

    {gives, gets, orphans, unfed, unused, best} =
      Enum.reduce(a.pairs, {[], [], 0, 0, 0, 0.0}, fn
        {i, j, ij, ji, s, _, _}, {gives, gets, orphans, unfed, unused, best}
        when i == at or j == at ->
          {other, xo, ox} = if i == at, do: {j, ij, ji}, else: {i, ji, ij}

          {
            [xo | gives],
            [ox | gets],
            orphans + if(elem(a.partners, other) == 1, do: 1, else: 0),
            unfed + if(xo != [] and elem(a.in_n, other) == 1, do: 1, else: 0),
            unused + if(ox != [] and elem(a.out_n, other) == 1, do: 1, else: 0),
            max(best, s)
          }

        _, acc ->
          acc
      end)

    mine = elem(a.hub, at)
    top = a.hub |> Tuple.to_list() |> Enum.max(fn -> 0.0 end)
    loops = found_loops(distinct(heads))
    {through, beside} = Enum.split_with(loops, &(elem(x, 1) in &1.ids))
    zero = :erlang.make_tuple(@kind_count, 0.0)
    given = Enum.reduce(gives, zero, &add_sparse(&2, &1, @kind_count))
    got = Enum.reduce(gets, zero, &add_sparse(&2, &1, @kind_count))

    [
      soft(mine, 6.0),
      if(a.total > 0, do: min(3.0, 3.0 * mine / a.total), else: 0.0),
      lg(elem(a.partners, at)),
      best,
      if(top > 0, do: min(3.0, 3.0 * mine / top), else: 0.0),
      flag(mine > 0 and mine >= top),
      lg(orphans),
      lg(unfed),
      lg(unused),
      cap(length(through)),
      cap(Enum.count(through, & &1.infinite?)),
      cap(length(beside)),
      lg(count_index(n, &(&1 != at and elem(elem(heads, &1), 1) == elem(x, 1))))
      | squash(given, squash(got, []))
    ]
  end

  ## Collections

  # Every pair of a collection: who links to whom, how strongly and by which kinds.
  defp analyse(heads) do
    n = tuple_size(heads)
    zeros = :erlang.make_tuple(n, 0)

    start = %{
      pairs: [],
      links: 0,
      linked: 0,
      mutual: 0,
      total: 0.0,
      hub: :erlang.make_tuple(n, 0.0),
      partners: zeros,
      in_n: zeros,
      out_n: zeros,
      by_kind: :erlang.make_tuple(@link_count, 0.0)
    }

    for i <- 0..(n - 2)//1, j <- (i + 1)..(n - 1)//1, reduce: start do
      acc ->
        case pair(elem(heads, i), elem(heads, j)) do
          {[], [], _, false, false} ->
            acc

          {[], [], _, loop_ij, loop_ji} ->
            %{acc | pairs: [{i, j, [], [], 0.0, loop_ij, loop_ji} | acc.pairs]}

          {ij, ji, s, loop_ij, loop_ji} ->
            there = fn sparse -> if sparse == [], do: 0, else: 1 end

            %{
              acc
              | pairs: [{i, j, ij, ji, s, loop_ij, loop_ji} | acc.pairs],
                links: acc.links + there.(ij) + there.(ji),
                linked: acc.linked + 1,
                mutual: acc.mutual + there.(ij) * there.(ji),
                total: acc.total + s,
                hub: acc.hub |> bump(i, s) |> bump(j, s),
                partners: acc.partners |> bump(i, 1) |> bump(j, 1),
                out_n: acc.out_n |> bump(i, there.(ij)) |> bump(j, there.(ji)),
                in_n: acc.in_n |> bump(j, there.(ij)) |> bump(i, there.(ji)),
                by_kind: acc.by_kind |> add_sparse(ij, @link_count) |> add_sparse(ji, @link_count)
            }
        end
    end
  end

  defp bump(tuple, i, by), do: put_elem(tuple, i, elem(tuple, i) + by)

  defp add_sparse(tuple, sparse, size) do
    Enum.reduce(sparse, tuple, fn {i, v}, t -> if i < size, do: bump(t, i, v), else: t end)
  end

  defp total(sparse) do
    Enum.reduce(sparse, 0.0, fn {i, v}, sum -> if i < @kind_count, do: sum + v, else: sum end)
  end

  defp squash(tuple, tail),
    do: tuple |> Tuple.to_list() |> Enum.reduce([], &[soft(&1, 4.0) | &2]) |> Enum.reverse(tail)

  defp top3(pairs) do
    Enum.reduce(pairs, {0.0, 0.0, 0.0}, fn {_, _, _, _, s, _, _}, {a, b, c} ->
      cond do
        s > a -> {s, a, b}
        s > b -> {a, s, b}
        s > c -> {a, b, s}
        true -> {a, b, c}
      end
    end)
  end

  defp top2(a, b, s) do
    cond do
      s > a -> {s, a}
      s > b -> {a, s}
      true -> {a, b}
    end
  end

  defp index_of_max(tuple) do
    tuple
    |> Tuple.to_list()
    |> Enum.with_index()
    |> Enum.max_by(&elem(&1, 0), fn -> nil end)
    |> case do
      {score, i} when score > 0 -> i
      _ -> nil
    end
  end

  defp count(heads, fun) when is_tuple(heads), do: heads |> Tuple.to_list() |> Enum.count(fun)
  defp count_index(n, fun), do: Enum.count(0..(n - 1)//1, fun)

  defp distinct(heads) do
    heads
    |> Tuple.to_list()
    |> Enum.reject(&(elem(&1, 0) == nil))
    |> Enum.uniq_by(&elem(&1, 1))
  end

  defp fed_by_other?(y, others),
    do: Enum.any?(others, &(elem(&1, 1) != elem(y, 1) and elem(pair(&1, y), 0) != []))

  defp feeds_other?(y, others),
    do: Enum.any?(others, &(elem(&1, 1) != elem(y, 1) and elem(pair(y, &1), 0) != []))

  defp payoff?(head), do: band(elem(head, 6), 1) != 0
  defp enabler?(head), do: band(elem(head, 6), 2) != 0
  defp self_loop?(head), do: band(elem(head, 6), 4) != 0

  defp lg(x) when x <= 0, do: 0.0
  defp lg(x), do: min(3.0, :math.log2(1 + x) / 2.5)
  defp soft(x, _scale) when x <= 0, do: 0.0
  defp soft(x, scale), do: 3.0 * :math.tanh(x / scale)
  defp cap(n), do: min(3.0, n * 1.0)
  defp flag(true), do: 1.0
  defp flag(_), do: 0.0

  defp dense([]), do: @zero_links

  defp dense(sparse) do
    sparse
    |> Enum.reduce(:erlang.make_tuple(@link_count, 0.0), fn {i, v}, t -> put_elem(t, i, v) end)
    |> Tuple.to_list()
  end

  ## Loops

  defp loops_through(x, others) do
    [x | others]
    |> Enum.reject(&(elem(&1, 0) == nil))
    |> Enum.uniq_by(&elem(&1, 1))
    |> found_loops()
    |> Enum.filter(&(elem(x, 1) in &1.ids))
  end

  # The loops among distinct cards: every set of up to four that some cycle of "one feeds a
  # need of the next" runs through, and the unions of such sets that share a card (a spell,
  # what brings it back and what pays for it are two cycles through the spell).
  # The loops among these cards, kept for the next time the same cards are asked about.
  defp found_loops(heads) do
    key = {:loops, heads |> Enum.map(&elem(&1, 1)) |> Enum.sort()}

    case :ets.lookup(table(), key) do
      [{_, loops}] ->
        loops

      [] ->
        loops = search_loops(heads)
        if :ets.info(@table, :size) < @max_entries, do: :ets.insert(@table, {key, loops})
        loops
    end
  end

  # Not all cycles of many cards can be walked, so where the search begins decides which are found: the cards are numbered
  # here by their names, and not by the order in which they happened to be met (`learn/2`), which no two runs share.
  defp search_loops(heads) do
    by_id =
      heads |> Enum.sort_by(&elem(&1, 0)) |> Enum.with_index() |> Map.new(fn {h, i} -> {i, h} end)

    ids = 0..(map_size(by_id) - 1)//1

    edges =
      for a <- ids, b <- ids, a < b, reduce: %{} do
        edges ->
          case pair(by_id[a], by_id[b]) do
            {_, _, _, false, false} ->
              edges

            {_, _, _, ab, ba} ->
              edges = if ab, do: Map.update(edges, a, [b], &[b | &1]), else: edges
              if ba, do: Map.update(edges, b, [a], &[a | &1]), else: edges
          end
      end

    singles = for id <- ids, self_loop?(by_id[id]), do: [id]
    edges = trim(edges)

    # Short cycles first, each length with its own budget of steps: among many cards the long
    # ones can't all be walked, and the short ones mustn't be lost for that.
    cycles =
      for longest <- 2..4,
          budget = :counters.new(1, []),
          start <- edges |> Map.keys() |> Enum.sort(),
          cycle <- cycles_from(edges, start, start, [start], longest, budget),
          uniq: true,
          do: Enum.sort(cycle)

    found =
      (singles ++ cycles)
      |> Enum.take(@max_loop_tries)
      |> Enum.map(&loop_of(&1, by_id))
      # One card that would loop if only something else did its part is no loop to speak of.
      |> Enum.reject(&(&1 == nil or (&1.missing != [] and length(&1.ids) == 1)))
      |> Enum.sort_by(&badness/1)
      |> Enum.take(@max_loop_sets)

    # A loop and a cycle that share a card may make a better loop together: one pays for the
    # other.
    seen = MapSet.new(found, & &1.ids)

    unions =
      for a <- found,
          b <- Enum.take(cycles, @max_loop_tries),
          a.ids != b,
          a.ids -- b != a.ids,
          union = Enum.uniq(a.ids ++ b) |> Enum.sort(),
          length(union) <= 4,
          not MapSet.member?(seen, union),
          uniq: true,
          do: union

    joined = for union <- unions, loop = loop_of(union, by_id), loop != nil, do: loop

    results = found ++ Enum.take(joined, @max_loop_sets)

    results
    |> Enum.sort_by(&badness/1)
    |> Enum.filter(fn loop ->
      length(loop.missing) <= 1 and
        not Enum.any?(results, fn other ->
          other != loop and other.ids -- loop.ids == [] and length(other.ids) < length(loop.ids) and
            (other.infinite? or
               (not loop.infinite? and other.needs_mana <= loop.needs_mana and
                  length(other.missing) <= length(loop.missing)))
        end)
    end)
    |> Enum.map(fn loop -> %{loop | ids: Enum.map(loop.ids, &elem(by_id[&1], 1))} end)
  end

  # A card nothing feeds, or that feeds nothing, is on no cycle; nor is one left so by that.
  defp trim(edges) do
    fed = edges |> Map.values() |> List.flatten() |> MapSet.new()

    kept =
      for {from, tos} <- edges,
          MapSet.member?(fed, from),
          tos = Enum.filter(tos, &Map.has_key?(edges, &1)),
          tos != [],
          into: %{},
          do: {from, tos}

    if kept == edges, do: edges, else: trim(kept)
  end

  # Simple cycles through `start` whose other cards all have greater ids (so each is found
  # once), as far as the budget of steps goes: a whole cube's cards have more than can be walked.
  defp cycles_from(edges, start, at, path, left, budget) do
    :counters.add(budget, 1, 1)

    if :counters.get(budget, 1) > @loop_steps do
      []
    else
      Enum.flat_map(Map.get(edges, at, []), fn next ->
        cond do
          next == start and length(path) > 1 -> [path]
          next <= start or next in path or left == 1 -> []
          true -> cycles_from(edges, start, next, [next | path], left - 1, budget)
        end
      end)
    end
  end

  # `ids` are the search's own numbers; what is kept is kept by the cards'.
  defp loop_of(ids, by_id) do
    heads = Enum.map(ids, &Map.fetch!(by_id, &1))
    known = Enum.map(heads, &elem(&1, 1))
    key = {:loop, known}

    loop =
      case :ets.lookup(table(), key) do
        [{_, loop}] ->
          loop

        [] ->
          loop = heads |> Enum.map(&profile_of/1) |> loop_among(known)
          :ets.insert(@table, {key, loop})
          loop
      end

    loop && %{loop | ids: ids}
  end

  # The cycle these cards' units make, if one runs through them all: the units that feed each
  # other round (a strongly connected part of "a cause of one meets a need of another").
  defp loop_among(profiles, ids) do
    units =
      for {p, c} <- Enum.with_index(profiles),
          {unit, u} <- Enum.with_index(Tuple.to_list(p.units)),
          do: {{c, u}, unit, p}

    all_causes = for p <- profiles, {_, list} <- p.causes, cause <- list, do: cause
    here = %{ev: :enters, f: :self, who: :you, ck: nil, kws: nil}

    # A permanent that comes back wasn't cast, unless casting it again is how it comes back.
    recast? = fn p ->
      Enum.any?(all_causes, &(&1.tag == :recast and sure(&1, here, p.attrs, false, true) > 0))
    end

    causes =
      for {p, c} <- Enum.with_index(profiles),
          tuple_size(p.units) > 0,
          cast = {match?(%{kind: :arrive}, elem(p.units, 0)) and not recast?.(p)},
          {_, list} <- p.causes,
          cause <- list,
          not (elem(cast, 0) and cause.u == 0 and
                 (cause.ev == :cast or cause.ev in @gone or match?({:fit, _}, cause.obj))),
          reduce: %{} do
        acc -> Map.update(acc, {c, cause.u}, [cause], &[cause | &1])
      end

    # What a "sacrifice a creature" cost is given to sacrifice here: what dies of it is that.
    supplied =
      for {{c, _} = id, unit, p} <- units,
          {:any, [%{kind: :pays_sacrifice} | _]} = need <- unit.needs,
          objs =
            for(
              {{from, _}, list} <- causes,
              cause <- list,
              meets_need?([cause], need, p.attrs, from == c),
              do: cause.obj
            ),
          objs != [],
          into: %{},
          do: {id, lasting(objs)}

    as_given = fn from, cause, need ->
      with objs when objs != nil <- supplied[from],
           true <- cause.ev in @gone,
           {:fit, _} <- cause.obj,
           {:any, [%{f: f} | _]} when is_list(f) <- need do
        Enum.map(objs, &%{cause | obj: given(&1, cause.obj)})
      else
        _ -> [cause]
      end
    end

    feeds? = fn {from, _}, {to, unit, p} ->
      mine = Map.get(causes, from, [])
      same? = elem(from, 0) == elem(to, 0)

      (unit.mana > 0 and Enum.any?(mine, &(&1.ev == :mana))) or
        Enum.any?(unit.needs, fn need ->
          mine |> Enum.flat_map(&as_given.(from, &1, need)) |> meets_need?(need, p.attrs, same?)
        end)
    end

    reach =
      for {from, _, _} = a <- units, into: %{} do
        {from, for({to, _, _} = b <- units, feeds?.({from, a}, b), do: to)}
      end

    all = Enum.map(units, fn {id, _, _} -> id end)

    # What can be done only once a turn isn't a piece short of a loop: it's no loop.
    case best_part(all, reach, length(profiles), &weigh(&1, units, causes, profiles, ids)) do
      %{missing: missing} = loop ->
        if Enum.any?(missing, &(&1 in [:once_each_turn, :one_at_a_time, :used_up])),
          do: nil,
          else: loop

      nil ->
        nil
    end
  end

  # The units that feed each other round, through every card; then without any unit that costs
  # mana, is limited or lacks something, if the round still closes and is better for it (an
  # ability that could join in for mana isn't part of a round that runs without it).
  defp best_part(allowed, reach, cards, weigh) do
    case round_through(allowed, reach, cards) do
      nil ->
        nil

      part ->
        loop = weigh.(part)

        if loop.infinite? do
          loop
        else
          part
          |> Enum.filter(&(&1 in loop.blemished))
          |> Enum.map(&best_part(part -- [&1], reach, cards, weigh))
          |> Enum.reject(&is_nil/1)
          |> Enum.min_by(&badness/1, fn -> nil end)
          |> case do
            nil -> loop
            other -> if badness(other) < badness(loop), do: other, else: loop
          end
        end
    end
  end

  defp badness(loop), do: {not loop.infinite?, length(loop.missing), loop.needs_mana}

  defp round_through(allowed, reach, cards) do
    within =
      Map.new(allowed, fn id -> {id, Enum.filter(Map.get(reach, id, []), &(&1 in allowed))} end)

    closure = close(within)

    allowed
    |> Enum.filter(&(&1 in Map.get(closure, &1, [])))
    |> Enum.map(fn id ->
      Enum.filter(Map.get(closure, id, []), &(id in Map.get(closure, &1, []))) |> Enum.sort()
    end)
    |> Enum.uniq()
    |> Enum.filter(fn part ->
      part |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> length() == cards
    end)
    |> Enum.max_by(&length/1, fn -> nil end)
  end

  # A card that arrived is there to sacrifice once; what keeps coming is what a loop runs on.
  defp lasting(objs) do
    case Enum.reject(objs, &match?({:is, _, :intrinsic}, &1)) do
      [] -> objs
      kept -> kept
    end
  end

  defp given({:is, attrs, _}, _), do: {:is, attrs, :made}

  defp given({:fit, narrower}, {:fit, filter}),
    do: if(Filter.compat(narrower, filter) > 0, do: {:fit, narrower}, else: {:fit, filter})

  defp given(_, obj), do: obj

  defp close(reach) do
    next =
      Map.new(reach, fn {from, tos} ->
        {from, Enum.uniq(tos ++ Enum.flat_map(tos, &Map.get(reach, &1, [])))}
      end)

    if next == reach, do: reach, else: close(next)
  end

  defp weigh(part, units, causes, profiles, ids) do
    in_part = for {id, unit, p} <- units, id in part, do: {id, unit, p}
    made = for {id, _, _} <- in_part, cause <- Map.get(causes, id, []), do: {id, cause}

    lacking =
      for {{c, _} = id, unit, p} <- in_part,
          need <- unit.needs,
          not Enum.any?(made, fn {{from, _}, cause} ->
            meets_need?([cause], need, p.attrs, from == c)
          end),
          do: {id, need_name(need)}

    # A card whose part is to die or leave has to come back for the next pass.
    stays_gone =
      for {{c, _} = id, unit, p} <- in_part,
          {:any, [%{ev: ev, f: :self} | _]} <- unit.needs,
          ev in @gone,
          back = {:any, [%{ev: :enters, f: :self, who: :you, ck: nil, kws: nil}]},
          not Enum.any?(made, fn {{from, u}, cause} ->
            {from, u} != {c, 0} and meets_need?([cause], back, p.attrs, from == c)
          end),
          uniq: true,
          do: {id, :comes_back}

    lacking = lacking ++ stays_gone
    missing = lacking |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

    blemished =
      Enum.map(lacking, &elem(&1, 0)) ++
        for({id, unit, _} <- in_part, unit.mana > 0 or unit.limited, do: id)

    limited =
      if Enum.any?(in_part, fn {_, unit, _} -> unit.limited end), do: [:once_each_turn], else: []

    short = if crowded?(in_part, made), do: [:one_at_a_time], else: []
    # A card that comes back only by being cast again costs its mana each time.
    recast =
      for {{c, _}, unit, p} <- in_part,
          {:any, [%{ev: :enters, f: :self} | _]} = need <- unit.needs,
          unit.kind != :spell,
          coming =
            Enum.filter(made, fn {{from, _}, cause} ->
              meets_need?([cause], need, p.attrs, from == c)
            end),
          coming != [],
          Enum.all?(coming, fn {_, cause} -> cause.tag == :recast end),
          uniq: true,
          do: {c, p.attrs.mv}

    needed =
      (in_part |> Enum.map(fn {_, unit, _} -> unit.mana end) |> Enum.sum()) +
        (recast |> Enum.map(&elem(&1, 1)) |> Enum.sum())

    mana =
      made
      |> Enum.filter(fn {_, cause} -> cause.ev == :mana end)
      |> Enum.group_by(&elem(&1, 0), fn {_, cause} -> cause.n end)
      |> Enum.map(fn {_, amounts} -> Enum.max(amounts) end)
      |> Enum.sum()

    spells = for {id, %{kind: :spell}, _} <- in_part, do: id

    missing = missing ++ limited ++ short

    gives =
      made
      |> Enum.reject(fn {id, cause} ->
        cause.tag == :cheaper or (cause.ev == :cast and id not in spells) or
          (cause.ev == :untap_obj and not match?({:fit, _}, cause.obj))
      end)
      |> Enum.map(fn {_, cause} -> Map.get(@gives, cause.ev) end)
      |> Enum.reject(&(&1 == nil or (&1 == :mana and mana <= needed)))
      |> Enum.uniq()
      |> Enum.sort()

    %{
      ids: ids,
      cards: Enum.map(profiles, & &1.name),
      infinite?: missing == [] and mana >= needed,
      needs_mana: max(0, needed - mana),
      gives: gives,
      missing: missing,
      blemished: blemished
    }
  end

  # More cards needing a thing done to them each pass than the one effect that does it reaches:
  # a spell that blinks one creature can't bring back the wizard and untap the elf as well.
  defp crowded?(in_part, made) do
    wanting =
      for {{c, _}, unit, p} <- in_part,
          {:any, [%{ev: ev, f: :self} | _]} = need <- unit.needs,
          ev in [:enters, :untap_obj, :return_obj],
          givers =
            for(
              {{from, _} = id, cause} <- made,
              from != c,
              meets_need?([cause], need, p.attrs, false),
              uniq: true,
              do: {id, if(cause.freq in [:repeat_mana, :repeat_free], do: 99, else: cause.n)}
            ),
          match?([_], Enum.uniq_by(givers, &elem(&1, 0))),
          uniq: true,
          do: {c, givers |> Enum.max_by(&elem(&1, 1))}

    wanting
    |> Enum.group_by(fn {_, {id, _}} -> id end, fn {c, {_, n}} -> {c, n} end)
    |> Enum.any?(fn {_, cards} ->
      reach = cards |> Enum.map(&elem(&1, 1)) |> Enum.max()
      cards |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> length() > max(reach, 1)
    end)
  end

  defp need_name(:never), do: :used_up
  defp need_name({:any, [%{ev: :untap_obj} | _]}), do: :untap

  defp need_name({:any, [%{kind: kind} | _]}) when kind in [:pays_sacrifice, :pays_tap],
    do: :fodder

  defp need_name({:any, [%{ev: :counters_put} | _]}), do: :counters
  defp need_name({:any, [%{ev: :counters_removed} | _]}), do: :counter_removed
  defp need_name({:any, [%{ev: :return_obj} | _]}), do: :recast
  defp need_name({:any, [%{ev: :gy_card} | _]}), do: :graveyard
  defp need_name({:any, [%{ev: :gain_life} | _]}), do: :life
  defp need_name({:any, [%{ev: :draw} | _]}), do: :cards

  defp need_name({:any, [%{ev: ev} | _]}) when ev in [:put_into_graveyard, :binned],
    do: :graveyard

  defp need_name({:any, [%{ev: ev, f: :self} | _]}) when ev == :enters, do: :reenter
  defp need_name(_), do: :trigger

  defp meets_need?(_causes, :never, _attrs, _same?), do: false

  defp meets_need?(causes, {:any, wants}, attrs, same?) do
    Enum.any?(wants, fn want ->
      Enum.any?(causes, fn cause ->
        # What a card does to "target creature" doesn't count as done to itself in a loop.
        cause.ev == want.ev and cause.tag not in [:cheaper, :from_hand] and
          not (same? and want.f == :self and match?({:fit, _}, cause.obj)) and
          sure(cause, want, attrs, same?, true) >= 0.5
      end)
    end)
  end

  defp meets_need?(_, _, _, _), do: false

  ## Pairs

  # `{a_to_b, b_to_a, strength, a_feeds_a_need_of_b, b_feeds_a_need_of_a}`, the links as
  # `[{index, number}]`.
  defp pair({_, ia, ca, ina, wa, swa, _} = a, {_, ib, cb, inb, wb, swb, _} = b) do
    if band(ca, wb) == 0 and band(cb, wa) == 0 and band(ina, swb) == 0 and band(inb, swa) == 0 do
      @none
    else
      forward? = ia <= ib
      key = if forward?, do: ia * 1_048_576 + ib, else: ib * 1_048_576 + ia

      stored =
        case :ets.lookup(table(), key) do
          [{_, stored}] ->
            stored

          [] ->
            {lo, hi} = if forward?, do: {a, b}, else: {b, a}
            stored = between(profile_of(lo), profile_of(hi))
            :ets.insert(@table, {key, stored})
            stored
        end

      if forward? do
        stored
      else
        {lo_hi, hi_lo, strength, loop_lo_hi, loop_hi_lo} = stored
        {hi_lo, lo_hi, strength, loop_hi_lo, loop_lo_hi}
      end
    end
  end

  defp between(pa, pb) do
    {ab, echo_ba, loop_ab} = feed(pa, pb)
    {ba, echo_ab, loop_ba} = feed(pb, pa)
    ab = sparse(Map.merge(ab, echo_ab, fn _, x, y -> x + y end))
    ba = sparse(Map.merge(ba, echo_ba, fn _, x, y -> x + y end))
    strength = soft(total(ab) + total(ba), 4.0)
    {ab, ba, strength, loop_ab, loop_ba}
  end

  defp sparse(sums) do
    sums
    |> Enum.map(fn {name, sum} -> {Map.fetch!(@index, name), soft(sum, 3.0)} end)
    |> Enum.filter(fn {_, v} -> v > 0.0 end)
    |> Enum.sort()
  end

  # How A feeds B: for each want of B, the best of A's causes. Also what that gives back to A
  # (a lord's creatures give it bodies, and it buffs them), and whether A feeds a need of B.
  defp feed(pa, pb) do
    {sums, echo} =
      Enum.reduce(pb.wants, {%{}, %{}}, fn want, {sums, echo} = acc ->
        {value, cause} =
          pa.causes
          |> Map.get(want.ev, [])
          |> Enum.reduce({0.0, nil}, fn cause, {best, _} = was ->
            value =
              sure(cause, want, pb.attrs, false, false) * amount(cause.n) * often(cause.freq) *
                origin(cause.obj)

            if value > best, do: {value, cause}, else: was
          end)

        if cause == nil do
          acc
        else
          value = value * want.w
          kind = if cause.tag == :cheaper, do: :cheapens, else: want.kind
          sums = sums |> plus(kind, value) |> traits(cause, want, value)
          echo = if want.echo, do: plus(echo, want.echo, value / 2), else: echo
          {sums, echo}
        end
      end)

    made = pa.causes |> Map.values() |> List.flatten()

    loop? =
      pb.units
      |> Tuple.to_list()
      |> Enum.any?(fn unit ->
        (unit.mana > 0 and Map.has_key?(pa.causes, :mana)) or
          Enum.any?(unit.needs, &meets_need?(made, &1, pb.attrs, false))
      end)

    {sums, echo, loop?}
  end

  # Being of a type that's wanted is less than making what's wanted.
  defp origin({:is, _, :intrinsic}), do: 0.5
  defp origin(_), do: 1.0

  defp plus(sums, name, value), do: Map.update(sums, name, value, &(&1 + value))

  defp traits(sums, cause, want, value) do
    sums =
      case cause.freq do
        :once -> plus(sums, :once, value)
        :each_turn -> plus(sums, :each_turn, value)
        _ -> plus(sums, :repeatable, value)
      end

    sums =
      if match?({:is, _, :intrinsic}, cause.obj), do: plus(sums, :wanted_type, value), else: sums

    sums = if cause.mana == 0 and cause.freq != :once, do: plus(sums, :free, value), else: sums
    sums = if cause.opt, do: plus(sums, :optional, value), else: sums
    if cause.who == :opp or want.who == :opponent, do: plus(sums, :opposing, value), else: sums
  end

  defp amount(n) when n <= 1, do: 1.0 * max(n, 0.5)
  defp amount(n), do: min(2.0, 1.0 + 0.5 * :math.log2(n))

  defp often(:once), do: 1.0
  defp often(:each_turn), do: 1.5
  defp often(:reactive), do: 1.6
  defp often(:repeat_mana), do: 1.8
  defp often(:repeat_free), do: 2.0
  defp often(_), do: 1.0

  # How surely a cause meets a want: 0.0 to 1.0. `attrs` are those of the card that wants;
  # `same?` when cause and want are of the one card on the battlefield; `again?` in a loop,
  # where the card arriving once more counts like anything else that arrives.
  defp sure(cause, want, attrs, same?, again?) do
    with side when side > 0.0 <- side(cause.who, want.who),
         true <- want.ck == nil or cause.ck == :any or cause.ck == want.ck,
         true <-
           want.kws == nil or (is_list(cause.kws) and Enum.any?(cause.kws, &(&1 in want.kws))),
         fit when fit > 0.0 <- object(cause.obj, want.f, attrs, same?, again?) do
      side * fit
    else
      _ -> 0.0
    end
  end

  defp side(_, :any), do: 1.0
  defp side(:opp, :you), do: 0.0
  defp side(:any, :you), do: 0.7
  defp side(_, :you), do: 1.0
  defp side(:you, :opponent), do: 0.0
  defp side(_, :opponent), do: 1.0
  defp side(_, _), do: 1.0

  defp object({:fit, given}, :self, attrs, same?, _again?) do
    if (same? and Filter.another?(given)) or attrs == nil or not Filter.fits?(attrs, given),
      do: 0.0,
      else: 1.0
  end

  defp object({:is, _, :self}, :self, _attrs, same?, _again?), do: if(same?, do: 1.0, else: 0.0)
  defp object(nil, :self, _attrs, _same?, _again?), do: 1.0
  defp object(_, :self, _attrs, _same?, _again?), do: 0.0

  defp object({:is, _, :intrinsic}, nil, _attrs, _same?, again?),
    do: if(again?, do: 1.0, else: 0.0)

  defp object(_, nil, _attrs, _same?, _again?), do: 1.0
  defp object(nil, _filter, _attrs, _same?, _again?), do: 0.0

  defp object({:is, is, origin}, filter, _attrs, same?, again?) do
    cond do
      origin == :intrinsic and not again? and Filter.fits?(Filter.plain(is), filter) -> 0.0
      origin != :made and same? and Filter.another?(filter) -> 0.0
      Filter.fits?(is, filter) -> 1.0
      true -> 0.0
    end
  end

  defp object({:fit, given}, filter, _attrs, _same?, _again?), do: Filter.compat(given, filter)
  defp object(_, _, _, _, _), do: 0.0

  ## Profiles, kept

  # `{name, id, causes, causes by being, wants, narrow wants, flags}`: all `pair/2` needs to
  # know that two cards have nothing for each other.
  defp head(%Card{name: name} = card) when is_binary(name), do: head(name, card)
  defp head(name) when is_binary(name), do: head(name, nil)
  defp head(%{card: %Card{} = card}), do: head(card)
  defp head(_), do: @no_head

  defp head(name, card) do
    case :ets.lookup(table(), name) do
      [head] -> head
      [] -> learn(name, card)
    end
  end

  defp learn(name, card) do
    case card || known(name) do
      nil ->
        @no_head

      card ->
        profile = Profile.build(card)
        id = :ets.update_counter(@table, :next_id, 1, {:next_id, 0})
        :ets.insert(@table, {{:profile, id}, profile})

        alone =
          case loop_among([profile], [id]) do
            %{missing: missing} when length(missing) <= 1 -> 4
            _ -> 0
          end

        flags = if(profile.payoff?, do: 1, else: 0) + if(profile.enabler?, do: 2, else: 0) + alone
        head = {name, id, profile.cmask, profile.imask, profile.wmask, profile.swmask, flags}

        if :ets.insert_new(@table, head) do
          head
        else
          [head] = :ets.lookup(@table, name)
          head
        end
    end
  rescue
    _ -> @no_head
  end

  defp known(name) do
    Card.get_any(name)
  rescue
    _ -> nil
  end

  defp profile_of({_, id, _, _, _, _, _}) do
    case :ets.lookup(table(), {:profile, id}) do
      [{_, profile}] -> profile
      [] -> %Profile{}
    end
  end

  defp table do
    if :ets.whereis(@table) == :undefined, do: start_table()
    @table
  end

  # The table needs an owner that outlives whoever asks first (a game, a test): a process of
  # its own, the one that gets the name.
  defp start_table do
    spawn(fn ->
      if claim_name() do
        :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
        Process.sleep(:infinity)
      end
    end)

    wait_table(200)
  end

  defp claim_name do
    Process.register(self(), __MODULE__)
  rescue
    ArgumentError -> false
  end

  defp wait_table(0), do: :ok

  defp wait_table(tries) do
    if :ets.whereis(@table) == :undefined do
      Process.sleep(1)
      wait_table(tries - 1)
    end
  end
end
