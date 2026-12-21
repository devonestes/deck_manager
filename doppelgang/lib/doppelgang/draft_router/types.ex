defmodule Doppelgang.DraftRouter.Types do
  @moduledoc """
  Deck types for a set the engine has no cards for, fitted from human decks by their card
  names alone: the same topic model as `Doppelgang.ArchetypeModel` (`ArchetypeModel.Net`,
  deck of card tokens to a mixture over types, each type a distribution over cards), with a
  one-hot feature per card in place of mechanic features (nothing the engine would need to
  know) and no win head. The result is a table as `Doppelgang.ArchetypeLean.table/2` makes:
  `%{k, prior, fit, lift, strength}`, so the router sees the same shape of table at training
  time as at run time.

  Data from 17lands.com, CC BY 4.0.
  """

  alias Doppelgang.ArchetypeModel.{Data, Net}
  alias Doppelgang.SeventeenLands, as: SL

  @clamp 2.0

  @doc """
  The table of `drafts` (maps with `:final`, the names of the final deck, one entry per copy).
  Options: `:k` (15), `:epochs` (40), `:seed`. Returns `nil` for no usable decks.
  """
  def table(drafts, opts \\ []) do
    k = Keyword.get(opts, :k, 15)
    decks = Enum.filter(drafts, &(&1.final != []))

    cards =
      decks
      |> Enum.flat_map(& &1.final)
      |> Enum.reject(&SL.basic?/1)
      |> Enum.uniq()
      |> Enum.sort()

    if length(decks) < 50 or length(cards) < k do
      nil
    else
      n = length(cards)
      index = cards |> Enum.with_index() |> Map.new()
      f = Nx.eye(n, type: :f32)

      raw =
        for d <- decks do
          counts = d.final |> Enum.reject(&SL.basic?/1) |> Enum.frequencies()

          %{
            cards: for({name, c} <- counts, do: {Map.fetch!(index, name), c}),
            wins: 1.0,
            games: 2.0,
            win_rate: nil,
            n_games: nil,
            colours: "",
            draft_id: d.id
          }
        end

      vocab = %{cards: cards, keys: [], matrix: f}
      data = Data.decks(%{names: cards, decks: raw}, vocab)
      rows = Enum.to_list(0..(length(raw) - 1)//1)
      weights = List.duplicate(1.0, length(raw))

      params =
        Net.train(f, data, rows, weights,
          k: k,
          epochs: Keyword.get(opts, :epochs, 40),
          lam_succ: 0.0,
          seed: Keyword.get(opts, :seed, 1),
          dim: 16,
          hidden: 32
        )

      build(params, f, data, cards, k)
    end
  end

  defp build(params, f, data, cards, k) do
    ids = data.ids
    mask = Nx.greater_equal(ids, 0)
    theta = Net.encode(params, f, Nx.max(ids, 0), Nx.as_type(mask, :f32))
    prior = theta |> Nx.mean(axes: [0]) |> Nx.to_flat_list()
    p = params |> Net.card_dist(f) |> Nx.to_list()
    # p: k lists of card probabilities
    cols = Enum.zip_with(p, & &1)

    fit =
      cards
      |> Enum.zip(cols)
      |> Map.new(fn {name, col} ->
        post = Enum.zip_with(col, prior, &(&1 * &2))
        total = max(Enum.sum(post), 1.0e-12)
        {name, Enum.map(post, &(&1 / total))}
      end)

    lift =
      Map.new(fit, fn {name, fs} ->
        {name,
         Enum.zip_with(fs, prior, fn x, q ->
           :math.log((x + 1.0e-4) / (q + 1.0e-4)) |> max(-@clamp) |> min(@clamp)
         end)}
      end)

    %{k: k, prior: prior, fit: fit, lift: lift, strength: List.duplicate(0.0, k)}
  end
end
