defmodule Doppelgang.ArchetypeModel do
  @moduledoc """
  Draft archetypes learned from 17Lands deck lists: a neural topic model
  (`Doppelgang.ArchetypeModel.Net`) that maps a deck to a mixture over archetypes and gives
  each archetype a distribution over cards and a success contribution per card.

  Cards are read through their mechanic features (`Doppelgang.Mechanics`), so the model can
  place a card it has never seen from the card's rules text.

      model = Doppelgang.ArchetypeModel.load("fdn")
      Doppelgang.ArchetypeModel.archetypes(model)             # per archetype summary
      Doppelgang.ArchetypeModel.fit(model, "Gorehorn Raider")  # P(archetype | card), a list
      Doppelgang.ArchetypeModel.pool_mixture(model, ["Gorehorn Raider", ...])  # mixture list

  `mix doppelgang.archetype_model train FDN` trains and saves the model (and see
  `Doppelgang.ArchetypeModel.Report`).

  Data from 17lands.com, CC BY 4.0.
  """

  alias Doppelgang.{Card, Companion, Mechanics}
  alias Doppelgang.ArchetypeModel.{Data, Net}
  alias Doppelgang.SeventeenLands, as: SL

  @enforce_keys [:set, :cards, :keys, :features, :params, :k, :prior, :archetypes]
  defstruct [:set, :cards, :keys, :features, :params, :k, :prior, :archetypes, :index]

  @doc "The path of a set's saved model (`\"fdn\"`)."
  def path(set), do: Path.join([:code.priv_dir(:doppelgang), "archetype_models", "#{set}.etf"])

  @doc "A model from its parts (see `save/2`'s file). `archetypes` is the per-archetype summaries."
  def new(set, vocab, params, k, prior, archetypes) do
    %__MODULE__{
      set: set,
      cards: vocab.cards,
      keys: vocab.keys,
      features: vocab.matrix,
      params: params,
      k: k,
      prior: prior,
      archetypes: archetypes,
      index: vocab.cards |> Enum.with_index() |> Map.new()
    }
  end

  @doc "Saves the model to `path` (default `path(set)`)."
  def save(%__MODULE__{} = model, path \\ nil) do
    path = path || path(model.set)
    File.mkdir_p!(Path.dirname(path))

    blob = %{
      set: model.set,
      cards: model.cards,
      keys: model.keys,
      features: pack(model.features),
      params: Map.new(model.params, fn {k, t} -> {k, pack(t)} end),
      k: model.k,
      prior: model.prior,
      archetypes: model.archetypes
    }

    File.write!(path, :erlang.term_to_binary(blob))
    path
  end

  @doc "Loads a saved model by set name (`\"fdn\"`) or path."
  def load(name_or_path) do
    path = if String.contains?(name_or_path, "/"), do: name_or_path, else: path(name_or_path)
    blob = path |> File.read!() |> :erlang.binary_to_term()

    %__MODULE__{
      set: blob.set,
      cards: blob.cards,
      keys: blob.keys,
      features: unpack(blob.features),
      params: Map.new(blob.params, fn {k, p} -> {k, unpack(p)} end),
      k: blob.k,
      prior: blob.prior,
      archetypes: blob.archetypes,
      index: blob.cards |> Enum.with_index() |> Map.new()
    }
  end

  defp pack(t), do: {Nx.shape(t), Nx.type(t), Nx.to_binary(t)}
  defp unpack({shape, type, bin}), do: bin |> Nx.from_binary(type) |> Nx.reshape(shape)

  @doc """
  The archetypes: a list of maps `%{id, name, share, colours, pair, mechanics, belongs,
  success, pairs, win_rate, trophy_rate}` (see `Doppelgang.ArchetypeModel.Report`).
  """
  def archetypes(%__MODULE__{archetypes: archetypes}), do: archetypes

  @doc """
  How much a card belongs to each archetype: `P(archetype | card)`, a list of `k` numbers
  summing to 1 (the archetype's prior times its probability of the card, normalised). A card
  the model has no vector for (another set's) is read from its rules text.
  """
  def fit(%__MODULE__{} = model, card_name) do
    {row, vector} = card_row(model, card_name)
    p = card_dist(model, row, vector)
    post = Nx.multiply(p, Nx.tensor(model.prior, type: :f32))
    post |> Nx.divide(Nx.sum(post)) |> Nx.to_flat_list()
  end

  @doc """
  `fit/2` of many cards at once, `%{name => [P(archetype | card)]}` (the model's normaliser is
  computed once). Cards the model cannot read are left out.
  """
  def fits(%__MODULE__{} = model, names) do
    prior = Nx.tensor(model.prior, type: :f32)
    lse = normaliser(model)

    for name <- Enum.uniq(names), card_row(model, name) != :none, into: %{} do
      {row, vector} = card_row(model, name)
      post = model |> card_dist(row, vector, lse) |> Nx.multiply(prior)
      {name, post |> Nx.divide(Nx.sum(post)) |> Nx.to_flat_list()}
    end
  end

  @doc """
  The archetype mixture of a pool or deck: a list of `k` numbers summing to 1. `cards` is a
  list of names (repeat a name for copies) or a `%{name => count}` map; basic lands and
  unknown cards are ignored.
  """
  def pool_mixture(%__MODULE__{} = model, cards) do
    counts =
      if is_map(cards), do: cards, else: cards |> Companion.starting() |> Enum.frequencies()

    embeddings =
      counts
      |> Enum.reject(fn {name, _} -> SL.basic?(name) end)
      |> Enum.flat_map(fn {name, n} ->
        case card_row(model, name) do
          :none -> []
          {row, vector} -> List.duplicate(encoder_vector(model, row, vector), n)
        end
      end)

    if embeddings == [] do
      model.prior
    else
      model |> encode(Nx.stack(embeddings)) |> Nx.to_flat_list()
    end
  end

  defp encoder_vector(model, row, vector) do
    e = Nx.dot(vector, model.params.we)
    if row, do: Nx.add(e, row(model.params.re, row)), else: e
  end

  @doc """
  A card's encoder embedding (a tensor), the vector `pool_mixture/2` pools, or nil for a basic
  land or a card the model cannot read.
  """
  def embedding(%__MODULE__{} = model, name) do
    if SL.basic?(name) do
      nil
    else
      case card_row(model, name) do
        :none -> nil
        {row, vector} -> encoder_vector(model, row, vector)
      end
    end
  end

  @doc """
  The mixture of a pool whose `n` cards' `embedding/2`s sum to `sum`: what `pool_mixture/2`
  returns, so a drafter can keep the sum as it picks. The prior for `n` = 0.
  """
  def mixture_from_sum(%__MODULE__{prior: prior}, _sum, 0), do: prior

  def mixture_from_sum(%__MODULE__{} = model, sum, n),
    do: model |> encode_sum(sum, n) |> Nx.to_flat_list()

  # The encoder on the cards' embeddings `{n, d}`: mean pool, then the MLP.
  defp encode(model, e), do: encode_sum(model, Nx.sum(e, axes: [0]), Nx.axis_size(e, 0))

  defp encode_sum(model, sum, n) do
    p = model.params
    mean = Nx.divide(sum, n)
    h = mean |> Nx.dot(p.w1) |> Nx.add(Nx.multiply(n / 23.0, p.w1n)) |> Nx.add(p.b1) |> Nx.tanh()
    logits = h |> Nx.dot(p.w2) |> Nx.add(p.b2)
    ez = logits |> Nx.subtract(Nx.reduce_max(logits)) |> Nx.exp()
    Nx.divide(ez, Nx.sum(ez))
  end

  # `{row index or nil, feature vector}` for a card, or `:none` if it has no rules.
  defp card_row(model, name) do
    name = SL.card_name(name)
    row = Map.get(model.index, name)

    cond do
      row != nil ->
        {row, row(model.features, row)}

      Data.in_vocabulary?(name) ->
        map = Mechanics.features(Card.get(name))
        {nil, Nx.tensor(for(k <- model.keys, do: Map.get(map, k, 0.0)), type: :f32)}

      true ->
        :none
    end
  end

  defp card_dist(model, row, vector, lse \\ nil) do
    p = model.params
    c = Nx.dot(vector, p.fw)
    c = if row, do: Nx.add(c, row(p.rd, row)), else: c
    logits = p.a |> Nx.dot(c) |> Nx.add(bias(p, row))
    Nx.exp(Nx.subtract(logits, lse || normaliser(model)))
  end

  # Log of the sum over the whole vocabulary, per archetype, as at training time.
  defp normaliser(model) do
    all = full_logits(model)
    mx = Nx.reduce_max(all, axes: [1])
    lse = all |> Nx.subtract(Nx.new_axis(mx, 1)) |> Nx.exp() |> Nx.sum(axes: [1]) |> Nx.log()
    Nx.add(mx, lse)
  end

  defp bias(p, nil), do: Nx.tensor(Nx.to_number(Nx.mean(p.bias)))
  defp bias(p, row), do: row(p.bias, row)

  # The row as a tensor index: `tensor[row]` is compiled anew for every row, which took the first
  # draft of a cube ten seconds.
  defp row(tensor, i), do: Nx.take(tensor, Nx.tensor(i, type: :s32))

  defp full_logits(model) do
    p = model.params
    Nx.add(Nx.dot(p.a, [1], Net.card_vectors(p, model.features), [1]), p.bias)
  end
end
