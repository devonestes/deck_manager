defmodule Doppelgang.Direction.Data do
  @moduledoc """
  Top drafters' drafts as tensors for `Doppelgang.Direction`, with each draft's final colour pair
  and archetype (of the drafter's most-played main deck).

  Data from 17lands.com, CC BY 4.0.
  """

  alias Doppelgang.PickModel
  alias Doppelgang.PickModel.Data, as: PickData
  alias Doppelgang.SeventeenLands, as: SL

  @colours ["W", "U", "B", "R", "G"]
  @pairs for {a, i} <- Enum.with_index(@colours),
             {b, j} <- Enum.with_index(@colours),
             i < j,
             do: a <> b

  @doc "The ten colour pairs in order: `[\"WU\", \"WB\", ...]`."
  def pairs, do: @pairs

  @doc "The index in `pairs/0` of a deck's colour string (`\"BW\"` or `\"WB\"`), or nil."
  def pair_index(colours) when is_binary(colours) do
    sorted =
      colours
      |> String.graphemes()
      |> Enum.uniq()
      |> Enum.sort_by(&Enum.find_index(@colours, fn c -> c == &1 end))

    case sorted do
      [_, _] -> Enum.find_index(@pairs, &(&1 == Enum.join(sorted)))
      _ -> nil
    end
  end

  def pair_index(_), do: nil

  @doc """
  `%{draft_id => colour pair index or nil}` of the final decks of `<dir>/<set>_decks.etf`.
  """
  def final_pairs(dir \\ "data/17lands", set \\ "fdn") do
    %{decks: decks} =
      dir |> Path.join("#{set}_decks.etf") |> File.read!() |> :erlang.binary_to_term()

    decks
    |> Enum.group_by(& &1.draft_id)
    |> Map.new(fn {id, ds} -> {id, pair_index(Enum.max_by(ds, & &1.games).colours)} end)
  end

  @doc """
  Tensors of `drafts` (from `PickModel.Data.load/2`, with `map` its index map and `n` the number
  of cards; a card the model has none for is `n`): `%{pack: {d, picks, size} s32, chosen: {d, picks},
  arch: {d}, pair: {d} (-1 where the deck had no two main colours)}`. Drafts of other lengths than
  `picks` picks are left out.
  """
  def tensors(drafts, map, n, labels, pairs, picks \\ 42, size \\ 14) do
    drafts =
      Enum.filter(drafts, &(length(&1.picks) == picks and Map.has_key?(labels, &1.draft_id)))

    to = fn i -> Map.get(map, i, n) end

    packs =
      for d <- drafts, {_, _, pack, _} <- d.picks, into: <<>> do
        row = pack |> Enum.map(to) |> Enum.take(size)

        for i <- row ++ List.duplicate(n, size - length(row)),
            into: <<>>,
            do: <<i::32-signed-native>>
      end

    chosen =
      for d <- drafts, {_, _, _, c} <- d.picks, into: <<>>, do: <<to.(c)::32-signed-native>>

    int = fn list ->
      list |> Enum.map(&<<&1::32-signed-native>>) |> IO.iodata_to_binary() |> Nx.from_binary(:s32)
    end

    %{
      pack: packs |> Nx.from_binary(:s32) |> Nx.reshape({length(drafts), picks, size}),
      chosen: chosen |> Nx.from_binary(:s32) |> Nx.reshape({length(drafts), picks}),
      arch: int.(Enum.map(drafts, &labels[&1.draft_id])),
      pair: int.(Enum.map(drafts, &(pairs[&1.draft_id] || -1))),
      ids: Enum.map(drafts, & &1.draft_id)
    }
  end

  @doc "Cards (`PickModel.Data.load/2`'s) as `{names, colour flag lists}` for index lookups."
  def card_flags(cards), do: Enum.map(cards, &PickModel.colour_flags/1)

  @doc false
  def load(dir \\ "data/17lands"), do: PickData.load(dir)

  @doc false
  def decode(names), do: Enum.map(names, &SL.card_name/1)
end
