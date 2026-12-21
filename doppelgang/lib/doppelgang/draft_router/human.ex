defmodule Doppelgang.DraftRouter.Human do
  @moduledoc """
  Human drafts for the router, from 17Lands' public data (Data from 17lands.com, CC BY 4.0):
  a sample of a set's drafts (chosen by a hash of the draft id, streamed, never the whole
  file in memory) with the packs each drafter saw, their picks and their final maindeck.
  Derived files go to a folder given by the caller; the data files are only read.
  """

  alias Doppelgang.SeventeenLands, as: SL

  @doc "The data files of a set: `{draft_path, game_path}`."
  def files(dir, set) do
    {Path.join(dir, "draft_data_public.#{set}.PremierDraft.csv.gz"),
     Path.join(dir, "game_data_public.#{set}.PremierDraft.csv.gz")}
  end

  @doc "Whether a draft id is in the sample of `per_mille` drafts in a thousand."
  def sampled?(id, per_mille), do: :erlang.phash2({id, :router}, 1000) < per_mille

  @doc """
  The sampled drafts of `set` that have a final deck: `[%{id, set, packs, picks, final}]`
  (names in Doppelgang's spelling; `packs` the pack before each pick). Cached in
  `out/<set>.drafts.etf`.
  """
  def drafts(set, data_dir, out, per_mille) do
    cache = Path.join(out, "#{set}.drafts2.#{per_mille}.etf")

    if File.exists?(cache) do
      cache |> File.read!() |> :erlang.binary_to_term()
    else
      {draft_path, game_path} = files(data_dir, set)
      keep? = &sampled?(&1, per_mille)
      decks = SL.load_final_decks(game_path, keep?)
      {names, raw} = SL.load_picks(draft_path, &(keep?.(&1) and Map.has_key?(decks, &1)))
      names = names |> Enum.map(&SL.card_name/1) |> List.to_tuple()

      list =
        for d <- raw, deck = decks[d.draft_id], length(d.picks) >= 30 do
          %{
            id: d.draft_id,
            set: set,
            packs: Enum.map(d.picks, fn {_, _, pack, _} -> Enum.map(pack, &elem(names, &1)) end),
            picks: Enum.map(d.picks, fn {_, _, _, c} -> elem(names, c) end),
            final: Enum.flat_map(deck.cards, fn {n, c} -> List.duplicate(n, c) end)
          }
        end

      File.mkdir_p!(out)
      File.write!(cache, :erlang.term_to_binary(list))
      list
    end
  end

  @doc "Which part a draft belongs to: `:test` (1 in 5), `:valid` (1 in 10) or `:train`."
  def part(id) do
    case :erlang.phash2({id, :split}, 10) do
      n when n < 2 -> :test
      2 -> :valid
      _ -> :train
    end
  end

  @doc "The distinct card names of drafts (packs and picks)."
  def names(drafts) do
    drafts |> Enum.flat_map(&(&1.picks ++ List.flatten(&1.packs))) |> Enum.uniq()
  end
end
