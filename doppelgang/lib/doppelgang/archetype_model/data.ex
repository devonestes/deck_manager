defmodule Doppelgang.ArchetypeModel.Data do
  @moduledoc """
  Training data for `Doppelgang.ArchetypeModel` from `Doppelgang.SeventeenLands` decks: a
  vocabulary of the set's non-basic cards, their mechanic features
  (`Doppelgang.Mechanics`), and each deck as a row of card indexes (one entry per copy,
  `-1` padding).
  """

  alias Doppelgang.{Card, Mechanics}
  alias Doppelgang.SeventeenLands, as: SL

  @max_cards 40

  @doc "The vocabulary and feature matrix of the cards in `names` (a 17Lands name list)."
  def vocabulary(names) do
    cards =
      names
      |> Enum.map(&SL.card_name/1)
      |> Enum.reject(&SL.basic?/1)
      |> Enum.filter(&in_vocabulary?/1)
      |> Enum.uniq()
      |> Enum.sort()

    features(cards)
  end

  @doc """
  Whether a card is in the model's vocabulary: a card with rules, and not a land that only
  makes mana (lands matter for a deck's colours, which the data records separately).
  """
  def in_vocabulary?(name) do
    Card.card?(name) and
      (fn card ->
         :land not in card.types or Enum.any?(card.abilities, &(Map.get(&1, :kind) == :activated))
       end).(Card.get(name))
  end

  @doc "`%{cards, keys, matrix}` for these card names: feature keys, and a `{cards, keys}` 0/1 tensor."
  def features(cards) do
    maps = Enum.map(cards, &Mechanics.features(Card.get(&1)))
    keys = maps |> Enum.flat_map(&Map.keys/1) |> Enum.uniq() |> Enum.sort_by(&inspect/1)
    %{cards: cards, keys: keys, matrix: matrix(maps, keys)}
  end

  @doc "The feature tensor of feature maps against `keys`."
  def matrix(maps, keys) do
    for(m <- maps, do: for(k <- keys, do: Map.get(m, k, 0.0)))
    |> Nx.tensor(type: :f32)
  end

  @doc """
  Decks as tensors; a draft is held out (10%) when `:erlang.phash2(draft_id, 10) == 0`.
  Returns `%{ids, wins, games, skill,
  top, trophy, held, colours}`: `ids` `{n, 40}` s32; the others per deck (tensors, except
  `colours`, a list of strings). A deck map with a `:weight` gives `weights` (else nil).
  """
  def decks(%{names: names, decks: decks}, vocab) do
    index = vocab.cards |> Enum.with_index() |> Map.new()
    column = names |> Enum.map(&Map.get(index, SL.card_name(&1))) |> List.to_tuple()
    decks = Enum.filter(decks, fn d -> tokens(d, column) != [] end)

    rows = Enum.map(decks, fn d -> tokens(d, column) |> Enum.take(@max_cards) |> pad() end)

    %{
      ids: Nx.tensor(rows, type: :s32),
      wins: Nx.tensor(Enum.map(decks, & &1.wins), type: :f32),
      games: Nx.tensor(Enum.map(decks, & &1.games), type: :f32),
      skill: Nx.tensor(Enum.map(decks, &skill/1), type: :f32),
      top: Nx.tensor(Enum.map(decks, &top/1), type: :u8),
      trophy: Nx.tensor(Enum.map(decks, &if(&1.wins >= 7, do: 1, else: 0)), type: :u8),
      held: Nx.tensor(Enum.map(decks, &held/1), type: :u8),
      colours: Enum.map(decks, & &1.colours),
      draft_ids: Enum.map(decks, & &1.draft_id),
      weights:
        if(Enum.any?(decks, &Map.has_key?(&1, :weight)),
          do: Enum.map(decks, &Map.get(&1, :weight, 1.0))
        )
    }
  end

  defp tokens(%{cards: cards}, column) do
    for {i, count} <- cards, v = elem(column, i), v != nil, _ <- 1..count, do: v
  end

  defp pad(list), do: list ++ List.duplicate(-1, @max_cards - length(list))

  defp top(d), do: if(SL.top?(d, 0.6, 50.0), do: 1, else: 0)
  defp held(d), do: if(:erlang.phash2(d.draft_id, 10) == 0, do: 1, else: 0)

  # The drafter's win rate bucket as a log-odds (centred on 0.5); unknown buckets are neutral.
  defp skill(%{win_rate: r}) when is_float(r) and r >= 0.2 do
    r = min(r, 0.85)
    :math.log(r / (1 - r))
  end

  defp skill(_), do: 0.0

  @doc "Rows of `d` (the tensors of `decks/2`) at the indexes of the list `rows`."
  def take(d, rows) do
    idx = Nx.tensor(rows, type: :s32)

    Map.new(Map.take(d, [:ids, :wins, :games, :skill, :top, :trophy, :held]), fn {k, t} ->
      {k, Nx.take(t, idx)}
    end)
  end

  @doc "Indexes (a list) of the decks where `d.<field>` equals `value`."
  def where(d, field, value) do
    for {x, i} <- d[field] |> Nx.to_flat_list() |> Enum.with_index(), x == value, do: i
  end
end
