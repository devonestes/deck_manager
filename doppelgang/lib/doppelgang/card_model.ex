defmodule Doppelgang.CardModel do
  @moduledoc """
  How much is a card worth to a drafter? A small neural network gives each
  card a value from its attributes (`features/1`: what `Doppelgang.DeckModel`
  reads of a card, without its rating, plus its colours, types, how many
  abilities, triggers and static abilities it has, and how much text), never
  from its name, so it rates a cube it has never seen. A deck's strength is
  the sum of its cards' values, and the chance that deck A beats deck B is
  `sigmoid(strength(A) - strength(B) + play)`: fitted on drafted decks playing
  each other (`mix doppelgang.deck_data`, `mix doppelgang.card_model`), the
  values are what each card added to its decks' results.

  `values/3` turns them into ratings for `Doppelgang.Draft` and
  `Doppelgang.Deckbuilder` (`%{name => rating}`, on `Doppelgang.Rating`'s
  scale), in place of `Doppelgang.Rating.values/1`.
  """

  import Nx.Defn

  alias Doppelgang.{Card, DeckModel, Rating}

  @colours [:W, :U, :B, :R, :G]
  @types [:artifact, :enchantment, :instant, :sorcery, :planeswalker]

  @names (DeckModel.card_names() -- ["rating"]) ++
           Enum.map(@colours, &"#{&1}") ++
           Enum.map(@types, &to_string/1) ++
           [
             "legendary",
             "activated abilities",
             "triggers",
             "static abilities",
             "keywords",
             "words of text"
           ]

  @doc "The names of a card's features, in `features/1`'s order."
  def names, do: @names

  @doc "A card's features (`names/0`), as floats."
  def features(%Card{} = card) do
    colours = Card.colours(card)
    statics = length(card.statics || []) + if(card.static, do: 1, else: 0)
    words = (card.text || "") |> String.split() |> length()

    (Enum.drop(DeckModel.card_vector(card), -1) ++
       Enum.map(@colours, &flag(&1 in colours)) ++
       Enum.map(@types, &flag(&1 in card.types)) ++
       [
         flag(:legendary in card.supertypes),
         Enum.count(card.abilities, &(&1.kind == :activated)),
         length(card.triggers),
         statics,
         Enum.count(card.keywords, &is_atom/1),
         min(words, 120) / 10
       ])
    |> Enum.map(&(&1 * 1.0))
  end

  defp flag(true), do: 1.0
  defp flag(false), do: 0.0

  ## Values

  @doc """
  The cards' values by `model`, in log-odds a deck gains with each: a
  tensor, every card in one batch.
  """
  def predict(model, cards) do
    x = cards |> Enum.map(&features/1) |> Nx.tensor(type: :f32)
    values = card_values(model.params, Nx.divide(Nx.subtract(x, model.mean), model.sd))

    case Map.get(model, :offsets, %{}) do
      offsets when offsets == %{} ->
        values

      offsets ->
        Nx.add(values, Nx.tensor(Enum.map(cards, &Map.get(offsets, &1.name, 0.0)), type: :f32))
    end
  end

  @doc "One card's value by `model` (`predict/2`)."
  def value(model, %Card{} = card), do: model |> predict([card]) |> Nx.to_flat_list() |> hd()

  @doc """
  Ratings for drafting `cards` (`%{name => rating}`): each spell's value
  around the cube's average, `scale` rating points per unit of log-odds
  (default 2.5, about 10 points per 100% of win rate, the scale of
  `Doppelgang.Rating.learned/2`), centred on the average rating the
  heuristic gives the cube's spells. Lands keep the heuristic's rating
  (what they're worth is how they fix, which the drafter weighs itself).
  """
  def values(model, cards, opts \\ []) do
    scale = Keyword.get(opts, :scale, 2.5)
    heuristic = Rating.heuristic(cards)
    spells = cards |> Enum.reject(&Card.land?/1) |> Enum.uniq_by(& &1.name)

    if spells == [] do
      heuristic
    else
      raw = predict(model, spells)
      level = Nx.mean(Nx.tensor(Enum.map(spells, &heuristic[&1.name]), type: :f32))
      ratings = rescale(raw, level, scale) |> Nx.to_flat_list()
      Map.merge(heuristic, Map.new(Enum.zip(Enum.map(spells, & &1.name), ratings)))
    end
  end

  defnp(rescale(raw, level, scale), do: Nx.max(level + scale * (raw - Nx.mean(raw)), 0.0))

  @doc "Saves a model (`fit/5`), its tensors copied off EXLA so the file is plain data."
  def save(model, path \\ "priv/card_model.etf") do
    model =
      model
      |> Map.update!(:mean, &binary/1)
      |> Map.update!(:sd, &binary/1)
      |> Map.update!(:params, fn params ->
        params |> Tuple.to_list() |> Enum.map(&binary/1) |> List.to_tuple()
      end)

    File.write!(path, :erlang.term_to_binary(model, [:compressed]))
  end

  defp binary(t), do: Nx.backend_copy(t, Nx.BinaryBackend)

  @doc """
  The project's saved model for a draft `environment` (a cube's name, such as
  "on_a_stick", or a retail set's): its fine-tuned model,
  `priv/card_models/<environment>.etf`, or else the base,
  `priv/card_model.etf`; nil if there's neither. Loaded once.
  """
  def saved(environment \\ nil) do
    key = {__MODULE__, :saved, environment}

    case :persistent_term.get(key, :none) do
      :none ->
        priv = :code.priv_dir(:doppelgang)
        tuned = environment && Path.join([priv, "card_models", "#{environment}.etf"])
        base = Path.join(priv, "card_model.etf")

        model =
          cond do
            tuned && File.exists?(tuned) -> load(tuned)
            File.exists?(base) -> load(base)
            true -> nil
          end

        :persistent_term.put(key, model)
        model

      model ->
        model
    end
  end

  @doc "Loads a saved model (one saved as lists, before tensors, too)."
  def load(path \\ "priv/card_model.etf") do
    case path |> File.read!() |> :erlang.binary_to_term() do
      %{params: _} = model ->
        model

      %{w1: w1} = old ->
        tensor = &Nx.tensor(&1, type: :f32)

        %{
          kind: :card_mlp,
          names: old.names,
          mean: tensor.(old.mean),
          sd: tensor.(old.sd),
          params:
            {w1 |> tensor.() |> Nx.transpose(), tensor.(old.b1), tensor.(old.w2), tensor.(old.u),
             tensor.(old.play)}
        }
    end
  end

  ## Fitting

  @doc """
  Fits a model. `cards`: the distinct `Doppelgang.Card`s the decks hold;
  `decks`: one list of card indexes (into `cards`) per deck; `games` and
  `held`: `{first, second, first_won?}` deck indexes, to fit on and to choose
  the step by. A deck holding two copies of a card (a retail draft's commons)
  counts it twice. Full-batch Adam. Options: `hidden:` (16), `steps:` (600),
  `rate:` (0.01), `decay:` (1.0e-3), `seed:`, `log:` (given `{step, loss,
  held loss}` every 20 steps), `environment:` (what the games are of, kept
  with the model).

  With `base:` (a fitted model) it fine-tunes the base for one draft
  environment instead: it starts from the base's weights and inputs'
  scaling, and `decay` pulls the weights towards the base's rather than
  towards zero, so an environment with few games stays close to the base
  and one with many learns what is worth more or less there. It also
  learns an offset for each of the environment's cards (`offsets:`, default
  true with a base), pulled towards zero by `card_decay:` (default 1.0e-3): what
  the environment's games say of a card beyond what its attributes do, for
  that environment alone (the model keeps them by name, `offsets`).
  """
  def fit(cards, decks, games, held, opts \\ []) do
    hidden = Keyword.get(opts, :hidden, 16)
    steps = Keyword.get(opts, :steps, 600)
    rate = Keyword.get(opts, :rate, 0.01)
    decay = Keyword.get(opts, :decay, 1.0e-3)
    log = Keyword.get(opts, :log, fn _ -> :ok end)
    base = Keyword.get(opts, :base)
    card_decay = Keyword.get(opts, :card_decay, 1.0e-3)
    mask = if Keyword.get(opts, :offsets, base != nil), do: 1.0, else: 0.0
    rng = :rand.seed_s(:exsss, {Keyword.get(opts, :seed, 1), 7, 11})

    x = cards |> Enum.map(&features/1) |> Nx.tensor(type: :f32)

    {mean, sd} =
      if base,
        do: {base.mean, base.sd},
        else:
          {Nx.mean(x, axes: [0]),
           x
           |> Nx.standard_deviation(axes: [0])
           |> then(&Nx.select(Nx.less(&1, 1.0e-6), 1.0, &1))}

    z = Nx.divide(Nx.subtract(x, mean), sd)
    k = Nx.axis_size(z, 1)
    counts = entries(decks)

    params = if base, do: base.params, else: k |> initial(hidden, rng) |> elem(0)
    zeros = map(params, &Nx.broadcast(0.0, Nx.shape(&1)))
    # What the weights are pulled towards: zero, or the base's.
    anchor = base_weights(base && base.params, zeros)
    r = Nx.broadcast(Nx.tensor(0.0, type: :f32), {length(cards)})
    state = {params, r}
    zero_state = {zeros, Nx.broadcast(Nx.tensor(0.0, type: :f32), {length(cards)})}
    {a, b, y} = game_tensors(games)
    {ha, hb, hy} = game_tensors(held)

    {_, _, _, best} =
      Enum.reduce(1..steps, {state, zero_state, zero_state, {state, :infinity}}, fn t,
                                                                                    {state, m, v,
                                                                                     best} ->
        {state, m, v, l} =
          step(state, m, v, z, counts, a, b, y, anchor, mask, t,
            rate: rate,
            decay: decay,
            card_decay: card_decay
          )

        if rem(t, 20) == 0 do
          held_loss =
            Nx.to_number(loss(state, z, counts, ha, hb, hy, anchor, 0.0, 0.0, mask))

          log.({t, Nx.to_number(l), held_loss})
          best = if held_loss < elem(best, 1), do: {state, held_loss}, else: best
          {state, m, v, best}
        else
          {state, m, v, best}
        end
      end)

    {{params, r}, _} = best

    offsets =
      if mask == 1.0,
        do: cards |> Enum.map(& &1.name) |> Enum.zip(Nx.to_flat_list(r)) |> Map.new(),
        else: %{}

    %{
      kind: :card_mlp,
      names: names(),
      environment: Keyword.get(opts, :environment),
      fine_tuned: base != nil,
      mean: mean,
      sd: sd,
      params: params,
      offsets: offsets
    }
  end

  defp base_weights(nil, {w1, _, w2, u, _}), do: {w1, w2, u}
  defp base_weights({w1, _, w2, u, _}, _), do: {w1, w2, u}

  @doc "Held-out log loss and accuracy of `model` on `games` between `decks` of `cards`."
  def evaluate(_model, _cards, _decks, []), do: %{log_loss: 0.0, accuracy: 0.0}

  def evaluate(model, cards, decks, games) do
    {a, b, y} = game_tensors(games)
    {log_loss, accuracy} = scores(predict(model, cards), entries(decks), a, b, y, model.params)
    %{log_loss: Nx.to_number(log_loss), accuracy: Nx.to_number(accuracy)}
  end

  defnp scores(values, {zeros, deck, card}, a, b, y, {_, _, _, _, play}) do
    s = Nx.indexed_add(zeros, deck, Nx.take(values, card))
    logit = Nx.take(s, a) - Nx.take(s, b) + play
    ce = Nx.max(logit, 0.0) - logit * y + Nx.log(1.0 + Nx.exp(-Nx.abs(logit)))
    {Nx.mean(ce), Nx.mean(Nx.equal(Nx.greater(logit, 0.0), y))}
  end

  # Every card of every deck: `{zeros, deck, card}`, a zero strength per deck and, entry by
  # entry, the deck's row and the card's index, to sum each deck's card values.
  defp entries(decks) do
    pairs = for {d, row} <- Enum.with_index(decks), c <- d, do: {row, c}

    {Nx.broadcast(Nx.tensor(0.0, type: :f32), {length(decks)}),
     Nx.tensor(Enum.map(pairs, &[elem(&1, 0)])), Nx.tensor(Enum.map(pairs, &elem(&1, 1)))}
  end

  defp game_tensors(games) do
    {Nx.tensor(Enum.map(games, &elem(&1, 0))), Nx.tensor(Enum.map(games, &elem(&1, 1))),
     Nx.tensor(Enum.map(games, &if(elem(&1, 2), do: 1.0, else: 0.0)), type: :f32)}
  end

  defp initial(k, hidden, rng) do
    {w1, rng} = normals(k * hidden, :math.sqrt(2 / k), rng)
    {w2, rng} = normals(hidden, :math.sqrt(1 / hidden) * 0.1, rng)

    {{Nx.tensor(w1, type: :f32) |> Nx.reshape({k, hidden}),
      Nx.broadcast(Nx.tensor(0.0), {hidden}), Nx.tensor(w2, type: :f32),
      Nx.broadcast(Nx.tensor(0.0), {k}), Nx.tensor(0.0)}, rng}
  end

  defp normals(n, sd, rng) do
    Enum.map_reduce(1..n, rng, fn _, rng ->
      {v, rng} = :rand.normal_s(rng)
      {v * sd, rng}
    end)
  end

  defp map({a, b, c, d, e}, f), do: {f.(a), f.(b), f.(c), f.(d), f.(e)}

  defn card_values({w1, b1, w2, u, _play}, z) do
    Nx.dot(Nx.max(Nx.dot(z, w1) + b1, 0.0), w2) + Nx.dot(z, u)
  end

  defn loss(
         {{_, _, _, _, play} = params, r},
         z,
         {zeros, deck, card},
         a,
         b,
         y,
         {a1, a2, a3},
         decay,
         card_decay,
         mask
       ) do
    values = card_values(params, z) + mask * r
    s = Nx.indexed_add(zeros, deck, Nx.take(values, card))
    logit = Nx.take(s, a) - Nx.take(s, b) + play
    ce = Nx.max(logit, 0.0) - logit * y + Nx.log(1.0 + Nx.exp(-Nx.abs(logit)))
    {w1, _, w2, u, _} = params

    Nx.mean(ce) +
      decay * (Nx.sum((w1 - a1) ** 2) + Nx.sum((w2 - a2) ** 2) + Nx.sum((u - a3) ** 2)) +
      card_decay * Nx.sum(r * r)
  end

  defn step(
         {params, r} = state,
         {m, mr},
         {v, vr},
         z,
         counts,
         a,
         b,
         y,
         anchor,
         mask,
         t,
         opts \\ []
       ) do
    opts = keyword!(opts, rate: 0.01, decay: 1.0e-3, card_decay: 1.0e-3)

    {l, {grads, gr}} =
      value_and_grad(
        state,
        &loss(&1, z, counts, a, b, y, anchor, opts[:decay], opts[:card_decay], mask)
      )

    {r, mr, vr} = adam(r, gr, mr, vr, t, opts[:rate])
    {p1, p2, p3, p4, p5} = params
    {g1, g2, g3, g4, g5} = grads
    {m1, m2, m3, m4, m5} = m
    {v1, v2, v3, v4, v5} = v
    {p1, m1, v1} = adam(p1, g1, m1, v1, t, opts[:rate])
    {p2, m2, v2} = adam(p2, g2, m2, v2, t, opts[:rate])
    {p3, m3, v3} = adam(p3, g3, m3, v3, t, opts[:rate])
    {p4, m4, v4} = adam(p4, g4, m4, v4, t, opts[:rate])
    {p5, m5, v5} = adam(p5, g5, m5, v5, t, opts[:rate])
    {{{p1, p2, p3, p4, p5}, r}, {{m1, m2, m3, m4, m5}, mr}, {{v1, v2, v3, v4, v5}, vr}, l}
  end

  defnp adam(p, g, m, v, t, rate) do
    m = 0.9 * m + 0.1 * g
    v = 0.999 * v + 0.001 * g * g
    m_hat = m / (1 - Nx.pow(0.9, t))
    v_hat = v / (1 - Nx.pow(0.999, t))
    {p - rate * m_hat / (Nx.sqrt(v_hat) + 1.0e-8), m, v}
  end
end
