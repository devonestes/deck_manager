defmodule Doppelgang.ArchetypePick.Data do
  @moduledoc """
  Labels for training and measuring `Doppelgang.ArchetypePick`: the archetype of each top draft's
  final deck (the dominant archetype of `Doppelgang.ArchetypeModel.pool_mixture/2` of the
  drafter's maindeck with most games), and the agreement measures per archetype.

  Data from 17lands.com, CC BY 4.0.
  """

  alias Doppelgang.ArchetypeModel
  alias Doppelgang.PickModel.Data, as: PickData
  alias Doppelgang.SeventeenLands, as: SL

  @cache "_build/cache/fdn_draft_archetypes.etf"

  @doc """
  `%{draft_id => archetype id}` for the drafts of `<dir>/<set>_decks.etf`; computed once and
  cached in `_build/cache`.
  """
  def labels(model, dir \\ "data/17lands", set \\ "fdn", opts \\ []) do
    cache = Keyword.get(opts, :cache, @cache)

    if File.exists?(cache) do
      cache |> File.read!() |> :erlang.binary_to_term()
    else
      %{names: names, decks: decks} =
        dir |> Path.join("#{set}_decks.etf") |> File.read!() |> :erlang.binary_to_term()

      embeddings =
        for name <- Enum.uniq(Enum.map(names, &SL.card_name/1)),
            e = ArchetypeModel.embedding(model, name),
            into: %{},
            do: {name, Nx.to_flat_list(e)}

      names = List.to_tuple(names)

      labels =
        decks
        |> Enum.group_by(& &1.draft_id)
        |> Map.new(fn {id, ds} ->
          counts = SL.decode_deck(Enum.max_by(ds, & &1.games), names)
          {id, dominant(mixture(model, embeddings, counts))}
        end)

      File.mkdir_p!(Path.dirname(cache))
      File.write!(cache, :erlang.term_to_binary(labels))
      labels
    end
  end

  # `ArchetypeModel.pool_mixture/2` from embeddings kept as lists, summed without the tensor
  # round trip per card.
  defp mixture(model, embeddings, counts) do
    {sum, n} =
      Enum.reduce(counts, {nil, 0}, fn {name, c}, {sum, n} ->
        case embeddings[name] do
          nil -> {sum, n}
          e -> {add(sum, Enum.map(e, &(&1 * c))), n + c}
        end
      end)

    if n == 0,
      do: model.prior,
      else: ArchetypeModel.mixture_from_sum(model, Nx.tensor(sum, type: :f32), n)
  end

  defp add(nil, e), do: e
  defp add(a, b), do: Enum.zip_with(a, b, &+/2)

  @doc "The index of the largest of a mixture."
  def dominant(mixture), do: mixture |> Enum.with_index() |> Enum.max_by(&elem(&1, 0)) |> elem(1)

  @doc "`drafts` that have a label, with the label tensor (`s32`, in their order): `{drafts, arch}`."
  def labelled(drafts, labels) do
    drafts = Enum.filter(drafts, &Map.has_key?(labels, &1.draft_id))
    {drafts, Nx.tensor(Enum.map(drafts, &labels[&1.draft_id]), type: :s32)}
  end

  @doc """
  Top-1 agreement of `predictions` (positions, `PickModel.Data.tensors/3` order) over `drafts`,
  tallied by archetype of the draft (`labels`), pack and pick bucket: `%{all, by_pack, by_pick,
  by_type: by archetype, late: packs 2-3 from pick 7}`, each `{n, hits}`.
  """
  def agreement(drafts, map, labels, predictions) do
    result = PickData.agreement_of_predictions(drafts, map, labels, predictions)

    hits =
      for {{_, e}, p} <-
            Enum.zip(for(d <- drafts, e <- PickData.examples(d, map), do: {d, e}), predictions) do
        {e.packno >= 1 and e.pick >= 6, Enum.at(e.pack, p) == e.chosen}
      end

    late_hits = for {true, h} <- hits, do: h
    Map.put(result, :late, {length(late_hits), Enum.count(late_hits, & &1)})
  end

  @doc "Percentage text of `{n, hits}`."
  def pct({n, h}), do: Float.round(100 * h / max(n, 1), 1)
end
