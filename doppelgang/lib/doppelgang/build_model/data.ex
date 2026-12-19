defmodule Doppelgang.BuildModel.Data do
  @moduledoc """
  Training data for `Doppelgang.BuildModel`: for each top drafter's draft in the 17Lands
  files, the final pool (every pick the engine has a card for), the maindeck they built
  (the build with the most games), and the deck's dominant archetype
  (`Doppelgang.ArchetypeModel.pool_mixture/2` of its non-basic cards).

  A draft is held out when `:erlang.phash2(draft_id, 10) == 0`, as in
  `Doppelgang.ArchetypeModel.Data`.
  """

  alias Doppelgang.{ArchetypeModel, Card}
  alias Doppelgang.SeventeenLands, as: SL

  @doc """
  `[%{draft_id, pool: %{name => n}, deck: %{name => n}, basics: %{name => n}, colours:
  "WB", splash: "", arch: index, held: boolean}]` from `<dir>/<set>_decks.etf` and
  `<set>_picks.etf`; `model` is the `Doppelgang.ArchetypeModel` that labels the decks.
  """
  def dataset(dir, set, %ArchetypeModel{} = model) do
    read = fn name ->
      dir |> Path.join("#{set}_#{name}.etf") |> File.read!() |> :erlang.binary_to_term()
    end

    decks = read.("decks")
    picks = read.("picks")
    deck_names = List.to_tuple(decks.names)
    pick_names = List.to_tuple(picks.names)

    best =
      decks.decks
      |> Enum.group_by(& &1.draft_id)
      |> Map.new(fn {id, ds} -> {id, Enum.max_by(ds, & &1.games)} end)

    for draft <- picks.drafts, deck = best[draft.draft_id], deck != nil, reduce: [] do
      acc ->
        counts = SL.decode_deck(deck, deck_names)
        {basics, spells} = Enum.split_with(counts, fn {name, _} -> SL.basic?(name) end)
        spells = Enum.filter(spells, fn {name, _} -> Card.card?(name) end)

        pool =
          draft.picks
          |> Enum.map(fn {_, _, _, i} -> SL.card_name(elem(pick_names, i)) end)
          |> Enum.filter(&(Card.card?(&1) and not SL.basic?(&1)))
          |> Enum.frequencies()

        if Enum.sum(Enum.map(counts, &elem(&1, 1))) == 40 and spells != [] do
          [
            %{
              draft_id: draft.draft_id,
              pool: pool,
              deck: Map.new(spells),
              basics: Map.new(basics),
              colours: deck.colours,
              splash: deck.splash,
              held: :erlang.phash2(draft.draft_id, 10) == 0
            }
            | acc
          ]
        else
          acc
        end
    end
    |> Enum.reverse()
    |> label(model)
  end

  # The dominant archetype of each deck, found in parallel (the model's encoder is cheap).
  defp label(rows, model) do
    rows
    |> Task.async_stream(
      fn r ->
        mix = ArchetypeModel.pool_mixture(model, r.deck)
        {_, arch} = mix |> Enum.with_index() |> Enum.max_by(&elem(&1, 0))
        Map.put(r, :arch, arch)
      end,
      max_concurrency: 3,
      timeout: :infinity,
      ordered: true
    )
    |> Enum.map(fn {:ok, r} -> r end)
  end
end
