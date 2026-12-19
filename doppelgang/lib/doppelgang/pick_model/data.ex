defmodule Doppelgang.PickModel.Data do
  @moduledoc """
  Training and test data for `Doppelgang.PickModel` from 17Lands' picks
  (`Doppelgang.SeventeenLands.load_picks/2`, as written by `mix doppelgang.seventeen_lands load`),
  and the pick-agreement measures: a method's top-1 agreement with the human pick, overall and
  by pack, pick number and the type of deck the drafter ended with.

  Data from 17lands.com, CC BY 4.0.
  """

  alias Doppelgang.{Card, CardSet, Draft, Environment, SeventeenLands}
  alias Doppelgang.PickModel

  @doc """
  Reads `<dir>/<set>_picks.etf`: `%{names, drafts}`, with `names` turned into Doppelgang cards:
  `cards` (the ones Doppelgang has, a list) and `map` (file index => index into `cards`).
  """
  def load(dir \\ "data/17lands", set \\ "fdn") do
    %{names: names, drafts: drafts} =
      dir |> Path.join("#{set}_picks.etf") |> File.read!() |> :erlang.binary_to_term()

    named = Enum.map(names, &SeventeenLands.card_name/1)
    known = named |> Enum.filter(&Card.card?/1) |> Enum.uniq()
    cards = Enum.map(known, &Card.get/1)
    pos = known |> Enum.with_index() |> Map.new()

    map =
      for {name, i} <- Enum.with_index(named), Map.has_key?(pos, name), into: %{} do
        {i, pos[name]}
      end

    %{drafts: drafts, cards: cards, map: map}
  end

  @doc "A fixed split of `drafts` by draft id: `{train, test}`, `test_share` (0.1) of them held out."
  def split(drafts, seed \\ 1993, test_share \\ 0.1) do
    rng = :rand.seed_s(:exsss, {seed, 4, 2})

    {keyed, _} =
      drafts
      |> Enum.sort_by(& &1.draft_id)
      |> Enum.map_reduce(rng, fn d, rng ->
        {r, rng} = :rand.uniform_s(rng)
        {{r, d}, rng}
      end)

    sorted = keyed |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1))
    {test, train} = Enum.split(sorted, round(length(sorted) * test_share))
    {train, test}
  end

  @doc """
  A draft's picks as examples, in the model's card indexes (`map` of `load/2`): a list of
  `%{pack: [idx], chosen: idx, pool: [idx] (before the pick, oldest first), packno, pick}`, leaving
  out picks of a card Doppelgang has no card for and such cards in a pack.
  """
  def examples(draft, map) do
    {rows, _} =
      Enum.flat_map_reduce(draft.picks, [], fn {packno, pick, pack, chosen}, pool ->
        case map[chosen] do
          nil ->
            {[], pool}

          c ->
            row = %{
              pack: for(i <- pack, map[i] != nil, do: map[i]),
              chosen: c,
              pool: Enum.reverse(pool),
              packno: packno,
              pick: pick
            }

            {[row], [c | pool]}
        end
      end)

    rows
  end

  @doc """
  Tensors to train or evaluate on: one example per pick of `drafts`. `n` is the number of cards
  (the padding index). Returns `%{pack, pool, draft, k, packno, pick, label}`: `pool` holds a row
  per draft (its picks in order, padded), `draft` says which row an example's pool is, and `k`
  how many of its cards it has.
  """
  def tensors(drafts, map, n) do
    {max_pack, max_pool} = PickModel.sizes()

    per = for d <- drafts, do: examples(d, map)
    pools = for ex <- per, do: pool_row(ex, n, max_pool)

    rows =
      for {ex, di} <- Enum.with_index(per), {e, k} <- Enum.with_index(ex), do: {di, k, e}

    # A pick's pool is the picks before it in the draft (`k` of them), not counting skipped ones.
    int = fn list -> list |> Enum.map(&<<&1::32-signed-native>>) |> IO.iodata_to_binary() end
    t = fn list -> Nx.from_binary(int.(list), :s32) end

    packs =
      for {_, _, e} <- rows, into: <<>> do
        for i <- padded(e.pack, max_pack, n), into: <<>>, do: <<i::32-signed-native>>
      end

    %{
      pack: packs |> Nx.from_binary(:s32) |> Nx.reshape({length(rows), max_pack}),
      pool: pools |> List.flatten() |> t.() |> Nx.reshape({length(pools), max_pool}),
      draft: t.(Enum.map(rows, &elem(&1, 0))),
      k: t.(Enum.map(rows, &elem(&1, 1))),
      packno: t.(Enum.map(rows, fn {_, _, e} -> min(e.packno, 2) end)),
      pick: t.(Enum.map(rows, fn {_, _, e} -> e.pick end)),
      label: t.(Enum.map(rows, fn {_, _, e} -> Enum.find_index(e.pack, &(&1 == e.chosen)) end))
    }
  end

  defp pool_row(ex, n, size) do
    picks = Enum.map(ex, & &1.chosen)
    padded(picks, size, n)
  end

  defp padded(list, size, fill) do
    list = Enum.take(list, size)
    list ++ List.duplicate(fill, size - length(list))
  end

  ## Rarity

  @doc "Each card's rarity in `set`'s boosters: `%{name => 0 common | 1 uncommon | 2 rare or mythic}`."
  def rarities(%CardSet{sheets: sheets}) do
    order = %{
      "common" => 0,
      "land" => 0,
      "uncommon" => 1,
      "rareMythicWithShowcase" => 2,
      "specialGuest" => 2
    }

    for {sheet, entries} <- sheets, r = order[sheet], {card, _} <- entries, reduce: %{} do
      acc -> Map.update(acc, card.name, r, &min(&1, r))
    end
  end

  ## Measures

  @doc """
  The decks' types for each draft: `%{draft_id => type id or :other}`, from the drafter's deck
  with most games (`<set>_decks.etf`) and the types of `<set>_deck_types.etf`.
  """
  def deck_types(dir \\ "data/17lands", set \\ "fdn") do
    %{names: names, decks: decks} =
      dir |> Path.join("#{set}_decks.etf") |> File.read!() |> :erlang.binary_to_term()

    %{types: types} =
      dir |> Path.join("#{set}_deck_types.etf") |> File.read!() |> :erlang.binary_to_term()

    names = List.to_tuple(names)

    decks
    |> Enum.group_by(& &1.draft_id)
    |> Map.new(fn {id, ds} -> {id, type_of(Enum.max_by(ds, & &1.games), names, types)} end)
  end

  @doc "The type id of a deck record (`SeventeenLands.load_decks/1`); `:other` unless it is two colours."
  def type_of(deck, names, types) do
    if String.length(deck.colours) == 2 do
      cards =
        deck
        |> SeventeenLands.decode_deck(names)
        |> Map.drop(~w(Plains Island Swamp Mountain Forest))

      pair = deck.colours |> String.graphemes() |> Enum.sort_by(&colour_rank/1) |> Enum.join()
      Doppelgang.SeventeenLands.Types.assign(types, pair, cards) || :other
    else
      :other
    end
  end

  defp colour_rank(c), do: Enum.find_index(~w(W U B R G), &(&1 == c))

  @doc """
  Top-1 agreement of a method with the human pick over `drafts` (`load/2`'s records). `choose` is
  `fn example -> chosen card index` (examples as `examples/2`, indexes into the model's cards).
  Returns `%{n, hit, by_pack: %{0..2 => {n, hit}}, by_pick: %{bucket => {n, hit}}, by_type:
  %{type => {n, hit}}}`; `types` is `deck_types/2`.
  """
  def agreement(drafts, map, types, choose) do
    summarise(
      for d <- drafts, e <- examples(d, map) do
        {e, Map.get(types, d.draft_id, :other), choose.(e, d) == e.chosen}
      end
    )
  end

  @doc "The pick-number bucket of a 0-based pick within its pack."
  def bucket(pick) when pick < 3, do: "1-3"
  def bucket(pick) when pick < 6, do: "4-6"
  def bucket(pick) when pick < 9, do: "7-9"
  def bucket(_), do: "10-14"

  @doc "Agreement of `predictions` (positions in each example's pack, in `tensors/3` order)."
  def agreement_of_predictions(drafts, map, types, predictions) do
    examples = for d <- drafts, e <- examples(d, map), do: {e, Map.get(types, d.draft_id, :other)}

    examples
    |> Enum.zip(predictions)
    |> Enum.map(fn {{e, t}, p} -> {e, t, Enum.at(e.pack, p) == e.chosen} end)
    |> summarise()
  end

  defp summarise(hits) do
    tally = fn key ->
      hits
      |> Enum.group_by(fn {e, t, _} -> key.(e, t) end, fn {_, _, h} -> h end)
      |> Map.new(fn {k, hs} -> {k, {length(hs), Enum.count(hs, & &1)}} end)
    end

    %{
      all: tally.(fn _, _ -> :all end)[:all],
      by_pack: tally.(fn e, _ -> e.packno end),
      by_pick: tally.(fn e, _ -> bucket(e.pick) end),
      by_type: tally.(fn _, t -> t end)
    }
  end

  @doc "A pick-agreement result as text lines: overall, by pack, by pick bucket."
  def format(label, %{all: {n, h}, by_pack: packs, by_pick: picks}) do
    pct = fn {n, h} -> "#{Float.round(100 * h / max(n, 1), 1)}" end

    "#{String.pad_trailing(label, 22)} all #{pct.({n, h})} | pack " <>
      Enum.map_join(0..2, "/", &pct.(packs[&1])) <>
      " | pick " <> Enum.map_join(["1-3", "4-6", "7-9", "10-14"], "/", &pct.(picks[&1]))
  end

  @doc "Today's bot's choice for an example: `Draft.pick/6` without noise, with FDN's values."
  def today_chooser(cards) do
    set = Environment.set(:fdn)
    by_name = Map.new(CardSet.cards(set), &{&1.name, &1})
    values = Environment.values(:fdn, CardSet.cards(set))
    at = List.to_tuple(cards)

    fn e, _draft ->
      card = fn i -> Map.get(by_name, elem(at, i).name, elem(at, i)) end
      pack = Enum.map(e.pack, card)
      pool = e.pool |> Enum.reverse() |> Enum.map(card)
      {picked, _} = Draft.pick(pack, pool, values, 0.0, :rand.seed_s(:exsss, 1))
      Enum.find(e.pack, &(card.(&1).name == picked.name))
    end
  end

  @doc "Average take position (`pack * 14 + pick + 1`) of each card over `drafts`: `%{index => ata}`."
  def ata(drafts, map) do
    for d <- drafts, {packno, pick, _, chosen} <- d.picks, c = map[chosen], reduce: %{} do
      acc ->
        Map.update(acc, c, {packno * 14 + pick + 1, 1}, fn {s, n} ->
          {s + packno * 14 + pick + 1, n + 1}
        end)
    end
    |> Map.new(fn {c, {s, n}} -> {c, s / n} end)
  end

  @doc "The chooser of the card with the lowest `ata` (a card never taken counts as 43)."
  def ata_chooser(ata), do: fn e, _ -> Enum.min_by(e.pack, &Map.get(ata, &1, 43.0)) end
end
